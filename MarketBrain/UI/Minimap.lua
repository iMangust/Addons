-- MarketBrain minimap button (LibMapCoord is embedded by Auctionator; we ship
-- our own tiny fallback using LibStub + a click-to-toggle button).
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
  btn:SetSize(32, 32)

  -- Visible textured background so the button is unmistakable even without an
  -- icon asset (WoW Forever may lack Interface/Compartment/LargeIcon-Auctionator).
  local bg = btn:CreateTexture(nil, "BACKGROUND")
  bg:SetPoint("CENTER", btn, "CENTER")
  bg:SetSize(36, 36)
  bg:SetTexture("Interface/Buttons/Ui-SmallPet-Battleground")
  bg:SetVertexColor(0.2, 0.8, 1)

  local normal = btn:CreateTexture(nil, "ARTWORK")
  normal:SetAllPoints(btn)
  normal:SetTexture("Interface/MINIMAP/UI-Minimap-Background")
  btn:SetNormalTexture(normal)

  local pushed = btn:CreateTexture(nil, "ARTWORK")
  pushed:SetAllPoints(btn)
  pushed:SetTexture("Interface/MINIMAP/UI-Minimap-Background")
  pushed:SetVertexColor(0.6, 0.6, 0.6)
  btn:SetPushedTexture(pushed)

  local label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  label:SetPoint("CENTER", btn, "CENTER")
  label:SetText("MB")
  label:SetTextColor(1, 1, 1)

  local highlight = btn:CreateTexture(nil, "OVERLAY")
  highlight:SetPoint("CENTER", btn, "CENTER")
  highlight:SetSize(48, 48)
  highlight:SetTexture("Interface/MINIMAP/UI-Minimap-ZoomButton-Highlight")
  highlight:SetBlendMode("ADD")
  highlight:Hide()
  btn:SetHighlightTexture(highlight)
  btn:SetScript("OnLeave", function(self)
    if self.__hl then self.__hl:Hide() end
  end)
  btn:RegisterForClicks("LeftButtonUp")
  btn:SetScript("OnClick", function()
    if MarketBrain.UI.Toggle then MarketBrain.UI.Toggle() end
  end)
  btn:SetScript("OnEnter", function(self)
    if self.__hl then self.__hl:Show() end
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("MarketBrain", 0.2, 0.8, 1)
    GameTooltip:AddLine("Открыть агрегатор сделок", 1, 1, 1)
    GameTooltip:AddLine("/mb — команды аддона", 0.6, 0.6, 0.6)
    GameTooltip:Show()
  end)
  btn:SetScript("OnLeave", function(self)
    if self.__hl then self.__hl:Hide() end
    GameTooltip:Hide()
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
