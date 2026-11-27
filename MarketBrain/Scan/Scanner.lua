-- MarketBrain scanner
-- Collects raw auction data per hub (ORGRIMMAR / BOOTY_BAY) and merges it into
-- a persistent snapshot used by the analysis engine.
--
-- Two sources of data:
--  1) Our own "replicate" scan via the legacy AH API (works on WoW Forever,
--     same approach as Auctionator's FullScan).
--  2) Passive capture: whenever Auctionator finishes its own full scan we hook
--     AUCTION_ITEM_LIST_UPDATE too and reuse the results without extra queries.
MarketBrain = MarketBrain or {}
MarketBrain.Scanner = {}
local Scanner = MarketBrain.Scanner

Scanner.Items = {}        -- [itemID] = { name, icon, quality, hubs = { ORGRIMMAR = stats, BOOTY_BAY = stats } }
Scanner.LastFullScan = {} -- [hub] = timestamp
Scanner.Scanning = false
Scanner.Progress = 0

local MAX_LOTS_PER_SCAN = 15000 -- safety cap

local function NewHubStats()
  return { min = nil, max = nil, sum = 0, count = 0, units = 0, lastUpdate = 0, bestLink = nil }
end

local function RecordLot(hubKey, itemID, link, stackSize, buyout, available)
  if not itemID or itemID == 0 then return end
  local entry = Scanner.Items[itemID]
  if not entry then
    local name, _, quality, _, _, _, _, _, _, icon = C_Item.GetItemInfoInstant(itemID)
    entry = { id = itemID, name = name, icon = icon, quality = quality or 0, hubs = {} }
    Scanner.Items[itemID] = entry
  end
  local stats = entry.hubs[hubKey]
  if not stats then
    stats = NewHubStats()
    entry.hubs[hubKey] = stats
  end
  local price = buyout or 0
  if price <= 0 then return end -- no buyout -> skip (bid-only lots are not actionable)
  stats.count = stats.count + 1
  stats.sum = stats.sum + price
  stats.units = stats.units + math.max(available or stackSize or 1, 1)
  if stats.min == nil or price < stats.min then
    stats.min = price
    stats.bestLink = link
  end
  if stats.max == nil or price > stats.max then stats.max = price end
  stats.lastUpdate = time()
end

-- Process whatever is currently in the "list" view of the legacy AH
local function ProcessListView(hubKey)
  local n = GetNumAuctionItems("list")
  if not n or n == 0 then return 0 end
  local processed = 0
  local limit = math.min(n, MAX_LOTS_PER_SCAN)
  for i = 1, limit do
    local info = { GetAuctionItemInfo("list", i) }
    local link = GetAuctionItemLink("list", i)
    local stackSize = info[3]              -- Quantity
    local buyout = info[10]                -- Buyout
    local available = info[4] or stackSize -- Available
    local itemID = info[17] or MarketBrain.Util.ItemIDFromLink(link)
    RecordLot(hubKey, itemID, link, stackSize, buyout, available)
    processed = processed + 1
  end
  return processed
end

Scanner.ProcessListView = ProcessListView

--------------------------------------------------------------------------------
-- Active full scan (own replication pass, hub-aware)
--------------------------------------------------------------------------------
local scanFrame = CreateFrame("Frame")
scanFrame:Hide()

local scanState = nil

local function FinishScan(success, reason)
  Scanner.Scanning = false
  scanFrame:UnregisterEvent("AUCTION_ITEM_LIST_UPDATE")
  scanFrame:UnregisterEvent("AUCTION_HOUSE_CLOSED")
  local totalLots = 0
  for _, e in pairs(Scanner.Items) do
    for _, s in pairs(e.hubs) do totalLots = totalLots + s.count end
  end
  MarketBrain.Events.Fire(MarketBrain.Events.SCAN_FINISHED, success, reason, totalLots)
  scanState = nil
end

