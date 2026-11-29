-- MarketBrain tooltip integration
-- 1) Hooks GameTooltip for any item and appends a compact "deal line":
--    best buy price per hub, vendor flip margin, cross-hub arbitrage hint.
-- 2) MarketBrain.Tooltips.ShowDeal(row, deal) — detailed tooltip for deal rows.
MarketBrain = MarketBrain or {}
MarketBrain.Tooltips = {}
local Tooltips = MarketBrain.Tooltips

local Util = MarketBrain.Util
local L = MarketBrain.L

local function hubName(h)
  local Events = MarketBrain.Events
  if h == "VENDOR" then return L.HUB_VENDOR end
  if Events and Events.LabelFor then return Events.LabelFor(h) end
  return h or "?"
end

--------------------------------------------------------------------------------
-- Deal-row tooltip (hover over a result row in the main window)
--------------------------------------------------------------------------------
function Tooltips.ShowDeal(row, deal)
  local W = MarketBrain.Widgets
  if not W then return end
  local tt = (type(GameTooltip) == "table") and GameTooltip or nil
  if not tt then return end
  if not W.TTSetOwner(tt, row, "ANCHOR_RIGHT") then return end
  W.TTClear(tt)

  if deal.id then
    local link = deal.link or MarketBrain.Util.ItemLinkSafe(deal.id)
    if link then
      if not W.TTHyperlink(tt, link) then
        W.TTLine(tt, deal.name or ("Item " .. tostring(deal.id)), 1, 1, 1)
      end
    else
      W.TTLine(tt, deal.name or ("Item " .. tostring(deal.id)), 1, 1, 1)
    end
  end

  W.TTLine(tt, " ")

  if deal.kind == "arb" or (deal.from and deal.to) then
    W.TTDouble(tt, L.COL_FROM .. ": " .. hubName(deal.from), Util.Money(deal.buy or deal.min), 0.6, 0.8, 1, 1, 1, 1)
    W.TTDouble(tt, L.COL_TO   .. ": " .. hubName(deal.to),   Util.Money(deal.sell), 0.6, 0.8, 1, 1, 1, 1)
  elseif deal.vendor then
    W.TTDouble(tt, L.COL_MIN, Util.Money(deal.buy or deal.min), 0.6, 0.8, 1, 1, 1, 1)
    W.TTDouble(tt, L.COL_VENDORS, Util.Money(deal.vendor), 0.6, 0.8, 1, 1, 1, 1)
  else
    if deal.min or deal.buy then
      W.TTDouble(tt, L.COL_MIN, Util.Money(deal.min or deal.buy), 0.6, 0.8, 1, 1, 1, 1)
    end
    if deal.avg then
      W.TTDouble(tt, L.COL_AVG, Util.Money(deal.avg), 0.6, 0.8, 1, 1, 1, 1)
    end
    if deal.max then
      W.TTDouble(tt, L.COL_MAX, Util.Money(deal.max), 0.6, 0.8, 1, 1, 1, 1)
    end
  end

  if deal.profit then
    W.TTDouble(tt, L.COL_PROFIT, "|cff00ff00" .. Util.Money(deal.profit) .. "|r", 1, 1, 1, 0, 1, 0)
  end
  if deal.roi then
    local color = deal.roi >= 50 and "|cff00ff00" or (deal.roi >= 20 and "|cffffff00" or "|cffff8800")
    W.TTDouble(tt, L.COL_ROI, color .. string.format("%.0f%%", deal.roi) .. "|r", 1, 1, 1, 1, 1, 1)
  end
  if deal.count then
    W.TTDouble(tt, L.COL_DEALS, tostring(deal.count), 0.6, 0.8, 1, 1, 1, 1)
  end
  if deal.hub then
    W.TTDouble(tt, "Хаб", hubName(deal.hub), 0.6, 0.8, 1, 1, 1, 1)
  end

  W.TTLine(tt, " ", nil, nil, nil, true)
  W.TTLine(tt, L.AUTOSELL_NOTE, 0.6, 0.6, 0.6, true)
  W.TTShow(tt)
end

--------------------------------------------------------------------------------
-- Item tooltip enrichment
--------------------------------------------------------------------------------
local function bestEntry(itemID)
  return MarketBrain.Scanner.Items[itemID]
end

