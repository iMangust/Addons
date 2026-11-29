-- MarketBrain bootstrap: slash commands, Auctionator integration, auto-analysis.
-- This file loads last (see MarketBrain.toc) so every module is defined.
MarketBrain = MarketBrain or {}

local Util = MarketBrain.Util
local L = MarketBrain.L or {}
setmetatable(L, {__index=function(_,k) return k end})
local Events = MarketBrain.Events

local Init = {}
MarketBrain.Init = Init

Init.Ready = false

--------------------------------------------------------------------------------
-- Database sync from Auctionator (passive reuse of its full-scan results)
-- After every Auctionator scan we refresh the "other hub" baseline prices from
-- AUCTIONATOR_PRICE_DATABASE and re-run the analysis if autoAnalyze is on.
--------------------------------------------------------------------------------
-- WoW Forever ships an older API where C_Item may be absent AND its
-- GetItemInfoInstant rejects bare numeric IDs — delegate to the hardened
-- wrapper in Util (pcall-guarded, cached, multi-API fallback chain).
local function ItemInfoInstant(itemID)
  return MarketBrain.Util.ItemInfoInstantSafe(itemID)
end

-- Keys in AUCTIONATOR_PRICE_DATABASE are plain numeric itemIDs ("19019") or
-- gear keys "gr:<id>:<suffix>" / pet keys "p:<id>" (see Utilities/DBKeyFromLink).
local function ExtractItemIDFromDBKey(key)
  if type(key) ~= "string" then return nil end
  local id = key:match("^gr:(%d+)") or key:match("^p:(%d+)") or key:match("^(%d+)$")
  return id and tonumber(id) or nil
end

-- Prefer the live deserialized Auctionator.Database (AUCTIONATOR_PRICE_DATABASE
-- is CBOR-serialized for other realms at logout), else read the raw table.
local function RealmPriceEntries()
  if _G.Auctionator and Auctionator.Database and Auctionator.Database.db then
    return Auctionator.Database.db
  end
  local sv = _G.AUCTIONATOR_PRICE_DATABASE
  if type(sv) ~= "table" then return nil end
  local realm = nil
  if Auctionator and Auctionator.Variables and Auctionator.Variables.GetConnectedRealmRoot then
    realm = Auctionator.Variables.GetConnectedRealmRoot()
  end
  realm = realm or GetRealmName()
  local entries = sv[realm]
  if type(entries) ~= "table" then return nil end
  if _G.C_EncodingUtil and C_EncodingUtil.DeserializeCBOR and type(entries) ~= "table" then
    entries = nil
  end
  return entries
end

local function PriceForDBKey(entries, key)
  local pd = entries[key]
  if type(pd) ~= "table" then return nil end
  local m = pd.m
  if m and m > 0 then return m end
  local bestDay, bestVal = -1, nil
  if type(pd.h) == "table" then
    for day, val in pairs(pd.h) do
      local d = tonumber(day)
      if d and d > bestDay and val and val > 0 then bestDay, bestVal = d, val end
    end
  end
  return bestVal
end

-- Fill missing hub baselines from Auctionator's price database (one shared
-- realm DB on WoW Forever). Marked `fromAuct = true` so a real per-hub scan
-- overrides these values later.
function Init.SyncFromAuctionator()
  if not Util.AuctionatorReady() then return 0 end
  local entries = RealmPriceEntries()
  if not entries then return 0 end

  local synced = 0
  for key, priceData in pairs(entries) do
    local itemID = ExtractItemIDFromDBKey(key)
    local price = itemID and PriceForDBKey(entries, key) or nil
    if itemID and price and price > 0 then
      local entry = MarketBrain.Scanner.Items[itemID]
      if not entry then
        -- wrapper order: itemID, name, type, quality, equipLoc, icon, ...
        local info = { ItemInfoInstant(itemID) }
        local name, quality, icon = info[2], info[4], info[6]
        if name then
          entry = { id = itemID, name = name, icon = icon, quality = quality or 0, hubs = {} }
          MarketBrain.Scanner.Items[itemID] = entry
        end
      end
      if entry then
        -- apply as a baseline (we don't know which AH Auctionator's price came from)
        local hub = MarketBrain.Events.LastKnownHub or "BASELINE"
        local s = entry.hubs[hub]
        if not s or s.fromAuct then
          entry.hubs[hub] = {
            min = price, max = price, sum = price, count = 1, units = 1,
            lastUpdate = GetTime(), bestLink = nil, fromAuct = true,
          }
          synced = synced + 1
        end
      end
    end
  end
  if synced > 0 then
    Events.Fire(Events.DATA_UPDATED)
  end
  return synced
