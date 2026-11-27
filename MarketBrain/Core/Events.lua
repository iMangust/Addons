-- MarketBrain event bus + AH state tracking
MarketBrain = MarketBrain or {}
MarketBrain.Events = {}
local Events = MarketBrain.Events

Events.SCAN_STARTED   = "MB_SCAN_STARTED"
Events.SCAN_PROGRESS  = "MB_SCAN_PROGRESS"
Events.SCAN_FINISHED  = "MB_SCAN_FINISHED"
Events.DATA_UPDATED   = "MB_DATA_UPDATED"     -- raw auction data refreshed (from Auctionator scan too)
Events.ANALYZED       = "MB_ANALYZED"         -- analysis results ready
Events.WATCH_CHANGED  = "MB_WATCH_CHANGED"

local listeners = {}

function Events.On(eventName, id, fn)
  listeners[eventName] = listeners[eventName] or {}
  listeners[eventName][id] = fn
end

function Events.Off(eventName, id)
  if listeners[eventName] then listeners[eventName][id] = nil end
end

function Events.Fire(eventName, ...)
  local set = listeners[eventName]
  if not set then return end
  for _, fn in pairs(set) do
    local ok, err = pcall(fn, ...)
    if not ok then MarketBrain.Util.Error("event handler: " .. tostring(err)) end
  end
end

-- Which auction hub is currently open? WoW Forever has two independent
-- auction houses (Orgrimmar / Booty Bay). We detect it from the frame's
-- selected tab / area name when possible, falling back to zone detection.
function Events.CurrentHub()
  local zone = GetZoneText and GetZoneText() or ""
  if zone:find("Оргриммар") or zone:lower():find("orgrimmar") then return "ORGRIMMAR" end
  if zone:find("Бухта") or zone:lower():find("booty") then return "BOOTY_BAY" end
  -- Try the AH frame title (some forever builds show the hub name there)
  local frameName = nil
  if _G.AuctionFrame and AuctionFrame.titleText then
    frameName = AuctionFrame.titleText:GetText()
  elseif _G.AuctionHouseFrame and AuctionHouseFrame.TitleText then
    frameName = AuctionHouseFrame.TitleText:GetText()
  end
  if frameName then
    if frameName:find("Оргриммар") or frameName:lower():find("orgrimmar") then return "ORGRIMMAR" end
    if frameName:find("Бухта") or frameName:lower():find("booty") then return "BOOTY_BAY" end
  end
  return "ORGRIMMAR" -- default faction hub for Horde; Alliance would be Stormwind-ish names
end

function Events.IsAHOpen()
  if (_G.AuctionFrame and AuctionFrame:IsShown()) or
     (_G.AuctionHouseFrame and AuctionHouseFrame:IsShown()) then
    return true
  end
  return false
end
