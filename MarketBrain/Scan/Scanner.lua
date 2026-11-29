-- MarketBrain scanner
-- Collects raw auction data per hub (ALL auction houses — Orgrimmar, Booty Bay,
-- Undercity, Thunder Bluff, Gadgetzan, ... any hub we ever connect to) and merges it into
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

Scanner.Items = {}        -- [itemID] = { name, icon, quality, hubs = { [hubKey] = stats, ... } } one entry per AUCTION HOUSE
Scanner.LastFullScan = {} -- [hub] = timestamp
Scanner.Scanning = false
Scanner.Progress = 0

local MAX_LOTS_PER_SCAN = 15000 -- safety cap

local function NewHubStats()
  return { min = nil, max = nil, sum = 0, count = 0, units = 0, lastUpdate = 0, bestLink = nil, ageSamples = {}, expiringSoon = false }
end

-- Auctionator's price DB stores per-UNIT prices (it divides stack buyouts by
-- available quantity during its scans), so RecordLot normalises everything to
-- unit prices too — cross-source comparisons stay consistent.
local function RecordLot(hubKey, itemID, link, stackSize, buyout, available, remainingSec)
  if not itemID or itemID == 0 then return end
  local entry = Scanner.Items[itemID]
  if not entry then
    local info = { MarketBrain.Util.ItemInfoInstantSafe(itemID) or {} }
    -- wrapper order: itemID, name, type, quality, equipLoc, icon, ...
    entry = { id = itemID, name = info[2], icon = info[6], quality = info[4] or 0, hubs = {} }
    Scanner.Items[itemID] = entry
  end
  local stats = entry.hubs[hubKey]
  if not stats then
    stats = NewHubStats()
    entry.hubs[hubKey] = stats
  end
  if not buyout or buyout <= 0 then return end -- bid-only lots are not actionable
  local qty = math.max(available or stackSize or 1, 1)
  local price = math.floor(buyout / qty) -- unit price, matches Auctionator's DB
  stats.count = stats.count + 1
  stats.sum = stats.sum + price
  stats.units = stats.units + qty
  if stats.min == nil or price < stats.min then
    stats.min = price
    stats.bestLink = link
  end
  if stats.max == nil or price > stats.max then stats.max = price end
  -- remaining auction time (index 5 of GetAuctionItemInfo legacy tuple):
  -- powers the "cash-out time" and sniper analytics in MoneyFlow
  if remainingSec and remainingSec > 0 then
    if #stats.ageSamples < 25 then stats.ageSamples[#stats.ageSamples+1] = remainingSec end
    if remainingSec <= 1800 then stats.expiringSoon = true end
  end
  stats.lastUpdate = GetTime()
end

-- Process whatever is currently in the "list" view of the legacy AH.
-- Field indexes come from Auctionator's own Constants.AuctionItemInfo map
-- (Buyout = 10, Quantity = 3, ItemID = 17 — verified against its source),
-- with classic-API fallbacks if Auctionator isn't loaded yet.
local function ListFieldIndexes()
  local A = _G.Auctionator
  if A and A.Constants and A.Constants.AuctionItemInfo then
    local C = A.Constants.AuctionItemInfo
    return C.Quantity or 3, C.Buyout or 10, C.ItemID or 17, 5
  end
  return 3, 10, 17, 5
end

local function ProcessListView(hubKey)
  local n = MarketBrain.AHCompat.NumAuctions("list")
  if n == 0 then return 0 end
  local iQty, iBuyout, iItemID, iRemaining = ListFieldIndexes()
  local processed = 0
  local limit = math.min(n, MAX_LOTS_PER_SCAN)
  for i = 1, limit do
    local info = MarketBrain.AHCompat.AuctionInfo("list", i)
    if not info then break end
    if info[iItemID] ~= nil then -- skip unready rows (owner still loading)
      local link = MarketBrain.AHCompat.AuctionLink("list", i)
      local stackSize = info[iQty]
      local buyout = info[iBuyout]
      -- Legacy "list" view has no separate Available column; Auctionator uses
      -- Quantity as the available amount too (GroupResultsForDB).
      local itemID = info[iItemID] or MarketBrain.Util.ItemIDFromLink(link)
      RecordLot(hubKey, itemID, link, stackSize, buyout, stackSize, info[iRemaining])
      processed = processed + 1
    end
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
  MarketBrain.AHCompat.Unregister(scanFrame)
  MarketBrain.AHCompat.CancelWait()
  scanFrame:UnregisterEvent("AUCTION_HOUSE_CLOSED")
  local totalLots = 0
  for _, e in pairs(Scanner.Items) do
    for _, s in pairs(e.hubs) do totalLots = totalLots + s.count end
  end
  MarketBrain.Events.Fire(MarketBrain.Events.SCAN_FINISHED, success, reason, totalLots)
  scanState = nil
end

