-- MarketBrain AutoBuy — semi-automatic sniping assistant.
--
-- IMPORTANT (ToS-safe design): this module NEVER buys anything by itself.
-- It only PREPARES a purchase: fills the standard auction "buy" button with
-- the best lot, so a single mouse click by the player confirms it. This is
-- exactly what clicking the row does manually — the game's own purchase flow
-- and its confirmation dialog stay fully in control of the player.
--
-- Workflow:
--   /mb auto on            -> enable assistant mode
--   After every scan+analyze the top deals are queued; pressing the global
--   hotkey (default ALT-SHIFT-B, configurable) arms the NEXT deal: scanner
--   queries that exact item, finds the cheapest fresh lot below our limit
--   price, fills the buyout button and beeps. Player clicks BUY. Press the
--   hotkey again for the next deal.
-- WoW Forever compat shims (auto-injected): SetSize/SetColorTexture/
-- SetAllPoints(true) are not guaranteed on the vanilla-16001 core.
local function MB_SetSize(o, w, h)
  if not o then return end
  if type(o.SetSize) == "function" then pcall(function() o:SetSize(w, h) end); return end
  if w and type(o.SetWidth) == "function" then pcall(function() o:SetWidth(w) end) end
  if h and type(o.SetHeight) == "function" then pcall(function() o:SetHeight(h) end) end
end
local function MB_texAllPoints(t)
  if not t then return end
  if not pcall(function() t:SetAllPoints(true) end) then
    pcall(function() t:SetAllPoints() end)
  end
end
local function MB_texColor(t, r, g, b, a)
  if not t then return end
  a = a or 1
  if type(t.SetColorTexture) == "function" then pcall(function() t:SetColorTexture(r, g, b, a) end)
  elseif type(t.SetVertexColor) == "function" then pcall(function() t:SetVertexColor(r, g, b, a) end) end
end


MarketBrain = MarketBrain or {}
MarketBrain.AutoBuy = {}
local AutoBuy = MarketBrain.AutoBuy

local Util = MarketBrain.Util
local L = MarketBrain.L or {}
setmetatable(L, {__index=function(_,k) return k end})
local Events = MarketBrain.Events

AutoBuy.Queue = {}        -- pending deals [{ id, name, maxUnit, hub, profit, roi }]
AutoBuy.Index = 0         -- pointer into Queue
AutoBuy.Armed = nil       -- currently armed deal being located
AutoBuy.Frame = nil

--------------------------------------------------------------------------------
-- Settings helpers (persisted via Config)
--------------------------------------------------------------------------------
function AutoBuy.Enabled() return MarketBrain.Config.Get("autoBuy") and true or false end
function AutoBuy.SetEnabled(on)
  MarketBrain.Config.Set("autoBuy", on and true or false)
  if not on then AutoBuy.Reset() end
end

function AutoBuy.Hotkey()
  local k = MarketBrain.Config.Get("autoBuyHotkey")
  return (k and k ~= "") and k or "ALT-SHIFT-B"
end

--------------------------------------------------------------------------------
-- Build the queue from analysis results.
-- Priority: sniper lots first (time-limited), then vendor flips (zero risk),
-- then arbitrage, then cheap buys. Duplicates by itemID removed (best kept).
--------------------------------------------------------------------------------
local function dealMaxUnit(d)
  return d.buy or d.min or 0
end

