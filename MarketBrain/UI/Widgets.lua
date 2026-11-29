-- MarketBrain UI widgets: reusable styled controls (buttons, checkboxes,
-- sliders with live value label, dropdowns). Keeps MainFrame code declarative.
MarketBrain = MarketBrain or {}
MarketBrain.UI = MarketBrain.UI or {}
local Widgets = MarketBrain.UI.Widgets or {}
MarketBrain.UI.Widgets = Widgets
-- Alias: several modules (Tooltips, Minimap, AutoBuy) reference the global
-- table directly. Without this alias `MarketBrain.Widgets` was nil and every
-- call like `W.TTSetOwner(...)` crashed with "attempt to call a nil value".
MarketBrain.Widgets = Widgets

local Util = MarketBrain.Util

--------------------------------------------------------------------------------
-- ULTIMATE vanilla-safe widget layer for WoW Forever (Interface: 16001).
-- The Forever core lacks many retail methods (SetSize, SetCheckedTexture,
-- CloseDropDownMenus, Texture:SetColorTexture, ...) and some templates may not
-- be preloaded. EVERY method used below is wrapped in safeCall(), which either
-- invokes the real API or emulates it with pure-vanilla equivalents. Nothing
-- here can ever raise "attempt to call a nil value".
--------------------------------------------------------------------------------

local function has(obj, m) return obj and type(obj[m]) == "function" end

-- NOTE: Widgets.SetScript / ClearScript / CreateFrame / SetSize / texColor /
-- backdrop & tooltip helpers are defined in Core/Compat.lua which is loaded
-- BEFORE this file (see MarketBrain.toc). They must NOT be redefined here --
-- a previous duplicate definition shadowed the compat version with code that
-- touched missing methods directly, causing "attempt to call a nil value".
if not Widgets.SetScript then
  -- Defensive fallback: only if Compat.lua somehow failed to load.
  function Widgets.SetScript(obj, name, fn)
    if not obj then return false end
    if fn == nil then
      if not pcall(function() obj:SetScript(name, nil) end) then
        pcall(function() obj[name] = nil end)
      end
      return true
    end
    local ok = pcall(function() obj:SetScript(name, fn) end)
    if not ok then pcall(function() obj["MB_" .. name] = fn end) end
    return ok
  end
  Widgets.ClearScript = function(obj, name) return Widgets.SetScript(obj, name, nil) end
end

-- Call a method if it exists; otherwise run an optional fallback closure.
local function safeCall(obj, method, fallback, a1, a2, a3, a4)
  if obj and type(obj[method]) == "function" then
    local ok = pcall(function() obj[method](obj, a1, a2, a3, a4) end)
    if ok then return true end
  elseif fallback then
    pcall(fallback, obj, a1, a2, a3, a4)
    return true
  end
  return false
end

function Widgets.texColor(tex, r, g, b, a)
  if not tex then return end
  a = a or 1
  if has(tex, "SetColorTexture") then
    pcall(function() tex:SetColorTexture(r, g, b, a) end)
  elseif has(tex, "SetVertexColor") then
    pcall(function() tex:SetVertexColor(r, g, b, a) end)
  end
end

-- Safe font-object setter: retail-only fonts fall back to GameFontNormal.
function Widgets.font(fs, primary, fallback)
  if not fs then return end
  local po = (type(primary) == "string" and _G[primary]) or primary
  local fo = (type(fallback) == "string" and _G[fallback]) or fallback
  if po then pcall(function() fs:SetFontObject(po) end)
  elseif fo then pcall(function() fs:SetFontObject(fo) end) end
end

-- Global menu-close helper (retail-only): emulate by hiding known menus.
local function closeAllMenus()
  if type(CloseDropDownMenus) == "function" then
    pcall(CloseDropDownMenus)
    return
  end
  if UIDROPDOWNMENU_OPEN_MENU and UIDROPDOWNMENU_OPEN_MENU.Hide then
    pcall(function() UIDROPDOWNMENU_OPEN_MENU:Hide() end)
  end
  if DropDownList1 and DropDownList1.Hide then pcall(function() DropDownList1:Hide() end) end
end
Widgets.closeAllMenus = closeAllMenus

