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

  local btn = CreateFrame("Button", "MarketBrainMinimapButton", _G.Minimap, "UIToggleButtonTemplate")
  btn:SetSize(32, 32)
  btn:SetNormalTexture("Interface/Compartment/LargeIcon-Auctionator")
  btn:GetNormalTexture():SetAllPoints(btn)
  btn:SetHighlightTexture("Interface/MINIMAP/UI-Minimap-ZoomButton-Highlight")
  btn:RegisterForClicks("LeftButtonUp")
  btn:SetScript("OnClick", function()
    if MarketBrain.UI.Toggle then MarketBrain.UI.Toggle() end
  end)
  btn.tooltipText = "MarketBrain — выгодные сделки"
  btn:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("MarketBrain", 0.2, 0.8, 1)
    GameTooltip:AddLine("Открыть агрегатор сделок", 1, 1, 1)
    GameTooltip:AddLine("/mb — команды аддона", 0.6, 0.6, 0.6)
    GameTooltip:Show()
  end)
  btn:SetScript("OnLeave", function() GameTooltip:Hide() end)

  -- position around the minimap (classic drag-less default: bottom-left of it)
  local radius = _G.Minimap:GetWidth() / 2 + 5
  local angle = math.rad(225)
  btn:SetPoint("CENTER", _G.Minimap, "CENTER",
    math.cos(angle) * radius, math.sin(angle) * radius)

  if lib and _G.LibStub and LibStub("LibMapCoord", true) == nil then
    -- register with LibDBIcon only if a data provider exists (no-op otherwise)
  end

  frame = btn
  Minimap.Button = btn
end

function Minimap.Toggle()
  if not frame then Minimap.Init() end
  if frame then frame:SetShown(not frame:IsShown()) end
end

return Minimap
