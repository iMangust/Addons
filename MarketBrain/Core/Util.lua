-- MarketBrain utilities
MarketBrain = MarketBrain or {}
MarketBrain.Util = {}
local Util = MarketBrain.Util

function Util.Message(msg)
  print("|cff33ccffMarketBrain:|r " .. tostring(msg))
end

function Util.Error(msg)
  print("|cffff4444MarketBrain:|r " .. tostring(msg))
end

-- Money formatting (gold/silver/copper), compact for table rows
function Util.Money(copper, compact)
  if copper == nil or copper == 0 then return "-" end
  local sign = ""
  if copper < 0 then
    sign = "-"
    copper = -copper
  end
  local g = math.floor(copper / 10000)
  local s = math.floor((copper % 10000) / 100)
  local c = copper % 100
  if compact then
    if g >= 10000 then
      return sign .. string.format("%.1fk", g / 1000) .. "g"
    elseif g > 0 then
      return sign .. g .. "g" .. (s > 0 and (" " .. s .. "s") or "")
    else
      return sign .. s .. "s" .. (c > 0 and (" " .. c .. "c") or "")
    end
  end
  return string.format("%s%dg %02ds %02dc", sign, g, s, c)
end

-- Plain text money (for chat copies)
function Util.MoneyText(copper)
  if not copper then return "-" end
  local g = math.floor(math.abs(copper) / 10000)
  local s = math.floor((math.abs(copper) % 10000) / 100)
  local c = math.abs(copper) % 100
  local prefix = copper < 0 and "-" or ""
  if g > 0 then return string.format("%s%dg%02ds%02dc", prefix, g, s, c) end
  if s > 0 then return string.format("%s%ds%02dc", prefix, s, c) end
  return prefix .. c .. "c"
end

function Util.ItemIDFromLink(link)
  if type(link) ~= "string" then return nil end
  local id = link:match("item:(%d+)")
  if id then return tonumber(id) end
  return nil
end

function Util.NameFromLink(link)
  if type(link) ~= "string" then return nil end
  return link:match("%[(.-)%]")
end

-- Safe GetItemInfoInstant wrapper.
-- WoW Forever quirks handled here:
--  * C_Item may be absent entirely;
--  * C_Item:GetItemInfoInstant rejects a bare numeric itemID
--    ("bad argument #1 ... Usage: local itemID, itemType, ... = C_Item.GetItemInfoInstant(itemInfo)")
--    -> prefer the global GetItemInfoInstant for numbers;
--  * any call may throw -> pcall guards everywhere;
--  * returns are cached so we never hammer the API with bad input repeatedly.
local instantCache = {}

function Util.ItemInfoInstantSafe(itemID)
  if not itemID or itemID == 0 then return nil end
  local key = tonumber(itemID)
  if not key then
    -- maybe a link was passed by mistake
    key = Util.ItemIDFromLink(itemID)
    if not key then return nil end
  end
  local cached = instantCache[key]
  if cached then return unpack(cached) end

  local results
  -- 1) Global GetItemInfoInstant (works in TBC/WoW Forever with a plain ID)
  if type(_G.GetItemInfoInstant) == "function" then
    local ok, a, b, c, d, e, f, g = pcall(GetItemInfoInstant, key)
    if ok and a then
      results = { a, b, c, d, e, f, g }
    end
  end
  -- 2) C_Item wrapper — only with an item LINK (numeric IDs are rejected there)
  if not results and _G.C_Item and C_Item.CreateItemLink and C_Item.GetItemInfoInstant then
    local link = select(2, pcall(function() return GetItemLink(key) end))
    if type(link) == "string" then
      local ok, a, b, c, d, e, f, g = pcall(C_Item.GetItemInfoInstant, C_Item:CreateItemLink(link))
      if ok and a then results = { a, b, c, d, e, f, g } end
    end
  end
  -- 3) Legacy fallback chain (name from tooltip-less GetItemInfo is unavailable; icon only)
  if not results and type(_G.GetItemIcon) == "function" then
    local ok, id, icon = pcall(GetItemIcon, key)
    if ok and id then results = { id, nil, nil, nil, icon } end
  end

  if not results then return nil end
  instantCache[key] = results
  return unpack(results)