end

--------------------------------------------------------------------------------
-- Hook into Auctionator's EventBus: react when ITS full scan finishes
--------------------------------------------------------------------------------
local auctListenerFrame
local pendingAutoAnalyze = false

local function OnAuctionatorScanComplete()
  Init.SyncFromAuctionator()
  MarketBrain.VendorCache.MergeAuctionator()
  if MarketBrain.Config.Get("autoAnalyze") then
    -- debounce: several events can fire in quick succession
    if not pendingAutoAnalyze then
      pendingAutoAnalyze = true
      MarketBrain.AHCompat.After(2, function()
        pendingAutoAnalyze = false
        MarketBrain.Engine.Analyze()
        if MarketBrain.UI.UpdateStatus then MarketBrain.UI.UpdateStatus() end
        Util.Message("Автоскан: данные Auctionator обновлены, анализ пересчитан.")
      end)
    end
  end
end

function Init.RegisterAuctionatorHooks()
  if auctListenerFrame then return end
  if not (_G.Auctionator and Auctionator.EventBus and Auctionator.FullScan and Auctionator.FullScan.Events) then
    return false
  end
  auctListenerFrame = CreateFrame("Frame")
  local incrementalComplete = (Auctionator.IncrementalScan and Auctionator.IncrementalScan.Events)
    and Auctionator.IncrementalScan.Events.ScanComplete or nil

  Auctionator.EventBus:RegisterSource(auctListenerFrame, "MarketBrain")
  Auctionator.EventBus:Register({
    ReceiveEvent = function(_, eventName)
      if eventName == Auctionator.FullScan.Events.ScanComplete
        or (incrementalComplete and eventName == incrementalComplete) then
        OnAuctionatorScanComplete()
      end
    end
  }, (function()
    local evts = { Auctionator.FullScan.Events.ScanComplete }
    if incrementalComplete then table.insert(evts, incrementalComplete) end
    return evts
  end)())
  return true
end

--------------------------------------------------------------------------------
-- Auto-analyze after OUR OWN scans too
--------------------------------------------------------------------------------
Events.On(Events.SCAN_FINISHED, "Init", function(success)
  if success and MarketBrain.Config.Get("autoAnalyze") then
    MarketBrain.Engine.Analyze()
  end
end)

--------------------------------------------------------------------------------
-- Chat-link detection: shift-clicking an item link in chat while enabled adds it
-- to the watchlist (classic companion-addon convenience).
--------------------------------------------------------------------------------
local linkWatcher = CreateFrame("Frame")
local lastSeenLink = nil
Widgets.SetScript(linkWatcher, "OnUpdate", function(self, elapsed)
  self.elapsed = (self.elapsed or 0) + elapsed
  if self.elapsed < 0.5 then return end
  self.elapsed = 0
  if ChatEdit_GetActiveCommitText then
    local text = ChatEdit_GetActiveCommitText()
    if text and text ~= lastSeenLink then
      lastSeenLink = text
      local id = Util.ItemIDFromLink(text)
      if id and MarketBrain.Watchlist.Add(id) then
        local name = Util.NameFromLink(text) or Util.ItemNameSafe(id)
        Util.Message((L.WATCH_ADDED):format(name or id))
      end
    end
  end
end)

--------------------------------------------------------------------------------
-- Slash command /mb (primary) + /marketbrain (alias)
-- The handler is exposed as MarketBrain.Init.RunCommand so every UI button
-- duplicates a slash command through exactly one code path.
--------------------------------------------------------------------------------
SLASH_MARKETBRAIN1 = "/mb"
SLASH_MARKETBRAIN2 = "/marketbrain"

local function Split(input)
  input = (input or ""):gsub("^%s+", ""):gsub("%s+$", "")
  local cmd, rest = input:match("^(%S+)%s*(.*)$")
  if not cmd then cmd, rest = "", "" end
  return cmd:lower(), rest
end

