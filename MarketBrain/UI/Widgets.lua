-- MarketBrain UI widgets: reusable styled controls (buttons, checkboxes,
-- sliders with live value label, dropdowns). Keeps MainFrame code declarative.
MarketBrain = MarketBrain or {}
MarketBrain.UI = MarketBrain.UI or {}
local Widgets = MarketBrain.UI.Widgets or {}
MarketBrain.UI.Widgets = Widgets

local Util = MarketBrain.Util

--------------------------------------------------------------------------------
-- Vanilla-safe button creation. WoW Forever's core does NOT ship the retail
-- "UIPanelButtonTemplate" global — CreateFrame(..., template) returns nil and
-- every subsequent :SetText()/:SetScript() on it crashed with
-- "attempt to call a nil value". This builder creates a plain Button and skins
-- it fully by hand, so it works on any client.
--------------------------------------------------------------------------------
local SKIN_NORMAL = { r = 0.20, g = 0.20, b = 0.27 }
local SKIN_HOVER  = { r = 0.30, g = 0.30, b = 0.42 }
local SKIN_PUSH   = { r = 0.12, g = 0.12, b = 0.16 }
local SKIN_DIS    = { r = 0.12, g = 0.12, b = 0.14 }

-- WoW Forever (vanilla core) does not have Texture:SetColorTexture (it was
-- added in later cores). This helper uses SetColorTexture when available and
-- falls back to the old SetVertexColor API otherwise, so hand-skinned widgets
-- never crash with "attempt to call a nil value".
function Widgets.texColor(tex, r, g, b, a)
  if not tex then return end
  if tex.SetColorTexture then
    tex:SetColorTexture(r, g, b, a or 1)
  else
    tex:SetVertexColor(r, g, b, a or 1)
  end
end

-- Safe font-object setter: retail-only fonts fall back to GameFontNormal.
function Widgets.font(fs, primary, fallback)
  if not fs then return end
  if primary and _G[primary] then
    fs:SetFontObject(primary)
  elseif fallback and _G[fallback] then
    fs:SetFontObject(fallback)
  end
end

function Widgets.NewButton(parent, name)
  local b = CreateFrame("Button", name, parent)
  b:SetHeight(22)

  local bg = b:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints(true)
  Widgets.texColor(bg, SKIN_NORMAL.r, SKIN_NORMAL.g, SKIN_NORMAL.b, 1)
  b.bgTex = bg

  local hl = b:CreateTexture(nil, "HIGHLIGHT")
  hl:SetAllPoints(true)
  Widgets.texColor(hl, SKIN_HOVER.r, SKIN_HOVER.g, SKIN_HOVER.b, 0.9)

  local fs = b:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  fs:SetPoint("CENTER", b, "CENTER", 0, 1)
  fs:SetTextColor(1, 1, 1)
  b.textFS = fs

  local border = CreateFrame("Frame", nil, b)
  border:SetPoint("TOPLEFT", -1, 1)
  border:SetPoint("BOTTOMRIGHT", 1, -1)
  border:SetBackdrop({ edgeFile = "Interface\\Buttons\\White8x8", edgeSize = 1 })
  border:SetBackdropBorderColor(0.45, 0.45, 0.55, 1)

  -- Text API compatible with templates
  b.SetText = function(self, t) self.textFS:SetText(t or "") end
  b.GetText = function(self) return self.textFS:GetText() end
  b.SetTextColor = function(self, r, g, bl, a) self.textFS:SetTextColor(r, g, bl, a or 1) end

  -- No-op stubs for template-only methods callers might use
  for _, m in ipairs({ "SetNormalTexture", "SetPushedTexture", "SetDisabledTexture",
    "SetHighlightTexture", "SetDisabledTextColor", "SetMotionWithoutFocus",
    "SetMotionWhileDown", "LockHighlight", "UnlockHighlight" }) do
    if type(b[m]) ~= "function" then b[m] = function() end end
  end

  local realEnable, realDisable = b.Enable, b.Disable
  function b:Enable()
    if realEnable then realEnable(self) end
    self.enabled_ = true
    Widgets.texColor(self.bgTex, SKIN_NORMAL.r, SKIN_NORMAL.g, SKIN_NORMAL.b, 1)
    self.textFS:SetTextColor(1, 1, 1)
  end
  function b:Disable()
    if realDisable then realDisable(self) end
    self.enabled_ = false
    Widgets.texColor(self.bgTex, SKIN_DIS.r, SKIN_DIS.g, SKIN_DIS.b, 1)
    self.textFS:SetTextColor(0.5, 0.5, 0.5)
  end
  function b:Is_Enabled() return self.enabled_ ~= false end

  b:RegisterForClicks("LeftButtonUp")
  b:SetScript("OnMouseDown", function(self)
    Widgets.texColor(self.bgTex, SKIN_PUSH.r, SKIN_PUSH.g, SKIN_PUSH.b, 1)
  end)
  b:SetScript("OnMouseUp", function(self)
    Widgets.texColor(self.bgTex, SKIN_NORMAL.r, SKIN_NORMAL.g, SKIN_NORMAL.b, 1)
  end)
  return b
