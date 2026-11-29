-- MarketBrain Automation — hands-free market loop.
--
-- Three cooperating pieces:
--  1) Scheduler: periodic passive refresh (sync Auctionator DB + re-analyze)
--     and opportunistic full scans when you're standing at an AH.
--  2) AutoPoster: takes the best SELL_HIGH deals and fills the standard
--     auction "sell" form (item on cursor from bags, price prefilled). The
--     player clicks CREATE AUCTION to confirm — nothing is posted silently.
--  3) Ledger: tracks posted/expected profit so automation stays honest.
--
-- All of it is opt-in via settings; defaults are OFF for posting, ON-light
-- for the passive scheduler once the user enables autoMode.
MarketBrain = MarketBrain or {}
MarketBrain.Automation = {}
local Auto = MarketBrain.Automation

local Util = MarketBrain.Util
local L = MarketBrain.L
local Events = MarketBrain.Events

Auto.Active = false
Auto.Timer = nil
Auto.PostQueue = {}
Auto.PostIndex = 0
Auto.LastFullScan = 0
Auto.SessionProfit = 0 -- expected copper queued this session

--------------------------------------------------------------------------------
-- Settings shortcuts
--------------------------------------------------------------------------------
local function cfg(k) return MarketBrain.Config.Get(k) end

function Auto.IsEnabled() return cfg("autoMode") and true or false end

function Auto.SetEnabled(on)
  MarketBrain.Config.Set("autoMode", on and true or false)
  if on then Auto.Start() else Auto.Stop() end
end

--------------------------------------------------------------------------------
-- Scheduler
--------------------------------------------------------------------------------
function Auto.Start()
  Auto.Stop()
  if not Auto.IsEnabled() then return end
  Auto.Active = true
  local interval = math.max(cfg("autoInterval") or 15, 5) * 60

  Auto.Timer = MarketBrain.AHCompat.NewTicker(interval, function()
    Auto.Tick()
  end)
  Util.Message(("Авто-режим включён: обновление каждые %d мин. Авто-размещение: %s")
    :format(interval, cfg("autoPost") and "|cffffa500ВКЛ (подтверждение кликом)|r" or "|cff888888выкл|r"))
end

function Auto.Stop()
  Auto.Active = false
  if Auto.Timer then Auto.Timer:Cancel(); Auto.Timer = nil end
end

function Auto.Tick()
  if not Auto.IsEnabled() then Auto.Stop() return end
  -- 1) cheap: pull latest prices from Auctionator's DB and recompute
  MarketBrain.Init.SyncFromAuctionator()
  if cfg("autoAnalyze") ~= false then
    MarketBrain.Engine.Analyze()
  end

  -- 2) opportunistic FULL scan if we happen to be at an AH and data is old
  local maxAge = (cfg("autoRescanHours") or 6) * 3600
  if Events.IsAHOpen() and (GetTime() - Auto.LastFullScan) > maxAge then
    if not MarketBrain.Scanner.Scanning then
      Auto.LastFullScan = GetTime()
      Util.Message("Авто-режим: вы на аукционе, запускаю полный скан…")
      MarketBrain.Scanner.StartFullScan()
    end
  end

  -- 3) build the posting queue from fresh results
  if cfg("autoPost") then Auto.BuildPostQueue() end
end

