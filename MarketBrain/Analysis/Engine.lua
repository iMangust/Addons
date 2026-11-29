-- MarketBrain analysis engine
-- Turns the raw scanner snapshot into ranked, actionable deals:
--   1. BUY_CHEAP   — items listed far below their average/other-hub price right now
--   2. SELL_HIGH   — items whose current max bid-out is far above average (post yours under it)
--   3. ARBITRAGE   — buy at hub A (Оргриммар), sell at hub B (Пиратская Бухта)
--   4. VENDOR_FLIP — buy on AH cheaper than vendor sell price
--   5. WATCHLIST   — tracked items with trend info
MarketBrain = MarketBrain or {}
MarketBrain.Engine = {}
local Engine = MarketBrain.Engine

Engine.Results = nil -- { buyCheap = {}, sellHigh = {}, arb = {}, vendor = {}, watch = {}, generated = ts }

local Util = MarketBrain.Util
-- HUBS is intentionally NOT hardcoded: every auction house we ever see is
-- tracked dynamically in entry.hubs[hubKey]. Helpers below enumerate them.

--------------------------------------------------------------------------------
-- Hub enumeration helpers (work with ANY number of hubs)
--------------------------------------------------------------------------------
local function hubList(entry)
  local out = {}
  for key, stats in pairs(entry.hubs or {}) do
    out[#out+1] = { h = key, s = stats }
  end
  table.sort(out, function(a, b) return a.h < b.h end) -- stable order
  return out
end

local function avgOf(stats)
  if stats and stats.count and stats.count > 0 then
    return math.floor(stats.sum / stats.count)
  end
  return nil
end

-- Global average across all hubs + per-hub averages
local function hubAverages(entry)
  local perHub, total, n = {}, 0, 0
  for _, pair in ipairs(hubList(entry)) do
    local a = avgOf(pair.s)
    if a then
      perHub[pair.h] = a
      total = total + a
      n = n + 1
    end
  end
  local globalAvg = n > 0 and math.floor(total / n) or nil
  return perHub, globalAvg
end

--------------------------------------------------------------------------------
-- Economics helpers
--------------------------------------------------------------------------------
-- WoW Forever (cataclysm-classic style) deposit: 5% of listing price for 12h,
-- 15% for 24h (we assume 12h postings by default). Conserved per-unit since
-- deposit scales with stack price.
local function depositRate() return MarketBrain.Config.Get("ahDepositRate") or 0.05 end

-- Net profit per unit when buying at `buy` and selling a stack at `sellPricePerUnit`
local function netFlip(buy, sell)
  if not buy or not sell or buy <= 0 or sell <= 0 then return nil end
  local fee = math.floor(sell * depositRate())
  local profit = sell - fee - buy
  if profit <= 0 then return nil end
  return profit
end

-- Auctionator's database is realm-wide; on WoW Forever the two AH hubs share it.
-- When our own scanner has no fresh data for an item, treat the last known
-- minimum as a fair-value baseline so vendor flips / cheap listings still show.
local function fallbackFair(entry)
  local best = nil
  for _, s in pairs(entry.hubs or {}) do
    if s.min and s.min > 0 and (not best or s.min < best) then best = s.min end
  end
  return best
end

local function roiPct(profit, cost)
  if not profit or not cost or cost <= 0 then return 0 end
  return profit / cost * 100
end

-- small helper to keep Config access terse & safe
local function ConfigVal(key)
  return MarketBrain.Config.Get(key)
end

local function passesFilters(profitPerUnit, roi)
  if profitPerUnit == nil then return false end
  if profitPerUnit < (ConfigVal("minProfitPerUnit")) then return false end
  if roi < (ConfigVal("minRoi")) then return false end
  return true
end

--------------------------------------------------------------------------------
-- Deal builders
--------------------------------------------------------------------------------
local function hubStats(entry, hub) return entry.hubs and entry.hubs[hub] end

local function enoughLots(stats)
  return stats and stats.count and stats.count >= (ConfigVal("minAuctions") or 2)
end

local function freshEnough(stats)
  if not stats or not stats.lastUpdate then return false end
  return (GetTime() - stats.lastUpdate) < 6 * 3600 -- data older than 6h is stale
end

function Engine.Analyze()
  local res = { generated = GetTime(), buyCheap = {}, sellHigh = {}, arb = {}, vendor = {}, watch = {} }

  for itemID, entry in pairs(MarketBrain.Scanner.Items) do
    if entry.name then
      local hubs = hubList(entry)
      local perHubAvg, globalAvg = hubAverages(entry)

      ------------------------------------------------------------------
      -- 1) BUY CHEAP: min price at a hub is well below the fair value
      --    (fair = average of ALL OTHER hubs, falling back to global avg)
      ------------------------------------------------------------------
      for _, pair in ipairs(hubs) do
        local stats = pair.s
        if stats and freshEnough(stats) then
          -- fair value excluding this hub itself
          local sum, n, fair = 0, 0, nil
          for _, other in ipairs(hubs) do
            if other.h ~= pair.h then
              local a = perHubAvg[other.h]
              if a then sum = sum + a; n = n + 1 end
            end
          end
          if n > 0 then fair = math.floor(sum / n) else fair = globalAvg end
          if fair and stats.min and stats.min < fair then
            local profit = fair - stats.min
            local roi = roiPct(profit, stats.min)
            if passesFilters(profit, roi) then
              table.insert(res.buyCheap, {
                id = itemID, name = entry.name, icon = entry.icon, quality = entry.quality,
                hub = pair.h, min = stats.min, avg = fair, count = stats.count, units = stats.units,
                profit = profit, roi = roi, link = stats.bestLink,
              })
            end
          end
        end
      end

      ------------------------------------------------------------------
      -- 2) SELL HIGH: current max at a hub is far above that hub's
      --    average -> post just under max to catch the fat buyer
      ------------------------------------------------------------------
      for _, pair in ipairs(hubs) do
        local stats = pair.s
        local avg = perHubAvg[pair.h]
        if stats and freshEnough(stats) and stats.max and avg and stats.max > avg * 1.15 then
          local target = stats.max - 1 -- undercut the top lot by 1 copper
          local profit = netFlip(avg, target)
          if profit then
            local roi = roiPct(profit, avg)
            if passesFilters(profit, roi) then
              table.insert(res.sellHigh, {
                id = itemID, name = entry.name, icon = entry.icon, quality = entry.quality,
                hub = pair.h, max = stats.max, avg = avg, count = stats.count, units = stats.units,
                profit = profit, roi = roi,
              })
            end
          end
        end
      end

      ------------------------------------------------------------------
      -- 3) HUB ARBITRAGE: compare EVERY pair of hubs we have data for.
      --    Buy min@cheapHub, sell just under min@expensiveHub.
      --    Keeps only the best (max-profit) direction per item.
      ------------------------------------------------------------------
      local bestArb = nil
      for _, cheapPair in ipairs(hubs) do
        for _, expPair in ipairs(hubs) do
          if cheapPair.h ~= expPair.h
             and enoughLots(cheapPair.s) and enoughLots(expPair.s)
             and freshEnough(cheapPair.s) and freshEnough(expPair.s) then
            local cheap, expensive = cheapPair.s, expPair.s
            if cheap.min and expensive.min and expensive.min > cheap.min then
              -- realistic exit: we can't beat the destination's current min
              local sellAt = expensive.min - 1
              local profit = netFlip(cheap.min, sellAt)
              if profit and (not bestArb or profit > bestArb.profit) then
                bestArb = {
                  id = itemID, name = entry.name, icon = entry.icon, quality = entry.quality,
                  from = cheapPair.h, to = expPair.h,
                  buy = cheap.min, sell = sellAt,
                  profit = profit, roi = roiPct(profit, cheap.min),
                  buyCount = cheap.count, sellCount = expensive.count,
                  units = math.min(cheap.units or 1, expensive.units or 1),
                  link = cheap.bestLink,
                }
              end
            end
          end
        end
      end
      if bestArb and passesFilters(bestArb.profit, bestArb.roi) then
        table.insert(res.arb, bestArb)
      end

      ------------------------------------------------------------------
      -- 4) VENDOR FLIP: AH min (at ANY hub) below vendor sell price
      --    Uses last-known data even if slightly stale, since vendor prices
      --    never change and the AH minimum is a hard "you could buy it now"
      --    signal from the most recent scan.
      ------------------------------------------------------------------
      if ConfigVal("includeVendor") then
        local vSell = MarketBrain.VendorCache and MarketBrain.VendorCache.SellPrice(itemID)
        if vSell and vSell > 0 then
          for _, pair in ipairs(hubs) do
            local stats = pair.s
            if stats and stats.min and stats.min > 0 and stats.min < vSell then
              -- no AH deposit when selling to vendor; pure margin
              local profit = vSell - stats.min
              local roi = roiPct(profit, stats.min)
              if passesFilters(profit, roi) then
                table.insert(res.vendor, {
                  id = itemID, name = entry.name, icon = entry.icon, quality = entry.quality,
                  hub = pair.h, buy = stats.min, vendor = vSell, count = stats.count,
                  units = stats.units, profit = profit, roi = roi, link = stats.bestLink,
                })
              end
            end
          end
        end
      end
    end
  end

  ------------------------------------------------------------------
  -- 5) WATCHLIST trends (all hubs)
  ------------------------------------------------------------------
  MARKETBRAIN_DB = MARKETBRAIN_DB or {}
  local history = MARKETBRAIN_DB.history or {}
  for key, w in pairs(MarketBrain.Watchlist.All()) do
    local id = tonumber(key) or w.id
    local entry = MarketBrain.Scanner.Items[id]
    if entry then
      local cur, curHub = nil, nil
      for _, pair in ipairs(hubList(entry)) do
        if pair.s.min and pair.s.min > 0 and (not cur or pair.s.min < cur) then
          cur, curHub = pair.s.min, pair.h
        end
      end
      local hist = history[key]
      local prev = hist and hist.prevMin or nil
      local delta = nil
      if cur and prev and prev > 0 then delta = cur - prev end
      table.insert(res.watch, {
        id = id, name = entry.name, icon = entry.icon, quality = entry.quality,
        min = cur, hub = curHub, delta = delta,
      })
    end
  end

  Engine.sortAll(res)

  local maxRows = ConfigVal("maxRows") or 60
  for _, listName in ipairs({ "buyCheap", "sellHigh", "arb", "vendor" }) do
    -- precompute total profit so the UI can sort by it
    for _, d in ipairs(res[listName]) do
      d.total = (d.profit or 0) * math.max(d.units or 1, 1)
    end
    if #res[listName] > maxRows then
      for i = #res[listName], maxRows + 1, -1 do res[listName][i] = nil end
    end
  end

  Engine.saveHistory()
  Engine.detectOpportunities(res)
  if MarketBrain.MoneyFlow then
    MarketBrain.MoneyFlow.RecordDaily()
    MarketBrain.MoneyFlow.Analyze()
  end
  Engine.Results = res
  MarketBrain.Events.Fire(MarketBrain.Events.ANALYZED, res)
  return res
