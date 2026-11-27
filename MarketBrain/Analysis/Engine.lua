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
local HUBS = { "ORGRIMMAR", "BOOTY_BAY" }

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
  return (time() - stats.lastUpdate) < 6 * 3600 -- data older than 6h is stale
end

function Engine.Analyze()
  local res = { generated = time(), buyCheap = {}, sellHigh = {}, arb = {}, vendor = {}, watch = {} }

  for itemID, entry in pairs(MarketBrain.Scanner.Items) do
    if entry.name then
      local o, b = hubStats(entry, "ORGRIMMAR"), hubStats(entry, "BOOTY_BAY")
      local avgO = (o and o.count and o.count > 0) and math.floor(o.sum / o.count) or nil
      local avgB = (b and b.count and b.count > 0) and math.floor(b.sum / b.count) or nil
      local globalAvg = nil
      if avgO and avgB then globalAvg = math.floor((avgO + avgB) / 2)
      elseif avgO then globalAvg = avgO
      elseif avgB then globalAvg = avgB end

      ------------------------------------------------------------------
      -- 1) BUY CHEAP: min price here is well below the fair value
      ------------------------------------------------------------------
      for _, pair in ipairs({ { h = "ORGRIMMAR", s = o, alt = avgB }, { h = "BOOTY_BAY", s = b, alt = avgO } }) do
        local stats = pair.s
        if stats and freshEnough(stats) then
          local fair = pair.alt or globalAvg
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
      -- 2) SELL HIGH: current max is far above average -> post just under max
      ------------------------------------------------------------------
      for _, pair in ipairs({ { h = "ORGRIMMAR", s = o, avg = avgO }, { h = "BOOTY_BAY", s = b, avg = avgB } }) do
        local stats = pair.s
        if stats and freshEnough(stats) and stats.max and pair.avg and stats.max > pair.avg * 1.15 then
          local target = stats.max - 1 -- undercut the top lot by 1 copper
          local profit = netFlip(pair.avg, target)
          if profit then
            local roi = roiPct(profit, pair.avg)
            if passesFilters(profit, roi) then
              table.insert(res.sellHigh, {
                id = itemID, name = entry.name, icon = entry.icon, quality = entry.quality,
                hub = pair.h, max = stats.max, avg = pair.avg, count = stats.count, units = stats.units,
                profit = profit, roi = roi,
              })
            end
          end
        end
      end

      ------------------------------------------------------------------
      -- 3) HUB ARBITRAGE: buy min@cheapHub, sell near avg@expensiveHub
      ------------------------------------------------------------------
      if enoughLots(o) and enoughLots(b) and freshEnough(o) and freshEnough(b) then
        local cheap, expensive, cheapName, expName = o, b, "ORGRIMMAR", "BOOTY_BAY"
        if (avgB or 0) < (avgO or 0) then
          cheap, expensive, cheapName, expName = b, o, "BOOTY_BAY", "ORGRIMMAR"
        end
        if cheap.min and expensive.min then
          -- realistic exit: we can't beat the destination's current min, so price just under it
          local sellAt = expensive.min - 1
          local profit = netFlip(cheap.min, sellAt)
          if profit then
            local roi = roiPct(profit, cheap.min)
            if passesFilters(profit, roi) then
              local transferFee = 0 -- mailbox fee negligible; kept for future config
              table.insert(res.arb, {
                id = itemID, name = entry.name, icon = entry.icon, quality = entry.quality,
                from = cheapName, to = expName,
                buy = cheap.min, sell = sellAt,
                profit = profit - transferFee, roi = roiPct(profit - transferFee, cheap.min),
                buyCount = cheap.count, sellCount = expensive.count,
                units = math.min(cheap.units or 1, expensive.units or 1),
                link = cheap.bestLink,
              })
            end
          end
        end
      end

      ------------------------------------------------------------------
      -- 4) VENDOR FLIP: AH min below vendor sell price
      --    Uses last-known data even if slightly stale, since vendor prices
      --    never change and the AH minimum is a hard "you could buy it now"
      --    signal from the most recent scan of either hub.
      ------------------------------------------------------------------
      if ConfigVal("includeVendor") then
        local vSell = MarketBrain.VendorCache and MarketBrain.VendorCache.SellPrice(itemID)
        if vSell and vSell > 0 then
          for _, pair in ipairs({ { h = "ORGRIMMAR", s = o }, { h = "BOOTY_BAY", s = b } }) do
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
  -- 5) WATCHLIST trends
  ------------------------------------------------------------------
  MARKETBRAIN_DB = MARKETBRAIN_DB or {}
  local history = MARKETBRAIN_DB.history or {}
  for key, w in pairs(MarketBrain.Watchlist.All()) do
    local id = tonumber(key) or w.id
    local entry = MarketBrain.Scanner.Items[id]
    if entry then
      local o, b = hubStats(entry, "ORGRIMMAR"), hubStats(entry, "BOOTY_BAY")
      local cur = (o and o.min) or (b and b.min)
      local hist = history[key]
      local prev = hist and hist.prevMin or nil
      local delta = nil
      if cur and prev and prev > 0 then delta = cur - prev end
      table.insert(res.watch, {
        id = id, name = entry.name, icon = entry.icon, quality = entry.quality,
        min = cur, avgO = o and o.count and math.floor(o.sum / o.count) or nil,
        avgB = b and b.count and math.floor(b.sum / b.count) or nil,
        delta = delta,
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
  local day = math.floor(time() / 86400)
  for itemID, entry in pairs(MarketBrain.Scanner.Items) do
    local o, b = entry.hubs and entry.hubs.ORGRIMMAR, entry.hubs and entry.hubs.BOOTY_BAY
    local minNow = math.min((o and o.min) or math.huge, (b and b.min) or math.huge)
    if minNow < math.huge then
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

return Engine