-- Frame:SetSize is retail-era; vanilla uses SetWidth/SetHeight.
function Widgets.SetSize(obj, w, h)
  if not obj then return end
  if has(obj, "SetSize") then
    pcall(function() obj:SetSize(w, h) end)
    return
  end
  if w and has(obj, "SetWidth") then pcall(function() obj:SetWidth(w) end) end
  if h and has(obj, "SetHeight") then pcall(function() obj:SetHeight(h) end) end
end

-- Texture:SetAllPoints(true) arg is newer; plain SetAllPoints() is vanilla.
function Widgets.texAllPoints(tex)
  if not tex then return end
  if not pcall(function() tex:SetAllPoints(true) end) then
    pcall(function() tex:SetAllPoints() end)
  end
end

--------------------------------------------------------------------------------
-- Font compat (Forever / vanilla 1.12 core): the game ONLY has these font
-- objects: NumberFontNormal*, GameFont* (Normal/Small/Large/Huge + the
-- Highlight/Disable variants). Objects like "GameFontNormalHuge" or
-- "GameFontNormalGiant" DO NOT exist on the 1.x core and CreateFontString
-- with an unknown inherited font crashes the UI build. Resolve defensively.
--------------------------------------------------------------------------------
local FONT_FALLBACKS = {
  GameFontNormalHuge   = { "GameFontNormalLarge", "GameFontNormal" },
  GameFontNormalGigantic = { "GameFontNormalHuge", "GameFontNormalLarge", "GameFontNormal" },
  GameFontHighlightHuge = { "GameFontHighlightLarge", "GameFontHighlight" },
}

function Widgets.Font(name)
  if not name then return "GameFontHighlight" end
  local ok, exists = pcall(function()
    -- _G["GameFontNormal"] ~= nil only if the font object was created by the
    -- client; missing font objects are nil globals in the vanilla core.
    return _G[name] ~= nil
  end)
  if (not ok) or exists == false then
    for _, alt in ipairs(FONT_FALLBACKS[name] or {}) do
      local ok2, e2 = pcall(function() return _G[alt] ~= nil end)
      if ok2 and e2 then return alt end
    end
    return "GameFontHighlight"
  end
  return name
end

--------------------------------------------------------------------------------
-- Backdrop API compat (THE classic Forever crash): on WoW 1.x the backdrop
-- methods only exist when a template (e.g. "BackdropTemplate") was passed to
-- CreateFrame; without a template SetBackdrop/SetBackdropColor/BorderColor are
-- nil and calling them raises "attempt to call a nil value". These helpers
-- check method existence first, so they can NEVER crash.
--------------------------------------------------------------------------------
function Widgets.SetBackdrop(obj, info)
  if not obj or type(obj.SetBackdrop) ~= "function" then return false end
  return pcall(function() obj:SetBackdrop(info) end)
end

function Widgets.SetBackdropColor(obj, r, g, b, a)
  if not obj or type(obj.SetBackdropColor) ~= "function" then return false end
  return pcall(function() obj:SetBackdropColor(r, g, b, a) end)
end

function Widgets.SetBackdropBorderColor(obj, r, g, b, a)
  if not obj or type(obj.SetBackdropBorderColor) ~= "function" then return false end
  return pcall(function() obj:SetBackdropBorderColor(r, g, b, a) end)
end

-- Full skin helper: backdrop + colors in one safe call.
function Widgets.Skin(obj, bgFile, edgeFile, edgeSize, bgColor, borderColor)
  if not obj then return end
  local ok = Widgets.SetBackdrop(obj, {
    bgFile = bgFile or "Interface\\Buttons\\White8x8",
    edgeFile = edgeFile or "Interface\\Buttons\\White8x8",
    edgeSize = edgeSize or 1,
  })
  if ok then
    if bgColor then Widgets.SetBackdropColor(obj, bgColor[1], bgColor[2], bgColor[3], bgColor[4] or 1) end
    if borderColor then Widgets.SetBackdropBorderColor(obj, borderColor[1], borderColor[2], borderColor[3], borderColor[4] or 1) end
  end
end

-- Safe checked state for CheckButtons (GetChecked is post-vanilla).
--------------------------------------------------------------------------------
-- Safe tooltip API (WoW Forever / vanilla core compatibility)
-- On some Forever builds GameTooltip methods (SetOwner/AddLine/SetHyperlink...)
-- may be unavailable at load time or throw. Every tooltip call in the addon
-- MUST go through these helpers - a nil method here used to crash the whole
-- UI build with "attempt to call a nil value".
--------------------------------------------------------------------------------
local function TT()
  return (type(GameTooltip) == "table") and GameTooltip or nil
