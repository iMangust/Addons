--------------------------------------------------------------------------------
-- MarketBrain / Core / AHCompat.lua
--
-- Compatibility shim for the auction "list updated" event.
--
-- Retail/WotLK-style clients fire AUCTION_ITEM_LIST_UPDATE, but WoW Forever's
-- (vanilla-era) client only has the uppercase frame-event name
-- AUCTION_HOUSE_SHOW / AUCTION_HOUSE_CLOSED style events and fires the legacy
-- event under a different name: "AUCTIONITEMLISTUPDATE" does not exist either;
-- the real vanilla event is registered via RegisterEvent("AuctionItemListUpdate")
-- in some cores, or simply does not exist at all -- the list refresh happens
-- synchronously after QueryAuctionItems returns cached results.
--
-- This module probes at runtime which form of the event the current client
-- actually knows about, and exposes:
--   AHCompat.EventName        -- registerable event string (or nil)
--   AHCompat.Register(frame)  -- safe registration helper
--   AHCompat.Unregister(frame)
--   AHCompat.WaitForUpdate(cb)-- poll fallback when no event exists: calls cb()
--                                on each OnUpdate tick until GetNumAuctionItems
--                                ("list") stops changing (or timeout).
--------------------------------------------------------------------------------

local MarketBrain = MarketBrain
if not MarketBrain then return end

local AHCompat = {}
MarketBrain.AHCompat = AHCompat

local LIST_EVENT_CANDIDATES = {
  "AUCTION_ITEM_LIST_UPDATE", -- modern retail/TBC naming
  "AuctionItemListUpdate",    -- legacy camelCase frame event (vanilla cores)
}

--------------------------------------------------------------------------------
-- Event probing: C_EventUtils.IsEventValid where available, otherwise a
-- protected pcall around RegisterEvent (unknown events raise an error).
--------------------------------------------------------------------------------
local function EventIsKnown(name)
  if type(C_EventUtils) == "table" and C_EventUtils.IsEventValid then
    local ok = C_EventUtils.IsEventValid(name)
    if ok ~= nil then return ok and true or false end
  end
  local probe = AHCompat.probeFrame
  if not probe then
    probe = CreateFrame("Frame")
    AHCompat.probeFrame = probe
  end
  local ok = pcall(function() probe:RegisterEvent(name) end)
  if ok then pcall(function() probe:UnregisterEvent(name) end) end
  return ok
end

local resolved = false

local function Resolve()
  if resolved then return end
  for _, name in ipairs(LIST_EVENT_CANDIDATES) do
    if EventIsKnown(name) then
      AHCompat.EventName = name
      break
    end
  end
  resolved = true
end

--------------------------------------------------------------------------------
-- Safe register/unregister helpers used by Scanner & AutoBuy.
-- If the client has no list-update event at all, Register() silently does
-- nothing and callers must rely on WaitForUpdate()/manual polling instead.
--------------------------------------------------------------------------------
function AHCompat.Register(frame)
  Resolve()
  if not AHCompat.EventName then return false end
  pcall(function() frame:RegisterEvent(AHCompat.EventName) end)
  if frame.IsEventRegistered then
    return frame:IsEventRegistered(AHCompat.EventName) and true or false
  end
  return AHCompat.EventName ~= nil
end

function AHCompat.Unregister(frame)
  if not AHCompat.EventName then return end
  pcall(function() frame:UnregisterEvent(AHCompat.EventName) end)
end

-- Does this client support the event-based flow at all?
--------------------------------------------------------------------------------
-- Auction API resolution (WoW Forever quirks)
--
-- On some WoW Forever client builds the classic auction functions
-- (GetNumAuctionItems / GetAuctionItemInfo / GetAuctionItemLink /
--  QueryAuctionItems) are NOT plain globals: they live on a private table or
-- are provided only by Auctionator's LegacyAH layer. Calling them directly as
-- globals crashes with "attempt to call a nil value". We resolve the real
-- function references once, lazily, and expose safe wrappers.
--------------------------------------------------------------------------------

