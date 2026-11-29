-- MarketBrain UI widgets: reusable styled controls (buttons, checkboxes,
-- sliders with live value label, dropdowns). Keeps MainFrame code declarative.
MarketBrain = MarketBrain or {}
MarketBrain.UI = MarketBrain.UI or {}
local Widgets = MarketBrain.UI.Widgets or {}
MarketBrain.UI.Widgets = Widgets

local Util = MarketBrain.Util

--------------------------------------------------------------------------------
-- Button with tooltip + optional accent color
--------------------------------------------------------------------------------
function Widgets.Button(parent, text, w, h, onClick, tip)
  local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
  b:SetText(text)
  b:SetSize(w or 120, h or 24)
  b:SetScript("OnClick", onClick)
  if tip then
    b.tooltipTitle = text
    b.tooltipText = tip
    b:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:SetText(self.tooltipTitle, 1, 0.82, 0)
      GameTooltip:AddLine(self.tooltipText, 1, 1, 1, true)
      GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  end
  return b
end

--------------------------------------------------------------------------------
-- Checkbox bound to a Config key (auto save + optional callback)
--------------------------------------------------------------------------------
function Widgets.Check(parent, configKey, label, onToggle)
  -- WoW Forever (vanilla 1.15.x): the frame type is "CheckButton", NOT "CheckBox"
  -- (that one only exists in retail). Using the wrong type aborts UI construction.
  local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
  cb.text:SetText(label)
  cb.text:SetFontObject(GameFontHighlightSmall)
  cb.configKey = configKey
  cb:SetScript("OnClick", function(self)
    local v = self:GetChecked() and true or false
    MarketBrain.Config.Set(configKey, v)
    if onToggle then onToggle(v) end
  end)
  function cb:Refresh() self:SetChecked(MarketBrain.Config.Get(configKey) and true or false) end
  cb:Refresh()
  return cb
end

--------------------------------------------------------------------------------
-- Slider bound to a Config key, shows current value in the title
--------------------------------------------------------------------------------
function Widgets.Slider(parent, configKey, label, minV, maxV, step, fmtFn, onDone)
  local name = "MarketBrainSlider_" .. configKey
  local s = CreateFrame("Slider", name, parent, "OptionsSliderTemplate")
  s:SetSize(300, 16)
  _G[name .. "Text"]:SetText(label)
  _G[name .. "Low"]:SetText(fmtFn and fmtFn(minV) or tostring(minV))
  _G[name .. "High"]:SetText(fmtFn and fmtFn(maxV) or tostring(maxV))
  s:SetMinMaxValues(minV, maxV)
  s:SetValueStep(step)
  s:SetObeyStepOnDrag(true)
  s.configKey = configKey
  s.fmtFn = fmtFn
  s.baseLabel = label
  s.onDone = onDone
  local function updateLabel(v)
    _G[name .. "Text"]:SetText(label .. ": " .. (fmtFn and fmtFn(v) or tostring(v)))
  end
  s:SetScript("OnValueChanged", function(self, v)
    v = math.floor(v + 0.5)
    updateLabel(v)
    MarketBrain.Config.Set(configKey, v)
  end)
  -- re-render list only when user releases the slider (avoid thrashing)
  s:SetScript("OnMouseUp", function(self)
    if self.onDone then self.onDone(self:GetValue()) end
  end)
  function s:Refresh()
    local v = MarketBrain.Config.Get(configKey)
    self:SetValue(v)
    updateLabel(v)
  end
  return s
end

