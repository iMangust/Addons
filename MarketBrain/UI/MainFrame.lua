-- MarketBrain main window: tabs, virtualized deal tables, settings dialog, slash commands.
MarketBrain = MarketBrain or {}
MarketBrain.UI = MarketBrain.UI or {}
MarketBrain.MainFrame = nil

local Util = MarketBrain.Util
local L = MarketBrain.L

local ROW_HEIGHT = 26
local VISIBLE_ROWS = 15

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
    row.bg:SetAllPoints(true)
    row.bg:SetColorTexture(0, 0, 0, 0.35)
    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints(true)
    hl:SetColorTexture(0.3, 0.6, 1, 0.25)
  end

  row.cells = row.cells or {}
  if #row.cells == 0 then
    for c = 1, 8 do
      local fs = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
      fs:SetPoint("LEFT", row, "LEFT", 6 + (c - 1) * 105, 0)
      fs:SetWidth(100)
      fs:SetJustifyH("LEFT")
      table.insert(row.cells, fs)
    end
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(20, 20)
    row.icon:SetPoint("LEFT", row, "LEFT", 2, 0)
    row.icon:Hide()

    -- interactions (previously done by the deleted CreateRow helper)
    row:SetScript("OnEnter", function(self)
      if self.deal then MarketBrain.Tooltips.ShowDeal(self, self.deal) end
    end)
    row:SetScript("OnLeave", function(self) GameTooltip:Hide() end)
    row:SetScript("OnClick", function(self)
      if self.deal then MarketBrain.UI.RowClicked(self.deal) end
    end)
  end
  return row
end

--------------------------------------------------------------------------------
-- Tab definitions
--------------------------------------------------------------------------------
local TABS = {
  { key = "buyCheap", label = function() return L.TAB_BUY_CHEAP end, columns = { "COL_ITEM", "COL_MIN", "COL_AVG", "COL_DEALS", "COL_PROFIT", "COL_ROI" } },
  { key = "sellHigh", label = function() return L.TAB_SELL_HIGH end, columns = { "COL_ITEM", "COL_MAX", "COL_AVG", "COL_DEALS", "COL_PROFIT", "COL_ROI" } },
  { key = "arb",      label = function() return L.TAB_ARB end,       columns = { "COL_ITEM", "COL_FROM", "COL_TO", "COL_MIN", "COL_PROFIT", "COL_ROI", "COL_TOTAL" } },
  { key = "vendor",   label = function() return L.TAB_VENDOR end,    columns = { "COL_ITEM", "COL_MIN", "COL_VENDORS", "COL_PROFIT", "COL_ROI", "COL_TOTAL" } },
  { key = "watch",    label = function() return L.TAB_WATCH end,     columns = { "COL_ITEM", "COL_MIN", "COL_AVG", "COL_AGE" } },
}

local frame, scrollChild, headersPool, rowsPool = nil, nil, {}, {}
local activeTab = "buyCheap"
local filtered = {}

--------------------------------------------------------------------------------
-- Filtering & rendering
--------------------------------------------------------------------------------
local function matchesSearch(deal, query)
  if query == "" then return true end
  return deal.name and deal.name:lower():find(query, 1, true) ~= nil
end

local function rebuildFiltered()
  local res = MarketBrain.Engine.Results
  filtered = {}
  if not res then return end
  local query = (frame.SearchBox:GetText() or ""):lower()
  if query == L.SEARCH_HINT:lower() then query = "" end
  for _, deal in ipairs(res[activeTab] or {}) do
    if matchesSearch(deal, query) then table.insert(filtered, deal) end
  end
end