local RESOLVE_MAX_TRIES = 30 -- ~1s per try -> up to 30s grace for load order

-- WoW Forever (vanilla-based client, API rev ~1.13.x): the classic auction
-- functions are plain globals there. Some taint-hardened builds hide them from
-- addons, but Auctionator's LegacyAH / Scan cycle re-exposes helpers on its own
-- tables. Search every plausible location so resolution never returns nil while
-- a working AH exists.
local EXTRA_TABLES = {}
local function AddSearchTable(t)
  if type(t) == "table" then EXTRA_TABLES[#EXTRA_TABLES+1] = t end
end

local function FindGlobalFunc(name)
  if type(_G[name]) == "function" then return _G[name] end
  local A = _G.Auctionator
  if type(A) == "table" then
    if type(A[name]) == "function" then return A[name] end
    if type(A.LegacyAH) == "table" and type(A.LegacyAH[name]) == "function" then
      return A.LegacyAH[name]
    end
    if type(A.API) == "table" and type(A.API.vendor) == "table"
       and type(A.API.vendor.LegacyAH) == "table"
       and type(A.API.vendor.LegacyAH[name]) == "function" then
      return A.API.vendor.LegacyAH[name]
    end
  end
  for i = 1, #EXTRA_TABLES do
    local t = EXTRA_TABLES[i]
    if type(t[name]) == "function" then return t[name] end
  end
  return nil
end

-- Late registration hook: other MarketBrain modules (e.g. Init after probing
-- Auctionator's internals) can add more tables to search.
function AHCompat.AddSearchTable(t) AddSearchTable(t) end

--------------------------------------------------------------------------------
-- C_Timer compatibility: WoW Forever is vanilla-based (API rev 1.13.x) and does
-- NOT have the C_Timer namespace (added in Retail 9.0). Calling C_Timer.* there
-- crashes with "attempt to call a nil value". These wrappers use C_Timer when
-- present, otherwise fall back to hidden OnUpdate driver frames.
--------------------------------------------------------------------------------
local timerDriver = CreateFrame("Frame")
timerDriver:Hide()
timerDriver.tasks = {}

local function DriverUpdate(self, elapsed)
  local tasks = self.tasks
  local hasAny = false
  for i = #tasks, 1, -1 do
    local t = tasks[i]
    if t.cancelled then
      table.remove(tasks, i)
    else
      t.remain = t.remain - elapsed
      if t.remain <= 0 then
        if t.repeats then
          -- carry over the overshoot so long intervals stay accurate
          t.remain = t.remain + t.interval
          hasAny = true
        else
          table.remove(tasks, i)
        end
        local ok, err = pcall(t.fn)
        if not ok then print("|cffff5555MarketBrain timer error:|r " .. tostring(err)) end
      else
        hasAny = true
      end
    end
  end
  if not hasAny then self:Hide() end
end
Widgets.SetScript(timerDriver, "OnUpdate", DriverUpdate)

local function Schedule(delaySec, fn, repeats)
  local task = { remain = delaySec, fn = fn, repeats = repeats, interval = delaySec, cancelled = false }
  table.insert(timerDriver.tasks, task)
  timerDriver:Show()
  return {
    Cancel = function(self) self.task.cancelled = true end,
    task = task,
  }
end

-- one-shot; returns handle (Cancel supported for symmetry)
function AHCompat.After(delaySec, fn)
  if type(fn) ~= "function" then return nil end
  if type(C_Timer) == "table" and C_Timer.After then
    local ok = pcall(C_Timer.After, delaySec, fn)
    if ok then return nil end
  end
  return Schedule(delaySec, fn, false)
end

-- repeating ticker; returns handle with :Cancel()
function AHCompat.NewTicker(intervalSec, fn)
  if type(fn) ~= "function" then return nil end
  if type(C_Timer) == "table" and C_Timer.NewTicker then
    local ok, handle = pcall(C_Timer.NewTicker, intervalSec, fn)
    if ok and handle then return handle end
  end
  return Schedule(math.max(intervalSec or 1, 0.1), fn, true)
end

local function ResolveOnce()
  AHCompat.GetNumAuctionItems   = FindGlobalFunc("GetNumAuctionItems")
  AHCompat.GetAuctionItemInfo   = FindGlobalFunc("GetAuctionItemInfo")
  AHCompat.GetAuctionItemLink   = FindGlobalFunc("GetAuctionItemLink")
  AHCompat.QueryAuctionItems    = FindGlobalFunc("QueryAuctionItems")
  return AHCompat.GetNumAuctionItems and AHCompat.QueryAuctionItems
end

AHCompat.APIReady = false

local resolveFrame = CreateFrame("Frame")
resolveFrame:Hide()
local tries = 0
Widgets.SetScript(resolveFrame, "OnUpdate", function(self, elapsed)
  self.elapsed = (self.elapsed or 0) + elapsed
  if self.elapsed < 1 then return end
  self.elapsed = 0
  tries = tries + 1
  if ResolveOnce() then
    AHCompat.APIReady = true
    self:Hide()
  elseif tries >= RESOLVE_MAX_TRIES then
    self:Hide()
  end
end)

function AHCompat.InitAPI()
  if AHCompat.APIReady then return true end
  if not ResolveOnce() then
    tries = 0
    resolveFrame:Show()
    return false
  end
  AHCompat.APIReady = true
  return true
end

-- Safe wrappers -------------------------------------------------------------

function AHCompat.NumAuctions(view)
  if not AHCompat.APIReady and not AHCompat.InitAPI() then return 0 end
  local ok, n = pcall(AHCompat.GetNumAuctionItems, view)
  return (ok and tonumber(n)) or 0
end

function AHCompat.AuctionInfo(view, index)
  if not AHCompat.APIReady then return nil end
  local ok, results = pcall(function()
    return { AHCompat.GetAuctionItemInfo(view, index) }
  end)
  if ok and results and #results > 0 then return results end
  return nil
end

function AHCompat.AuctionLink(view, index)
  if not AHCompat.APIReady then return nil end
  local ok, link = pcall(AHCompat.GetAuctionItemLink, view, index)
  return (ok and link) or nil
end

function AHCompat.Query(...)
  if not AHCompat.APIReady and not AHCompat.InitAPI() then return false end
  local ok = pcall(AHCompat.QueryAuctionItems, ...)
  return ok
end

function AHCompat.HasEvent()
  Resolve()
  return AHCompat.EventName ~= nil
end

--------------------------------------------------------------------------------
-- Poll fallback: wait until the auction list view settles (two consecutive
-- samples with same count), then invoke cb(). Used when no list-update event
-- exists, so scanning still works purely off QueryAuctionItems + OnUpdate.
--------------------------------------------------------------------------------
local poller = nil

local function GetPoller()
  if poller then return poller end
  poller = CreateFrame("Frame")
  poller:Hide()
  poller.timeout = 0
  poller.lastCount = -1
  poller.stableTicks = 0
  Widgets.SetScript(poller, "OnUpdate", function(self, elapsed)
    self.elapsed = (self.elapsed or 0) + elapsed
    if self.elapsed < 0.25 then return end -- sample 4x/sec max
    self.elapsed = 0
    self.timeout = self.timeout - 0.25
    local n = AHCompat.NumAuctions("list")
    if n == self.lastCount then
      self.stableTicks = self.stableTicks + 1
    else
      self.stableTicks = 0
      self.lastCount = n
    end
    if self.stableTicks >= 2 or self.timeout <= 0 then
      local cb = self.cb
      self:Hide()
      self.cb = nil
      if cb then cb(n) end
    end
  end)
  return poller
end

-- cb(finalCount) called once list appears stable or after ~timeoutSec.
function AHCompat.WaitForUpdate(cb, timeoutSec)
  local p = GetPoller()
  p.cb = cb
  p.timeout = timeoutSec or 3
  p.lastCount = -1
  p.stableTicks = 0
  p:Show()
end

function AHCompat.CancelWait()
  if poller then
    poller:Hide()
    poller.cb = nil
  end
end