end

function Engine.sortAll(res)
  table.sort(res.buyCheap, function(a, x) return a.roi > x.roi end)
  table.sort(res.sellHigh, function(a, x) return (a.profit or 0) > (x.profit or 0) end)
  table.sort(res.arb,      function(a, x) return (a.profit or 0) > (x.profit or 0) end)
  table.sort(res.vendor,   function(a, x) return a.roi > x.roi end)
end

-- Persist a lightweight daily price history for watchlist + trend arrows
function Engine.saveHistory()
  MARKETBRAIN_DB = MARKETBRAIN_DB or {}
  MARKETBRAIN_DB.history = MARKETBRAIN_DB.history or {}
  local day = math.floor(GetTime() / 86400)
  for itemID, entry in pairs(MarketBrain.Scanner.Items) do
    -- cheapest current min across ALL hubs
    local minNow = nil
    for _, s in pairs(entry.hubs or {}) do
      if s.min and s.min > 0 and (not minNow or s.min < minNow) then minNow = s.min end
    end
    if minNow then
      local key = tostring(itemID)
      local h = MARKETBRAIN_DB.history[key]
      if not h then
        h = { firstMin = minNow, prevMin = nil, day = day }
        MARKETBRAIN_DB.history[key] = h
      elseif h.day ~= day then
        h.prevMin = h.lastMin or h.firstMin
        h.day = day
      end
      h.lastMin = minNow
    end
  end
