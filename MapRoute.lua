--[[ Luna - MapRoute.lua
  Draws Luna's planned route directly on the World Map as compact circular
  numbered badges (1, 2, 3...) connected by smooth route lines.
    * Works on both zone maps and zoomed-out continent maps.
    * Scales cleanly with World Map zoom without lines detaching.
    * Hover a number to see the quest, zone, distance, and notes.
    * Shift-click a number to skip that quest for this session.
  Uses a plain non-secure overlay on WorldMapFrame's canvas so it never
  touches WorldMapFrame.dataProviders or causes taint.
]]
local _, Luna = ...
local M = {}
Luna.MapRoute = M

local MAX_PINS = 15
local OVERLAP_DIST = 0.017
local overlay, canvas, lineFrame, playerAnchor, activeHalo
local pins, coreLines, casingLines = {}, {}, {}
local lastScale = 1

local function getCanvas()
  local wm = rawget(_G, "WorldMapFrame")
  if not wm then return nil end
  if wm.GetCanvas then
    local ok, c = pcall(wm.GetCanvas, wm)
    if ok and c then return c end
  end
  return wm.ScrollContainer and wm.ScrollContainer.Child or nil
end

local function canvasScale()
  local wm = rawget(_G, "WorldMapFrame")
  local sc = wm and wm.ScrollContainer
  if sc and sc.GetCanvasScale then
    local ok, s = pcall(sc.GetCanvasScale, sc)
    if ok and type(s) == "number" and s > 0 then return s end
  end
  return 1
end

local function projectTarget(target, viewMapID)
  if not (target and target.mapID and target.x and target.y and viewMapID) then return nil end
  if target.mapID == viewMapID then
    if target.x >= 0 and target.x <= 1 and target.y >= 0 and target.y <= 1 then
      return target.x, target.y
    end
    return nil
  end
  if not (C_Map and C_Map.GetMapPosFromWorldPos and CreateVector2D) then return nil end
  local c, wx, wy = Luna.Locate.ToWorld(target.mapID, target.x, target.y)
  if not c then return nil end
  local ok, _, pos = pcall(C_Map.GetMapPosFromWorldPos, c, CreateVector2D(wx, wy), viewMapID)
  if not ok or not pos or not pos.GetXY then return nil end
  local ok2, px, py = pcall(pos.GetXY, pos)
  px = ok2 and Luna.API.Clean(px) or nil
  py = ok2 and Luna.API.Clean(py) or nil
  if px and py and px >= 0 and px <= 1 and py >= 0 and py <= 1 then
    return px, py
  end
  return nil
end

local function stepColors(step, idx)
  if idx == 1 then return 1.00, 0.85, 0.25, 1 end -- bright gold highlight for #1
  if step.isClass or step.isDungeonChain then return 0.72, 0.52, 1.00, 1 end -- purple
  if step.kind == "turnin" or step.kind == "turnin_later" then return 0.25, 0.95, 0.35, 1 end -- green
  if step.kind == "pickup" or step.kind == "travel" or step.kind == "train" then return 0.35, 0.80, 1.00, 1 end -- sky blue
  if step.isTough or step.section == "wait" then return 1.00, 0.52, 0.18, 1 end -- orange (tough/waiting)
  return 0.95, 0.78, 0.20, 1 -- objective gold
end

