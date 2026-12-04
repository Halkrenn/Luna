--[[ Luna - Arrow.lua
  Luna's own on-screen arrow (like other guide addons have). It always points
  at your NEXT STEP, with the distance and the step name under it. It works
  with or without WaypointUI (WaypointUI is the separate map/3D waypoint).

    * Drag it with the left mouse button to move it (position is saved).
    * Right-click it to hide it.  /luna pointer  or the minimap menu brings it back.
    * Green = you're facing the right way, yellow = a bit off, red = turn around.
    * Size: scroll the mouse wheel over the arrow (Shift + wheel = text
      size), or Luna menu -> "Arrow & text size" (sliders), or
      /luna pointer size 40  and  /luna pointer text 80.
    * Look: Luna menu -> "Arrow style", or /luna pointer style.

  How it points: we take your position and the target's position, work out
  which way is "north" and "east" from the map itself, then compare that with
  the way your character faces (GetPlayerFacing: 0 = north, counter-clockwise).

  It needs to turn smoothly, so it uses an OnUpdate script - but throttled to
  20 times a second, and only while the arrow is visible. The work done each
  time is a few small calculations.
]]
local _, Luna = ...
local A = {}
Luna.Arrow = A

local UPDATE_EVERY = 0.05   -- seconds between redraws (20 per second)
local ARRIVED_YARDS = 8     -- closer than this: show "here" instead of the arrow
local IN_AREA_YARDS = 40    -- kill/collect steps: this close to ANY spawn = "in the area"
local LEAVE_AREA_YARDS = 90 -- ...and you only count as "left" beyond this
local frame

-- Arrow looks. Luna's own pictures live in Luna\Media (128x128, white so
-- they can be tinted green/yellow/red). "classic" is the game's minimap arrow
-- (small picture, so it looks blurry when drawn big).
local MEDIA = "Interface\\AddOns\\Luna\\Media\\"
A.STYLES = {
  { key = "luna",    name = "Luna Compass", file = MEDIA .. "ArrowLuna.tga" },
  { key = "nav",     name = "Navigation",   file = MEDIA .. "ArrowNav.tga" },
  { key = "chevron", name = "Chevron",      file = MEDIA .. "ArrowChevron.tga" },
  { key = "dart",    name = "Dart",         file = MEDIA .. "ArrowDart.tga" },
  { key = "classic", name = "Classic",      file = "Interface\\Minimap\\MinimapArrow" },
}
A.MIN_SIZE, A.MAX_SIZE, A.SIZE_STEP = 16, 128, 2 -- arrow size in pixels
A.MIN_TEXT, A.MAX_TEXT, A.TEXT_STEP = 50, 200, 5  -- text size, percent of normal

local function find(list, key)
  for i, v in ipairs(list) do if v.key == key then return v, i end end
  return list[1], 1
end
function A.StyleName() return find(A.STYLES, Luna.db.arrowFrame.style).name end
local function currentSize()
  local n = tonumber(Luna.db.arrowFrame.size) or 64
  return math.max(A.MIN_SIZE, math.min(A.MAX_SIZE, n))
end
function A.SizeName() return currentSize() .. " px" end
local function currentText()
  local n = tonumber(Luna.db.arrowFrame.textSize) or 100
  return math.max(A.MIN_TEXT, math.min(A.MAX_TEXT, n))
end
function A.TextSizeName() return currentText() .. "%" end

local toWorld = function(...) return Luna.Locate.ToWorld(...) end
local Clean = function(v) return Luna.API and Luna.API.Clean and Luna.API.Clean(v) or v end

-- Your map + map position (0..1), lightweight version for 20x a second.
local function playerMapPos()
  if not (C_Map and C_Map.GetBestMapForUnit and C_Map.GetPlayerMapPosition) then return nil end
  local ok, mapID = pcall(C_Map.GetBestMapForUnit, "player")
  mapID = ok and Clean(mapID) or nil
  if not mapID then return nil end
  local ok2, pos = pcall(C_Map.GetPlayerMapPosition, mapID, "player")
  if not ok2 or not pos or Luna.API.IsSecret(pos) then return nil end
  local ok3, x, y = pcall(pos.GetXY, pos)
  if not ok3 then return nil end
  x, y = Clean(x), Clean(y)
  if not x or not y then return nil end
  return mapID, x, y