end

-- Convenience: best overall opportunities across categories, for the dashboard header
function Engine.TopSummary(limit)
  limit = limit or 3
  local out = {}
  local res = Engine.Results
  if not res then return out end
  local pools = {
    { list = res.arb,     kind = "arb" },
    { list = res.buyCheap, kind = "buy" },
    { list = res.vendor,  kind = "vendor" },
  }
  for _, p in ipairs(pools) do
    for i = 1, math.min(limit, #p.list) do
      table.insert(out, { kind = p.kind, deal = p.list[i] })
    end
  end
  table.sort(out, function(a, b) return (a.deal.roi or 0) > (b.deal.roi or 0) end)
  local trimmed = {}
  for i = 1, math.min(limit * 2, #out) do trimmed[i] = out[i] end
  return trimmed
end

--------------------------------------------------------------------------------
-- Opportunity alerts: notify about NEW high-value deals between scans.
-- Compares current results with the previously announced set so you get pinged
-- only when fresh money appears (not spam on every re-analysis).
--------------------------------------------------------------------------------
local ANNOUNCE_COOLDOWN = 30 * 60 -- don't ping the same item more often than 30 min

function Engine.detectOpportunities(res)
  MARKETBRAIN_DB = MARKETBRAIN_DB or {}
  local seen = MARKETBRAIN_DB.announced
  if not seen then seen = {}; MARKETBRAIN_DB.announced = seen end
  local now = GetTime()

  -- prune stale entries (>24h)
  for k, ts in pairs(seen) do
    if now - ts > 86400 then seen[k] = nil end
  end

  local candidates = {}
  for _, d in ipairs(res.arb or {})   do candidates[#candidates+1] = { tag = L and "⇄" or "<->", deal = d } end
  for _, d in ipairs(res.buyCheap or {}) do
    if (d.roi or 0) >= 50 then candidates[#candidates+1] = { tag = "▼", deal = d } end
  end
  for _, d in ipairs(res.vendor or {}) do
    if (d.roi or 0) >= 50 then candidates[#candidates+1] = { tag = "⚒", deal = d } end
  end

  table.sort(candidates, function(a, b) return (a.deal.profit or 0) > (b.deal.profit or 0) end)

  local Util = MarketBrain.Util
  local announced = 0
  for _, c in ipairs(candidates) do
    if announced >= 3 then break end
    local d = c.deal
    local key = tostring(d.id) .. "|" .. tostring(d.from or d.hub)
    if not seen[key] then
      seen[key] = now
      announced = announced + 1
      if Util and Util.Message then
        Util.Message(string.format("%s %s |cffffd100+%s|r (%.0f%%)",
          c.tag, d.name or "?", Util.Money(d.profit, true), d.roi or 0))
      end
    end
  end
end

return Engine