--------------------------------------------------------------------------------
-- Simple dropdown (click-to-open menu) bound to a getter/setter pair
--------------------------------------------------------------------------------
function Widgets.Dropdown(parent, label, options, getFn, setFn)
  -- options: { {value=..., text=...}, ... }
  local dd = CreateFrame("Frame", nil, parent)
  dd:SetSize(170, 22)

  local bg = dd:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints(true)
  bg:SetColorTexture(0, 0, 0, 0.4)
  dd.bg = bg

  local fs = dd:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  fs:SetPoint("LEFT", dd, "LEFT", 6, 0)
  fs:SetPoint("RIGHT", dd, "RIGHT", -18, 0)
  fs:SetJustifyH("LEFT")
  dd.labelFS = fs

  local arrow = dd:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  arrow:SetPoint("RIGHT", dd, "RIGHT", -5, 0)
  arrow:SetText("v")
  arrow:SetTextColor(0.8, 0.8, 0.8)

  local button = CreateFrame("Button", nil, dd)
  button:SetAllPoints(true)
  button:RegisterForClicks("LeftButtonUp")

  local menu = CreateFrame("Frame", nil, UIParent, BackdropTemplateMixin and "BackdropTemplate")
  menu:Hide()
  menu:SetFrameStrata("TOOLTIP")
  if BackdropTemplateMixin then
    menu.backdropInfo = {
      bgFile = "Interface/Tooltips/UI-Tooltip-Background",
      edgeFile = "Interface/Tooltips/UI-Tooltip-Border",
      edgeSize = 12,
    }
    menu:ApplyBackdrop()
  end
  menu.buttons = {}
  for i, opt in ipairs(options) do
    local mb = CreateFrame("Button", nil, menu)
    mb:SetHeight(18)
    mb:SetWidth(190)
    if i == 1 then mb:SetPoint("TOP", menu, "TOP", 0, -6)
    else mb:SetPoint("TOP", menu.buttons[i - 1], "BOTTOM", 0, 0) end
    mb.highlight = mb:CreateTexture(nil, "HIGHLIGHT")
    mb.highlight:SetAllPoints(true)
    mb.highlight:SetColorTexture(0.3, 0.6, 1, 0.3)
    local mfs = mb:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    mfs:SetPoint("LEFT", mb, "LEFT", 8, 0)
    mfs:SetText(opt.text)
    mb.value = opt.value
    mb:SetScript("OnClick", function(self)
      menu:Hide()
      setFn(self.value)
      dd:Refresh()
    end)
    menu.buttons[i] = mb
  end
  menu:SetHeight(#options * 18 + 12)
  menu:SetWidth(200)

  button:SetScript("OnClick", function(self)
    if menu:IsShown() then menu:Hide() return end
    menu:ClearAllPoints()
    menu:SetPoint("TOPLEFT", dd, "BOTTOMLEFT", 0, -2)
    CloseDropDownMenus()
    menu:Show()
  end)

  function dd:Refresh()
    local cur = getFn()
    for _, opt in ipairs(options) do
      if opt.value == cur then fs:SetText((label and label .. ": " or "") .. opt.text); return end
    end
    fs:SetText((label and label .. ": " or "") .. "|cff888888—|r")
  end
  dd.Refresh()
  return dd
end

--------------------------------------------------------------------------------
-- Column header button (sortable): highlights active sort, toggles asc/desc
--------------------------------------------------------------------------------
function Widgets.SortHeader(parent, text, width, onClick)
  local b = CreateFrame("Button", nil, parent)
  b:SetHeight(20)
  b:SetWidth(width or 100)
  local normal = b:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  normal:SetPoint("LEFT", b, "LEFT", 4, 0)
  normal:SetText(text)
  normal:SetTextColor(0.6, 0.8, 1)
  b.fontString = normal
  local hl = b:CreateTexture(nil, "BACKGROUND")
  hl:SetAllPoints(true)
  hl:SetColorTexture(0.2, 0.3, 0.5, 0.35)
  hl:Hide()
  b.hlTex = hl
  local enter = b:CreateTexture(nil, "HIGHLIGHT")
  enter:SetAllPoints(true)
  enter:SetColorTexture(0.3, 0.6, 1, 0.2)
  b:SetScript("OnClick", onClick)
  function b:SetActive(arrow)
    -- vanilla-safe SetShown alternative (SetShown is not on all Forever widgets)
    if arrow then hl:Show() else hl:Hide() end
    normal:SetText(b.baseText .. (arrow and (" " .. arrow) or ""))
  end
  b.baseText = text
  return b
end

--------------------------------------------------------------------------------
-- Section title helper
--------------------------------------------------------------------------------
function Widgets.SectionTitle(parent, text)
  local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  fs:SetText("|cffFFD100" .. text .. "|r")
  return fs
end
