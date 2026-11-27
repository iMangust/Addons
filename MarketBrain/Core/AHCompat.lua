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
  poller:SetScript("OnUpdate", function(self, elapsed)
    self.elapsed = (self.elapsed or 0) + elapsed
    if self.elapsed < 0.25 then return end -- sample 4x/sec max
    self.elapsed = 0
    self.timeout = self.timeout - 0.25
    local n = (GetNumAuctionItems and GetNumAuctionItems("list")) or 0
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