local function styleBadge(b)
  b.halo = b:CreateTexture(nil, "BACKGROUND")
  b.halo:SetPoint("TOPLEFT", -6, 6)
  b.halo:SetPoint("BOTTOMRIGHT", 6, -6)
  b.halo:Hide()

  b.shadow = b:CreateTexture(nil, "ARTWORK", nil, -1)
  b.shadow:SetAllPoints()
  b.ring = b:CreateTexture(nil, "ARTWORK", nil, 0)
  b.ring:SetPoint("TOPLEFT", 1.5, -1.5)
  b.ring:SetPoint("BOTTOMRIGHT", -1.5, 1.5)
  b.bg = b:CreateTexture(nil, "ARTWORK", nil, 1)
  b.bg:SetPoint("TOPLEFT", 3.5, -3.5)
  b.bg:SetPoint("BOTTOMRIGHT", -3.5, 3.5)
  local hl = b:CreateTexture(nil, "HIGHLIGHT")
  hl:SetAllPoints()

  if b.CreateMaskTexture then
    local function addCircleMask(tex, target)
      local mask = b:CreateMaskTexture()
      if target then mask:SetAllPoints(target) else mask:SetAllPoints() end
      mask:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask")
      tex:AddMaskTexture(mask)
      return mask
    end
    addCircleMask(b.halo, b.halo)
    b.halo:SetColorTexture(1.00, 0.85, 0.20, 0.45)

    local outerMask = addCircleMask(b.shadow)
    addCircleMask(b.ring, b.ring)
    addCircleMask(b.bg, b.bg)
    hl:AddMaskTexture(outerMask)

    b.shadow:SetColorTexture(0.02, 0.02, 0.05, 0.95)
    b.ring:SetColorTexture(1, 1, 1, 1)
    b.bg:SetColorTexture(0.06, 0.05, 0.11, 0.96)
    hl:SetColorTexture(1, 1, 1, 0.28)
    function b:SetRingColor(r, g, bl, a) self.ring:SetColorTexture(r, g, bl, a or 1) end
  else
    b.halo:SetTexture("Interface\\COMMON\\Indicator-Gray")
    b.halo:SetVertexColor(1.00, 0.85, 0.20, 0.45)
    b.shadow:SetTexture("Interface\\COMMON\\Indicator-Gray")
    b.shadow:SetVertexColor(0.02, 0.02, 0.05, 0.95)
    b.ring:SetTexture("Interface\\COMMON\\Indicator-Gray")
    b.bg:SetTexture("Interface\\COMMON\\Indicator-Gray")
    b.bg:SetVertexColor(0.06, 0.05, 0.11, 0.96)
    hl:SetTexture("Interface\\COMMON\\Indicator-Gray")
    hl:SetVertexColor(1, 1, 1, 0.28)
    function b:SetRingColor(r, g, bl, a) self.ring:SetVertexColor(r, g, bl, a or 1) end
  end
end