local function appendDealLines(tooltip, itemID)
  if not MarketBrain.Config.Get("tooltips") then return end
  local entry = bestEntry(itemID)
  if not entry or not entry.hubs then return end

  local label = MarketBrain.Events and MarketBrain.Events.LabelFor or function(h) return h end
  -- collect ALL hubs we have data for, sorted by min price (cheapest first)
  local hubs = {}
  for h, s in pairs(entry.hubs) do
    if s and s.min then hubs[#hubs+1] = { h = h, s = s } end
  end
  table.sort(hubs, function(a, b) return a.s.min < b.s.min end)

  local lines = {}
  local shown = false

  -- current min prices per hub (all auction houses)
  for i = 1, math.min(#hubs, 5) do
    local pair = hubs[i]
    table.insert(lines, string.format("%s: |cffffffff%s|r (%d лотов)", label(pair.h), Util.Money(pair.s.min, true), pair.s.count or 0))
    shown = true
  end
  if #hubs > 5 then
    table.insert(lines, string.format("|cff888888...и ещё %d аукционов|r", #hubs - 5))
  end

  -- arbitrage hint: cheapest vs most expensive hub among all scanned
  if #hubs >= 2 then
    local cheap, exp = hubs[1], hubs[#hubs]
    if cheap.s.min ~= exp.s.min then
      local spread = exp.s.min - cheap.s.min
      if spread >= (MarketBrain.Config.Get("minProfitPerUnit") or 500) then
        table.insert(lines, string.format("|cffffa500Арбитраж: купить в %s -> продать в %s (+%s)|r",
          label(cheap.h), label(exp.h), Util.Money(spread, true)))
      end
    end
  end

  -- vendor flip hint
  if MarketBrain.Config.Get("includeVendor") and MarketBrain.VendorCache then
    local vSell = MarketBrain.VendorCache.SellPrice(itemID)
    local ahMin = (#hubs > 0) and hubs[1].s.min or nil
    if vSell and vSell > 0 and ahMin and ahMin < vSell then
      table.insert(lines, string.format("|cff00ff00Вендор платит %s -> профит %s/шт|r",
        Util.Money(vSell, true), Util.Money(vSell - ahMin, true)))
    end
  end

  -- watchlist marker
  if MarketBrain.Watchlist.Contains(itemID) then
    table.insert(lines, "|cff33ccff★ В списке слежения|r")
  end

  if #lines > 0 then
    local W = MarketBrain.Widgets
    if not W then return shown end
    W.TTLine(tooltip, " ")
    W.TTTitle(tooltip, "|cff33ccffMarketBrain|r", 0.4, 0.8, 1)
    for _, line in ipairs(lines) do
      W.TTLine(tooltip, line, 1, 1, 1, true)
    end
    W.TTShow(tooltip)
  end
  return shown
end

local hooked = false
local mbTipHook = CreateFrame("Frame")
pcall(function() mbTipHook:RegisterEvent("ADDON_LOADED") end)
Widgets.SetScript(mbTipHook, "OnEvent", function(self, event, addonName)
  if addonName ~= "MarketBrain" or hooked then return end
  hooked = true

  local origSetHyperlink = (type(GameTooltip.SetHyperlink) == "function") and GameTooltip.SetHyperlink or nil
  if not origSetHyperlink then return end
  GameTooltip.SetHyperlink = function(self, hyperlink, ...)
    local ok0, result = pcall(origSetHyperlink, self, hyperlink, ...)
    if not ok0 then return end
    local itemID = Util.ItemIDFromLink(hyperlink)
    if itemID then
      Tooltips.LastHoveredItemID = itemID
      local ok, err = pcall(appendDealLines, self, itemID)
      if not ok then Util.Error("tooltip: " .. tostring(err)) end
    end
    return result
  end

  -- also cover SetItem / bag hover paths that don't go via SetHyperlink
  local origSetItem = GameTooltip.SetItem
  if origSetItem then
    GameTooltip.SetItem = function(self, action, id, ...)
      local result = origSetItem(self, action, id, ...)
      local link = self:GetItem()
      local itemID = link and Util.ItemIDFromLink(link)
      if itemID then
        Tooltips.LastHoveredItemID = itemID
        pcall(appendDealLines, self, itemID)
      end
      return result
    end
  end
end)

return Tooltips