local function hubLabel(hub)
  if hub == "ORGRIMMAR" then return L.HUB_ORGRIMMAR end
  if hub == "BOOTY_BAY" then return L.HUB_BUHTA end
  if hub == "VENDOR" then return L.HUB_VENDOR end
  return hub or "-"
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
    local v = deal.avg or deal.avgO
    if tabKey == "watch" then
      local parts = {}
      if deal.avgO then parts[#parts+1] = L.HUB_ORGRIMMAR:sub(1,3) .. " " .. Util.Money(deal.avgO, true) end
      if deal.avgB then parts[#parts+1] = L.HUB_BUHTA:sub(1,3) .. " " .. Util.Money(deal.avgB, true) end
      return table.concat(parts, " / ")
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
  end
  return ""
end

local function RenderRows()
  rebuildFiltered()
  local tabDef
  for _, t in ipairs(TABS) do if t.key == activeTab then tabDef = t end end
  if not tabDef then return end

  scrollChild:SetHeight(math.max(#filtered, 1) * ROW_HEIGHT + 4)

  for i = 1, VISIBLE_ROWS do
    local row = rowsPool[i]
    local deal = filtered[i]
    if deal then
      row:Show()
      row.deal = deal
      row.icon:Show()
      if deal.icon then
        row.icon:SetTexture(deal.icon)
        row.icon:Show()
      else
        row.icon:Hide()
      end
      for c, colKey in ipairs(tabDef.columns) do
        row.cells[c]:SetText(fmtCell(deal, colKey, activeTab))
        row.cells[c]:Show()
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
    frame.EmptyText:SetText(MarketBrain.Scanner and next(MarketBrain.Scanner.Items) and "Нет сделок по текущим фильтрам" or L.NO_DATA)
    frame.EmptyText:Show()
  else
    frame.EmptyText:Hide()
  end
end

local function UpdateHeaders()
  local tabDef
  for _, t in ipairs(TABS) do if t.key == activeTab then tabDef = t end end
  if not tabDef then return end
  headersPool[1]:SetText(L.COL_ITEM)
  headersPool[1]:SetPoint("LEFT", scrollChild:GetParent(), "LEFT", 26, 0)
  headersPool[1]:SetWidth(170)
  for c = 2, #tabDef.columns do
    local h = headersPool[c]
    h:SetText(L[tabDef.columns[c]] or tabDef.columns[c])
    h:SetPoint("LEFT", scrollChild:GetParent(), "LEFT", 200 + (c - 2) * 110, 0)
    h:Show()
  end
  for c = #tabDef.columns + 1, #headersPool do headersPool[c]:Hide() end
end

--------------------------------------------------------------------------------
-- Tab switching
--------------------------------------------------------------------------------
local function SelectTab(key)
  activeTab = key
  for i, t in ipairs(TABS) do
    local btn = frame.TabContainer.PagerButtons[i]
    if btn then btn:SetChecked(btn:GetText() == t.label()) end
  end
  UpdateHeaders()
  RenderRows()
end

--------------------------------------------------------------------------------
-- Build the UI
--------------------------------------------------------------------------------
function MarketBrain.UI.CreateMainFrame()
  if frame then return frame end

  frame = CreateFrame("Frame", "MarketBrainMainFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate")
  local bd = frame:CreateTexture(nil, "BACKGROUND")
  bd:SetAllPoints(true)
  bd:SetColorTexture(0.1, 0.1, 0.12, 0.92)
  if BackdropTemplateMixin then
    frame.backdropInfo = { bgFile = nil, edgeFile = "Interface/DialogFrame/UI-DialogBox-Border", edgeSize = 16 }
    frame:ApplyBackdrop()
  end
  frame:SetSize(880, 600)
  frame:SetPoint("CENTER")
  frame:SetMovable(true)
  frame:EnableMouse(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
  frame:SetScript("OnHide", function() MarketBrain.UI.CloseAll() end)
  frame:Hide()
  tinsert(UISpecialFrames, "MarketBrainMainFrame")

  frame.TitleText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
  frame.TitleText:SetPoint("TOPLEFT", 16, -12)
  frame.TitleText:SetText(L.TITLE)
  frame.Subtitle = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.Subtitle:SetPoint("TOPLEFT", frame.TitleText, "BOTTOMLEFT", 0, -2)
  frame.Subtitle:SetText(L.SUBTITLE)

  frame.StatusText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  frame.StatusText:SetPoint("TOPRIGHT", -140, -16)
  frame.StatusText:SetText("")

  frame.CloseButton = CreateFrame("Button", nil, frame, "UIPanelCloseButtonDefaultAnchors")

  -- Toolbar
  frame.ScanButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
  frame.ScanButton:SetText(L.BTN_SCAN)
  frame.ScanButton:SetSize(120, 24)
  frame.ScanButton:SetPoint("TOPLEFT", 16, -56)
  frame.ScanButton:SetScript("OnClick", function() MarketBrain.Scanner.StartFullScan() end)

  frame.FastScanButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
  frame.FastScanButton:SetText(L.BTN_SCAN_FAST)
  frame.FastScanButton:SetSize(110, 24)
  frame.FastScanButton:SetPoint("LEFT", frame.ScanButton, "RIGHT", 6, 0)
  frame.FastScanButton:SetScript("OnClick", function()
    MarketBrain.Scanner.StartFullScan(MarketBrain.Events.CurrentHub())
  end)

  frame.AnalyzeButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
  frame.AnalyzeButton:SetText(L.BTN_ANALYZE)
  frame.AnalyzeButton:SetSize(100, 24)
  frame.AnalyzeButton:SetPoint("LEFT", frame.FastScanButton, "RIGHT", 6, 0)
  frame.AnalyzeButton:SetScript("OnClick", function()
    MarketBrain.Engine.Analyze()
    MarketBrain.UI.UpdateStatus()
  end)

  frame.SettingsButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
  frame.SettingsButton:SetText(L.SETTINGS_TITLE)
  frame.SettingsButton:SetSize(100, 24)
  frame.SettingsButton:SetPoint("TOPRIGHT", -16, -56)
  frame.SettingsButton:SetScript("OnClick", MarketBrain.UI.ToggleSettings)

  frame.SearchBox = CreateFrame("EditBox", "MarketBrainSearchBox", frame, "InputBoxTemplate")
  frame.SearchBox:SetSize(180, 22)
  frame.SearchBox:SetPoint("RIGHT", frame.SettingsButton, "LEFT", -10, 0)
  frame.SearchBox:SetAutoFocus(false)
  frame.SearchBox:SetText(L.SEARCH_HINT)
  frame.SearchBox:SetFontObject(GameFontDisableSmall)
  frame.SearchBox:SetScript("OnFocusReceived", function(self)
    if self:GetText() == L.SEARCH_HINT then self:SetText("") self:SetFontObject(GameFontHighlightSmall) end
  end)
  frame.SearchBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  frame.SearchBox:SetScript("OnTextChanged", function(self) RenderRows() end)

  -- Tabs
  frame.TabContainer = CreateFrame("Frame", nil, frame)
  frame.TabContainer:SetPoint("TOPLEFT", 16, -92)
  frame.TabContainer:SetHeight(24)
  local prevBtn
  frame.TabContainer.PagerButtons = {}
  for i, t in ipairs(TABS) do
    local btn = CreateFrame("Button", nil, frame.TabContainer, "UIPanelButtonTemplate")
    btn:SetText(t.label())
    btn:SetAutoSize(true)
    btn:SetHeight(24)
    if prevBtn then btn:SetPoint("LEFT", prevBtn, "RIGHT", 4, 0)
    else btn:SetPoint("LEFT", frame.TabContainer, "LEFT", 0, 0) end
    btn:SetScript("OnClick", function() SelectTab(t.key) end)
    prevBtn = btn
    frame.TabContainer.PagerButtons[i] = btn
  end

  -- Header row + scroll area
  local scroll = CreateFrame("ScrollFrame", "MarketBrainScroll", frame, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", 16, -124)
  scroll:SetPoint("BOTTOMRIGHT", -36, 34)

  scrollChild = CreateFrame("Frame", nil, scroll)
  scrollChild:SetWidth(800)
  scrollChild:SetHeight(400)
  scroll:SetScrollChild(scrollChild)

  for c = 1, 8 do
    local h = scroll:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    h:SetTextColor(0.6, 0.8, 1)
    table.insert(headersPool, h)
  end

  for i = 1, VISIBLE_ROWS do
    local row = MakeRow(scrollChild, i)
    row:SetPoint("TOPLEFT", scrollChild, "TOPLEFT", 0, -(i - 1) * ROW_HEIGHT)
    row:SetPoint("RIGHT", scrollChild, "RIGHT", 0, 0)
    table.insert(rowsPool, row)
  end

  frame.EmptyText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  frame.EmptyText:SetPoint("CENTER", scroll, "CENTER", 0, 40)

  frame.FooterNote = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  frame.FooterNote:SetPoint("BOTTOMLEFT", 16, 12)
  frame.FooterNote:SetText(L.AUTOSELL_NOTE)

  -- Events -> refresh
  MarketBrain.Events.On(MarketBrain.Events.ANALYZED, "MainFrame", function()
    RenderRows()
    MarketBrain.UI.UpdateStatus()
  end)
  MarketBrain.Events.On(MarketBrain.Events.SCAN_PROGRESS, "MainFrame", function(p)
    frame.StatusText:SetText(L.SCANNING .. string.format(" %.0f%%", p * 100))
  end)
  MarketBrain.Events.On(MarketBrain.Events.SCAN_FINISHED, "MainFrame", function(ok, reason, lots)
    if ok then
      frame.StatusText:SetText((L.SCAN_DONE):format(lots or 0, Util.TableCount(MarketBrain.Scanner.Items)))
      if MarketBrain.Config.Get("autoAnalyze") then MarketBrain.Engine.Analyze() end
    else
      frame.StatusText:SetText("Скан прерван: " .. tostring(reason))
    end
  end)

  UpdateHeaders()
  SelectTab(activeTab)
  return frame
end

--------------------------------------------------------------------------------
-- Status / open-close / row click
--------------------------------------------------------------------------------
function MarketBrain.UI.UpdateStatus()
  if not frame then return end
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
  if f:IsShown() then f:Hide() else f:Show(); f:SetFrameStrata("DIALOG"); MarketBrain.UI.UpdateStatus() end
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
  local function scanFrame(root)
    if not root or not root.GetFramesChildren then return nil end
    local queue = { root }
    local guard = 0
    while #queue > 0 and guard < 400 do
      guard = guard + 1
      local f = table.remove(queue, 1)
      for _, child in ipairs({ f:GetChildren() }) do
        if child:IsObjectType("EditBox") then
          local n = child:GetName() or ""
          for _, p in ipairs(patterns) do
            if n:find(p) then return child end
          end
        end
        queue[#queue + 1] = child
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
    for _, hub in ipairs({ "ORGRIMMAR", "BOOTY_BAY" }) do
      local s = entry and entry.hubs and entry.hubs[hub]
      if s and s.bestLink then link = s.bestLink break end
    end
  end
  if not link then
    if _G.C_Item and C_Item.GetItemInfo then
      link = select(2, C_Item:GetItemInfo(deal.id))
    elseif GetItemInfo then
      link = select(2, GetItemInfo(deal.id))
    end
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
    sf:SetSize(420, 360)
    sf:SetPoint("CENTER")
    sf:SetMovable(true); sf:EnableMouse(true)
    sf:RegisterForDrag("LeftButton")
    sf:SetScript("OnDragStart", sf.StartMoving)
    sf:SetScript("OnDragStop", sf.StopMovingOrSizing)
    sf:SetFrameStrata("DIALOG")
    local bd = sf:CreateTexture(nil, "BACKGROUND")
    bd:SetAllPoints(true)
    bd:SetColorTexture(0.08, 0.08, 0.1, 0.95)
    if BackdropTemplateMixin then
      sf.backdropInfo = { edgeFile = "Interface/DialogFrame/UI-DialogBox-Border", edgeSize = 12 }
      sf:ApplyBackdrop()
    end
    tinsert(UISpecialFrames, "MarketBrainSettingsFrame")

    local title = sf:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOP", 0, -20)
    title:SetText(L.SETTINGS_TITLE)
    sf.CloseButton = CreateFrame("Button", nil, sf, "UIPanelCloseButtonDefaultAnchors")

    local function Check(key, text, anchorTo)
      local cb = CreateFrame("CheckBox", nil, sf, "UICheckButtonTemplate")
      cb.text:SetText(text)
      cb:SetPoint("TOPLEFT", anchorTo or sf, "TOPLEFT", 24, anchorTo and -8 or -60)
      cb:SetScript("OnClick", function(self) MarketBrain.Config.Set(key, self:GetChecked()) end)
      sf[key .. "Check"] = cb
      return cb
    end
    local c1 = Check("autoAnalyze", L.SET_AUTOANALYZE)
    local c2 = Check("tooltips", L.SET_TOOLTIP, c1)
    local c3 = Check("includeVendor", L.SET_INCLUDEVENDOR, c2)

    local function Slider(key, text, minV, maxV, step, anchorTo, fmtFn)
      local s = CreateFrame("Slider", "MarketBrainSlider" .. key, sf, "OptionsSliderTemplate")
      s:SetSize(280, 16)
      s:SetPoint("TOPLEFT", anchorTo, "BOTTOMLEFT", 10, -30)
      _G[s:GetName() .. "Text"]:SetText(text)
      _G[s:GetName() .. "Low"]:SetText(fmtFn and fmtFn(minV) or minV)
      _G[s:GetName() .. "High"]:SetText(fmtFn and fmtFn(maxV) or maxV)
      s:SetMinMaxValues(minV, maxV)
      s:SetValueStep(step)
      s:SetObeyStepOnDrag(true)
      s:SetScript("OnValueChanged", function(self, v)
        MarketBrain.Config.Set(key, v)
        _G[self:GetName() .. "Text"]:SetText(text .. ": " .. (fmtFn and fmtFn(v) or v))
      end)
      sf[key .. "Slider"] = s
      return s
    end
    Slider("minRoi", L.FILTER_MINROI, 0, 100, 5, c3)
    Slider("minProfitPerUnit", L.FILTER_MINPROFIT, 0, 100000, 100, sf.minRoiSlider, function(v) return Util.Money(v, true) end)
    Slider("minAuctions", L.SET_MINSTOCK, 1, 20, 1, sf.minProfitPerUnitSlider)

    sf.applyRefresh = function()
      sf.autoAnalyzeCheck:SetChecked(MarketBrain.Config.Get("autoAnalyze"))
      sf.tooltipsCheck:SetChecked(MarketBrain.Config.Get("tooltips"))
      sf.includeVendorCheck:SetChecked(MarketBrain.Config.Get("includeVendor"))
      sf.minRoiSlider:SetValue(MarketBrain.Config.Get("minRoi"))
      sf.minProfitPerUnitSlider:SetValue(MarketBrain.Config.Get("minProfitPerUnit"))
      sf.minAuctionsSlider:SetValue(MarketBrain.Config.Get("minAuctions"))
    end
    MarketBrain.UI.settingsFrame = sf
  end
  if sf:IsShown() then sf:Hide() else sf:applyRefresh(); sf:Show() end
end

--------------------------------------------------------------------------------
-- NOTE: the /mb slash command lives in Core/Init.lua (loaded after this file),
-- so there is exactly one SlashCmdList handler for the addon.
--------------------------------------------------------------------------------
