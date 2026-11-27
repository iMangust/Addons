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

-- Safe GetItemInfoInstant wrapper (C_Item may be absent on WoW Forever's API).
function Util.ItemInfoInstantSafe(itemID)
  if _G.C_Item and C_Item.GetItemInfoInstant then
    return C_Item:GetItemInfoInstant(itemID)
  end
  return GetItemInfoInstant(itemID)
end

function Util.QualityColor(link)
  local itemID = Util.ItemIDFromLink(link)
  if not itemID then return 1, 1, 1 end
  local quality = select(3, Util.ItemInfoInstantSafe(itemID)) or 0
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