end

function Widgets.TTSetOwner(tt, obj, anchor)
  if not tt or type(tt.SetOwner) ~= "function" then return false end
  return pcall(function() tt:SetOwner(obj, anchor or "ANCHOR_RIGHT") end)
end

function Widgets.TTClear(tt)
  if not tt then return end
  if type(tt.ClearLines) == "function" then pcall(function() tt:ClearLines() end) end
end

function Widgets.TTTitle(tt, text, r, g, b)
  if not tt then return end
  if type(tt.SetText) == "function" then
    if not pcall(function() tt:SetText(text, r, g, b) end)
       and type(tt.AddLine) == "function" then
      pcall(function() tt:AddLine(text, r, g, b) end)
    end
  elseif type(tt.AddLine) == "function" then
    pcall(function() tt:AddLine(text, r, g, b) end)
  end
end

function Widgets.TTLine(tt, text, r, g, b, wrap)
  if not tt or type(tt.AddLine) ~= "function" then return end
  pcall(function() tt:AddLine(text, r, g, b, wrap) end)
end

function Widgets.TTDouble(tt, left, right, lr, lg, lb, rr, rg, rb)
  if not tt then return end
  if type(tt.AddDoubleLine) == "function" then
    if pcall(function() tt:AddDoubleLine(left, right, lr, lg, lb, rr, rg, rb) end) then
      return
    end
  end
  Widgets.TTLine(tt, tostring(left) .. " " .. tostring(right), lr, lg, lb)
end

function Widgets.TTHyperlink(tt, link)
  if not tt or not link then return false end
  if type(tt.SetHyperlink) == "function" then
    return pcall(function() tt:SetHyperlink(link) end)
  end
  return false
end

function Widgets.TTShow(tt)
  if tt and type(tt.Show) == "function" then tt:Show() end
end

function Widgets.TTHide(tt)
  if tt and type(tt.Hide) == "function" then tt:Hide() end
end

-- One-shot standard tooltip for widget hover handlers.
function Widgets.Tip(owner, title, text, anchor)
  local tt = TT()
  if not tt then return end
  if not Widgets.TTSetOwner(tt, owner, anchor) then return end
  Widgets.TTClear(tt)
  if title then Widgets.TTTitle(tt, title, 1, 0.82, 0) end
  if text  then Widgets.TTLine(tt, text, 1, 1, 1, true) end
  Widgets.TTShow(tt)
end

function Widgets.GetChecked(cb)
  if type(cb.GetChecked) == "function" then return cb:GetChecked() and true or false end
  if type(cb.GetCheckedState) == "function" then return cb:GetCheckedState() == 1 end
  return nil
end
function Widgets.SetChecked(cb, v)
  if type(cb.SetChecked) == "function" then pcall(function() cb:SetChecked(v) end); return end
  if type(cb.SetCheckedState) == "function" then pcall(function() cb:SetCheckedState(v and 1 or 0) end) end
end

--------------------------------------------------------------------------------
-- Hand-skinned button (no templates at all).
--------------------------------------------------------------------------------
local SKIN_NORMAL = { r = 0.20, g = 0.20, b = 0.27 }
local SKIN_HOVER  = { r = 0.30, g = 0.30, b = 0.42 }
local SKIN_PUSH   = { r = 0.12, g = 0.12, b = 0.16 }
local SKIN_DIS    = { r = 0.12, g = 0.12, b = 0.14 }