local function getPin(i)
  if pins[i] then return pins[i] end
  local b = CreateFrame("Button", nil, overlay)
  b:SetFrameLevel(overlay:GetFrameLevel() + 5)
  b:RegisterForClicks("LeftButtonUp")
  styleBadge(b)

  b.num = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  b.num:SetPoint("CENTER", 0, 0)
  b.numBaseFont = (b.num:GetFont())

  b:SetScript("OnEnter", function(self)
    local st = self.step
    if not st then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(("#%d - %s"):format(self.routeNum or 1, st.text or "?"))
    if st.quest and st.quest.zone then
      GameTooltip:AddLine("Zone: " .. st.quest.zone, 0.85, 0.85, 0.85)
    end
    if st.distance then
      GameTooltip:AddLine(("Distance from you: %d yd"):format(st.distance), 1, 1, 1)
    elseif st.sameContinent == false then
      GameTooltip:AddLine("Distance: other continent", 0.7, 0.7, 0.7)
    end
    if st.leg then
      GameTooltip:AddLine(("Leg from previous stop: %d yd"):format(st.leg), 0.75, 0.75, 0.75)
    end
    if st.note and st.note ~= "" then
      GameTooltip:AddLine("Note: " .. st.note, 0.65, 0.85, 1)
    elseif st.section and st.section ~= "" then
      GameTooltip:AddLine("Section: " .. st.section, 0.7, 0.7, 0.7)
    end
    if st.quest and st.quest.questID then
      GameTooltip:AddLine("Click: stay on this quest | Shift-click: skip", 0.6, 1, 0.6)
    end
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  b:SetScript("OnClick", function(self)
    local st = self.step
    if not (st and st.quest and st.quest.questID) then return end
    if IsShiftKeyDown and IsShiftKeyDown() then
      if Luna.Steps and Luna.Steps.SkipQuest then
        Luna.SafeCall("map skip", Luna.Steps.SkipQuest, st.quest.questID, st.quest.title)
      end
    elseif Luna.Steps and Luna.Steps.FocusQuest then
      Luna.SafeCall("map focus", Luna.Steps.FocusQuest, st.quest.questID, st.quest.title)
    end
  end)
  pins[i] = b
  return b
end

local function getLegLines(i)
  if coreLines[i] then return casingLines[i], coreLines[i] end
  local host = lineFrame or overlay
  if not (host and host.CreateLine) then return nil end
  local casing = host:CreateLine(nil, "BACKGROUND")
  local core = host:CreateLine(nil, "ARTWORK")
  casingLines[i] = casing
  coreLines[i] = core
  return casing, core
end

local function legThickness(scale, isActive)
  local s = math.max(1, scale or 1)
  local coreThick = math.max(1.2, 2.4 / s)
  local casingThick = coreThick + math.max(1.2, 2.6 / s)
  if isActive then
    coreThick = coreThick * 1.3
    casingThick = casingThick * 1.25
  end
  return casingThick, coreThick
end

local function hideAll()
  activeHalo = nil
  for _, p in ipairs(pins) do
    p:Hide()
    if p.halo then p.halo:Hide() end
  end
  for _, l in ipairs(casingLines) do l:Hide() end
  for _, l in ipairs(coreLines) do l:Hide() end
  if playerAnchor then playerAnchor:Hide() end
end

local function applyZoomLayout()
  if not (overlay and canvas) then return end
  local w, h = canvas:GetWidth(), canvas:GetHeight()
  if not w or not h or w <= 0 or h <= 0 then return end
  local scale = math.max(1, canvasScale())
  local invScale = 1 / scale
  lastScale = scale
  for _, p in ipairs(pins) do
    if p:IsShown() and p.nx and p.ny then
      p:SetScale(invScale)
      p:ClearAllPoints()
      p:SetPoint("CENTER", canvas, "TOPLEFT", (p.nx * w) / invScale, -(p.ny * h) / invScale)
    end
  end
  for i, core in ipairs(coreLines) do
    if core:IsShown() then
      local casing = casingLines[i]
      local casingThick, coreThick = legThickness(scale, core.isActiveLeg)
      core:SetThickness(coreThick)
      if casing then casing:SetThickness(casingThick) end
    end
  end
end

--- Redraws numbered circular pins and connecting lines for the viewed map.
function M.Update()
  local wm = rawget(_G, "WorldMapFrame")
  if not overlay or not wm or not wm:IsShown() then return end
  if not (Luna.db and Luna.db.mapRoute) then
    hideAll()
    overlay:Hide()
    return
  end
  overlay:Show()
  hideAll()

  local viewMapID = wm.GetMapID and wm:GetMapID()
  if not viewMapID then return end
  local w, h = canvas:GetWidth(), canvas:GetHeight()
  if not w or not h or w <= 0 or h <= 0 then return end

  local scale = math.max(1, canvasScale())
  local invScale = 1 / scale
  lastScale = scale
  local function drawSteps(allowWait)
    local placed, list = {}, {}
    local routeNum = 0
    for _, st in ipairs(Luna.state.steps or {}) do
      if st.target and st.section ~= "farOther" and (allowWait or st.section ~= "wait") then
        routeNum = routeNum + 1
        if routeNum > MAX_PINS then break end
        local px, py = projectTarget(st.target, viewMapID)
        if px and py then
          -- Two-ring fan-out so stacked town turn-ins stay legible
          local dx, dy = px, py
          for attempt = 1, 12 do
            local clash = false
            for _, prev in ipairs(placed) do
              if math.abs(dx - prev.x) < OVERLAP_DIST and math.abs(dy - prev.y) < OVERLAP_DIST then
                clash = true
                break
              end
            end
            if not clash then break end
            local slot = (attempt - 1) % 6
            local ring2 = attempt > 6
            local ang = slot * (math.pi / 3) + (ring2 and (math.pi / 6) or 0)
            local radius = OVERLAP_DIST * (ring2 and 2.1 or 1.15)
            dx = math.max(0.02, math.min(0.98, px + math.cos(ang) * radius))
            dy = math.max(0.02, math.min(0.98, py + math.sin(ang) * radius))
          end
          placed[#placed + 1] = { x = dx, y = dy }

          local pin = getPin(#placed)
          local isFirst = routeNum == 1
          local sz = isFirst and 22 or 18
          pin:SetSize(sz, sz)
          pin:SetFrameLevel(overlay:GetFrameLevel() + (isFirst and 8 or 5))
          pin:SetScale(invScale)
          pin:SetRingColor(stepColors(st, routeNum))
          if pin.halo then
            if isFirst then
              pin.halo:Show()
              activeHalo = pin.halo
            else
              pin.halo:Hide()
            end
          end
          if pin.numBaseFont then
            pcall(pin.num.SetFont, pin.num, pin.numBaseFont, isFirst and 12 or 10, "OUTLINE")
          end
          pin.num:SetText(tostring(routeNum))
          pin.step = st
          pin.routeNum = routeNum
          pin.nx, pin.ny = dx, dy
          pin:ClearAllPoints()
          pin:SetPoint("CENTER", canvas, "TOPLEFT", (dx * w) / invScale, -(dy * h) / invScale)
          pin:Show()
          list[#list + 1] = pin
        end
      end
    end
    return list
  end

  local visiblePins = drawSteps(false)
  if #visiblePins == 0 then
    visiblePins = drawSteps(true)
  end

  if #visiblePins == 0 then return end

  local function drawLeg(idx, startPin, endPin, isActive, r, g, bl, a)
    local casing, core = getLegLines(idx)
    if not core then return end
    local casingThick, coreThick = legThickness(scale, isActive)
    core.isActiveLeg = isActive
    if casing then
      casing:SetThickness(casingThick)
      casing:SetColorTexture(0.04, 0.03, 0.08, 0.88)
      casing:SetStartPoint("CENTER", startPin, 0, 0)
      casing:SetEndPoint("CENTER", endPin, 0, 0)
      casing:Show()
    end
    core:SetThickness(coreThick)
    core:SetColorTexture(r, g, bl, a)
    core:SetStartPoint("CENTER", startPin, 0, 0)
    core:SetEndPoint("CENTER", endPin, 0, 0)
    core:Show()
  end

  local lineIdx = 0
  local loc = Luna.API and Luna.API.GetLocation and Luna.API.GetLocation()
  local ppx, ppy
  if loc then ppx, ppy = projectTarget(loc, viewMapID) end
  if ppx and ppy and playerAnchor then
    playerAnchor:ClearAllPoints()
    playerAnchor:SetPoint("CENTER", canvas, "TOPLEFT", ppx * w, -ppy * h)
    playerAnchor:Show()
    lineIdx = lineIdx + 1
    drawLeg(lineIdx, playerAnchor, visiblePins[1], true, 1.00, 0.88, 0.22, 0.96)
  end

  for i = 1, #visiblePins - 1 do
    lineIdx = lineIdx + 1
    drawLeg(lineIdx, visiblePins[i], visiblePins[i + 1], false, 0.58, 0.88, 1.00, 0.92)
  end
end

--- Creates the World Map overlay and hooks map show/change/zoom events.
function M.Create()
  if overlay then return end
  local wm = rawget(_G, "WorldMapFrame")
  canvas = getCanvas()
  if not (wm and canvas) then return end

  overlay = CreateFrame("Frame", "LunaMapRouteOverlay", canvas)
  overlay:SetAllPoints(canvas)
  -- Render above Blizzard's World Map quest pins (typically frame levels ~2000-2500)
  overlay:SetFrameLevel(math.max(canvas:GetFrameLevel() + 200, 3000))

  lineFrame = CreateFrame("Frame", nil, overlay)
  lineFrame:SetAllPoints(overlay)
  lineFrame:SetFrameLevel(overlay:GetFrameLevel() + 1)

  playerAnchor = CreateFrame("Frame", nil, overlay)
  playerAnchor:SetSize(1, 1)
  playerAnchor:Hide()

  overlay:SetScript("OnUpdate", function()
    local s = math.max(1, canvasScale())
    if math.abs(s - lastScale) > 0.005 then
      applyZoomLayout()
    end
    if activeHalo and activeHalo:IsShown() then
      activeHalo:SetAlpha(0.22 + 0.38 * math.abs(math.cos(GetTime() * 3.0)))
    end
  end)

  wm:HookScript("OnShow", function() Luna.SafeCall("MapRoute", M.Update) end)
  if wm.OnMapChanged then hooksecurefunc(wm, "OnMapChanged", function() Luna.SafeCall("MapRoute", M.Update) end) end
  if wm.SetMapID then hooksecurefunc(wm, "SetMapID", function() Luna.SafeCall("MapRoute", M.Update) end) end
  if wm.OnCanvasScaleChanged then
    hooksecurefunc(wm, "OnCanvasScaleChanged", function() Luna.SafeCall("MapRoute", M.Update) end)
  end
  M.Update()
end

function M.SetShown(show)
  Luna.db.mapRoute = show and true or false
  M.Update()
end

function M.Toggle()
  M.SetShown(not (Luna.db and Luna.db.mapRoute))
  Luna.Print("Map route pins: " .. (Luna.db.mapRoute and "|cff40ff40ON|r" or "OFF"))
end
