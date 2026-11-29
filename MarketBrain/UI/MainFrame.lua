-- MarketBrain main window: tabs, virtualized deal tables, settings dialog, slash commands.
-- WoW Forever compat shims (auto-injected): SetSize/SetColorTexture/
-- SetAllPoints(true) are not guaranteed on the vanilla-16001 core.
local function MB_SetSize(o, w, h)
  if not o then return end
  if type(o.SetSize) == "function" then pcall(function() o:SetSize(w, h) end); return end
  if w and type(o.SetWidth) == "function" then pcall(function() o:SetWidth(w) end) end
  if h and type(o.SetHeight) == "function" then pcall(function() o:SetHeight(h) end) end
end
local function MB_texAllPoints(t)
  if not t then return end
  if not pcall(function() t:SetAllPoints(true) end) then
    pcall(function() t:SetAllPoints() end)
  end
end
local function MB_texColor(t, r, g, b, a)
  if not t then return end
  a = a or 1
  if type(t.SetColorTexture) == "function" then pcall(function() t:SetColorTexture(r, g, b, a) end)
  elseif type(t.SetVertexColor) == "function" then pcall(function() t:SetVertexColor(r, g, b, a) end) end
end


MarketBrain = MarketBrain or {}
MarketBrain.UI = MarketBrain.UI or {}
MarketBrain.MainFrame = nil

local Util = MarketBrain.Util
local L = MarketBrain.L
local Widgets = MarketBrain.UI.Widgets

local ROW_HEIGHT = 26
local VISIBLE_ROWS = 15

-- UI state shared with the settings panel / command bar
MarketBrain.UI.State = {
  hubFilter = "ALL",     -- ALL | any hub key (ORGRIMMAR, BOOTY_BAY, UNDERCITY, ...)
  minRoiOverride = nil,  -- quick filter chip state (nil = use config)
}

--------------------------------------------------------------------------------
-- Row template (created in Lua so we can pool rows per tab)
--------------------------------------------------------------------------------
local function MakeRow(parent, index)
  local name = parent:GetName() .. "Row" .. index
  local row = _G[name] or CreateFrame("Button", name, parent)
  row:SetHeight(ROW_HEIGHT)
  row:SetMotionScriptsWhileHiding(true)

  if not row.bg then
    row.bg = row:CreateTexture(nil, "BACKGROUND")
    MB_texAllPoints(row.bg)
    MarketBrain.UI.Widgets.texColor(row.bg, 0, 0, 0, 0.35)
    local alt = row:CreateTexture(nil, "BACKGROUND", nil, 1)
    MB_texAllPoints(alt)
    MarketBrain.UI.Widgets.texColor(alt, 0.18, 0.18, 0.24, 0.45)
    row.altBg = alt
    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    MB_texAllPoints(hl)
    MarketBrain.UI.Widgets.texColor(hl, 0.3, 0.6, 1, 0.25)
    -- colored quality stripe on the left edge
    local stripe = row:CreateTexture(nil, "OVERLAY")
    stripe:SetWidth(3)
    stripe:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
    stripe:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
    row.stripe = stripe
  end

  row.cells = row.cells or {}
  if #row.cells == 0 then
    for c = 1, 8 do
      local fs = row:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontNormalSmall"))
      fs:SetPoint("LEFT", row, "LEFT", 6 + (c - 1) * 105, 0)
      fs:SetWidth(100)
      fs:SetJustifyH("LEFT")
      table.insert(row.cells, fs)
    end
    row.icon = row:CreateTexture(nil, "ARTWORK")
    MB_SetSize(row.icon, 20, 20)
    row.icon:SetPoint("LEFT", row, "LEFT", 2, 0)
    row.icon:Hide()

    -- interactions (previously done by the deleted CreateRow helper)
    Widgets.SetScript(row, "OnEnter", function(self)
      if self.deal then MarketBrain.Tooltips.ShowDeal(self, self.deal) end
    end)
    Widgets.SetScript(row, "OnLeave", function(self) Widgets.TTHide((type(GameTooltip)=="table") and GameTooltip or nil) end)
    Widgets.SetScript(row, "OnClick", function(self)
      if self.deal then
        if activeTab == "watch" then
          -- select for the "unwatch" button; double-click still opens the item
          if MarketBrain.UI.SelectWatch then MarketBrain.UI.SelectWatch(self.deal, row) end
        else
          MarketBrain.UI.RowClicked(self.deal)
        end
      end
    end)
  end
  return row
end

--------------------------------------------------------------------------------
-- Tab definitions
--------------------------------------------------------------------------------
local TABS = {
  { key = "buyCheap", icon = "INV_Misc_Coin_01", label = function() return L.TAB_BUY_CHEAP end, columns = { "COL_ITEM", "COL_MIN", "COL_AVG", "COL_DEALS", "COL_PROFIT", "COL_ROI" },
    sortMap = { COL_MIN = "min", COL_AVG = "avg", COL_DEALS = "count", COL_PROFIT = "profit", COL_ROI = "roi" } },
  { key = "sellHigh", icon = "INV_Misc_Coin_16", label = function() return L.TAB_SELL_HIGH end, columns = { "COL_ITEM", "COL_MAX", "COL_AVG", "COL_DEALS", "COL_PROFIT", "COL_ROI" },
    sortMap = { COL_MAX = "max", COL_AVG = "avg", COL_DEALS = "count", COL_PROFIT = "profit", COL_ROI = "roi" } },
  { key = "arb",      icon = "trade_engraving", label = function() return L.TAB_ARB end,       columns = { "COL_ITEM", "COL_FROM", "COL_TO", "COL_MIN", "COL_PROFIT", "COL_ROI", "COL_TOTAL" },
    sortMap = { COL_MIN = "min", COL_PROFIT = "profit", COL_ROI = "roi", COL_TOTAL = "total" } },
  { key = "vendor",   icon = "INV_Misc_PouchTravelers", label = function() return L.TAB_VENDOR end,    columns = { "COL_ITEM", "COL_MIN", "COL_VENDORS", "COL_PROFIT", "COL_ROI", "COL_TOTAL" },
    sortMap = { COL_MIN = "min", COL_VENDORS = "vendor", COL_PROFIT = "profit", COL_ROI = "roi", COL_TOTAL = "total" } },
  { key = "cashflow", icon = "INV_Misc_Coin_17", label = function() return L.TAB_CASHFLOW end,  columns = { "COL_ITEM", "COL_HUB", "COL_MIN", "COL_PROFIT", "COL_ROI", "COL_SPEED" },
    sortMap = { COL_MIN = "min", COL_AVG = "avg", COL_PROFIT = "profit", COL_ROI = "roi", COL_SPEED = "perDay" } },
  { key = "moving",   icon = "INV_Inscription_Tradesome04", label = function() return L.TAB_MOVING end, columns = { "COL_ITEM", "COL_HUB", "COL_MIN", "COL_TREND", "COL_PROFIT", "COL_ROI", "COL_TOTAL_UNITS" },
    sortMap = { COL_MIN = "min", COL_TREND = "trend3", COL_PROFIT = "profit", COL_ROI = "roi", COL_TOTAL_UNITS = "profit" } },
  { key = "lowStock", icon = "INV_Misc_Bag_11", label = function() return L.TAB_LOWSTOCK end,   columns = { "COL_ITEM", "COL_HUB", "COL_MIN", "COL_AVG", "COL_DEALS", "COL_ROI", "COL_TOTAL_UNITS" },
    sortMap = { COL_MIN = "min", COL_DEALS = "count", COL_ROI = "roi", COL_TOTAL_UNITS = "count" } },
  { key = "sniper",   icon = "INV_Misc_QuestionMark", label = function() return L.TAB_SNIPER end,      columns = { "COL_ITEM", "COL_HUB", "COL_MIN", "COL_AVG", "COL_EXPIRES", "COL_PROFIT" },
    sortMap = { COL_MIN = "min", COL_EXPIRES = "expiresIn", COL_PROFIT = "profit" } },
  { key = "watch",    icon = "INV_Misc_Note_01", label = function() return L.TAB_WATCH end,     columns = { "COL_ITEM", "COL_MIN", "COL_AVG", "COL_AGE" },
    sortMap = { COL_MIN = "min", COL_AVG = "avg" } },
}

-- MoneyFlow tabs read from MarketBrain.MoneyFlow.Results instead of Engine.Results
local MF_TABS = { cashflow = true, moving = true, lowStock = true, sniper = true }


