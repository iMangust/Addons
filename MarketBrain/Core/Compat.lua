--------------------------------------------------------------------------------
-- MarketBrain / Core / Compat.lua
--
-- ULTIMATE vanilla-safe compatibility layer for WoW Forever (Interface: 16001).
--
-- This file is loaded FIRST (right after Util.lua) so that EVERY other module
-- -- Core, Scan, Analysis, UI -- can rely on the global `Widgets` table and on
-- safe frame helpers. The Forever core lacks many retail methods
-- (SetSize, Texture:SetColorTexture, SetScript(name,nil), C_Timer, ...), and
-- calling a missing method raises "attempt to call a nil value". Nothing in
-- this file can ever raise: every API touch is guarded by type() checks and
-- pcall().
--------------------------------------------------------------------------------

MarketBrain = MarketBrain or {}
MarketBrain.UI = MarketBrain.UI or {}

local Widgets = MarketBrain.UI.Widgets or {}
MarketBrain.UI.Widgets = Widgets
MarketBrain.Widgets = Widgets   -- namespaced alias used by UI modules

-- CRITICAL: several non-UI modules (AHCompat, AutoBuy, Init, Scanner,
-- VendorCache) reference the bare global `Widgets`. Without this line they
-- crashed with "attempt to index global 'Widgets' (a nil value)" at load time.
_G.Widgets = Widgets

--------------------------------------------------------------------------------
-- Frame creation helpers (never return nil silently without telling us why)
--------------------------------------------------------------------------------

function Widgets.CreateFrame(ftype, name, parent, template)
  if template then
    local ok, f = pcall(CreateFrame, ftype, name, parent, template)
    if ok and f then return f end
  end
  local ok, f = pcall(CreateFrame, ftype, name, parent)
  if ok and f then return f end
  return nil
end

-- Safe OnUpdate/OnEvent/etc handler installer. Vanilla cores reject the
-- two-argument clearing form SetScript(name, nil) with
-- "bad argument #2"; fall back to direct field assignment.
function Widgets.SetScript(obj, name, fn)
  if not obj then return false end
  if fn == nil then
    if not pcall(function() obj:SetScript(name, nil) end) then
      pcall(function() obj[name] = nil end)
    end
    return true
  end
  local ok = pcall(function() obj:SetScript(name, fn) end)
  if not ok then
    pcall(function() obj["MB_" .. name] = fn end)
  end
  return ok
end

function Widgets.ClearScript(obj, name)
  return Widgets.SetScript(obj, name, nil)
end

--------------------------------------------------------------------------------
-- Geometry helpers (SetSize/SetWidth/SetHeight may be absent on some objects)
--------------------------------------------------------------------------------

function Widgets.SetSize(obj, w, h)
  if not obj then return end
  if type(obj.SetWidth) == "function" then pcall(function() obj:SetWidth(w) end) end
  if type(obj.SetHeight) == "function" then pcall(function() obj:SetHeight(h) end) end
  if type(obj.SetSize) == "function" then pcall(function() obj:SetSize(w, h) end) end
end

function Widgets.SetPointSafe(obj, point, relativeTo, relativePoint, x, y)
  if not obj or type(obj.SetPoint) ~= "function" then return false end
  local ok = pcall(function()
    if relativeTo then
      obj:SetPoint(point, relativeTo, relativePoint, x, y)
    else
      obj:SetPoint(point, x, y)
    end
  end)
  if not ok then
    pcall(function() obj:SetPoint(point) end)
  end
  return ok
end

--------------------------------------------------------------------------------
-- Texture coloring (retail uses SetColorTexture; vanilla only has vertex color)
--------------------------------------------------------------------------------

function Widgets.texColor(tex, r, g, b, a)
  if not tex then return end
  if type(tex.SetColorTexture) == "function" then
    if pcall(function() tex:SetColorTexture(r, g, b, a or 1) end) then return end
  end
  if type(tex.SetVertexColor) == "function" then
    pcall(function() tex:SetVertexColor(r, g, b, a or 1) end)
  end
end

function Widgets.texGradient(tex, orient)
  if not tex then return end
  if type(tex.SetGradient) == "function" then
    pcall(function() tex:SetGradient(orient or "VERTICAL",
      CreateGradient(0, 1, 1, 1), CreateGradient(1, 0, 0, 0)) end)
  end
end

--------------------------------------------------------------------------------
-- Backdrop helpers (SetBackdrop exists ONLY on backdrop-capable frames)
--------------------------------------------------------------------------------

function Widgets.SetBackdrop(obj, info)
  if obj and type(obj.SetBackdrop) == "function" then
    pcall(function() obj:SetBackdrop(info) end)
  end
end

function Widgets.SetBackdropColor(obj, r, g, b, a)
  if obj and type(obj.SetBackdropColor) == "function" then
    pcall(function() obj:SetBackdropColor(r, g, b, a) end)
  end
end

function Widgets.SetBackdropBorderColor(obj, r, g, b, a)
  if obj and type(obj.SetBackdropBorderColor) == "function" then
    pcall(function() obj:SetBackdropBorderColor(r, g, b, a) end)
  end
end

--------------------------------------------------------------------------------
-- Show/Hide state (IsShown/GetEffectiveAlpha fallbacks)
--------------------------------------------------------------------------------

function Widgets.Show(obj, show)
  if not obj then return end
  if show then
    pcall(function() obj:Show() end)
  else
    pcall(function() obj:Hide() end)
  end
end