end

--------------------------------------------------------------------------------
-- Button with tooltip + optional accent color
--------------------------------------------------------------------------------
function Widgets.Button(parent, text, w, h, onClick, tip)
  local b = Widgets.NewButton(parent)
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
  -- WoW Forever (vanilla 1.15.x): the frame type is "CheckButton", NOT "CheckBox".
  -- UICheckButtonTemplate may still be missing at our load time (it lives in XML
  -- templates that can fail to preload), so verify and skin manually if needed.
  local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate") or CreateFrame("CheckButton", nil, parent)
  if not cb then return nil end
  if not cb.SetCheckedTexture then
    -- fully hand-skinned vanilla checkbox
    cb:SetSize(20, 20)
    cb:SetNormalTexture("Interface\\Buttons\\UI-CheckBox-Up")
    cb:SetPushedTexture("Interface\\Buttons\\UI-CheckBox-Down")
    cb:SetHighlightTexture("Interface\\Buttons\\UI-CheckBox-Highlight", "ADD")
    cb:SetCheckedTexture("Interface\\Buttons\\UI-CheckBox-Check")
    cb:SetDisabledCheckedTexture("Interface\\Buttons\\UI-CheckBox-Check-Disabled")
    local fs = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    fs:SetPoint("LEFT", cb, "RIGHT", 4, 0)
    fs:SetWordWrap(true)
    cb.text = fs
    for _, m in ipairs({ "SetChecked", "GetChecked" }) do
      if type(cb[m]) ~= "function" then cb[m] = function() return false end end
    end
  elseif not cb.text then
    local fs = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    fs:SetPoint("LEFT", cb, "RIGHT", 4, 0)
    cb.text = fs
  end
  cb.text:SetText(label)
  pcall(function() cb.text:SetFontObject(GameFontHighlightSmall) end)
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
  -- OptionsSliderTemplate may not exist at load time on Forever; hand-skin fallback.
  local s = CreateFrame("Slider", name, parent, "OptionsSliderTemplate") or CreateFrame("Slider", name, parent)
  if not s then return nil end
  s:SetOrientation("HORIZONTAL")
  s:SetSize(300, 16)

  local lowText, highText
  if _G[name .. "Low"] then
    lowText, highText = _G[name .. "Low"], _G[name .. "High"]
    s.textFS = _G[name .. "Text"]
  else
    -- template missing: build track + thumb ourselves with vanilla textures
    pcall(function() s:SetBackdrop({
      bgFile = "Interface\\Buttons\\SliderBackground", edgeFile = "Interface\\Buttons\\SliderBorder", edgeSize = 4 })
    end)
    local thumb = s:CreateTexture(nil, "ARTWORK")
    thumb:SetSize(15, 15)
    thumb:SetPoint("CENTER")
    pcall(function() thumb:SetTexture("Interface\\Buttons\\SliderThumb") end)
    if type(s.SetThumbTexture) == "function" then s:SetThumbTexture(thumb) end
    s.textFS = s:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    s.textFS:SetPoint("BOTTOM", s, "TOP", 0, 3)
    lowText = s:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    lowText:SetPoint("TOPLEFT", s, "BOTTOMLEFT", -2, -2)
    highText = s:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    highText:SetPoint("TOPRIGHT", s, "BOTTOMRIGHT", 2, -2)
    for _, m in ipairs({ "SetObeyStepOnDrag", "SetValueStep" }) do
      if type(s[m]) ~= "function" then s[m] = function() end end
    end
  end
  lowText:SetText(fmtFn and fmtFn(minV) or tostring(minV))
  highText:SetText(fmtFn and fmtFn(maxV) or tostring(maxV))
  s:SetMinMaxValues(minV, maxV)
  pcall(function() s:SetValueStep(step) end)
  pcall(function() s:SetObeyStepOnDrag(true) end)
  s.configKey = configKey
  s.fmtFn = fmtFn
  s.baseLabel = label
  s.onDone = onDone
  local function updateLabel(v)
    s.textFS:SetText(label .. ": " .. (fmtFn and fmtFn(v) or tostring(v)))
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
  Widgets.texColor(bg, 0, 0, 0, 0.4)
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
    Widgets.texColor(mb.highlight, 0.3, 0.6, 1, 0.3)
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
  Widgets.texColor(hl, 0.2, 0.3, 0.5, 0.35)
  hl:Hide()
  b.hlTex = hl
  local enter = b:CreateTexture(nil, "HIGHLIGHT")
  enter:SetAllPoints(true)
  Widgets.texColor(enter, 0.3, 0.6, 1, 0.2)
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