local function Handler(input)
  local cmd, rest = Split(input)

  if cmd == "scan" then
    if not Events.IsAHOpen() then
      Util.Message(L.NOT_AT_AH)
      return
    end
    MarketBrain.Scanner.StartFullScan()
  elseif cmd == "quick" or cmd == "buy" then
    -- quick pass: capture whatever is loaded + sync Auctionator's DB + analyze
    if Events.IsAHOpen() then
      MarketBrain.Scanner.ProcessListView(Events.CurrentHub())
    end
    Init.SyncFromAuctionator()
    MarketBrain.Engine.Analyze()
    if MarketBrain.UI.UpdateStatus then MarketBrain.UI.UpdateStatus() end
    if MarketBrain.UI.Toggle and not (MarketBrain.UI.IsShown and MarketBrain.UI.IsShown()) then
      MarketBrain.UI.Toggle()
    end
  elseif cmd == "analyze" then
    Init.SyncFromAuctionator()
    MarketBrain.Engine.Analyze()
    if MarketBrain.UI.UpdateStatus then MarketBrain.UI.UpdateStatus() end
    Util.Message("Анализ завершён.")
  elseif cmd == "sync" then
    local n = Init.SyncFromAuctionator()
    Util.Message(("Данные Auctionator синхронизированы: %d записей"):format(n))
  elseif cmd == "top" or cmd == "open" or cmd == "" then
    if MarketBrain.UI.Toggle then MarketBrain.UI.Toggle() else Util.Message("UI не загружен.") end
  elseif cmd == "watch" then
    if rest == "" then
      Util.Error("Использование: /mb watch <название предмета>")
      return
    end
    local found = MarketBrain.Watchlist.FindByName(rest)
    if found then
      MarketBrain.Watchlist.Add(found.id, found.name, found.icon)
      Util.Message((L.WATCH_ADDED):format(found.name))
    else
      Util.Error("Предмет не найден в кэше скана: " .. rest .. ". Сначала выполните /mb scan.")
    end
  elseif cmd == "unwatch" then
    local found = MarketBrain.Watchlist.FindByName(rest)
    if found and MarketBrain.Watchlist.Remove(found.id) then
      Util.Message((L.WATCH_REMOVED):format(found.name))
    else
      Util.Error("Не найдено в списке слежения: " .. rest)
    end
  elseif cmd == "config" or cmd == "settings" then
    if MarketBrain.UI.ToggleSettings then MarketBrain.UI.ToggleSettings() end
  elseif cmd == "clear" then
    MarketBrain.Scanner.Reset()
    MarketBrain.Engine.Results = nil
    if MarketBrain.MoneyFlow then MarketBrain.MoneyFlow.Results = nil end
    Util.Message("Кэш скана очищен.")
  elseif cmd == "auto" then
    -- automation master switch: /mb auto on|off|status|next|post
    local sub = rest:lower()
    local Automation = MarketBrain.Automation
    if sub == "on" then
      Automation.SetEnabled(true)
    elseif sub == "off" then
      Automation.SetEnabled(false)
      Util.Message("Авто-режим выключен.")
    elseif sub == "next" then
      if MarketBrain.AutoBuy then MarketBrain.AutoBuy.ArmNext() end
    elseif sub == "post" then
      if Automation then Automation.NextPosting() end
    else
      Util.Message(("Авто-режим: %s | Размещение: %s | Покупки: %s | Очередь сделок: %d | Очередь размещения: %d")
        :format(Automation.IsEnabled() and "|cffffa500вкл|r" or "|cff888888выкл|r",
                MarketBrain.Config.Get("autoPost") and "вкл" or "выкл",
                MarketBrain.Config.Get("autoBuy") and "вкл" or "выкл",
                #(MarketBrain.AutoBuy and MarketBrain.AutoBuy.Queue or {}),
                #Automation.PostQueue))
      print("|cffffff00/mb auto on|r — фоновое обновление + анализ по таймеру")
      print("|cffffff00/mb auto next|r — подготовить следующую выгодную покупку (горячая клавиша)")
      print("|cffffff00/mb auto post|r — подготовить следующую продажу к размещению")
    end
  elseif cmd == "status" or cmd == "check" then
    -- Diagnostics: proves the addon is loaded and shows what it knows.
    print("|cff33ccffMarketBrain — статус|r")
    print("  Ядро загружено: |cff66ff66да|r (Ready=" .. tostring(Init.Ready) .. ")")
    print("  Auctionator обнаружен: " .. (Util.AuctionatorReady() and "|cff66ff66да|r" or "|cffff4444нет|r"))
    local sc = MarketBrain.Scanner
    print("  Сканирование сейчас: " .. tostring(sc and sc.Scanning))
    local items = sc and sc.Items or {}
    local hubs, lots = {}, 0
    for _, rec in pairs(items) do
      if type(rec) == "table" then
        for hub in pairs(rec.hubs or {}) do hubs[hub] = true end
        lots = lots + #(rec.lots or {})
      end
    end
    local nh = 0; for _ in pairs(hubs) do nh = nh + 1 end
    print(("  Предметов в базе: %d | хабов: %d | лотов: %d"):format((next(items) and #items or 0), nh, lots))
    local res = MarketBrain.Engine and MarketBrain.Engine.Results
    if res then
      print(("  Сделок после анализа: купить %d | продать %d | арбитраж %d | вендор %d"):format(
        #(res.buyCheap or {}), #(res.sellHigh or {}), #(res.arb or {}), #(res.vendor or {})))
    else
      print("  Анализ ещё не выполнялся — введите |cffffff00/mb scan|r или нажмите «Скан» в окне.")
    end
    print("  Мини-кнопка у миникарты: " .. (MarketBrain.Minimap and MarketBrain.Minimap.Button and "|cff66ff66есть|r" or "|cffff4444не создана|r"))
    local s = MARKETBRAIN_DB and MARKETBRAIN_DB.settings
    print("  Авто-режим: " .. (s and s.autoMode and "|cff66ff66включён|r" or "выключен"))
    MarketBrain.UI.Toggle()

  elseif cmd == "history" then
    if not MARKETBRAIN_DB or not next(MARKETBRAIN_DB.priceHistory or {}) then
      Util.Message("История цен пуста. Выполните пару сканов в разные дни — /mb scan")
      return
    end
    local top, n = {}, 0
    for key, hubs in pairs(MARKETBRAIN_DB.priceHistory) do
      local entry = MarketBrain.Scanner.Items[tonumber(key)]
      local tr = MarketBrain.MoneyFlow and MarketBrain.MoneyFlow.TrendPct(tonumber(key), 3)
      if entry and tr then
        n = n + 1
        top[#top+1] = { name = entry.name, trend = tr }
      end
    end
    table.sort(top, function(a, b) return a.trend > b.trend end)
    Util.Message(("Записей с трендом: %d. Топ роста за 3 дня:"):format(n))
    for i = 1, math.min(5, #top) do
      print(string.format("  %s: |cffff6666+%.0f%%|r", top[i].name, top[i].trend))
    end
  elseif cmd == "help" then
    print(L.COMMANDS_HELP)
  else
    Util.Error("Неизвестная команда: " .. cmd)
    print(L.COMMANDS_HELP)
  end
end

-- Single entry point shared by the slash command and every UI button.
Init.RunCommand = Handler

SlashCmdList["MARKETBRAIN"] = function(input) Handler(input) end

--------------------------------------------------------------------------------
-- Startup
--------------------------------------------------------------------------------
local startupFrame = CreateFrame("Frame")
pcall(function() startupFrame:RegisterEvent("ADDON_LOADED") end)
Widgets.SetScript(startupFrame, "OnEvent", function(self, event, addonName)
  if addonName ~= "MarketBrain" then return end
  self:UnregisterEvent("ADDON_LOADED")

  -- WoW Forever: our SavedVariables load AFTER Auctionator's, so its vendor
  -- price cache (AUCTIONATOR_VENDOR_PRICE_CACHE) is already populated here.
  MARKETBRAIN_DB = MARKETBRAIN_DB or {}
  MARKETBRAIN_DB.settings = MARKETBRAIN_DB.settings or {}
  MARKETBRAIN_DB.watch = MARKETBRAIN_DB.watch or {}
  MARKETBRAIN_DB.history = MARKETBRAIN_DB.history or {}
  MARKETBRAIN_DB.vendor = MARKETBRAIN_DB.vendor or {}
  MARKETBRAIN_DB.hubLabels = MARKETBRAIN_DB.hubLabels or {}

  -- Restore human labels for dynamically-discovered auction houses
  local Events = MarketBrain.Events
  if Events and Events.HubLabels then
    for k, v in pairs(MARKETBRAIN_DB.hubLabels) do Events.HubLabels[k] = v end
    Events.On(Events.SCAN_FINISHED, "PersistHubLabels", function()
      for k, v in pairs(Events.HubLabels or {}) do MARKETBRAIN_DB.hubLabels[k] = v end
    end)
  end

  if not Util.AuctionatorReady() then
    Util.Error(L.AUCTIONATOR_MISSING)
  end

  MarketBrain.VendorCache.LoadFromSaved()
  MarketBrain.VendorCache.MergeAuctionator()

  -- Every init is pcall-guarded: one failing module must not abort the rest
  -- (previously a Minimap error silently killed AutoBuy/Automation init and
  -- left the addon with zero visible signs of life).
  local function SafeCall(fn, label)
    local ok, err = pcall(fn)
    if not ok then Util.Error(label .. ": " .. tostring(err)) end
    return ok
  end

  if MarketBrain.Minimap then SafeCall(MarketBrain.Minimap.Init, "Minimap") end
  if MarketBrain.AutoBuy then SafeCall(MarketBrain.AutoBuy.Init, "AutoBuy") end
  if MarketBrain.Automation then SafeCall(MarketBrain.Automation.Init, "Automation") end

  -- Create the main window up-front so it exists even before first command.
  if MarketBrain.UI and MarketBrain.UI.CreateMainFrame then
    SafeCall(MarketBrain.UI.CreateMainFrame, "MainFrame")
  end

  Init.Ready = true

  -- === Visible proof the addon is running ===
  Util.Message("|cff66ff66ЗАГРУЖЕН и работает!|r")
  print("|cff33ccffMarketBrain:|r мини-кнопка у миникарты (слева внизу от неё). Клик — открывает окно сделок.")
  print("|cff33ccffMarketBrain:|r команды: |cffffff00/mb top|r — открыть окно, |cffffff00/mb scan|r — скан всех аукционов, |cffffff00/mb status|r — проверка работы, |cffffff00/mb help|r — помощь.")

  -- If Auctionator isn't ready yet, say it once — but stay fully functional
  -- for manual scans via the legacy AH API.
  if not Util.AuctionatorReady() then
    Util.Error(L.AUCTIONATOR_MISSING .. " Часть функций (sync) недоступна, ручной /mb scan работает.")
  end

  -- On-login reminder only when autoMode is off, so the user always knows
  -- whether background automation is active.
  local s = MARKETBRAIN_DB.settings
  if s and s.autoMode then
    Util.Message("|cff66ff66Авто-режим ВКЛЮЧЕН|r — фоновые сканы и очередь продаж активны (/mb auto status).")
  else
    Util.Message("Авто-режим выключен. Включить: |cffffff00/mb auto on|r или галочки во вкладке «Авто».")
  end

  -- Self-test command alias: /mb check == /mb status
end)

-- Auctionator may load AFTER us (load order isn't guaranteed by Dependencies at
-- runtime in all clients), so keep trying to register hooks until it succeeds.
-- NOTE: do NOT reference the `hookTimer` local from inside its own callback —
-- if C_Timer.NewTicker errors/returns early the global stays nil and the ticker
-- body throws "attempt to index global 'hookTimer' (a nil value)". Use a named
-- local function + on-tick self-cancellation instead.
local hookTicker = nil
local function stopHookTicker()
  if not hookTicker then return end
  local t = hookTicker
  hookTicker = nil
  if t.Cancel then t:Cancel() elseif t.Stop then t:Stop() end
end
local function hookTick()
  -- RegisterAuctionatorHooks returns false while Auctionator is still missing;
  -- pcall guards against errors from its EventBus API differences.
  local ok, registered = pcall(Init.RegisterAuctionatorHooks)
  if ok and registered then stopHookTicker() end
end
hookTicker = MarketBrain.AHCompat.NewTicker(2, hookTick)
if not hookTicker then
  -- Fallback for clients without C_Timer tickers: OnUpdate-based polling frame
  local elapsed = 0
  local poller = CreateFrame("Frame")
  Widgets.SetScript(poller, "OnUpdate", function(self, du)
    elapsed = elapsed + du
    if elapsed < 2 then return end
    elapsed = 0
    local ok, registered = pcall(Init.RegisterAuctionatorHooks)
    if ok and registered then
      -- WoW Forever (vanilla 16001) rejects SetScript(name, nil) with
      -- "bad argument #2". Clear the script by direct field assignment.
      local W = MarketBrain.UI and MarketBrain.UI.Widgets
      if W and W.ClearScript then W.ClearScript(self, "OnUpdate")
      else pcall(function() self.OnUpdate = nil end) end
    end
  end)
end
