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

--------------------------------------------------------------------------------
-- Auction hubs
-- WoW Forever has MANY independent auction houses across the world — not just
-- Orgrimmar / Booty Bay (the classic pair): Undercity, Thunder Bluff, Orgrimmar
-- Trade District & Valley of Spirits, Gadgetzan, Ratchet, Theramore, Menethil
-- Harbor, Southshore, Valormo... Every one of them has its own auction set, so
-- we track and compare ALL of them dynamically.
--
-- Known hubs give nice display names; ANY other house we ever connect to is
-- auto-registered as a dynamic hub keyed by its zone/subzone text, so new or
-- custom (forever-specific) AHs are compared too without code changes.
--------------------------------------------------------------------------------
local KNOWN_HUBS = {
  ORGRIMMAR   = { zones = { "Оргриммар", "Orgrimmar" },      label = "Оргриммар" },
  BOOTY_BAY   = { zones = { "Бухта Тёмная Песнь", "Пиратская", "Booty Bay" }, label = "Бухта Тёмная Песнь" },
  UNDERCITY   = { zones = { "Подгород", "Undercity" },        label = "Подгород" },
  THUNDER_BLUFF = { zones = { "Громовой Утёс", "Thunder Bluff" }, label = "Громовой Утёс" },
  SENJIN      = { zones = { "Сен'джин", "Sen'jin" },          label = "Сен'джин" },
  AGAMDOR     = { zones = { "Агамедор", "Agamagg" },          label = "Лагерь Агамедор" },
  MORSHAN     = { zones = { "Моршан", "Mor'shan" },           label = "Лагерь Моршан" },
  GADGETZAN   = { zones = { "Гаджетзан", "Gadgetzan" },       label = "Гаджетзан" },
  RATCHET     = { zones = { "Кабестан", "Ratchet" },          label = "Кабестан" },
  THERAMORE   = { zones = { "Терамор", "Theramore" },         label = "Терамор" },
  MENETHIL    = { zones = { "Менилгар", "Menethil" },         label = "Порт Менетила" },
  SOUTHSHORE  = { zones = { "Южная Гавань", "Southshore" },   label = "Южная Гавань" },
  VALORMO     = { zones = { "Валормо", "Valormo" },           label = "Валормо" },
  STORMVITE   = { zones = { "Штормовое", "Stormwind" },       label = "Штормград" },
}

-- Reverse lookup: lowercase substring -> canonical hub key
local ZONE_TO_HUB = {}
for key, def in pairs(KNOWN_HUBS) do
  for _, z in ipairs(def.zones) do
    ZONE_TO_HUB[z:lower()] = key
  end
end

local function matchHub(text)
  if not text or text == "" then return nil end
  local lower = text:lower()
  -- exact known-zone match first
  for zone, key in pairs(ZONE_TO_HUB) do
    if lower == zone or lower:find(zone, 1, true) then return key end
  end
  return nil
end

-- Sanitize arbitrary zone text into a stable hub key (dynamic hubs)
local function dynamicKey(text)
  local key = text:gsub("[%s%p%d]+", "_"):upper()
  key = key:gsub("^_+",""):gsub("_+$","")
  if key == "" then key = "UNKNOWN_" .. tostring(#text) end
  return "HUB_" .. key
end

-- Remembered last hub per zone text so scans keep working after we leave the AH
Events.HubLabels = {} -- [hubKey] = human label (persisted via SavedVariables in Init)

function Events.LabelFor(hubKey)
  if Events.HubLabels and Events.HubLabels[hubKey] then return Events.HubLabels[hubKey] end
  local def = KNOWN_HUBS[hubKey]
  if def then return def.label end
  return hubKey
end

-- Detect hub from any available signal: AH frame title, zone, subzone, area
function Events.DetectHub(...)
  local texts = {}
  for i = 1, select("#", ...) do texts[#texts+1] = select(i, ...) end
  -- Frame titles
  if _G.AuctionFrame and AuctionFrame.titleText then
    texts[#texts+1] = AuctionFrame.titleText:GetText()
  elseif _G.AuctionHouseFrame and AuctionHouseFrame.TitleText then
    texts[#texts+1] = AuctionHouseFrame.TitleText:GetText()
  end
  texts[#texts+1] = GetSubZoneText and GetSubZoneText() or ""
  texts[#texts+1] = GetZoneText and GetZoneText() or ""
  texts[#texts+1] = GetAreaText and GetAreaText() or ""

  for _, t in ipairs(texts) do
    if t and t ~= "" then
      local known = matchHub(t)
      if known then
        Events.HubLabels[known] = KNOWN_HUBS[known].label
        return known
      end
    end
  end
  -- Dynamic hub: use the most specific non-empty text (subzone preferred)
  for _, t in ipairs(texts) do
    if t and t ~= "" then
      local key = dynamicKey(t)
      Events.HubLabels[key] = t
      return key
    end
  end
  return "UNKNOWN"
end

function Events.CurrentHub()
  local hub = Events.DetectHub()
  if hub and hub ~= "UNKNOWN" then Events.LastKnownHub = hub end
  return Events.LastKnownHub or hub
end

function Events.IsAHOpen()
  if (_G.AuctionFrame and AuctionFrame:IsShown()) or
     (_G.AuctionHouseFrame and AuctionHouseFrame:IsShown()) then
    return true
  end
  return false
end