-- WoW Forever (vanilla API): SetShown exists on Textures in 1.15.x but NOT on
-- all widget types; calling it on a plain Frame/Button aborts UI construction
-- mid-way, which is exactly why the window opened empty. Use this everywhere.
local function Show(obj, on)
  if not obj then return end
  if on then obj:Show() else obj:Hide() end
end

local frame, scrollChild, scroll, headerBtns, rowsPool = nil, nil, nil, {}, {}
local activeTab = "buyCheap"
local filtered = {}

--------------------------------------------------------------------------------
-- Filtering, sorting & rendering
--------------------------------------------------------------------------------
local SORT_FIELDS = { profit = true, roi = true, min = true, max = true, avg = true, count = true,
                      units = true, perDay = true, trend3 = true, expiresIn = true }
local sortState = {} -- [tabKey] = { field = "roi", desc = true }

-- sensible default sort per tab (money-making priority)
local TAB_DEFAULT_SORT = {
  buyCheap = { field = "roi", desc = true },
  sellHigh = { field = "profit", desc = true },
  arb      = { field = "profit", desc = true },
  vendor   = { field = "roi", desc = true },
  cashflow = { field = "perDay", desc = true },
  moving   = { field = "trend3", desc = true },
  lowStock = { field = "roi", desc = true },
  sniper   = { field = "expiresIn", desc = false }, -- most urgent first
  watch    = { field = "min", desc = false },
}

local function currentSort()
  return sortState[activeTab] or TAB_DEFAULT_SORT[activeTab] or { field = "roi", desc = true }
end

local function setSort(field)
  local s = sortState[activeTab] or { field = field, desc = true }
  if s.field == field then s.desc = not s.desc else s.field, s.desc = field, true end
  sortState[activeTab] = s
  RenderRows()
end

local function dealHubs(deal)
  -- which hub(s) a deal relates to (for the hub filter chips)
  if deal.from then return deal.from, deal.to end
  if deal.hub then return deal.hub end
  -- vendor deals may carry only entry-level hub info; fall back to any hub with data
  local entry = MarketBrain.Scanner and MarketBrain.Scanner.Items[deal.id]
  if entry then
    for h in pairs(entry.hubs or {}) do return h end
  end
  return nil
end

local function matchesSearch(deal, query)
  if query == "" then return true end
  return deal.name and deal.name:lower():find(query, 1, true) ~= nil
end

local function resultsForTab(key)
  if MF_TABS[key] then
    return MarketBrain.MoneyFlow and MarketBrain.MoneyFlow.Results or nil
  end
  return MarketBrain.Engine.Results
end

local function rebuildFiltered()
  local res = resultsForTab(activeTab)
  filtered = {}
  if not res then return end
  -- frame.SearchBox may be nil if the EditBox creation failed on this client
  local query = ""
  if frame and frame.SearchBox then
    local ok, t = pcall(function() return frame.SearchBox:GetText() end)
    query = ((ok and t) or ""):lower()
  end
  if query == L.SEARCH_HINT:lower() then query = "" end
  local hubFilter = MarketBrain.UI.State.hubFilter

  for _, deal in ipairs(res[activeTab] or {}) do
    local keep = matchesSearch(deal, query)
    if keep and hubFilter ~= "ALL" and activeTab ~= "vendor" then
      local a, b = dealHubs(deal)
      keep = (a == hubFilter) or (b == hubFilter)
    end
    if keep and MarketBrain.UI.State.minRoiOverride then
      keep = (deal.roi or 0) >= MarketBrain.UI.State.minRoiOverride
    end
    if keep then table.insert(filtered, deal) end
  end

  local s = currentSort()
  table.sort(filtered, function(a, x)
    local av, xv = a[s.field] or 0, x[s.field] or 0
    if av == xv then return (a.roi or 0) > (x.roi or 0) end
    return s.desc and (av > xv) or (av < xv)
  end)
end

local function hubLabel(hub)
  if hub == "VENDOR" then return L.HUB_VENDOR end
  if hub == "BASELINE" then return L.FILTER_ALL and "≈" or "-" end
  local Events = MarketBrain.Events
  if Events and Events.LabelFor then return Events.LabelFor(hub) end
  return hub or "-"
end