function Widgets.IsVisible(obj)
  if not obj then return false end
  if type(obj.IsShown) == "function" then
    local ok, v = pcall(function() return obj:IsShown() end)
    if ok then return v end
  end
  if type(obj.IsVisible) == "function" then
    local ok, v = pcall(function() return obj:IsVisible() end)
    if ok then return v end
  end
  return false
end

--------------------------------------------------------------------------------
-- Event registration (unknown events raise errors on strict cores)
--------------------------------------------------------------------------------

function Widgets.RegisterEventSafe(obj, event)
  if not obj or type(obj.RegisterEvent) ~= "function" or not event then return false end
  return pcall(function() obj:RegisterEvent(event) end)
end

function Widgets.UnregisterEventSafe(obj, event)
  if not obj or type(obj.UnregisterEvent) ~= "function" or not event then return false end
  return pcall(function() obj:UnregisterEvent(event) end)
end

--------------------------------------------------------------------------------
-- Font resolution (GameFont* objects may be nil before UI loads)
--------------------------------------------------------------------------------

local FONT_CANDIDATES = {
  "GameFontNormal", "GameFontHighlight", "NumberFontNormal",
  "ChatFontNormal", "SystemFont_Tiny",
}

function Widgets.Font(size)
  for _, name in ipairs(FONT_CANDIDATES) do
    local f = _G[name]
    if f then return f end
  end
  return nil
end

function Widgets.CreateText(parent, text, size, color)
  local fs = nil
  if parent and type(parent.CreateFontString) == "function" then
    local ok, r = pcall(function() return parent:CreateFontString(nil, "OVERLAY") end)
    if ok then fs = r end
  end
  if not fs then return nil end
  local font = Widgets.Font(size)
  if font and type(fs.SetFont) == "function" then
    pcall(function() fs:SetFontObject(font) end)
  end
  if color and type(fs.SetTextColor) == "function" then
    pcall(function() fs:SetTextColor(color[1], color[2], color[3], color[4] or 1) end)
  end
  if type(fs.SetText) == "function" then
    pcall(function() fs:SetText(text or "") end)
  end
  return fs
end

--------------------------------------------------------------------------------
-- Tooltip helpers (SetOwner signature differs between cores)
--------------------------------------------------------------------------------

function Widgets.TTSetOwner(tt, owner, anchor)
  if not tt then return false end
  if type(tt.SetOwner) == "function" then
    local ok = pcall(function() tt:SetOwner(owner, anchor or "ANCHOR_RIGHT") end)
    if ok then return true end
  end
  if type(tt.SetParent) == "function" then
    return pcall(function() tt:SetParent(owner) end)
  end
  return false
end

function Widgets.TTLine(tt, left, right)
  if not tt then return end
  if type(tt.AddDoubleLine) == "function" then
    if pcall(function() tt:AddDoubleLine(left, right) end) then return end
  end
  if type(tt.AddLine) == "function" then
    pcall(function() tt:AddLine(tostring(left) .. ((right and " |r" .. tostring(right)) or "")) end)
  end
end

function Widgets.TTHide(tt)
  if tt and type(tt.Hide) == "function" then pcall(function() tt:Hide() end) end
end

--------------------------------------------------------------------------------
-- Timer abstraction (C_Timer is absent on vanilla cores -> OnUpdate driver)
--------------------------------------------------------------------------------

local tasks = {}
local driver = nil

local function ensureDriver()
  if driver then return driver end
  driver = Widgets.CreateFrame("Frame", "MarketBrainTimerDriver")
  if not driver then return nil end
  local acc = 0
  Widgets.SetScript(driver, "OnUpdate", function(self, elapsed)
    for i = #tasks, 1, -1 do
      local t = tasks[i]
      if t.cancelled then
        table.remove(tasks, i)
      else
        t.remain = t.remain - elapsed
        if t.remain <= 0 then
          if t.repeats then
            t.remain = t.remain + t.interval
          else
            table.remove(tasks, i)
          end
          local ok, err = pcall(t.fn)
          if not ok and print then
            print("|cffff5555MarketBrain timer error:|r " .. tostring(err))
          end
        end
      end
    end
  end)
  return driver
end

local function schedule(delaySec, fn, repeats)
  ensureDriver()
  local task = { remain = delaySec or 0.1, fn = fn, repeats = repeats,
                 interval = delaySec or 0.1, cancelled = false }
  table.insert(tasks, task)
  return { Cancel = function(self) self.task.cancelled = true end, task = task }
end

function Widgets.After(delaySec, fn)
  if type(fn) ~= "function" then return nil end
  if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
    if pcall(C_Timer.After, delaySec, fn) then return nil end
  end
  return schedule(delaySec, fn, false)
end

function Widgets.NewTicker(intervalSec, fn)
  if type(fn) ~= "function" then return nil end
  if type(C_Timer) == "table" and type(C_Timer.NewTicker) == "function" then
    local ok, handle = pcall(C_Timer.NewTicker, intervalSec, fn)
    if ok and handle then return handle end
  end
  return schedule(math.max(intervalSec or 1, 0.1), fn, true)
end

if not MarketBrain.C then
  MarketBrain.C = { After = Widgets.After, NewTicker = Widgets.NewTicker }
end

--------------------------------------------------------------------------------
-- Misc safe utilities
--------------------------------------------------------------------------------

function Widgets.playSound(name)
  if type(PlaySoundFile) == "function" then
    pcall(PlaySoundFile, name)
  elseif type(PlaySound) == "function" then
    pcall(PlaySound, name)
  end
end

function Widgets.copyTable(src)
  local dst = {}
  if type(src) ~= "table" then return dst end
  for k, v in pairs(src) do
    if type(v) == "table" then dst[k] = Widgets.copyTable(v) else dst[k] = v end
  end
  return dst
end
