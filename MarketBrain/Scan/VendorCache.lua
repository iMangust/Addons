-- MarketBrain vendor cache
-- Caches merchant buy/sell prices by scanning the currently open vendor frame,
-- and reuses Auctionator's AUCTIONATOR_VENDOR_PRICE_CACHE when available.
-- Used by the analysis engine for "buy cheap on AH -> sell to vendor" flips and
-- for detecting items that are cheaper to buy from a vendor than on the AH.
MarketBrain = MarketBrain or {}
MarketBrain.VendorCache = {}
local VendorCache = MarketBrain.VendorCache

-- [itemID] = { id, name, icon, quality, vendored (vendor sells it to us), vendorb (vendor buys it from us), lastUpdate }
VendorCache.Items = {}

local function ItemIDFromLink(link)
  return MarketBrain.Util.ItemIDFromLink(link)
end

--------------------------------------------------------------------------------
-- Capture from an open merchant frame
--------------------------------------------------------------------------------
function VendorCache.CaptureMerchant()
  local captured = 0

  -- Items the vendor SELLS to us (merchant inventory)
  if MerchantFrame then
    for i = 1, GetNumMerchantItems() or 0 do
      local link = GetMerchantItemLink(i)
      local itemID = ItemIDFromLink(link)
      if itemID then
        local cost = GetMerchantItemCostInfo and select(2, GetMerchantItemCostInfo(i)) or nil
        local price = GetMerchantItemPrice and GetMerchantItemPrice(i) or cost
        local entry = VendorCache.GetOrCreate(itemID, link)
        if price and price > 0 then
          entry.vendored = price
          entry.lastUpdate = time()
          captured = captured + 1
        end
      end
    end

    -- What the vendor BUYS from us: iterate our bags via GetItemInfo sell price
    -- (GetItemInfo returns sell price as the 11th value once the tooltip data is loaded)
    for bag = 0, NUM_BAG_FRAMES or 4 do
      if bag == 0 or GetContainerNumSlots(bag) then
        local slots = (bag == 0 and GetContainerNumSlots(0)) or GetContainerNumSlots(bag)
        for slot = 1, slots or 0 do
          local link = GetContainerItemLink(bag, slot)
          local itemID = ItemIDFromLink(link)
          if itemID then
            local sell = MarketBrain.Util.VendorSellPrice(itemID)
            if sell and sell > 0 then
              local entry = VendorCache.GetOrCreate(itemID, link)
              entry.vendorb = sell
              entry.lastUpdate = time()
              captured = captured + 1
            end
          end
        end
      end
    end
  end

  if captured > 0 then
    MARKETBRAIN_DB = MARKETBRAIN_DB or {}
    MARKETBRAIN_DB.vendor = MARKETBRAIN_DB.vendor or {}
    for id, e in pairs(VendorCache.Items) do
      MARKETBRAIN_DB.vendor[tostring(id)] = {
        id = e.id, name = e.name, vendored = e.vendored, vendorb = e.vendorb, ts = e.lastUpdate,
      }
    end
    MarketBrain.Events.Fire(MarketBrain.Events.DATA_UPDATED)
  end
  return captured
end

function VendorCache.GetOrCreate(itemID, link)
  local e = VendorCache.Items[itemID]
  if not e then
    local name, _, quality, _, _, _, _, _, _, icon = C_Item.GetItemInfoInstant(itemID)
    e = { id = itemID, name = name or MarketBrain.Util.NameFromLink(link), quality = quality or 0, icon = icon }
    VendorCache.Items[itemID] = e
  end
  return e
end

--------------------------------------------------------------------------------
-- Queries (merged with Auctionator's persistent vendor cache + saved vars)
--------------------------------------------------------------------------------
-- Price you PAY a vendor for one unit of the item (nil if not sold by any known vendor)
function VendorCache.BuyPrice(itemID)
  local e = VendorCache.Items[itemID]
  if e and e.vendored then return e.vendored end
  local sv = MARKETBRAIN_DB and MARKETBRAIN_DB.vendor and MARKETBRAIN_DB.vendor[tostring(itemID)]
  if sv and sv.vendored then return sv.vendored end
  return nil
end

-- Price a vendor PAYS YOU for one unit (fallback: direct item info sell price)
function VendorCache.SellPrice(itemID)
  local e = VendorCache.Items[itemID]
  if e and e.vendorb then return e.vendorb end
  local sv = MARKETBRAIN_DB and MARKETBRAIN_DB.vendor and MARKETBRAIN_DB.vendor[tostring(itemID)]
  if sv and sv.vendorb then return sv.vendorb end
  local auctionatorCached = MarketBrain.Util.VendorBuyPrice(itemID) -- AUCTIONATOR_VENDOR_PRICE_CACHE holds what vendors charge, but reuse as hint
  local direct = MarketBrain.Util.VendorSellPrice(itemID)
  if direct then return direct end
  return auctionatorCached
end

function VendorCache.LoadFromSaved()
  local sv = MARKETBRAIN_DB and MARKETBRAIN_DB.vendor
  if not sv then return end
  for _, row in pairs(sv) do
    if row.id then
      local e = VendorCache.GetOrCreate(row.id)
      e.vendored = row.vendored or e.vendored
      e.vendorb = row.vendorb or e.vendorb
      e.lastUpdate = row.ts or e.lastUpdate
    end
  end
end

-- Merge Auctionator's vendor price cache (populated as the player visits vendors)
function VendorCache.MergeAuctionator()
  local cache = _G.AUCTIONATOR_VENDOR_PRICE_CACHE
  if not cache then return 0 end
  local merged = 0
  for key, price in pairs(cache) do
    local itemID = tonumber(key)
    if itemID and price and price > 0 then
      local e = VendorCache.GetOrCreate(itemID)
      if not e.vendored then
        e.vendored = price
        e.lastUpdate = time()
        merged = merged + 1
      end
    end
  end
  return merged
end

--------------------------------------------------------------------------------
-- Auto-capture whenever a merchant window opens
--------------------------------------------------------------------------------
local frame = CreateFrame("Frame")
frame:RegisterEvent("MERCHANT_SHOW")
frame:SetScript("OnEvent", function()
  -- small delay so merchant item links resolve
  C_Timer.After(0.5, function()
    local n = VendorCache.CaptureMerchant()
    if n and n > 0 then
      MarketBrain.Util.Message(("Затронировано предметов у торговца: %d"):format(n))
    end
  end)
end)