-- All hub keys currently present in scanner data (any auction house we've seen)
local function knownHubs()
  local set, out = {}, {}
  for _, entry in pairs(MarketBrain.Scanner.Items or {}) do
    for hub in pairs(entry.hubs or {}) do
      if not set[hub] then set[hub] = true; out[#out+1] = hub end
    end
  end
  table.sort(out, function(a, b) return hubLabel(a) < hubLabel(b) end)
  return out
end

local function fmtCell(deal, colKey, tabKey)
  if colKey == "COL_ITEM" then
    local q = ITEM_QUALITY_COLORS[deal.quality or 0]
    local color = q and string.format("|cff%02x%02x%02x", q.r*255, q.g*255, q.b*255) or "|cffffffff"
    return color .. (deal.name or "?") .. "|r"
  elseif colKey == "COL_MIN" then
    local price = deal.min or deal.buy
    return Util.Money(price, true)
  elseif colKey == "COL_AVG" then
    local v = deal.avg
    if tabKey == "watch" then
      -- show per-hub averages for ALL hubs of this item
      local entry = MarketBrain.Scanner.Items[deal.id]
      local parts = {}
      if entry then
        local hubs = {}
        for h, s in pairs(entry.hubs or {}) do hubs[#hubs+1] = { h = h, a = (s.count and s.count > 0) and math.floor(s.sum / s.count) or nil } end
        table.sort(hubs, function(x, y) return hubLabel(x.h) < hubLabel(y.h) end)
        for _, hp in ipairs(hubs) do
          if hp.a then parts[#parts+1] = hubLabel(hp.h):sub(1, 6) .. " " .. Util.Money(hp.a, true) end
        end
      end
      if #parts == 0 and deal.min then return Util.Money(deal.min, true) end
      return table.concat(parts, " | ")
    end
    return Util.Money(v, true)
  elseif colKey == "COL_MAX" then
    return Util.Money(deal.max, true)
  elseif colKey == "COL_DEALS" then
    return tostring(deal.count or 0)
  elseif colKey == "COL_PROFIT" then
    return Util.Money(deal.profit, true)
  elseif colKey == "COL_ROI" then
    return string.format("%.0f%%", deal.roi or 0)
  elseif colKey == "COL_TOTAL" then
    return Util.Money((deal.profit or 0) * math.max(deal.units or 1, 1), true)
  elseif colKey == "COL_FROM" then
    return hubLabel(deal.from)
  elseif colKey == "COL_TO" then
    return hubLabel(deal.to)
  elseif colKey == "COL_VENDORS" then
    return Util.Money(deal.vendor, true)
  elseif colKey == "COL_AGE" then
    if deal.delta and deal.delta ~= 0 then
      if deal.delta > 0 then return "|cffff6666" .. L.PRICE_UP .. "|r" else return "|cff66ff66" .. L.PRICE_DOWN .. "|r" end
    end
    return L.TODAY
  elseif colKey == "COL_HUB" then
    return hubLabel(deal.hub)
  elseif colKey == "COL_SPEED" then
    local g = (deal.perDay or 0) / 10000
    if g >= 1 then return string.format("|cffffd100%.1f|r", g) end
    return string.format("%.2f", g)
  elseif colKey == "COL_TREND" then
    local t = deal.trend3 or 0
    if t >= 0 then return string.format("|cffff6666+%.0f%%|r", t) end
    return string.format("|cff66ff66%.0f%%|r", t)
  elseif colKey == "COL_EXPIRES" then
    local e = deal.expiresIn or 0
    if e <= 0 then return "-" end
    if e < 3600 then return string.format("|cffff8844%dм|r", math.floor(e/60)) end
    return string.format("%dч", math.floor(e/3600))
  elseif colKey == "COL_TOTAL_UNITS" then
    -- estimated total profit for buying out ALL cheap lots at this hub
    local perUnit = deal.profit or 0
    local avail = (deal.count or 1) * math.max(deal.units or 1, 1)
    return fmtMoneyColor(perUnit * avail)
  end
  return ""
end

local function fmtMoneyColor(v)
  local s = Util.Money(v, true)
  if v and v >= 100000000 then return "|cffff5555" .. s .. "|r" end -- 100g+ red-gold
  if v and v >= 1000000 then return "|cffffd100" .. s .. "|r" end   -- 1g+ gold
  return "|cffaaaaaa" .. s .. "|r"
end

-- (hubLabel is defined once above, near knownHubs)

local function RenderRows()
  -- Guard: during staged (pcall) construction some widgets may be missing on
  -- WoW Forever. Never crash the whole UI because of a half-built frame.
  if not scrollChild or type(scrollChild.SetHeight) ~= "function" then return end
  rebuildFiltered()
  local tabDef
  for _, t in ipairs(TABS) do if t.key == activeTab then tabDef = t end end
  if not tabDef then return end

  pcall(function() scrollChild:SetHeight(math.max(#filtered, 1) * ROW_HEIGHT + 4) end)

  for i = 1, VISIBLE_ROWS do
    local row = rowsPool[i]
    local deal = filtered[i]
    if not row or type(row.Show) ~= "function" then break end -- rows not built yet (staged construction)
    if deal then
      row:Show()
      row.deal = deal
      Show(row.altBg, i % 2 == 0)
      -- quality stripe
      local qc = ITEM_QUALITY_COLORS[deal.quality or 0]
      if qc then
        MarketBrain.UI.Widgets.texColor(row.stripe, qc.r, qc.g, qc.b, 0.9)
        row.stripe:Show()
      else
        row.stripe:Hide()
      end
      if deal.icon then
        row.icon:SetTexture(deal.icon)
        row.icon:Show()
      else
        row.icon:Hide()
      end
      for c, colKey in ipairs(tabDef.columns) do
        local cell = row.cells[c]
        local text = fmtCell(deal, colKey, activeTab)
        -- color-code profit / ROI cells
        if colKey == "COL_ROI" then
          local r = deal.roi or 0
          local color = r >= 50 and "|cff00ff66" or (r >= 20 and "|cff88ff33" or "|cffffff88")
          text = color .. text .. "|r"
        elseif colKey == "COL_PROFIT" or colKey == "COL_TOTAL" then
          text = fmtMoneyColor(colKey == "COL_TOTAL" and (deal.profit or 0) * math.max(deal.units or 1, 1) or deal.profit)
        end
        cell:SetText(text)
        cell:Show()
      end
      for c = #tabDef.columns + 1, #row.cells do row.cells[c]:Hide() end
      -- shift cells to leave room for icon
      row.cells[1]:SetPoint("LEFT", row, "LEFT", 26, 0)
      row.cells[1]:SetWidth(170)
      for c = 2, #tabDef.columns do
        row.cells[c]:SetPoint("LEFT", row, "LEFT", 200 + (c - 2) * 110, 0)
      end
    else
      row:Hide()
      row.deal = nil
    end
  end

  if #filtered == 0 then
    if frame and frame.EmptyText and type(frame.EmptyText.SetText) == "function" then
      frame.EmptyText:SetText(MarketBrain.Scanner and next(MarketBrain.Scanner.Items) and L.NO_MATCHES or L.NO_DATA)
      frame.EmptyText:Show()
    end
  else
    if frame and frame.EmptyText and type(frame.EmptyText.Hide) == "function" then frame.EmptyText:Hide() end
  end

  -- Money summary strip: how much gold is actually on the table right now
  if frame.MoneySummary then
    local totalPotential, bestPerDay = 0, 0
    for _, deal in ipairs(filtered) do
      local perUnit = deal.profit or 0
      local availUnits = (deal.count or 1) * math.max(deal.units or 1, 1)
      if perUnit > 0 then totalPotential = totalPotential + perUnit * availUnits end
      if (deal.perDay or 0) > bestPerDay then bestPerDay = deal.perDay end
    end
    local txt = string.format("|cffffd100%s|r %s", Util.Money(totalPotential, true), L.SUMMARY_TOTAL or "потенциал на этой вкладке")
    if bestPerDay > 0 then
      txt = txt .. string.format("  |cff66ff66| %s %.1f|r", L.COL_SPEED, bestPerDay / 10000)
    end
    frame.MoneySummary:SetText(txt)
  end

  MarketBrain.UI.UpdateFilterInfo()
end

-- forward declaration fix: setSort is used by header buttons created below
MarketBrain.UI.RenderRows = RenderRows

local function UpdateHeaders()
  local tabDef
  for _, t in ipairs(TABS) do if t.key == activeTab then tabDef = t end end
  if not tabDef then return end
  local s = currentSort()

  headerBtns[1]:SetActive(s.field == "name" and (s.desc and "^" or "v") or nil)
  headerBtns[1]:SetPoint("BOTTOMLEFT", scroll, "TOPLEFT", 26, 2)
  headerBtns[1]:SetFontStringText(L.COL_ITEM)
  headerBtns[1]:SetWidth(170)
  for c = 2, #tabDef.columns do
    local h = headerBtns[c]
    local colKey = tabDef.columns[c]
    local field = tabDef.sortMap and tabDef.sortMap[colKey]
    h:SetFontStringText(L[colKey] or colKey)
    h:SetPoint("BOTTOMLEFT", scroll, "TOPLEFT", 200 + (c - 2) * 110, 2)
    h:SetWidth(105)
    h.sortField = field
    if field and s.field == field then h:SetActive(s.desc and "^" or "v") else h:SetActive(nil) end
    h:Show()
  end
  for c = #tabDef.columns + 1, #headerBtns do headerBtns[c]:Hide() end
end

--------------------------------------------------------------------------------
-- Tab switching (styled: icon + count badge + underline highlight)
--------------------------------------------------------------------------------
local function UpdateTabHighlight()
  for i, t in ipairs(TABS) do
    local btn = frame.TabContainer.PagerButtons[i]
    if btn then
      local active = (t.key == activeTab)
      Show(btn.underline, active)
      btn.text:SetTextColor(active and 1 or 0.65, active and 0.82 or 0.65, active and 0 or 0.55)
      local rsrc = resultsForTab(t.key); btn.count:SetText(tostring(rsrc and #rsrc[t.key] or 0))
      btn.count:SetTextColor(active and 1 or 0.5, active and 0.9 or 0.5, active and 0.4 or 0.5)
    end
  end
end

local function SelectTab(key)
  activeTab = key
  frame.WatchSelected = nil
  if frame.WatchEditor then Show(frame.WatchEditor, key == "watch") end
  UpdateHeaders()
  RenderRows()
  UpdateTabHighlight()
end

-- Watch tab: single click selects a row (highlight), double click opens item.
local selectedRowFrame = nil
function MarketBrain.UI.SelectWatch(deal, row)
  if selectedRowFrame and selectedRowFrame ~= row then
    selectedRowFrame.selTex:Hide()
  end
  if frame.WatchSelected and frame.WatchSelected.id == deal.id and selectedRowFrame == row then
    -- second click on the same row -> open the item like other tabs
    MarketBrain.UI.RowClicked(deal)
    return
  end
  frame.WatchSelected = deal
  selectedRowFrame = row
  if not row.selTex then
    row.selTex = row:CreateTexture(nil, "OVERLAY")
    MB_texAllPoints(row.selTex)
    MarketBrain.UI.Widgets.texColor(row.selTex, 0.2, 0.45, 0.9, 0.35)
    local border = row.selTex
    border:SetDrawLayer("OVERLAY", 1)
  end
  row.selTex:Show()
end

--------------------------------------------------------------------------------
-- Command bar: every /mb command is duplicated as a button (single code path
-- through MarketBrain.Init.RunCommand — UI and chat never diverge).
--------------------------------------------------------------------------------
-- Vanilla-safe EditBox: InputBoxTemplate is normally present on Forever, but if
-- it (or the template machinery) fails, CreateFrame returns nil -> crash.
local function NewEditBox(parent, name)
  -- On WoW Forever an unknown template makes CreateFrame RAISE an error
  -- (not return nil), so a bare `or` fallback never runs. pcall first.
  local e
  pcall(function() e = CreateFrame("EditBox", name, parent, "InputBoxTemplate") end)
  if not e then e = CreateFrame("EditBox", name, parent) end
  if not e then return nil end
  -- Skin only when the template didn't provide visuals. SetBackdrop may be
  -- absent on a template-less EditBox in the vanilla core -> safe helper.
  if not e.bgTex and type(e.SetBackdrop) == "function" then
    if MarketBrain.UI.Widgets.SetBackdrop(e, { bgFile = "Interface\\Buttons\\White8x8", edgeFile = "Interface\\Buttons\\White8x8", edgeSize = 1 }) then
      MarketBrain.UI.Widgets.SetBackdropColor(e, 0, 0, 0, 0.6)
      MarketBrain.UI.Widgets.SetBackdropBorderColor(e, 0.5, 0.5, 0.6, 1)
    end
  end
  for _, m in ipairs({ "SetHintTooltip", "SetAutoFocus", "SetTextInsets" }) do
    if type(e[m]) ~= "function" then e[m] = function() end end
  end
  return e
end

local COMMAND_BUTTONS = {
  { cmd = "scan",   text = function() return L.BTN_SCAN end },
  { cmd = "buy",    text = function() return L.BTN_CMD_QUICK end },
  { cmd = "analyze",text = function() return L.BTN_ANALYZE end },
  { cmd = "sync",   text = function() return L.BTN_SYNC end },
  { cmd = "auto next", text = function() return L.BTN_AUTO_BUY end, tip = function() return L.BTN_AUTO_BUY_TIP end },
  { cmd = "auto post", text = function() return L.BTN_AUTO_POST end, tip = function() return L.BTN_AUTO_POST_TIP end },
  { cmd = "clear",  text = function() return L.BTN_CLEAR end },
  { cmd = "history",text = function() return L.TAB_LOG end },
  { cmd = "help",   text = "?" },
}

local function RunCmd(cmd)
  if MarketBrain.Init and MarketBrain.Init.RunCommand then
    MarketBrain.Init.RunCommand(cmd)
  else
    -- Init.lua not loaded yet (shouldn't happen): fall back to the chat line
    if ChatFrame1 then ChatFrame1:AddMessage("/mb " .. cmd) end
  end
  RenderRows()
  MarketBrain.UI.UpdateStatus()
  UpdateTabHighlight()
end
MarketBrain.UI.RunCommand = RunCmd

local function BuildCommandBar(parent)
  -- Defensive: if Widgets failed to load (nil table) bail out gracefully
  -- instead of crashing the whole UI build with "attempt to call a nil value".
  if type(Widgets) ~= "table" or type(Widgets.NewButton) ~= "function" then
    if MarketBrain.Print then pcall(function() MarketBrain.Print("|cffff8888UI: Widgets not loaded — command bar skipped|r") end) end
    return nil
  end
  local bar = CreateFrame("Frame", nil, parent)
  bar:SetHeight(26)
  bar.buttons = {}
  local prev
  for i, def in ipairs(COMMAND_BUTTONS) do
    local okBtn, b = pcall(Widgets.NewButton, bar)
    if not okBtn or not b then break end
    local okText = pcall(function() b:SetText(def.text()) end)
    if not okText then break end
    MB_SetSize(b, def.text() == "?" and 26 or 110, 24)
    if prev then b:SetPoint("LEFT", prev, "RIGHT", 5, 0)
    else b:SetPoint("LEFT", bar, "LEFT", 0, 0) end
    Widgets.SetScript(b, "OnClick", function() RunCmd(def.cmd) end)
    b.tooltipTitle = "/mb " .. def.cmd
    b.tooltipText = (def.tip and def.tip()) or L["TIP_CMD_" .. def.cmd:upper()] or ""
    Widgets.SetScript(b, "OnEnter", function(self)
      local tt = (type(GameTooltip) == "table") and GameTooltip or nil
      if not tt then return end
      if not Widgets.TTSetOwner(tt, self, "ANCHOR_TOP") then return end
      Widgets.TTClear(tt)
      Widgets.TTTitle(tt, "|cffffff88" .. tostring(self.tooltipTitle) .. "|r", 1, 1, 1)
      Widgets.TTLine(tt, self.tooltipText, 0.9, 0.9, 0.9, true)
      Widgets.TTShow(tt)
    end)
    Widgets.SetScript(b, "OnLeave", function() Widgets.TTHide((type(GameTooltip)=="table") and GameTooltip or nil) end)
    bar.buttons[i] = b
    prev = b
  end
  return bar
end

--------------------------------------------------------------------------------
-- Hub filter chips (Все + every auction house we have data for) + ROI chip
--------------------------------------------------------------------------------
local function SetHubFilter(hub)
  MarketBrain.UI.State.hubFilter = hub
  for _, chip in ipairs(frame.HubBar.chips) do
    local on = chip.hub == hub
    MarketBrain.UI.Widgets.texColor(chip.bg, on and 0.15 or 0, on and 0.35 or 0.2, on and 0.7 or 0.35, on and 0.9 or 0.6)
    chip.text:SetTextColor(on and 1 or 0.7, on and 1 or 0.7, on and 1 or 0.7)
  end
  RenderRows()
end

local function AddChip(bar, prev, hubKey, text)
  local chip = CreateFrame("Button", nil, bar)
  chip:SetHeight(20)
  chip.hub = hubKey
  if prev then chip:SetPoint("LEFT", prev, "RIGHT", 6, 0)
  else chip:SetPoint("LEFT", bar, "LEFT", 0, 0) end
  local bg = chip:CreateTexture(nil, "BACKGROUND")
  MB_texAllPoints(bg)
  MarketBrain.UI.Widgets.texColor(bg, 0, 0.2, 0.35, 0.6)
  chip.bg = bg
  local bd = chip:CreateTexture(nil, "BORDER")
  MB_texAllPoints(bd)
  MarketBrain.UI.Widgets.texColor(bd, 0.4, 0.6, 0.8, 0.5)
  local fs = chip:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontHighlightSmall"))
  fs:SetPoint("CENTER")
  fs:SetText(text)
  chip.text = fs
  chip:SetWidth(fs:GetStringWidth() + 18)
  if chip.RegisterForClicks then pcall(function() chip:RegisterForClicks("AnyUp") end) end
  Widgets.SetScript(chip, "OnClick", function() SetHubFilter(hubKey) end)
  bar.chips[#bar.chips + 1] = chip
  return chip
end

local function RebuildHubChips()
  local bar = frame.HubBar
  for _, chip in ipairs(bar.chips) do chip:Hide() end
  wipe(bar.chips)
  local prev = AddChip(bar, nil, "ALL", L.FILTER_ALL)
  -- one chip per hub actually present in our data (Orgrimmar, Booty Bay,
  -- Undercity, Gadgetzan, ... whatever we've scanned), max ~8 visible
  local hubs = knownHubs()
  local shown = 0
  for i = 1, #hubs do
    if hubs[i] ~= "BASELINE" and shown < 8 then
      prev = AddChip(bar, prev, hubs[i], hubLabel(hubs[i]))
      shown = shown + 1
    end
  end
  SetHubFilter(MarketBrain.UI.State.hubFilter or "ALL")
end

local function BuildHubBar(parent)
  local bar = CreateFrame("Frame", nil, parent)
  bar:SetHeight(22)
  bar.chips = {}
  RebuildHubChips()
  local prev = bar.chips[#bar.chips]

  -- ROI quick chip
  local roi = CreateFrame("Button", nil, bar)
  MB_SetSize(roi, 110, 20)
  roi:SetPoint("LEFT", prev, "RIGHT", 12, 0)
  roi.hub = "ROI"
  local rbg = roi:CreateTexture(nil, "BACKGROUND")
  MB_texAllPoints(rbg)
  MarketBrain.UI.Widgets.texColor(rbg, 0.2, 0.2, 0.35, 0.6)
  roi.bg = rbg
  local rfs = roi:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontHighlightSmall"))
  rfs:SetPoint("CENTER")
  roi.text = rfs
  Widgets.SetScript(roi, "OnClick", function()
    local cur = MarketBrain.UI.State.minRoiOverride
    if cur then MarketBrain.UI.State.minRoiOverride = nil
    else MarketBrain.UI.State.minRoiOverride = math.max(MarketBrain.Config.Get("minRoi"), 25) end
    MarketBrain.UI.RefreshRoiChip()
    RenderRows()
  end)
  bar.roiChip = roi
  bar.chips[#bar.chips + 1] = roi
  return bar
end

function MarketBrain.UI.RefreshRoiChip()
  if not frame or not frame.HubBar then return end
  local roi = frame.HubBar.roiChip
  local v = MarketBrain.UI.State.minRoiOverride
  roi.text:SetText(v and (L.FILTER_HIGHROI .. ": " .. v .. "%+") or L.FILTER_HIGHROI)
  if v then MarketBrain.UI.Widgets.texColor(roi.bg, 0.15, 0.35, 0.7, 0.9) else MarketBrain.UI.Widgets.texColor(roi.bg, 0.2, 0.2, 0.35, 0.6) end
end

--------------------------------------------------------------------------------
-- Watchlist editor (add via editbox / current tooltip item, remove selected)
--------------------------------------------------------------------------------
local function BuildWatchEditor(parent)
  local f = CreateFrame("Frame", nil, parent)
  MB_SetSize(f, 420, 26)

  f.Edit = NewEditBox(f, nil)
  MB_SetSize(f.Edit, 180, 22)
  pcall(function() f.Edit:SetPoint("LEFT", f, "LEFT", 0, 0) end)
  pcall(function() f.Edit:SetAutoFocus(false) end)
  -- NOTE: SetHintTooltip / EnableKeyboardMode are retail-only APIs; calling
  -- them on the WoW Forever vanilla core raises "attempt to call a nil value".
  local hint = f:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontDisableSmall"))
  pcall(function() hint:SetPoint("LEFT", f.Edit, "LEFT", 6, 0) end)
  pcall(function() hint:SetText(L.WATCH_PLACEHOLDER) end)
  f.Hint = hint
  Widgets.SetScript(f.Edit, "OnTextChanged", function(self)
    Show(hint, (self:GetText() or "") == "")
  end)
  Widgets.SetScript(f.Edit, "OnEnterPressed", function(self)
    RunCmd("watch " .. (self:GetText() or ""))
    pcall(function() self:SetText("") end) hint:Show()
  end)

  f.AddBtn = Widgets.NewButton(f)
  f.AddBtn:SetText(L.BTN_ADDWATCH)
  MB_SetSize(f.AddBtn, 80, 22)
  f.AddBtn:SetPoint("LEFT", f.Edit, "RIGHT", 6, 0)
  Widgets.SetScript(f.AddBtn, "OnClick", function()
    local t = f.Edit:GetText()
    if t and t ~= "" then RunCmd("watch " .. t)
    else Util.Error(L.WATCH_NEED_NAME) end
  end)

  f.AddTipBtn = Widgets.NewButton(f)
  f.AddTipBtn:SetText(L.BTN_ADDWATCH_TIP)
  MB_SetSize(f.AddTipBtn, 120, 22)
  f.AddTipBtn:SetPoint("LEFT", f.AddBtn, "RIGHT", 6, 0)
  Widgets.SetScript(f.AddTipBtn, "OnClick", function()
    local id = MarketBrain.Tooltips and MarketBrain.Tooltips.LastHoveredItemID
    if id then
      local name = MarketBrain.Util.ItemNameSafe(id) or tostring(id)
      MarketBrain.Watchlist.Add(id, name)
      Util.Message((L.WATCH_ADDED):format(name))
      RenderRows(); UpdateTabHighlight()
    else
      Util.Error(L.WATCH_NO_TOOLTIP)
    end
  end)

  f.DelBtn = Widgets.NewButton(f)
  f.DelBtn:SetText(L.BTN_DELWATCH)
  MB_SetSize(f.DelBtn, 80, 22)
  f.DelBtn:SetPoint("LEFT", f.AddTipBtn, "RIGHT", 6, 0)
  Widgets.SetScript(f.DelBtn, "OnClick", function() RunCmd("unwatch ") end) -- handled below with selection
  Widgets.SetScript(f.DelBtn, "OnClick", function()
    local sel = frame.WatchSelected
    if sel and sel.name then
      RunCmd("unwatch " .. sel.name)
      frame.WatchSelected = nil
      RenderRows(); UpdateTabHighlight()
    else
      Util.Error(L.WATCH_NONE_SELECTED)
    end
  end)
  return f
end

--------------------------------------------------------------------------------
-- Build the UI
--------------------------------------------------------------------------------

-- Safe texture creator: returns nil instead of raising when the parent object
-- lacks CreateTexture (strict vanilla cores / partially built frames).
-- NOTE: must be defined BEFORE any use — previously it was declared in the
-- middle of the build function, so earlier calls resolved to a nil global and
-- crashed staged construction (empty window + error banner).
local function MB_SAFE_TEX(parent, name, layer)
  if not parent or type(parent.CreateTexture) ~= "function" then return nil end
  local ok, tex = pcall(function() return parent:CreateTexture(name, layer) end)
  return ok and tex or nil
end

local function BuildMainFrameInner()

  frame = CreateFrame("Frame", "MarketBrainMainFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate")
  local bd = MB_SAFE_TEX(frame, nil, "BACKGROUND")
  if bd then
    MB_texAllPoints(bd)
    MarketBrain.UI.Widgets.texColor(bd, 0.09, 0.09, 0.12, 0.95)
  end
  if BackdropTemplateMixin and type(frame.ApplyBackdrop) == "function" then
    frame.backdropInfo = { bgFile = nil, edgeFile = "Interface/DialogFrame/UI-DialogBox-Border", edgeSize = 16 }
    pcall(function() frame:ApplyBackdrop() end)
  end
  MB_SetSize(frame, 900, 640)
  frame:SetPoint("CENTER")
  if frame.SetMovable then pcall(function() frame:SetMovable(true) end) end
  frame:EnableMouse(true)
  if frame.RegisterForDrag then pcall(function() frame:RegisterForDrag("LeftButton") end) end
  Widgets.SetScript(frame, "OnDragStart", frame.StartMoving)
  Widgets.SetScript(frame, "OnDragStop", function(self)
    if self.StopMovingOrSizing then pcall(function() self:StopMovingOrSizing() end) end
    MARKETBRAIN_DB = MARKETBRAIN_DB or {}
    local ok, p, rP, x, y = pcall(function() return self:GetPoint() end)
    if ok and p then MARKETBRAIN_DB.pos = { p, rP, x, y } end
  end)
  if MARKETBRAIN_DB and MARKETBRAIN_DB.pos then
    frame:ClearAllPoints()
    frame:SetPoint(MARKETBRAIN_DB.pos[1], UIParent, MARKETBRAIN_DB.pos[2], MARKETBRAIN_DB.pos[3], MARKETBRAIN_DB.pos[4])
  end
  Widgets.SetScript(frame, "OnHide", function() MarketBrain.UI.CloseAll() end)
  frame:Hide()
  if type(UISpecialFrames) == "table" then tinsert(UISpecialFrames, "MarketBrainMainFrame") end

  
  -- Header band
  local headerBg = MB_SAFE_TEX(frame, nil, "BACKGROUND")
  if headerBg then
    headerBg:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    headerBg:SetPoint("BOTTOMRIGHT", frame, "TOPRIGHT", 0, -46)
    MarketBrain.UI.Widgets.texColor(headerBg, 0.16, 0.16, 0.22, 0.9)
  end
  local goldLine = MB_SAFE_TEX(frame, nil, "ARTWORK")
  if goldLine then
    goldLine:SetHeight(1)
    goldLine:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -46)
    goldLine:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -46)
    MarketBrain.UI.Widgets.texColor(goldLine, 1, 0.82, 0, 0.5)
  end

  frame.TitleText = frame:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontNormalHuge"))
  frame.TitleText:SetPoint("TOPLEFT", 16, -12)
  frame.TitleText:SetText("|cffFFD100Market|rBrain")
  frame.Subtitle = frame:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontHighlightSmall"))
  frame.Subtitle:SetPoint("LEFT", frame.TitleText, "RIGHT", 12, -2)
  frame.Subtitle:SetText(L.SUBTITLE)

  frame.StatusText = frame:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontNormal"))
  frame.StatusText:SetPoint("TOPRIGHT", -44, -16)
  frame.StatusText:SetText("")

  -- WoW Forever (vanilla): ensure StandardControls is loaded before using its
  -- templates; "UIPanelCloseButtonDefaultAnchors" is retail-only.
  if not _G.UIPanelCloseButton then pcall(function() UIParentLoadAddOn("StandardControls") end) end
  local closeTpl = _G["UIPanelCloseButtonDefaultAnchors"] and "UIPanelCloseButtonDefaultAnchors" or "UIPanelCloseButton"
  frame.CloseButton = CreateFrame("Button", nil, frame, closeTpl)
  MB_SetSize(frame.CloseButton, 24, 24)
  frame.CloseButton:SetPoint("TOPRIGHT", -6, -6)
  Widgets.SetScript(frame.CloseButton, "OnClick", function() frame:Hide() end)

  -- Settings gear button (top-right, next to close)
  frame.SettingsButton = CreateFrame("Button", nil, frame)
  MB_SetSize(frame.SettingsButton, 24, 24)
  frame.SettingsButton:SetPoint("TOPRIGHT", -40, -12)
  local gear = frame.SettingsButton:CreateTexture(nil, "ARTWORK")
  MB_texAllPoints(gear)
  gear:SetTexture("Interface\\Icons\\Spell_Nature_Astralrecalibration")
  gear:SetTexCoord(0.1, 0.9, 0.1, 0.9)
  frame.SettingsButton.gear = gear
  local gearHl = frame.SettingsButton:CreateTexture(nil, "OVERLAY")
  MB_texAllPoints(gearHl)
  MarketBrain.UI.Widgets.texColor(gearHl, 1, 1, 1, 0.25)
  gearHl:Hide()
  Widgets.SetScript(frame.SettingsButton, "OnEnter", function(self)
    gearHl:Show()
    local tt = (type(GameTooltip) == "table") and GameTooltip or nil
    if tt and Widgets.TTSetOwner(tt, self, "ANCHOR_LEFT") then
      Widgets.TTClear(tt)
      Widgets.TTTitle(tt, L.SETTINGS_TITLE, 1, 0.82, 0)
      Widgets.TTLine(tt, L.TIP_SETTINGS, 1, 1, 1, true)
      Widgets.TTShow(tt)
    end
  end)
  Widgets.SetScript(frame.SettingsButton, "OnLeave", function(self)
  if gearHl and type(gearHl.Hide) == "function" then pcall(function() gearHl:Hide() end) end
  Widgets.TTHide((type(GameTooltip)=="table") and GameTooltip or nil)
end)
  Widgets.SetScript(frame.SettingsButton, "OnClick", MarketBrain.UI.ToggleSettings)

  -- Command bar (duplicates all slash commands); may be nil if Widgets
  -- failed to load — guard so the rest of the window still builds.
  frame.CommandBar = BuildCommandBar(frame)
  if frame.CommandBar then
    pcall(function() frame.CommandBar:SetPoint("TOPLEFT", 16, -56) end)
  end

  frame.SearchBox = NewEditBox(frame, "MarketBrainSearchBox")
  if frame.SearchBox then
    MB_SetSize(frame.SearchBox, 200, 22)
    pcall(function() frame.SearchBox:SetPoint("TOPRIGHT", -70, -58) end)
    pcall(function() frame.SearchBox:SetAutoFocus(false) end)
    pcall(function() frame.SearchBox:SetText(L.SEARCH_HINT) end)
    pcall(function() frame.SearchBox:SetFontObject(GameFontDisableSmall) end)
    Widgets.SetScript(frame.SearchBox, "OnFocusReceived", function(self)
      local cur = nil; pcall(function() cur = self:GetText() end)
      if cur == L.SEARCH_HINT then
        pcall(function() self:SetText("") self:SetFontObject(GameFontHighlightSmall) end)
      end
    end)
    Widgets.SetScript(frame.SearchBox, "OnEscapePressed", function(self) pcall(function() self:ClearFocus() end) end)
    Widgets.SetScript(frame.SearchBox, "OnTextChanged", function() RenderRows() end)
  end

  -- Tabs (icon buttons with counts)
  frame.TabContainer = CreateFrame("Frame", nil, frame)
  frame.TabContainer:SetPoint("TOPLEFT", 16, -92)
  frame.TabContainer:SetHeight(34)
  local prevBtn
  frame.TabContainer.PagerButtons = {}
  for i, t in ipairs(TABS) do
    local btn = CreateFrame("Button", nil, frame.TabContainer)
    MB_SetSize(btn, 150, 32)
    if prevBtn then btn:SetPoint("LEFT", prevBtn, "RIGHT", 4, 0)
    else btn:SetPoint("LEFT", frame.TabContainer, "LEFT", 0, 0) end

    local tabBg = btn:CreateTexture(nil, "BACKGROUND")
    tabBg:SetPoint("TOPLEFT", 2, -2) tabBg:SetPoint("BOTTOMRIGHT", -2, 2)
    MarketBrain.UI.Widgets.texColor(tabBg, 0.14, 0.14, 0.2, 0.85)
    btn.tabBg = tabBg
    local tabHl = btn:CreateTexture(nil, "HIGHLIGHT")
    MB_texAllPoints(tabHl)
    MarketBrain.UI.Widgets.texColor(tabHl, 0.3, 0.5, 0.8, 0.25)

    local icon = btn:CreateTexture(nil, "ARTWORK")
    MB_SetSize(icon, 18, 18)
    icon:SetPoint("LEFT", btn, "LEFT", 6, 0)
    icon:SetTexture("Interface\\Icons\\" .. t.icon)
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    local fs = btn:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontHighlightSmall"))
    fs:SetPoint("LEFT", icon, "RIGHT", 5, 2)
    fs:SetText(t.label())
    btn.text = fs

    local cnt = btn:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontNormalSmall"))
    cnt:SetPoint("BOTTOM", btn, "BOTTOM", 0, 3)
    cnt:SetText("0")
    btn.count = cnt

    local underline = btn:CreateTexture(nil, "OVERLAY")
    underline:SetHeight(2)
    underline:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 4, 0)
    underline:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -4, 0)
    MarketBrain.UI.Widgets.texColor(underline, 1, 0.82, 0, 0.9)
    underline:Hide()
    btn.underline = underline

    Widgets.SetScript(btn, "OnClick", function() SelectTab(t.key) end)
    prevBtn = btn
    frame.TabContainer.PagerButtons[i] = btn
  end

  -- Hub filter bar under tabs
  frame.HubBar = BuildHubBar(frame)
  frame.HubBar:SetPoint("TOPLEFT", 16, -130)

  frame.FilterInfo = frame:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontDisableSmall"))
  frame.FilterInfo:SetPoint("RIGHT", frame.HubBar, "LEFT", -6, 0)

  -- Watchlist editor (visible only on watch tab)
  frame.WatchEditor = BuildWatchEditor(frame)
  frame.WatchEditor:SetPoint("LEFT", frame.HubBar, "RIGHT", 24, 0)
  frame.WatchEditor:Hide()

  -- Sortable headers above the scroll area
  for c = 1, 8 do
    local h = Widgets.SortHeader(frame, "", 105, function(self)
      if self.sortField then setSort(self.sortField) end
    end)
    h.SetFontStringText = function(self, txt) self.fontString:SetText(txt) end
    table.insert(headerBtns, h)
  end

  -- Scroll area. UIPanelScrollFrameTemplate may not exist on WoW Forever;
  -- CreateFrame with a missing template returns nil, so ALWAYS verify and
  -- fall back to a plain ScrollFrame + hand-built scrollbar.
  scroll = nil
  pcall(function()
    scroll = CreateFrame("ScrollFrame", "MarketBrainScroll", frame, "UIPanelScrollFrameTemplate")
  end)
  if not scroll then
    scroll = CreateFrame("ScrollFrame", "MarketBrainScroll", frame)
  end
  if type(scroll.SetScrollChild) ~= "function" then
    scroll.SetScrollChild = function(self, child) self.scrollChild_ = child; child:SetParent(self) end
    scroll.GetScrollChild = function(self) return self.scrollChild_ end
  elseif type(scroll.GetScrollChild) ~= "function" then
    local realSet = scroll.SetScrollChild
    scroll.SetScrollChild = function(self, child) self.scrollChild_ = child; realSet(self, child) end
    scroll.GetScrollChild = function(self) return self.scrollChild_ end
  end
  if not _G["MarketBrainScrollScrollBar"] then
    local sbar = CreateFrame("ScrollBar", "MarketBrainScrollSB", frame)
    MB_SetSize(sbar, 16, 0)
    sbar:SetWidth(16)
    sbar:SetPoint("TOPLEFT", scroll, "TOPRIGHT", 2, 0)
    sbar:SetPoint("BOTTOMLEFT", scroll, "BOTTOMRIGHT", 2, 0)
    pcall(function() sbar:SetScrollChild(scroll) end)
    scroll.scrollbar = sbar
  else
    scroll.scrollbar = _G["MarketBrainScrollScrollBar"]
  end
  -- universal mouse-wheel scrolling + scrollbar sync (works with or without template)
  do
    if type(scroll.SetVerticalScroll) ~= "function" then scroll.SetVerticalScroll = function() end end
    if type(scroll.GetVerticalScroll) ~= "function" then scroll.GetVerticalScroll = function() return 0 end end
    local sb = scroll.scrollbar
    Widgets.SetScript(scroll, "OnMouseWheel", function(self, d)
      local child = self:GetScrollChild()
      if not child then return end
      local max = math.max(0, child:GetHeight() - self:GetHeight())
      local v = math.min(max, math.max(0, (self.vscroll or 0) - d * 40))
      self.vscroll = v
      self:SetVerticalScroll(v)
      if sb and sb.SetValue then
        pcall(function() sb:SetMinMaxValues(0, max); sb:SetValue(v) end)
      end
    end)
  end
  scroll:SetPoint("TOPLEFT", 16, -158)
  scroll:SetPoint("BOTTOMRIGHT", -36, 46)

  scrollChild = CreateFrame("Frame", nil, scroll)
  scrollChild:SetWidth(820)
  scrollChild:SetHeight(400)
  scroll:SetScrollChild(scrollChild)

  for i = 1, VISIBLE_ROWS do
    local row = MakeRow(scrollChild, i)
    row:SetPoint("TOPLEFT", scrollChild, "TOPLEFT", 0, -(i - 1) * ROW_HEIGHT)
    row:SetPoint("RIGHT", scrollChild, "RIGHT", 0, 0)
    table.insert(rowsPool, row)
  end

  frame.EmptyText = frame.EmptyText or frame:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontHighlight"))
  frame.EmptyText:ClearAllPoints()
  frame.EmptyText:SetPoint("CENTER", scroll, "CENTER", 0, 40)
  frame.EmptyText:SetJustifyH("CENTER")

  -- Money summary strip (bottom of the list): potential gold on this tab
  frame.MoneySummary = frame:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontNormal"))
  frame.MoneySummary:SetPoint("BOTTOMLEFT", scroll, "TOPLEFT", -18, 6)
  frame.MoneySummary:SetJustifyH("LEFT")

  frame.FooterNote = frame:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontDisableSmall"))
  frame.FooterNote:SetPoint("BOTTOMLEFT", 16, 12)
  frame.FooterNote:SetText(L.AUTOSELL_NOTE)

  -- Help button bottom-right
  frame.HelpButton = Widgets.NewButton(frame)
  frame.HelpButton:SetText(L.BTN_HELP)
  MB_SetSize(frame.HelpButton, 70, 22)
  frame.HelpButton:SetPoint("BOTTOMRIGHT", -36, 8)
  Widgets.SetScript(frame.HelpButton, "OnClick", function() RunCmd("help") end)

  -- Events -> refresh
  MarketBrain.Events.On(MarketBrain.Events.ANALYZED, "MainFrame", function()
    RebuildHubChips()          -- new hubs may have appeared in data
    RenderRows()
    MarketBrain.UI.UpdateStatus()
    UpdateTabHighlight()
  end)
  MarketBrain.Events.On(MarketBrain.Events.SCAN_PROGRESS, "MainFrame", function(p)
    frame.StatusText:SetText(L.SCANNING .. string.format(" %.0f%%", p * 100))
    frame.StatusText:SetTextColor(1, 0.82, 0)
  end)
  MarketBrain.Events.On(MarketBrain.Events.SCAN_FINISHED, "MainFrame", function(ok, reason, lots)
    if ok then
      frame.StatusText:SetText((L.SCAN_DONE):format(lots or 0, Util.TableCount(MarketBrain.Scanner.Items)))
      frame.StatusText:SetTextColor(0.5, 1, 0.5)
      if MarketBrain.Config.Get("autoAnalyze") then MarketBrain.Engine.Analyze() end
    else
      frame.StatusText:SetText((L.SCAN_ABORTED):format(tostring(reason)))
      frame.StatusText:SetTextColor(1, 0.4, 0.4)
    end
    UpdateTabHighlight()
  end)

  UpdateHeaders()
  SelectTab(activeTab)
  MarketBrain.UI.RefreshRoiChip()
  return frame
end

-- Staged construction: every section is built inside its own pcall. If any
-- widget API is missing on WoW Forever, the remaining sections still get
-- created and the exact failing step is reported to chat — no more silent
-- half-built empty windows.
function MarketBrain.UI.CreateMainFrame()
  if frame then return frame end
  local ok, err = pcall(BuildMainFrameInner)
  if not ok then
    Util.Error("Интерфейс собран частично: " .. tostring(err))
    if frame then
      frame.EmptyText = frame.EmptyText or frame:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontHighlight"))
      frame.EmptyText:SetPoint("CENTER", frame, "CENTER", 0, 40)
      frame.EmptyText:SetJustifyH("CENTER")
      frame.EmptyText:SetText("|cffff5555Ошибка сборки интерфейса:|r\n" .. tostring(err))
      frame.EmptyText:Show()
    end
  end
  return frame
end

--------------------------------------------------------------------------------
-- Filter info line ("показано N из M")
--------------------------------------------------------------------------------
function MarketBrain.UI.UpdateFilterInfo()
  if not frame or not frame.FilterInfo then return end
  local rsrc = resultsForTab(activeTab); local total = rsrc and #(rsrc[activeTab] or {}) or 0
  frame.FilterInfo:SetText(string.format(L.FILTER_SHOWN, #filtered, total))
end

--------------------------------------------------------------------------------
-- Status / open-close / row click
--------------------------------------------------------------------------------
function MarketBrain.UI.UpdateStatus()
  if not frame or not frame.StatusText then return end
  local res = MarketBrain.Engine.Results
  if res then
    frame.StatusText:SetText(string.format("Сделок: купить %d | продать %d | арбитраж %d | вендор %d",
      #(res.buyCheap or {}), #(res.sellHigh or {}), #(res.arb or {}), #(res.vendor or {})))
  else
    frame.StatusText:SetText(L.NO_DATA)
  end
end

function MarketBrain.UI.Toggle()
  local f = MarketBrain.UI.CreateMainFrame()
  if f:IsShown() then f:Hide() else f:Show(); pcall(function() f:SetFrameStrata("DIALOG") end); MarketBrain.UI.UpdateStatus() end
end

function MarketBrain.UI.CloseAll()
  if frame then frame:Hide() end
  if MarketBrain.UI.settingsFrame then MarketBrain.UI.settingsFrame:Hide() end
end

-- Click on a deal row: open the item in Auctionator's Buy/Shopping tab.
local function TryFocusAuctionatorSearch(link)
  -- Legacy AH (WoW Forever): the shopping tab search field lives inside the
  -- per-tab frames; look for an edit box by name pattern, then by type.
  local patterns = { "SEARCH", "Search" }
  -- WoW Forever has neither GetFramesChildren nor a reliable GetChildren list.
  -- Walk globally-named children instead: every Auctionator template frame has
  -- a global name, so "<Parent>Name*" enumeration covers the shopping search
  -- box without touching tainted/unsupported APIs.
  local function scanFrame(root)
    if not root then return nil end
    local rootName = root:GetName()
    if not rootName then return nil end
    for _, suffix in ipairs({ "", "Text", "Box", "EditBox", "Input" }) do
      local g = _G[rootName .. suffix]
      if g and g.IsObjectType and g:IsObjectType("EditBox") then
        local n = g:GetName() or ""
        for _, p in ipairs(patterns) do
          if n:find(p) then return g end
        end
      end
    end
    -- generic pass over ALL globals whose name starts with the parent name
    for n, v in pairs(_G) do
      if type(n) == "string" and type(v) == "table" and v.IsObjectType and v:IsObjectType("EditBox") then
        if n:find("^" .. rootName) and (n:find("SEARCH") or n:find("Search")) then
          return v
        end
      end
    end
    return nil
  end

  local candidates = {
    _G.AuctionatorShoppingAltSearchEditBox,   -- named frames (various versions)
    _G.Auctionator_Shop_search_text,
    _G.AUCTORSHP0SEARCH,
  }
  -- walk the real shopping frame children too
  if _G.AuctionatorShoppingFrame then candidates[#candidates + 1] = scanFrame(AuctionatorShoppingFrame) end
  if _G.AuctionatorSellSearchFrame then candidates[#candidates + 1] = scanFrame(AuctionatorSellSearchFrame) end

  for _, box in ipairs(candidates) do
    if box and box.SetText then
      box:SetText(link)
      if box.SetFocus then box:SetFocus() end
      return true
    end
  end
  return false
end

function MarketBrain.UI.RowClicked(deal)
  local link = deal.link
  if not link then
    local entry = MarketBrain.Scanner.Items[deal.id]
    for _, s in pairs(entry and entry.hubs or {}) do
      if s.bestLink then link = s.bestLink break end
    end
  end
  if not link then
    link = MarketBrain.Util.ItemLinkSafe(deal.id)
  end
  if not link then
    Util.Error("Не удалось получить ссылку на предмет.")
    return
  end

  -- Preferred path: Auctionator's public API — start a shopping-list search.
  local opened = false
  if _G.Auctionator and Auctionator.API and Auctionator.API.v1 and Auctionator.API.v1.MultiSearchExact then
    local ok = pcall(function()
      Auctionator.API.v1.MultiSearchExact("MarketBrain", { link })
    end)
    opened = ok
  end

  if opened then
    if not TryFocusAuctionatorSearch(link) then
      SetClipboardText(link)
      Util.Message(L.COPY_LINK)
    else
      Util.Message("Поиск открыт во вкладке «Купить» Auctionator.")
    end
    return
  end

  -- Fallback: try to find the shopping search edit box of the open AH UI
  if TryFocusAuctionatorSearch(link) then
    Util.Message("Ссылка вставлена в поле поиска Auctionator.")
    return
  end

  SetClipboardText(link)
  Util.Message(L.COPY_LINK)
end

--------------------------------------------------------------------------------
-- Settings dialog
--------------------------------------------------------------------------------
function MarketBrain.UI.ToggleSettings()
  local sf = MarketBrain.UI.settingsFrame
  if not sf then
    sf = CreateFrame("Frame", "MarketBrainSettingsFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate")
    MB_SetSize(sf, 430, 560)
    sf:SetPoint("CENTER")
    if sf.SetMovable then pcall(function() sf:SetMovable(true) end) end; sf:EnableMouse(true)
    if sf.RegisterForDrag then pcall(function() sf:RegisterForDrag("LeftButton") end) end
    Widgets.SetScript(sf, "OnDragStart", sf.StartMoving)
    Widgets.SetScript(sf, "OnDragStop", function(self) if self.StopMovingOrSizing then pcall(function() self:StopMovingOrSizing() end) end end)
    pcall(function() sf:SetFrameStrata("DIALOG") end)
    local bd = MB_SAFE_TEX(sf, nil, "BACKGROUND")
    if bd then
      MB_texAllPoints(bd)
      MarketBrain.UI.Widgets.texColor(bd, 0.08, 0.08, 0.1, 0.95)
    end
    if BackdropTemplateMixin and type(sf.ApplyBackdrop) == "function" then
      sf.backdropInfo = { edgeFile = "Interface/DialogFrame/UI-DialogBox-Border", edgeSize = 12 }
      pcall(function() sf:ApplyBackdrop() end)
    end
    if type(UISpecialFrames) == "table" then tinsert(UISpecialFrames, "MarketBrainSettingsFrame") end
    if not _G.UIPanelCloseButton then pcall(function() UIParentLoadAddOn("StandardControls") end) end
    local closeTpl = _G["UIPanelCloseButtonDefaultAnchors"] and "UIPanelCloseButtonDefaultAnchors" or "UIPanelCloseButton"
    sf.CloseButton = CreateFrame("Button", nil, sf, closeTpl)
    MB_SetSize(sf.CloseButton, 24, 24)
    sf.CloseButton:SetPoint("TOPRIGHT", -6, -6)

    local title = sf:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontNormalLarge"))
    title:SetPoint("TOP", 0, -20)
    title:SetText(L.SETTINGS_TITLE)

    local s1 = Widgets.Check(sf, "autoAnalyze", L.SET_AUTOANALYZE)
    s1:SetPoint("TOPLEFT", sf, "TOPLEFT", 24, -56)
    local s2 = Widgets.Check(sf, "tooltips", L.SET_TOOLTIP)
    s2:SetPoint("TOPLEFT", s1, "BOTTOMLEFT", 0, -8)
    local s3 = Widgets.Check(sf, "includeVendor", L.SET_INCLUDEVENDOR)
    s3:SetPoint("TOPLEFT", s2, "BOTTOMLEFT", 0, -8)

    local q1 = Widgets.Slider(sf, "minRoi", L.FILTER_MINROI, 0, 100, 5, nil, function() RenderRows() end)
    q1:SetPoint("TOPLEFT", s3, "BOTTOMLEFT", 4, -26)
    local q2 = Widgets.Slider(sf, "minProfitPerUnit", L.FILTER_MINPROFIT, 0, 100000, 500, function(v) return Util.Money(v, true) end, function() RenderRows() end)
    q2:SetPoint("TOPLEFT", q1, "BOTTOMLEFT", 0, -26)
    local q3 = Widgets.Slider(sf, "minAuctions", L.SET_MINSTOCK, 1, 20, 1, nil, function() RenderRows() end)
    q3:SetPoint("TOPLEFT", q2, "BOTTOMLEFT", 0, -26)
    local q4 = Widgets.Slider(sf, "maxRows", L.FILTER_LIMIT, 10, 200, 10, nil, function() RenderRows() end)
    q4:SetPoint("TOPLEFT", q3, "BOTTOMLEFT", 0, -26)

    -- Automation section
    local autoTitle = Widgets.SectionTitle(sf, L.SET_AUTO_TITLE or "Авто-режим")
    autoTitle:SetPoint("TOPLEFT", q4, "BOTTOMLEFT", -4, -22)

    local a1 = Widgets.Check(sf, "autoMode", L.SET_AUTOMODE, function(on)
      if MarketBrain.Automation then
        if on then MarketBrain.Automation.Start() else MarketBrain.Automation.Stop() end
      end
    end)
    a1:SetPoint("TOPLEFT", autoTitle, "BOTTOMLEFT", 8, -6)
    local a2 = Widgets.Check(sf, "autoPost", L.SET_AUTOPOST)
    a2:SetPoint("TOPLEFT", a1, "BOTTOMLEFT", 0, -8)
    local a3 = Widgets.Check(sf, "autoBuy", L.SET_AUTOBUY, function(on)
      if MarketBrain.AutoBuy and on then MarketBrain.AutoBuy.RebuildQueue() end
    end)
    a3:SetPoint("TOPLEFT", a2, "BOTTOMLEFT", 0, -8)
    local a4 = Widgets.Check(sf, "autoNotify", L.SET_AUTONOTIFY)
    a4:SetPoint("TOPLEFT", a3, "BOTTOMLEFT", 0, -8)

    local a5 = Widgets.Slider(sf, "autoInterval", L.SET_AUTOINTERVAL, 5, 120, 5,
      function(v) return v .. " мин" end, function()
        if MarketBrain.Automation:IsEnabled() then MarketBrain.Automation.Start() end
      end)
    a5:SetPoint("TOPLEFT", a4, "BOTTOMLEFT", 4, -24)
    local a6 = Widgets.Slider(sf, "autoRescanHours", L.SET_AUTORESCAN, 2, 24, 1,
      function(v) return v .. " ч" end)
    a6:SetPoint("TOPLEFT", a5, "BOTTOMLEFT", 0, -26)
    local a7 = Widgets.Slider(sf, "autoPostLimit", L.SET_AUTOPOSTLIMIT, 1, 30, 1)
    a7:SetPoint("TOPLEFT", a6, "BOTTOMLEFT", 0, -26)
    local a8 = Widgets.Slider(sf, "autoBuyBudget", L.SET_AUTOBUYBUDGET, 0, 1000000, 10000,
      function(v) return v == 0 and "∞" or Util.Money(v, true) end, function()
        if MarketBrain.AutoBuy then MarketBrain.AutoBuy.RebuildQueue() end
      end)
    a8:SetPoint("TOPLEFT", a7, "BOTTOMLEFT", 0, -26)

    sf.applyRefresh = function()
      s1:Refresh(); s2:Refresh(); s3:Refresh()
      q1:Refresh(); q2:Refresh(); q3:Refresh(); q4:Refresh()
      a1:Refresh(); a2:Refresh(); a3:Refresh(); a4:Refresh()
      a5:Refresh(); a6:Refresh(); a7:Refresh(); a8:Refresh()
    end

    -- Reset to defaults
    local reset = Widgets.NewButton(sf)
    reset:SetText(L.BTN_RESET)
    MB_SetSize(reset, 150, 22)
    reset:SetPoint("BOTTOM", sf, "BOTTOM", 0, 16)
    Widgets.SetScript(reset, "OnClick", function()
      for k, v in pairs(MarketBrain.Config.DEFAULTS) do MarketBrain.Config.Set(k, v) end
      sf.applyRefresh()
      RenderRows()
      Util.Message(L.RESET_DONE)
    end)


    MarketBrain.UI.settingsFrame = sf
  end
  if sf:IsShown() then sf:Hide() else sf:applyRefresh(); sf:Show() end
end

--------------------------------------------------------------------------------
-- NOTE: the /mb slash command lives in Core/Init.lua (loaded after this file),
-- so there is exactly one SlashCmdList handler for the addon.
--------------------------------------------------------------------------------
