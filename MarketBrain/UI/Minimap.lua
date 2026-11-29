-- MarketBrain minimap button (LibMapCoord is embedded by Auctionator; we ship
-- our own tiny fallback using LibStub + a click-to-toggle button).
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
MarketBrain.Minimap = {}
local Minimap = MarketBrain.Minimap

local frame, icon

function Minimap.Init()
  if frame then return end

  -- Prefer an existing minimap-button library so users can reposition us
  local lib = nil
  if _G.LibStub then
    lib = LibStub("LibDBIcon-1.0", true)
  end

  -- NOTE: WoW Forever (TBC-era API) has no "UIToggleButtonTemplate" — inheriting
  -- it throws "Couldn't find inherited node". Create a plain frame instead.
  local btn = CreateFrame("Button", "MarketBrainMinimapButton", _G.Minimap or UIParent)
  if not btn then return end
  MB_SetSize(btn, 32, 32)

  -- Visible textured background so the button is unmistakable even without an
  -- icon asset (WoW Forever may lack Interface/Compartment/LargeIcon-Auctionator).
  local bg = (btn.CreateTexture) and btn:CreateTexture(nil, "BACKGROUND")
  if bg then
    pcall(function() bg:SetPoint("CENTER", btn, "CENTER") end)
    MB_SetSize(bg, 36, 36)
    pcall(function() bg:SetTexture("Interface/Buttons/Ui-SmallPet-Battleground") end)
    pcall(function() bg:SetVertexColor(0.2, 0.8, 1) end)
  end

  local normal = (btn.CreateTexture) and btn:CreateTexture(nil, "ARTWORK")
  normal:SetAllPoints(btn)
  normal:SetTexture("Interface/MINIMAP/UI-Minimap-Background")
  pcall(function() btn:SetNormalTexture(normal) end)

  local pushed = btn:CreateTexture(nil, "ARTWORK")
  pushed:SetAllPoints(btn)
  pushed:SetTexture("Interface/MINIMAP/UI-Minimap-Background")
  pushed:SetVertexColor(0.6, 0.6, 0.6)
  pcall(function() btn:SetPushedTexture(pushed) end)

  -- vanilla-safe font name (NumberFontNormalLarge exists on the 1.x core;
  -- still wrapped in pcall with a no-template fallback just in case)
  local ok, label = pcall(function()
    return btn:CreateFontString(nil, "OVERLAY", "NumberFontNormalLarge")
  end)
  if not ok or not label then
    label = btn:CreateFontString(nil, "OVERLAY")
    if label and label.SetFont then
      pcall(function() label:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", 12) end)
    end
  end
  if not label then return btn end
  label:SetPoint("CENTER", btn, "CENTER")
  label:SetText("MB")
  label:SetTextColor(1, 1, 1)

  local highlight = btn:CreateTexture(nil, "OVERLAY")
  highlight:SetPoint("CENTER", btn, "CENTER")
  MB_SetSize(highlight, 48, 48)
  highlight:SetTexture("Interface/MINIMAP/UI-Minimap-ZoomButton-Highlight")
  highlight:SetBlendMode("ADD")
  highlight:Hide()
  pcall(function() btn:SetHighlightTexture(highlight) end)
  Widgets.SetScript(btn, "OnLeave", function(self)
    if self.__hl then self.__hl:Hide() end
  end)
  if btn.RegisterForClicks then pcall(function() btn:RegisterForClicks("LeftButtonUp") end) end
  Widgets.SetScript(btn, "OnClick", function()
    if MarketBrain.UI.Toggle then MarketBrain.UI.Toggle() end
  end)
  Widgets.SetScript(btn, "OnEnter", function(self)
    if self.__hl then self.__hl:Show() end
    local W = MarketBrain.Widgets
    local tt = (type(GameTooltip) == "table") and GameTooltip or nil
    if not W or not tt then return end
    if not W.TTSetOwner(tt, self, "ANCHOR_LEFT") then return end
    W.TTClear(tt)
    W.TTLine(tt, "MarketBrain", 0.2, 0.8, 1)
    W.TTLine(tt, "Открыть агрегатор сделок", 1, 1, 1)
    W.TTLine(tt, "/mb — команды аддона", 0.6, 0.6, 0.6)
    W.TTShow(tt)
  end)
  Widgets.SetScript(btn, "OnLeave", function(self)
    if self.__hl then self.__hl:Hide() end
    if MarketBrain.Widgets then MarketBrain.Widgets.TTHide((type(GameTooltip)=="table") and GameTooltip or nil) end
  end)
  btn.__hl = highlight

  -- position around the minimap (classic drag-less default: bottom-left of it).
  -- Anchor to Minimap only when it actually exists; otherwise park at top-right.
  if _G.Minimap then
    local radius = (_G.Minimap:GetWidth() or 148) / 2 + 5
    local angle = math.rad(225)
    btn:SetPoint("CENTER", _G.Minimap, "CENTER",
      math.cos(angle) * radius, math.sin(angle) * radius)
  else
    btn:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -64, -120)
  end

  if lib and _G.LibStub and LibStub("LibMapCoord", true) == nil then
    -- register with LibDBIcon only if a data provider exists (no-op otherwise)
  end

  frame = btn
  Minimap.Button = btn
end

function Minimap.Toggle()
  if not frame then Minimap.Init() end
  if frame then if frame:IsShown() then frame:Hide() else frame:Show() end end
end

return Minimap