function AutoBuy.RebuildQueue()
  local res = MarketBrain.Engine.Results
  if not res then return end
  local seen, q = {}, {}
  local budget = MarketBrain.Config.Get("autoBuyBudget") or 0

  local function push(list, kind)
    for _, d in ipairs(list or {}) do
      if d.id and not seen[d.id] then
        local maxUnit = dealMaxUnit(d)
        if maxUnit > 0 and (budget <= 0 or maxUnit * math.max(d.units or 1, 1) <= budget) then
          seen[d.id] = true
          q[#q+1] = {
            id = d.id, name = d.name, icon = d.icon, quality = d.quality,
            maxUnit = maxUnit, hub = d.hub or d.from, kind = kind,
            profit = d.profit, roi = d.roi, link = d.link,
          }
        end
      end
    end
  end

  if MarketBrain.MoneyFlow and MarketBrain.MoneyFlow.Results then
    push(MarketBrain.MoneyFlow.Results.sniper, "sniper")
  end
  push(res.vendor, "vendor")
  push(res.arb, "arb")
  push(res.buyCheap, "cheap")

  AutoBuy.Queue = q
  AutoBuy.Index = 0
  if MarketBrain.Config.Get("autoNotify") and #q > 0 then
    Util.Message(("Авто-помощник: %d сделок в очереди. Клавиша: |cffffff00%s|r"):format(#q, AutoBuy.Hotkey()))
  end
end

--------------------------------------------------------------------------------
-- Lot lookup: page through the AH "list" query for an item and find the
-- cheapest unit-price lot with buyout <= maxUnit. Reuses Scanner field indexes.
--------------------------------------------------------------------------------
local lookupFrame, lookupCb, lookupState
local HandleLookupPage -- defined below; referenced by the OnEvent/poll callbacks

local function ListFieldIndexes()
  local A = _G.Auctionator
  if A and A.Constants and A.Constants.AuctionItemInfo then
    local C = A.Constants.AuctionItemInfo
    return C.Quantity or 3, C.Buyout or 10, C.ItemID or 17, 5
  end
  return 3, 10, 17, 5
end

local function FinishLookup(found)
  local cb = lookupCb
  lookupCb = nil
  if lookupFrame then MarketBrain.AHCompat.Unregister(lookupFrame) end
  MarketBrain.AHCompat.CancelWait()
  lookupState = nil
  if cb then cb(found) end
end

local function EvaluateList(maxUnit)
  local n = MarketBrain.AHCompat.NumAuctions("list")
  if not n or n == 0 then return nil end
  local iQty, iBuyout, iItemID, iRemaining = ListFieldIndexes()
  local best = nil
  for i = 1, n do
    local info = MarketBrain.AHCompat.AuctionInfo("list", i)
    if not info then break end
    local itemID = info[iItemID]
    local buyout = info[iBuyout]
    if itemID and buyout and buyout > 0 then
      local qty = math.max(info[iQty] or 1, 1)
      local unit = math.floor(buyout / qty)
      if unit <= maxUnit and (not best or unit < best.unit) then
        best = { index = i, unit = unit, buyout = buyout, qty = qty,
                 remaining = info[iRemaining], link = MarketBrain.AHCompat.AuctionLink("list", i) }
      end
    end
  end
  return best
end

-- nameQuery: search string; maxUnit: per-unit copper limit; cb(lot|nil, err)
function AutoBuy.FindBestLot(name, maxUnit, cb)
  if not Events.IsAHOpen() then cb(nil, "ah_closed") return end
  if lookupCb then cb(nil, "busy") return end
  lookupCb = cb
  lookupState = maxUnit
  if not lookupFrame then
    lookupFrame = CreateFrame("Frame")
    Widgets.SetScript(lookupFrame, "OnEvent", function(self, event)
      if event ~= MarketBrain.AHCompat.EventName or not lookupCb then return end
      MarketBrain.AHCompat.Unregister(self)
      HandleLookupPage()
    end)
  end
  lookupFrame.page = 0
  lookupFrame.name = name or ""
  local ok = MarketBrain.AHCompat.Query(name or "", nil, nil, 0, nil, nil, false, 0, nil, true, nil)
  if not ok then FinishLookup(nil) return end
  if MarketBrain.AHCompat.HasEvent() then
    MarketBrain.AHCompat.Register(lookupFrame)
  else
    -- WoW Forever client without the list-update event: poll for results.
    MarketBrain.AHCompat.WaitForUpdate(HandleLookupPage, 4)
  end
end

-- One lookup step: evaluate current list view; if no hit, advance a page.
HandleLookupPage = function()
  if not lookupCb then return end
  local best = EvaluateList(lookupState)
  if best then
    FinishLookup(best)
  else
    local page = (lookupFrame and lookupFrame.page or 0) + 1
    if lookupFrame then lookupFrame.page = page end
    if page >= 10 then
      if lookupFrame then lookupFrame.page = 0 end
      FinishLookup(nil)
    else
      local ok = MarketBrain.AHCompat.Query(
        (lookupFrame and lookupFrame.name) or "", nil, nil, page * 15, nil, nil, false, 0, nil, true, nil)
      if not ok then FinishLookup(nil) return end
      if MarketBrain.AHCompat.HasEvent() then
        MarketBrain.AHCompat.Register(lookupFrame)
      else
        MarketBrain.AHCompat.WaitForUpdate(HandleLookupPage, 4)
      end
    end
  end
end

--------------------------------------------------------------------------------
-- Arm the next deal: locate its cheapest lot and fill the buy button.
--------------------------------------------------------------------------------
local function PlayAlert()
  if PlaySoundFile then
    pcall(PlaySoundFile, "Sound\\Interface\\RaidWarning.ogg", "Master")
  elseif PlaySound then
    pcall(PlaySound, SOUND, "Master")
  end
end

function AutoBuy.ArmNext()
  if not AutoBuy.Enabled() then
    Util.Error(L.AUTOBUY_DISABLED or "Авто-режим выключен (Настройки → Авто-помощник).")
    return
  end
  if not Events.IsAHOpen() then
    Util.Error(L.NOT_AT_AH)
    return
  end
  if #AutoBuy.Queue == 0 then
    Util.Message("Очередь пуста. Сначала выполните скан (кнопка «Скан» или /mb scan).")
    return
  end
  AutoBuy.Index = AutoBuy.Index + 1
  if AutoBuy.Index > #AutoBuy.Queue then
    Util.Message("|cff66ff66Очередь авто-покупок завершена!|r (" .. #AutoBuy.Queue .. " сделок просмотрено)")
    AutoBuy.Index = 0
    return
  end
  local deal = AutoBuy.Queue[AutoBuy.Index]
  AutoBuy.Armed = deal
  Util.Message(("▶ %s (%d/%d): цель ≤ %s за штуку — ищу лучший лот..."):format(
    deal.name, AutoBuy.Index, #AutoBuy.Queue, Util.Money(deal.maxUnit)))

  AutoBuy.FindBestLot(deal.name, deal.maxUnit, function(lot, err)
    if err == "ah_closed" then Util.Error(L.NOT_AT_AH) return end
    if err == "busy" then Util.Error("Поиск уже выполняется…") return end
    if not lot then
      Util.Message(("✖ %s: лотов ниже %s не найдено — пропускаю. Следующий: ещё раз клавиша.")
        :format(deal.name, Util.Money(deal.maxUnit)))
      return
    end
    -- Fill the standard buy flow WITHOUT auto-purchasing: we select the best
    -- lot in the list view so the native BUY button targets it. The player
    -- confirms with a click — Blizzard's purchase path stays fully manual.
    pcall(function()
      if _G.SelectAuctionItem then
        SelectAuctionItem("list", lot.index - 1) -- API is 0-based
      end
    end)
    PlayAlert()
    local W = MarketBrain.Widgets
    local tt = (type(GameTooltip) == "table") and GameTooltip or nil
    if W and tt then
      if W.TTSetOwner(tt, WorldFrame, "ANCHOR_NONE") then
        W.TTHyperlink(tt, lot.link or deal.link or ("item:" .. deal.id))
        W.TTShow(tt)
      end
    end
    Util.Message(("✔ %s: лучший лот %s шт за %s (%s/шт) — подтвердите покупку кнопкой BUY. Profит ~%s/шт.")
      :format(deal.name, lot.qty, Util.Money(lot.buyout), Util.Money(lot.unit), Util.Money(deal.profit or 0)))
    AutoBuy.LastFound = lot
  end)
end

function AutoBuy.Reset()
  AutoBuy.Queue = {}
  AutoBuy.Index = 0
  AutoBuy.Armed = nil
end

--------------------------------------------------------------------------------
-- Hidden hotkey button (bindable in Standard Controls → Key Bindings)
--------------------------------------------------------------------------------
local function listenersRef()
  -- Events keeps its listener table local; re-registering with the same id is
  -- idempotent anyway (Events.On overwrites by id), so just call On directly.
  return MarketBrain.Events
end

function AutoBuy.Init()
  if AutoBuy.Frame then return end
  local f = CreateFrame("Button", "MarketBrainAutoBuyButton", UIParent)
  MB_SetSize(f, 1, 1); f:ClearAllPoints(); f:SetPoint("CENTER")
  -- SetMotionScriptsWhileDisabled is retail-era; may be absent on Forever core.
  pcall(function() f:SetMotionScriptsWhileDisabled(true) end)
  if f.RegisterForClicks then pcall(function() f:RegisterForClicks("AnyUp") end) end
  Widgets.SetScript(f, "OnClick", function() AutoBuy.ArmNext() end)
  Widgets.SetScript(f, "OnShow", function() f:Hide() end)
  AutoBuy.Frame = f

  -- Rebuild the queue automatically after every analysis
  listenersRef().On(MarketBrain.Events.ANALYZED, "AutoBuy", function()
    if AutoBuy.Enabled() then AutoBuy.RebuildQueue() end
  end)
end