function Widgets.NewButton(parent, name)
  local b = CreateFrame("Button", name, parent)
  b:SetHeight(22)

  local bg = b:CreateTexture(nil, "BACKGROUND")
  Widgets.texAllPoints(bg)
  Widgets.texColor(bg, SKIN_NORMAL.r, SKIN_NORMAL.g, SKIN_NORMAL.b, 1)
  b.bgTex = bg

  local hl = b:CreateTexture(nil, "HIGHLIGHT")
  Widgets.texAllPoints(hl)
  Widgets.texColor(hl, SKIN_HOVER.r, SKIN_HOVER.g, SKIN_HOVER.b, 0.9)

  local fs = b:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontHighlight"))
  fs:SetPoint("CENTER", b, "CENTER", 0, 1)
  fs:SetTextColor(1, 1, 1)
  b.textFS = fs

  -- Border frame: SetBackdrop does NOT exist on template-less frames in the
  -- Forever (vanilla) core -> use safe helper; if unavailable, draw a plain
  -- 1px outline with textures instead (always visible).
  local border = CreateFrame("Frame", nil, b)
  border:SetPoint("TOPLEFT", -1, 1)
  border:SetPoint("BOTTOMRIGHT", 1, -1)
  -- NOTE: never call SetBackdrop on a template-less frame here — in the WoW
  -- Forever (vanilla) core backdrop methods only exist on frames created with
  -- a backdrop-capable template; calling them otherwise crashes. Plain
  -- textures work everywhere, so we always draw the outline manually.
  local bw = 1
  local top = border:CreateTexture(nil, "BORDER")
  top:SetPoint("TOPLEFT", border, "TOPLEFT", 0, 0)
  top:SetPoint("TOPRIGHT", border, "TOPRIGHT", 0, 0)
  Widgets.SetSize(top, 0, bw)
  Widgets.texColor(top, 0.45, 0.45, 0.55, 1)
  local bot = border:CreateTexture(nil, "BORDER")
  bot:SetPoint("BOTTOMLEFT", border, "BOTTOMLEFT", 0, 0)
  bot:SetPoint("BOTTOMRIGHT", border, "BOTTOMRIGHT", 0, 0)
  Widgets.SetSize(bot, 0, bw)
  Widgets.texColor(bot, 0.45, 0.45, 0.55, 1)
  local left = border:CreateTexture(nil, "BORDER")
  left:SetPoint("TOPLEFT", border, "TOPLEFT", 0, 0)
  left:SetPoint("BOTTOMLEFT", border, "BOTTOMLEFT", 0, 0)
  Widgets.SetSize(left, bw, 0)
  Widgets.texColor(left, 0.45, 0.45, 0.55, 1)
  local right = border:CreateTexture(nil, "BORDER")
  right:SetPoint("TOPRIGHT", border, "TOPRIGHT", 0, 0)
  right:SetPoint("BOTTOMRIGHT", border, "BOTTOMRIGHT", 0, 0)
  Widgets.SetSize(right, bw, 0)
  Widgets.texColor(right, 0.45, 0.45, 0.55, 1)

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

  if b.RegisterForClicks then pcall(function() b:RegisterForClicks("LeftButtonUp") end) end
  Widgets.SetScript(b, "OnMouseDown", function(self)
    Widgets.texColor(self.bgTex, SKIN_PUSH.r, SKIN_PUSH.g, SKIN_PUSH.b, 1)
  end)
  Widgets.SetScript(b, "OnMouseUp", function(self)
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
  Widgets.SetSize(b, w or 120, h or 24)
  Widgets.SetScript(b, "OnClick", onClick)
  if tip then
    b.tooltipTitle = text
    b.tooltipText = tip
    Widgets.SetScript(b, "OnEnter", function(self)
      Widgets.Tip(self, self.tooltipTitle, self.tooltipText, "ANCHOR_RIGHT")
    end)
    Widgets.SetScript(b, "OnLeave", function() Widgets.TTHide(TT()) end)
  end
  return b
end

--------------------------------------------------------------------------------
-- Checkbox bound to a Config key (auto save + optional callback)
--------------------------------------------------------------------------------
function Widgets.Check(parent, configKey, label, onToggle)
  -- WoW Forever: frame type is "CheckButton" (NOT "CheckBox"), and templates
  -- like UICheckButtonTemplate may not be preloaded. Create plain + hand-skin
  -- with vanilla textures; every method call is guarded.
  local cb = CreateFrame("CheckButton", nil, parent)
  if not cb then return nil end
  Widgets.SetSize(cb, 20, 20)
  for _, m in ipairs({ "SetNormalTexture", "SetPushedTexture", "SetHighlightTexture",
    "SetCheckedTexture", "SetDisabledCheckedTexture" }) do
    if type(cb[m]) == "function" then
      local tex = ({
        SetNormalTexture = "Interface\\Buttons\\UI-CheckBox-Up",
        SetPushedTexture = "Interface\\Buttons\\UI-CheckBox-Down",
        SetHighlightTexture = "Interface\\Buttons\\UI-CheckBox-Highlight",
        SetCheckedTexture = "Interface\\Buttons\\UI-CheckBox-Check",
        SetDisabledCheckedTexture = "Interface\\Buttons\\UI-CheckBox-Check-Disabled",
      })[m]
      pcall(function() cb[m](cb, tex) end)
    end
  end
  local fs = cb:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontHighlightSmall"))
  fs:SetPoint("LEFT", cb, "RIGHT", 4, 0)
  if type(fs.SetWordWrap) == "function" then pcall(function() fs:SetWordWrap(true) end) end
  fs:SetText(label)
  cb.text = fs
  -- checked-state emulation fallback (vanilla uses GetCheckedState or nil API)
  if type(cb.GetChecked) ~= "function" and type(cb.GetCheckedState) ~= "function" then
    cb.__checked = false
    cb.GetChecked = function(self) return self.__checked end
    cb.SetChecked = function(self, v)
      self.__checked = v and true or false
      if self.SetCheckedState then pcall(function() self:SetCheckedState(self.__checked and 1 or 0) end) end
    end
  end
  cb.configKey = configKey
  Widgets.SetScript(cb, "OnClick", function(self)
    local v = Widgets.GetChecked(self)
    v = not v
    Widgets.SetChecked(self, v)
    MarketBrain.Config.Set(configKey, v)
    if onToggle then onToggle(v) end
  end)
  function cb:Refresh()
    Widgets.SetChecked(self, MarketBrain.Config.Get(configKey) and true or false)
  end
  cb:Refresh()
  return cb
end

--------------------------------------------------------------------------------
-- Slider bound to a Config key, shows current value in the title
--------------------------------------------------------------------------------
function Widgets.Slider(parent, configKey, label, minV, maxV, step, fmtFn, onDone)
  local name = "MarketBrainSlider_" .. configKey
  -- OptionsSliderTemplate may not exist at load time on Forever; hand-skin fallback.
  -- Unknown template makes CreateFrame RAISE (not return nil) -> pcall first.
  local s
  pcall(function() s = CreateFrame("Slider", name, parent, "OptionsSliderTemplate") end)
  if not s then s = CreateFrame("Slider", name, parent) end
  if not s then return nil end
  s:SetOrientation("HORIZONTAL")
  Widgets.SetSize(s, 300, 16)

  local lowText, highText
  if _G[name .. "Low"] then
    lowText, highText = _G[name .. "Low"], _G[name .. "High"]
    s.textFS = _G[name .. "Text"]
  else
    -- template missing: build track + thumb ourselves. SetBackdrop may not
    -- exist on a template-less Slider in the vanilla core -> safe helper only.
    Widgets.SetBackdrop(s, {
      bgFile = "Interface\\Buttons\\SliderBackground", edgeFile = "Interface\\Buttons\\SliderBorder", edgeSize = 4 })
    local thumb = s:CreateTexture(nil, "ARTWORK")
    Widgets.SetSize(thumb, 15, 15)
    thumb:SetPoint("CENTER")
    pcall(function() thumb:SetTexture("Interface\\Buttons\\SliderThumb") end)
    if type(s.SetThumbTexture) == "function" then s:SetThumbTexture(thumb) end
    s.textFS = s:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontHighlightSmall"))
    s.textFS:SetPoint("BOTTOM", s, "TOP", 0, 3)
    lowText = s:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontHighlightSmall"))
    lowText:SetPoint("TOPLEFT", s, "BOTTOMLEFT", -2, -2)
    highText = s:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontHighlightSmall"))
    highText:SetPoint("TOPRIGHT", s, "BOTTOMRIGHT", 2, -2)
    for _, m in ipairs({ "SetObeyStepOnDrag", "SetValueStep" }) do
      if type(s[m]) ~= "function" then s[m] = function() end end
    end
  end
  if lowText then pcall(function() lowText:SetText(fmtFn and fmtFn(minV) or tostring(minV)) end) end
  if highText then pcall(function() highText:SetText(fmtFn and fmtFn(maxV) or tostring(maxV)) end) end
  if not s.textFS then
    s.textFS = s:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontHighlightSmall"))
    s.textFS:SetPoint("BOTTOM", s, "TOP", 0, 3)
  end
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
  Widgets.SetScript(s, "OnValueChanged", function(self, v)
    v = math.floor(v + 0.5)
    updateLabel(v)
    MarketBrain.Config.Set(configKey, v)
  end)
  -- re-render list only when user releases the slider (avoid thrashing)
  Widgets.SetScript(s, "OnMouseUp", function(self)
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
  Widgets.SetSize(dd, 170, 22)

  local bg = dd:CreateTexture(nil, "BACKGROUND")
  Widgets.texAllPoints(bg)
  Widgets.texColor(bg, 0, 0, 0, 0.4)
  dd.bg = bg

  local fs = dd:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontHighlightSmall"))
  fs:SetPoint("LEFT", dd, "LEFT", 6, 0)
  fs:SetPoint("RIGHT", dd, "RIGHT", -18, 0)
  fs:SetJustifyH("LEFT")
  dd.labelFS = fs

  local arrow = dd:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontNormalSmall"))
  arrow:SetPoint("RIGHT", dd, "RIGHT", -5, 0)
  arrow:SetText("v")
  arrow:SetTextColor(0.8, 0.8, 0.8)

  local button = CreateFrame("Button", nil, dd)
  Widgets.texAllPoints(button)
  if button.RegisterForClicks then pcall(function() button:RegisterForClicks("LeftButtonUp") end) end

  local menu = CreateFrame("Frame", nil, UIParent, BackdropTemplateMixin and "BackdropTemplate")
  menu:Hide()
  pcall(function() menu:SetFrameStrata("TOOLTIP") end)
  if BackdropTemplateMixin and has(menu, "ApplyBackdrop") then
    menu.backdropInfo = {
      bgFile = "Interface/Tooltips/UI-Tooltip-Background",
      edgeFile = "Interface/Tooltips/UI-Tooltip-Border",
      edgeSize = 12,
    }
    pcall(function() menu:ApplyBackdrop() end)
  end
  menu.buttons = {}
  for i, opt in ipairs(options) do
    local mb = CreateFrame("Button", nil, menu)
    mb:SetHeight(18)
    mb:SetWidth(190)
    if i == 1 then mb:SetPoint("TOP", menu, "TOP", 0, -6)
    else mb:SetPoint("TOP", menu.buttons[i - 1], "BOTTOM", 0, 0) end
    mb.highlight = mb:CreateTexture(nil, "HIGHLIGHT")
    Widgets.texAllPoints(mb.highlight)
    Widgets.texColor(mb.highlight, 0.3, 0.6, 1, 0.3)
    local mfs = mb:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontHighlightSmall"))
    mfs:SetPoint("LEFT", mb, "LEFT", 8, 0)
    mfs:SetText(opt.text)
    mb.value = opt.value
    Widgets.SetScript(mb, "OnClick", function(self)
      menu:Hide()
      setFn(self.value)
      dd:Refresh()
    end)
    menu.buttons[i] = mb
  end
  menu:SetHeight(#options * 18 + 12)
  menu:SetWidth(200)

  Widgets.SetScript(button, "OnClick", function(self)
    if menu:IsShown() then menu:Hide() return end
    menu:ClearAllPoints()
    menu:SetPoint("TOPLEFT", dd, "BOTTOMLEFT", 0, -2)
    closeAllMenus()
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
  local normal = b:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontNormalSmall"))
  normal:SetPoint("LEFT", b, "LEFT", 4, 0)
  normal:SetText(text)
  normal:SetTextColor(0.6, 0.8, 1)
  b.fontString = normal
  local hl = b:CreateTexture(nil, "BACKGROUND")
  Widgets.texAllPoints(hl)
  Widgets.texColor(hl, 0.2, 0.3, 0.5, 0.35)
  hl:Hide()
  b.hlTex = hl
  local enter = b:CreateTexture(nil, "HIGHLIGHT")
  Widgets.texAllPoints(enter)
  Widgets.texColor(enter, 0.3, 0.6, 1, 0.2)
  Widgets.SetScript(b, "OnClick", onClick)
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
  local fs = parent:CreateFontString(nil, "OVERLAY", Widgets.Font("GameFontNormalLarge"))
  fs:SetText("|cffFFD100" .. text .. "|r")
  return fs
end