end

-- For each map: the world-space direction of "east" and "south" on that map.
-- Worked out once per map from three points, so we never have to know how the
-- game's world X/Y axes are oriented.
local axesCache = {}
local function mapAxes(mapID)
  local a = axesCache[mapID]
  if a == nil then
    a = false
    local c0, x0, y0 = toWorld(mapID, 0.5, 0.5)
    local c1, x1, y1 = toWorld(mapID, 0.6, 0.5) -- a bit to the east
    local c2, x2, y2 = toWorld(mapID, 0.5, 0.6) -- a bit to the south
    if c0 and c1 and c2 then
      local ex, ey, sx, sy = x1 - x0, y1 - y0, x2 - x0, y2 - y0
      local el, sl = math.sqrt(ex * ex + ey * ey), math.sqrt(sx * sx + sy * sy)
      if el > 0 and sl > 0 then a = { ex = ex / el, ey = ey / el, sx = sx / sl, sy = sy / sl } end
    end
    axesCache[mapID] = a
  end
  return a or nil
end

-- You right now: map, world position and facing (worked out once per redraw).
local function playerNow()
  local mapID, px, py = playerMapPos()
  if not mapID then return nil end
  local c, wx, wy = toWorld(mapID, px, py)
  if not c then return nil end
  return { mapID = mapID, c = c, x = wx, y = wy, facing = GetPlayerFacing and Clean(GetPlayerFacing()) }
end