end

-- Single-value helpers built on the safe wrapper (nil-safe for callers).
function Util.ItemQualitySafe(itemID)
  local _, _, quality = Util.ItemInfoInstantSafe(itemID)
  return quality or 0
end

function Util.ItemNameSafe(itemID)
  local _, name = Util.ItemInfoInstantSafe(itemID)
  if name then return name end
  local n = select(2, pcall(function() return GetItemInfo(itemID) end))
  return n
end

function Util.ItemIconSafe(itemID)
  local _, _, _, _, icon = Util.ItemInfoInstantSafe(itemID)
  return icon
end

function Util.QualityColor(link)
  local itemID = Util.ItemIDFromLink(link)
  if not itemID then return 1, 1, 1 end
  -- wrapper order: itemID, name, type, quality, ... -> quality is #4
  local quality = select(4, Util.ItemInfoInstantSafe(itemID)) or 0
  local q = ITEM_QUALITY_COLORS[quality]
  if q then return q.r, q.g, q.b end
  return 1, 1, 1
end

-- Auctionator availability check (this addon is a companion, never standalone)
function Util.AuctionatorReady()
  return _G.Auctionator ~= nil
    and _G.Auctionator.API ~= nil
    and _G.Auctionator.API.v1 ~= nil
end

-- Safe wrappers around the Auctionator API with caller ID
local CALLER = "MarketBrain"

function Util.AHPriceByItemID(itemID)
  if not Util.AuctionatorReady() then return nil end
  local ok, price = pcall(function()
    return Auctionator.API.v1.GetAuctionPriceByItemID(CALLER, itemID)
  end)
  if ok then return price end
  return nil
end

function Util.AHAgeByItemID(itemID)
  if not Util.AuctionatorReady() then return nil end
  local ok, age = pcall(function()
    return Auctionator.API.v1.GetAuctionAgeByItemID(CALLER, itemID)
  end)
  if ok then return age end
  return nil
end

-- Vendor sell price (what a vendor pays YOU for the item), per unit.
function Util.VendorSellPrice(itemID)
  if not itemID then return nil end
  local link = nil
  if _G.C_Item and C_Item.GetItemInfo then
    link = select(2, C_Item:GetItemInfo(itemID))
  elseif GetItemInfo then
    link = select(2, GetItemInfo(itemID))
  end
  if not link then return nil end
  -- Classic GetItemInfo: 11th value is the vendor sell price
  local sell = select(11, _G.C_Item and C_Item.GetItemInfo and C_Item:GetItemInfo(link) or GetItemInfo(link))
  if sell and sell > 0 then return sell end
  return nil
end

-- Vendor buy price cached by Auctionator (what you pay a merchant), per unit.
function Util.VendorBuyPrice(itemID)
  if _G.AUCTIONATOR_VENDOR_PRICE_CACHE then
    return AUCTIONATOR_VENDOR_PRICE_CACHE[tostring(itemID)]
  end
  return nil
end

function Util.TimeSince(ts)
  local d = time() - ts
  if d < 60 then return "<1 мин" end
  if d < 3600 then return math.floor(d / 60) .. " мин" end
  if d < 86400 then return string.format("%.1f ч", d / 3600) end
  return string.format("%.1f дн", d / 86400)
end

function Util.TableCount(t)
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  return n
end

-- Sort array descending by numeric key function
function Util.SortedDesc(t, keyFn)
  local arr = {}
  for _, v in ipairs(t) do table.insert(arr, v) end
  table.sort(arr, function(a, b) return (keyFn(a) or -math.huge) > (keyFn(b) or -math.huge) end)
  return arr
end