-- Core of one page-step: process current list view and advance or finish.
-- Shared between the event-driven path and the OnUpdate-polling fallback
-- (WoW Forever's client may not have AUCTION_ITEM_LIST_UPDATE at all).
local function HandlePageArrived()
  if not scanState then return end

  local n = MarketBrain.AHCompat.NumAuctions("list")
  scanState.processed = scanState.processed + ProcessListView(scanState.hub)
  scanState.attempts = scanState.attempts + 1

  Scanner.Progress = math.min(scanState.attempts / scanState.maxPages, 0.99)
  MarketBrain.Events.Fire(MarketBrain.Events.SCAN_PROGRESS, Scanner.Progress)

  -- Stop when a short/empty page arrives (end of results) or the cap is hit.
  if n < scanState.perPage or scanState.attempts >= scanState.maxPages then
    Scanner.LastFullScan[scanState.hub] = GetTime()
    FinishScan(true)
  else
    -- request next page by offset
    scanState.offset = scanState.offset + scanState.perPage
    local ok = MarketBrain.AHCompat.Query("", nil, nil, scanState.offset, nil, nil, true, false, nil)
    if not ok then FinishScan(false, "QUERY_FAILED") return end
    -- If the client has no list-update event, drive the next step by polling.
    if not MarketBrain.AHCompat.HasEvent() then
      MarketBrain.AHCompat.WaitForUpdate(HandlePageArrived, 4)
    end
  end
end

Widgets.SetScript(scanFrame, "OnEvent", function(self, event, ...)
  if event == "AUCTION_HOUSE_CLOSED" then
    MarketBrain.AHCompat.CancelWait()
    FinishScan(false, "AH_CLOSED")
    return
  end
  if event ~= MarketBrain.AHCompat.EventName then return end
  HandlePageArrived()
end)

-- expectedSteps: legacy AH returns up to MaxResultsPerPage (50) lots per query;
-- we page through the result list with increasing offsets until pages come back
-- empty or we hit the safety cap.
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

  local perPage = (_G.Auctionator and Auctionator.Constants and Auctionator.Constants.MaxResultsPerPage) or 50
  scanState = {
    hub = hub,
    processed = 0,
    attempts = 0,
    offset = 0,
    perPage = perPage,
    maxPages = math.ceil(MAX_LOTS_PER_SCAN / perPage),
  }

  -- AUCTION_HOUSE_CLOSED may not exist on some Forever builds (unknown event
  -- raises in RegisterEvent) -> pcall-guard it; scan also finishes via polling.
  pcall(function() scanFrame:RegisterEvent("AUCTION_HOUSE_CLOSED") end)
  MarketBrain.AHCompat.Register(scanFrame)

  -- First page (replicate query, same call shape Auctionator uses)
  local ok = MarketBrain.AHCompat.Query("", nil, nil, 0, nil, nil, true, false, nil)
  if not ok then FinishScan(false, "QUERY_FAILED") return end

  -- Event-driven clients wait for AUCTION_ITEM_LIST_UPDATE; WoW Forever's
  -- vanilla-style client may lack it -> fall back to OnUpdate polling.
  if not MarketBrain.AHCompat.HasEvent() then
    MarketBrain.AHCompat.WaitForUpdate(HandlePageArrived, 4)
  end
end

--------------------------------------------------------------------------------
-- Passive capture from Auctionator scans
--------------------------------------------------------------------------------
local passiveFrame = CreateFrame("Frame")
MarketBrain.AHCompat.Register(passiveFrame)

local function PassiveCapture()
  if Scanner.Scanning then return end -- active scan handles itself
  if not MarketBrain.Events.IsAHOpen() then return end
  local hub = MarketBrain.Events.CurrentHub()
  local n = MarketBrain.AHCompat.NumAuctions("list")
  if n > 0 then
    ProcessListView(hub)
    Scanner.LastPassive = GetTime()
  end
end

Widgets.SetScript(passiveFrame, "OnEvent", function(self, event)
  if event == MarketBrain.AHCompat.EventName then PassiveCapture() end
end)

-- No-event clients: sample the list view periodically while the AH is open.
if not MarketBrain.AHCompat.HasEvent() then
  local acc = 0
  Widgets.SetScript(passiveFrame, "OnUpdate", function(self, elapsed)
    acc = acc + elapsed
    if acc < 1 then return end
    acc = 0
    PassiveCapture()
  end)
end

-- Merge Auctionator's price database (single-hub prices it already computed)
-- as a fallback baseline for items we never saw ourselves.
function Scanner.MergeAuctionatorDB()
  if not MarketBrain.Util.AuctionatorReady() then return 0 end
  local merged = 0
  -- Auctionator's DB is a realm-wide baseline; put it under the last-known
  -- hub (or BASELINE) only where we have no fresher own data.
  local homeHub = (MarketBrain.Events.Current and MarketBrain.Events.Current())
                  or MarketBrain.Events.LastKnownHub
                  or "BASELINE"
  for itemID, entry in pairs(Scanner.Items) do
    local hasFresh = false
    for _, s in pairs(entry.hubs or {}) do
      if s.lastUpdate and (GetTime() - s.lastUpdate) < 6 * 3600 then hasFresh = true break end
    end
    if not hasFresh then
      local price = MarketBrain.Util.AHPriceByItemID(itemID)
      if price then
        local hub = homeHub
        if entry.hubs[hub] and entry.hubs[hub].min then
          -- home already has this item; use as baseline elsewhere instead
          hub = "BASELINE"
        end
        if not entry.hubs[hub] then entry.hubs[hub] = NewHubStats() end
        local stats = entry.hubs[hub]
        if stats.min == nil then
          stats.min = price
          stats.max = price
          stats.sum = price
          stats.count = 1
          stats.lastUpdate = GetTime()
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