--------------------------------------------------------------------------------
-- AutoPoster
-- Sell-high deals tell us: item, hub, target price (just under current max).
-- To post we need the item in bags. We scan the bags for matching itemIDs and
-- prepare ONE posting at a time; the player confirms with one click.
--------------------------------------------------------------------------------
function Auto.BuildPostQueue()
  local res = MarketBrain.Engine.Results
  if not res then return end
  local minRoi = cfg("minRoi") or 10
  local q, seen = {}, {}
  for _, d in ipairs(res.sellHigh or {}) do
    if d.id and not seen[d.id] and (d.roi or 0) >= minRoi then
      seen[d.id] = true
      q[#q+1] = { id = d.id, name = d.name, target = d.target or d.max, avg = d.avg, roi = d.roi }
    end
  end
  table.sort(q, function(a, b) return (a.roi or 0) > (b.roi or 0) end)
  local cap = cfg("autoPostLimit") or 10
  if #q > cap then for i = #q, cap + 1, -1 do q[i] = nil end end
  Auto.PostQueue = q
  Auto.PostIndex = 0
end

-- Find first bag slot containing itemID (bags only, skip bank)
local function FindInBags(itemID)
  for bag = 0, NUM_BAG_SLOTS or 4 do
    local numSlots = GetContainerNumSlots(bag) or 0
    for slot = 1, numSlots do
      local link = GetContainerItemLink(bag, slot)
      if link and Util.ItemIDFromLink(link) == itemID then
        return bag, slot
      end
    end
  end
  return nil
end

function Auto.NextPosting()
  if not cfg("autoPost") then
    Util.Error("Авто-размещение выключено (Настройки → Авто-режим).")
    return
  end
  if not Events.IsAHOpen() then Util.Error(L.NOT_AT_AH) return end
  if #Auto.PostQueue == 0 then
    Auto.BuildPostQueue()
    if #Auto.PostQueue == 0 then
      Util.Message("Нет сделок «Продать дорого» для размещения. Выполните скан.")
      return
    end
  end

  -- advance until we find something actually in our bags
  while Auto.PostIndex < #Auto.PostQueue do
    Auto.PostIndex = Auto.PostIndex + 1
    local deal = Auto.PostQueue[Auto.PostIndex]
    local bag, slot = FindInBags(deal.id)
    if bag then
      Auto.PreparePosting(deal, bag, slot)
      return
    end
  end
  Util.Message("|cffffa500Все сделки в очереди размещены или предметов нет в сумках.|r Итог сессии: ~" .. Util.Money(Auto.SessionProfit))
  Auto.PostIndex = 0
end

function Auto.PreparePosting(deal, bag, slot)
  -- Put the item on the cursor and prefill the buyout price field with our
  -- target price. WE DO NOT press START AUCTION — that final click is the
  -- player's confirmation (ToS-safe).
  local ok = PickContainerItem(bag, slot)
  if not ok then
    Util.Message("Не удалось взять " .. deal.name .. " из сумки — пропускаю.")
    Auto.NextPosting()
    return
  end

  local stackSize = select(2, GetContainerItemInfo(bag, slot)) or 1
  local unitPrice = deal.target or deal.avg or 0
  local total = math.floor(unitPrice * math.max(stackSize, 1))

  -- Prefill the buyout field of whichever AH frame this client uses. Frame
  -- names differ across versions, so probe a list of known candidates and
  -- never error if none exist. The player still drags the (already cursorred)
  -- item into the sell slot and presses CREATE AUCTION to confirm.
  local BUYOUT_FIELDS = { "AuctionFrameBuyoutPrice", "AuctionsBuyOutPrice", "BuyoutPrice" }
  pcall(function()
    for _, name in ipairs(BUYOUT_FIELDS) do
      local edit = _G[name]
      if edit and edit.SetText and edit.IsShown and edit:IsShown() then
        edit:SetText(tostring(total)) -- copper amount, as the frame expects
        break
      end
    end
    local modern = _G.AuctionHouseFrame and _G.AuctionHouseFrame.BuyoutPrice
    if modern then
      local box = modern.EditBox or modern
      if box.SetText then box:SetText(tostring(total)) end
    end
  end)

  Auto.SessionProfit = Auto.SessionProfit + math.max((unitPrice - (deal.avg or unitPrice)) * stackSize, 0)
  Util.Message(("▶ %d/%d %s x%d: цена на курсоре |cffffd100%s|r — бросьте предмет в слот продажи и нажмите СОЗДАТЬ АУКЦИОН.")
    :format(Auto.PostIndex, #Auto.PostQueue, deal.name, stackSize, Util.Money(total)))
end

--------------------------------------------------------------------------------
-- Ledger: remember what we prepared, rough session stats
--------------------------------------------------------------------------------
function Auto.LogPosted(name, price)
  MARKETBRAIN_DB = MARKETBRAIN_DB or {}
  local log = MARKETBRAIN_DB.postLog
  if not log then log = {}; MARKETBRAIN_DB.postLog = log end
  log[#log+1] = { name = name, price = price, ts = GetTime() }
  while #log > 200 do table.remove(log, 1) end
end

function Auto.SessionSummary()
  local n = Auto.PostIndex
  return ("Очередь размещения: %d позиций, подготовлено %d, ожидаемая маржа ~%s")
    :format(#Auto.PostQueue, n, Util.Money(Auto.SessionProfit))
end

--------------------------------------------------------------------------------
-- Wire-up: start scheduler when analysis pipeline first runs / login
--------------------------------------------------------------------------------
Events.On(Events.SCAN_FINISHED, "Automation", function(success)
  if success and Auto.IsEnabled() then Auto.LastFullScan = GetTime() end
end)

function Auto.Init()
  if Auto.IsEnabled() then Auto.Start() end
end

return Auto