scanFrame:SetScript("OnEvent", function(self, event, ...)
  if event == "AUCTION_HOUSE_CLOSED" then
    FinishScan(false, "AH_CLOSED")
    return
  end
  if event ~= "AUCTION_ITEM_LIST_UPDATE" then return end
  if not scanState then return end

  scanState.processed = scanState.processed + ProcessListView(scanState.hub)
  scanState.attempts = scanState.attempts + 1

  local n = GetNumAuctionItems("list") or 0
  Scanner.Progress = math.min(scanState.attempts / scanState.expectedSteps, 0.99)
  MarketBrain.Events.Fire(MarketBrain.Events.SCAN_PROGRESS, Scanner.Progress)

  if n == 0 or scanState.attempts >= scanState.expectedSteps then
    Scanner.LastFullScan[scanState.hub] = time()
    FinishScan(true)
  else
    -- request next chunk; offset-based paging of the replicate query
    QueryAuctionItems("", nil, nil, scanState.nextPage, nil, nil, true, false, nil)
    scanState.nextPage = scanState.nextPage + 1
  end
end)

-- expectedSteps: legacy AH returns up to ~250 lots per page-ish query when
-- replicating; we simply re-issue the replicate query a few times until the
-- list stops changing (classic behaviour: one replicate returns everything
-- currently loaded, more pages need explicit offsets).
function Scanner.StartFullScan(hubOverride)
  if Scanner.Scanning then return end
  if not MarketBrain.Util.AuctionatorReady() then
    MarketBrain.Util.Error(MarketBrain.L.AUCTIONATOR_MISSING)
    return
  end
  if not MarketBrain.Events.IsAHOpen() then
    MarketBrain.Util.Message(MarketBrain.L.NOT_AT_AH)
    return
  end

  local hub = hubOverride or MarketBrain.Events.CurrentHub()
  Scanner.Scanning = true
  Scanner.Progress = 0
  MarketBrain.Events.Fire(MarketBrain.Events.SCAN_STARTED, hub)

  scanState = {
    hub = hub,
    processed = 0,
    attempts = 0,
    nextPage = 1,
    expectedSteps = 8, -- replicate + up to 7 page follow-ups
  }

  scanFrame:RegisterEvent("AUCTION_ITEM_LIST_UPDATE")
  scanFrame:RegisterEvent("AUCTION_HOUSE_CLOSED")

  -- Replicate items (same call Auctionator uses)
  QueryAuctionItems("", nil, nil, 0, nil, nil, true, false, nil)
end

--------------------------------------------------------------------------------
-- Passive capture from Auctionator scans
--------------------------------------------------------------------------------
local passiveFrame = CreateFrame("Frame")
passiveFrame:RegisterEvent("AUCTION_ITEM_LIST_UPDATE")
passiveFrame:SetScript("OnEvent", function()
  if Scanner.Scanning then return end -- active scan handles itself
  if not MarketBrain.Events.IsAHOpen() then return end
  local hub = MarketBrain.Events.CurrentHub()
  local n = GetNumAuctionItems("list") or 0
  if n > 0 then
    ProcessListView(hub)
    Scanner.LastPassive = time()
  end
end)

-- Merge Auctionator's price database (single-hub prices it already computed)
-- as a fallback baseline for items we never saw ourselves.
function Scanner.MergeAuctionatorDB()
  if not MarketBrain.Util.AuctionatorReady() then return 0 end
  local merged = 0
  for itemID, entry in pairs(Scanner.Items) do
    if not entry.hubs.ORGRIMMAR or not entry.hubs.BOOTY_BAY then
      local price = MarketBrain.Util.AHPriceByItemID(itemID)
      if price then
        local hub = entry.hubs.ORGRIMMAR and "BOOTY_BAY" or "ORGRIMMAR"
        if not entry.hubs[hub] then entry.hubs[hub] = NewHubStats() end
        local stats = entry.hubs[hub]
        if stats.min == nil then
          stats.min = price
          stats.max = price
          stats.sum = price
          stats.count = 1
          stats.lastUpdate = time()
          merged = merged + 1
        end
      end
    end
  end
  return merged
end

function Scanner.Reset()
  Scanner.Items = {}
  Scanner.LastFullScan = {}
end