-- The target's spot(s) in world yards. A kill/collect step has a whole spawn
-- area (target.area, up to 40 spots); other steps have one spot. Cached per
-- target, so the 40 conversions happen once, not 20 times a second.
local areaFor, areaWorld
local function worldSpots(t)
  if t ~= areaFor then
    areaFor, areaWorld = t, {}
    for _, p in ipairs(t.area or { t }) do
      local c, x, y = toWorld(p.mapID, p.x, p.y)
      if c then areaWorld[#areaWorld + 1] = { c = c, x = x, y = y } end
    end
  end
  return areaWorld
end

-- Nearest spot of the target. Returns: angle to turn the arrow (radians,
-- counter-clockwise; nil if unknown), yards (nil = other continent / no data).
local function direction(me, t)
  local best, bestD
  for _, s in ipairs(worldSpots(t)) do
    if s.c == me.c then
      local d = (s.x - me.x) ^ 2 + (s.y - me.y) ^ 2
      if not bestD or d < bestD then best, bestD = s, d end
    end
  end
  if not best then return nil end
  local dx, dy = best.x - me.x, best.y - me.y
  local yards = math.sqrt(bestD)
  local ax = mapAxes(me.mapID)
  if not ax or not me.facing then return nil, yards end
  local east = dx * ax.ex + dy * ax.ey
  local north = -(dx * ax.sx + dy * ax.sy)
  local bearing = math.atan2(-east, north) -- counter-clockwise from north, like facing
  return bearing - me.facing, yards
end

-- "\nMobs there: Lv 24-26" for kill/collect steps, coloured like quest levels
-- (green easy ... red too strong). "?" = level from QuestieDB, not seen in game
-- yet (WoW: Forever changed some mobs; Luna learns real levels as you see them).
-- "there" while travelling, "here" once you're in the area.
-- Cached per target so it isn't redone 20x a second.
local mobCacheTarget, mobCacheText
local function mobText(step, t, here)
  if step.kind ~= "objective" then return "" end
  if t ~= mobCacheTarget then
    -- (Not "a and f()": "and" keeps only f's FIRST result, which lost hi.)
    local lo, hi, guessed
    if Luna.Questie.MobLevelsAt then lo, hi, guessed = Luna.Questie.MobLevelsAt(t) end
    local text = ""
    if lo and hi then
      local col = ({ red = "ff4040", orange = "ff8020", yellow = "ffff00", green = "40c040", grey = "a0a0a0" })[
        Luna.QuestColor(hi, Luna.PlanLevel())] or "ffffff"
      text = ("\n|cff%s%%s: Lv %s%s|r"):format(col, lo == hi and lo or (lo .. "-" .. hi), guessed and "?" or "")
    end
    mobCacheTarget, mobCacheText = t, text
  end
  if mobCacheText == "" then return "" end
  return mobCacheText:format(here and "Mobs here" or "Mobs there")
end

local entCacheTarget, entCacheStep, entCacheIn, entCacheAt, entCacheVal
local progCacheStep, progCacheText, progCacheArea, progCacheAt, progCacheLines
local hintCacheKey, hintCacheVal

local function cachedEntrance(t, step)
  local now = GetTime and GetTime() or 0
  local indoors = (IsIndoors and IsIndoors()) and true or false
  if entCacheTarget == t and entCacheStep == step and entCacheIn == indoors and (now - (entCacheAt or 0)) < 0.5 then
    return entCacheVal
  end
  entCacheTarget, entCacheStep, entCacheIn, entCacheAt = t, step, indoors, now
  entCacheVal = Luna.Locate and Luna.Locate.ResolveEntrance and Luna.Locate.ResolveEntrance(t, step) or nil
  return entCacheVal
end

local function cachedProgress(step, isArea)
  if not (isArea and Luna.Steps and Luna.Steps.ProgressLines) then return nil end
  local now = GetTime and GetTime() or 0
  local txt = step and step.text
  if progCacheStep == step and progCacheText == txt and progCacheArea == isArea and (now - (progCacheAt or 0)) < 1.0 then
    return progCacheLines
  end
  progCacheStep, progCacheText, progCacheArea, progCacheAt = step, txt, isArea, now
  progCacheLines = Luna.Steps.ProgressLines(step, 2)
  return progCacheLines
end

local function draw(self)

  local step = Luna.state.steps and Luna.state.steps[1]
  local t = step and step.target
  if not t then
    self.inArea = nil
    self.arrow:Hide(); self.here:Hide()
    if step and step.kind == "use_item" then
      self.dist:SetText("|cff40ff40In your bags|r")
      self.title:SetText((step.text or "") .. (step.note and ("\n|cffcccccc" .. step.note .. "|r") or ""))
    else
      self.dist:SetText(step and step.useHearth and "|cff66ccffuse your Hearthstone|r" or "|cff888888no location|r")
      self.title:SetText(step and step.text or "|cff888888Nothing to do|r")
    end
    return
  end
  local ent = cachedEntrance(t, step)
  local navT = ent or t
  local me = playerNow()
  local angle, yards
  if me then angle, yards = direction(me, navT) end
  -- Kill/collect steps: you're "in the area" while you're near ANY spawn of the
  -- camp. Once in, you stay in until you're clearly out (no flicker at the edge).
  local isArea = (step.kind == "objective") and not ent
  local stepKey = (step.quest and step.quest.questID or "?") .. step.kind
  if not isArea or not yards then
    self.inArea = nil
  elseif yards <= IN_AREA_YARDS then
    self.inArea = stepKey
  elseif yards > LEAVE_AREA_YARDS or self.inArea ~= stepKey then
    self.inArea = nil
  end
  local title = step.text .. mobText(step, t, self.inArea == stepKey)
  if ent then
    title = title .. "\n|cff66ccffEnter " .. (ent.entranceKind or "cave") .. ": " .. (ent.entranceName or "entrance") .. "|r"
  elseif self.inArea ~= stepKey and Luna.Locate and Luna.Locate.CaveHint then
    local ck = stepKey .. ":" .. tostring(t)
    if hintCacheKey ~= ck then
      hintCacheKey = ck
      hintCacheVal = Luna.Locate.CaveHint(step, t) or false
    end
    if hintCacheVal then title = title .. "\n|cff66ccff(" .. hintCacheVal .. ")|r" end
  end
  local prog = cachedProgress(step, isArea)
  if prog and #prog > 0 then
    title = title .. "\n|cffcccccc" .. table.concat(prog, "\n") .. "|r"
  end
  self.title:SetText(title)
  if not yards then
    self.arrow:Hide(); self.here:Hide()
    self.dist:SetText(me and "|cff888888other continent|r" or "|cff888888position unknown|r")
    return
  end
  if (isArea and self.inArea == stepKey) or (not isArea and yards < ARRIVED_YARDS) then
    self.arrow:Hide(); self.here:Show()
    self.dist:SetText(isArea and "|cff40ff40In the area|r" or "|cff40ff40You're here|r")
    return
  end
  self.here:Hide()
  self.dist:SetText(("%d yd"):format(yards))
  if not angle then self.arrow:Hide(); return end
  self.arrow:Show()
  self.arrow:SetRotation(angle)
  -- colour: how far off are you? (0 = straight ahead, pi = behind you)
  local off = math.abs(((angle + math.pi) % (2 * math.pi)) - math.pi)
  if off < 0.35 then self.arrow:SetVertexColor(0.3, 1, 0.3)
  elseif off < 1.6 then self.arrow:SetVertexColor(1, 0.85, 0.2)
  else self.arrow:SetVertexColor(1, 0.3, 0.3) end
end

-- Runs 20x a second, so it is protected: if drawing ever fails, the error is
-- logged ONCE (/luna errors) and the arrow pauses for 5 seconds instead of
-- throwing 20 errors a second at the game.
local failCount = 0
local function update(self, elapsed)
  self.wait = (self.wait or 0) - elapsed
  if self.wait > 0 then return end
  self.wait = UPDATE_EVERY
  local ok, err = pcall(draw, self)
  if not ok then
    failCount = failCount + 1
    if failCount == 1 then Luna.LogError("on-screen arrow", err) end
    self.wait = 5
    self.arrow:Hide()
    self.dist:SetText("|cffff5555arrow error - /luna errors|r")
  end
end

function A.Create()
  if frame then return end
  frame = CreateFrame("Frame", "LunaArrowFrame", UIParent)
  frame:SetSize(120, 110)
  frame:SetFrameStrata("MEDIUM")
  frame:SetClampedToScreen(true)
  frame:SetMovable(true)
  frame:EnableMouse(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", function(self) self:StartMoving() end)
  frame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local x, y = self:GetCenter()
    Luna.db.arrowFrame.x, Luna.db.arrowFrame.y = x, y
  end)
  -- Mouse wheel over the arrow: bigger / smaller. Hold Shift: the text instead.
  frame:EnableMouseWheel(true)
  frame:SetScript("OnMouseWheel", function(_, delta)
    if IsShiftKeyDown() then A.SetTextSize(currentText() + delta * A.TEXT_STEP)
    else A.SetArrowSize(currentSize() + delta * 4) end
  end)
  frame:SetScript("OnMouseUp", function(_, button)
    if button == "RightButton" then
      A.SetShown(false)
      Luna.Print("Luna arrow hidden. /luna pointer or the minimap menu brings it back.")
    end
  end)

  -- The arrow picture (points up; turned with SetRotation). Look/size: A.Apply.
  frame.arrow = frame:CreateTexture(nil, "ARTWORK")
  frame.arrow:SetPoint("TOP", 0, 0)
  -- Keep the picture smooth while it turns (no snapping to screen pixels).
  -- These exist in modern clients; checked first so older ones don't error.
  if frame.arrow.SetSnapToPixelGrid then pcall(frame.arrow.SetSnapToPixelGrid, frame.arrow, false) end
  if frame.arrow.SetTexelSnappingBias then pcall(frame.arrow.SetTexelSnappingBias, frame.arrow, 0) end
  frame.here = frame:CreateTexture(nil, "ARTWORK") -- green check mark when you've arrived
  frame.here:SetTexture("Interface\\RaidFrame\\ReadyCheck-Ready")
  frame.here:SetPoint("CENTER", frame.arrow, "CENTER")
  frame.here:Hide()
  frame.dist = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
  frame.dist:SetPoint("TOP", frame.arrow, "BOTTOM", 0, -5) -- a little air under the arrow
  frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  frame.title:SetPoint("TOP", frame.dist, "BOTTOM", 0, -4)
  frame.title:SetWordWrap(true)
  -- Remember the normal fonts, so the text size setting can scale from them.
  for _, fs in ipairs({ frame.dist, frame.title }) do
    local file, size, flags = fs:GetFont()
    fs.baseFont = file and { file, size or 12, flags } or nil
  end
  A.Apply()

  local p = Luna.db.arrowFrame
  frame:ClearAllPoints()
  if p.x and p.y then frame:SetPoint("CENTER", UIParent, "BOTTOMLEFT", p.x, p.y)
  else frame:SetPoint("TOP", UIParent, "TOP", 0, -120) end
  frame:SetScale(Luna.db.panel.scale or 1)

  frame:SetScript("OnUpdate", update) -- only runs while the frame is shown
  frame:SetShown(p.show)
end

function A.SetShown(show)
  Luna.db.arrowFrame.show = show and true or false
  if frame then frame:SetShown(Luna.db.arrowFrame.show) end
end

function A.Toggle() A.SetShown(not Luna.db.arrowFrame.show) end

function A.ApplyScale()
  if frame then frame:SetScale(Luna.db.panel.scale or 1) end
end

function A.Reset()
  if not frame then return end
  A.ApplyScale()
  A.Apply()
  frame:ClearAllPoints()
  local p = Luna.db.arrowFrame
  if p.x and p.y then frame:SetPoint("CENTER", UIParent, "BOTTOMLEFT", p.x, p.y)
  else frame:SetPoint("TOP", UIParent, "TOP", 0, -120) end
  frame:SetShown(p.show)
  if A.slider and A.slider:IsShown() then A.slider.UpdateFromDB() end
end

-- Puts the saved look and size on the arrow.
function A.Apply()
  if not frame then return end
  local style = find(A.STYLES, Luna.db.arrowFrame.style)
  local size = currentSize()
  frame.arrow:SetTexture(style.file)
  frame.arrow:SetSize(size, size)
  frame.here:SetSize(size * 0.62, size * 0.62)
  local pct = currentText() / 100
  for _, fs in ipairs({ frame.dist, frame.title }) do
    local f = fs.baseFont
    if f then pcall(fs.SetFont, fs, f[1], math.floor(f[2] * pct + 0.5), f[3]) end
  end
  frame.title:SetWidth(240 * math.max(1, pct)) -- bigger text gets a wider line
  frame:SetSize(math.max(120, size + 40), size + 52)
end

-- Menu / slash: step to the next look (wraps around), and say which.
function A.NextStyle()
  local _, i = find(A.STYLES, Luna.db.arrowFrame.style)
  Luna.db.arrowFrame.style = A.STYLES[i % #A.STYLES + 1].key
  A.Apply()
  Luna.Print("Arrow style: " .. A.StyleName())
end
-- Set the arrow size in pixels (kept between MIN_SIZE and MAX_SIZE).
function A.SetArrowSize(n)
  n = math.floor((tonumber(n) or 64) / A.SIZE_STEP + 0.5) * A.SIZE_STEP
  Luna.db.arrowFrame.size = math.max(A.MIN_SIZE, math.min(A.MAX_SIZE, n))
  A.Apply()
  if A.slider and A.slider:IsShown() then A.slider.UpdateFromDB() end
end

-- Set the text size (percent of normal, kept between MIN_TEXT and MAX_TEXT).
function A.SetTextSize(n)
  n = math.floor((tonumber(n) or 100) / A.TEXT_STEP + 0.5) * A.TEXT_STEP
  Luna.db.arrowFrame.textSize = math.max(A.MIN_TEXT, math.min(A.MAX_TEXT, n))
  A.Apply()
  if A.slider and A.slider:IsShown() then A.slider.UpdateFromDB() end
end

-- One labelled slider row: "Arrow size: 40 px" + the bar. Plain frames, no templates.
local function sliderRow(w, top, minV, maxV, step, get, set, labelText)
  local label = w:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  label:SetPoint("TOPLEFT", 10, top)
  local s = CreateFrame("Slider", nil, w)
  s:SetOrientation("HORIZONTAL")
  s:SetPoint("TOPLEFT", 12, top - 18)
  s:SetPoint("TOPRIGHT", -12, top - 18)
  s:SetHeight(16)
  s:SetMinMaxValues(minV, maxV)
  s:SetValueStep(step)
  if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end
  local track = s:CreateTexture(nil, "BACKGROUND")
  track:SetPoint("LEFT"); track:SetPoint("RIGHT"); track:SetHeight(4)
  track:SetColorTexture(1, 1, 1, 0.18)
  s:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
  s:EnableMouseWheel(true)
  s:SetScript("OnMouseWheel", function(_, delta) set(get() + delta * step) end)
  s:SetScript("OnValueChanged", function(_, value)
    if w.updating then return end
    set(value)
  end)
  return function() -- refresh this row from the saved setting
    s:SetValue(get())
    label:SetText(labelText())
  end
end

-- A small window with sliders for the arrow size and the text size
-- (Luna menu -> Arrow & text size). Esc or "x" closes it; drag it to move it.
function A.ShowSizeSlider()
  local w = A.slider
  if not w then
    w = CreateFrame("Frame", "LunaArrowSizeWindow", UIParent)
    w:SetSize(240, 104)
    w:SetFrameStrata("DIALOG")
    w:SetClampedToScreen(true)
    w:EnableMouse(true)
    w:SetMovable(true)
    w:RegisterForDrag("LeftButton")
    w:SetScript("OnDragStart", w.StartMoving)
    w:SetScript("OnDragStop", w.StopMovingOrSizing)
    local bg = w:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0.06, 0.05, 0.10, 0.92)
    local edge = w:CreateTexture(nil, "BORDER") -- thin purple line on top, like the panel
    edge:SetPoint("TOPLEFT"); edge:SetPoint("TOPRIGHT"); edge:SetHeight(2)
    edge:SetColorTexture(0.55, 0.40, 0.95, 1)

    local close = CreateFrame("Button", nil, w)
    close:SetSize(20, 20)
    close:SetPoint("TOPRIGHT", -4, -4)
    local cx = close:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    cx:SetPoint("CENTER"); cx:SetText("x")
    close:SetScript("OnClick", function() w:Hide() end)

    local rows = {
      sliderRow(w, -9, A.MIN_SIZE, A.MAX_SIZE, A.SIZE_STEP, currentSize, A.SetArrowSize,
        function() return "Arrow size: |cffd8c4ff" .. A.SizeName() .. "|r" end),
      sliderRow(w, -55, A.MIN_TEXT, A.MAX_TEXT, A.TEXT_STEP, currentText, A.SetTextSize,
        function() return "Text size: |cffd8c4ff" .. A.TextSizeName() .. "|r" end),
    }
    function w.UpdateFromDB()
      w.updating = true
      for _, refresh in ipairs(rows) do refresh() end
      w.updating = false
    end
    table.insert(UISpecialFrames, "LunaArrowSizeWindow") -- Esc closes it
    A.slider = w
  end
  w:ClearAllPoints()
  if frame and frame:IsShown() then w:SetPoint("TOP", frame, "BOTTOM", 0, -60)
  else w:SetPoint("CENTER", UIParent, "CENTER", 0, 100) end
  w.UpdateFromDB()
  w:Show()
end
