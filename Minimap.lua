--[[ Luna - Minimap.lua
  A round button on the edge of the minimap (moon icon).
    Left-click  : show / hide the Luna panel
    Right-click : open Luna menu
    Drag        : move it around the minimap edge (position is saved)
  /luna minimap  hides or shows the button.
  Plain non-secure button, no libraries needed.
]]
local _, Luna = ...
local M = {}
Luna.Minimap = M
local btn

-- Place the button on the minimap's edge at the saved angle (degrees).
local function updatePosition()
  local angle = math.rad(Luna.db.minimap.angle or 200)
  local radius = (Minimap:GetWidth() / 2) + 5
  btn:ClearAllPoints()
  btn:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

-- While dragging: follow the cursor around the minimap edge.
local function followCursor()
  local mx, my = Minimap:GetCenter()
  local cx, cy = GetCursorPosition()
  local scale = Minimap:GetEffectiveScale()
  Luna.db.minimap.angle = math.deg(math.atan2(cy / scale - my, cx / scale - mx))
  updatePosition()
end

function M.Create()
  if btn or not Minimap then return end
  btn = CreateFrame("Button", "LunaMinimapButton", Minimap)
  btn:SetSize(31, 31)
  btn:SetFrameStrata("MEDIUM")
  btn:SetFrameLevel(8)
  btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  btn:RegisterForDrag("LeftButton")
  btn:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

  -- Standard round minimap-button look: dark background, icon, gold ring.
  local bg = btn:CreateTexture(nil, "BACKGROUND")
  bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
  bg:SetSize(20, 20)
  bg:SetPoint("TOPLEFT", 7, -5)
  local icon = btn:CreateTexture(nil, "ARTWORK")
  icon:SetTexture("Interface\\Icons\\Spell_Nature_StarFall") -- the Moonfire icon: Luna = moon
  icon:SetSize(18, 18)
  icon:SetPoint("TOPLEFT", 7, -6)
  icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
  local border = btn:CreateTexture(nil, "OVERLAY")
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  border:SetSize(53, 53)
  border:SetPoint("TOPLEFT")

  btn:SetScript("OnClick", function(_, button)
    if button == "RightButton" then
      -- The same menu as the panel's Menu button (report, errors, zones, options...).
      Luna.Panel.ShowMenu(btn)
    else
      Luna.Panel.Toggle()
    end
  end)
  btn:SetScript("OnDragStart", function(self) self:SetScript("OnUpdate", followCursor) end)
  btn:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  btn:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:SetText("|cffd8c4ffLuna|r")
    GameTooltip:AddLine("Left-click: show / hide panel", 1, 1, 1)
    GameTooltip:AddLine("Right-click: Luna menu (report, zones, options)", 1, 1, 1)
    GameTooltip:AddLine(("Auto turn-in %s, auto accept %s"):format(
      Luna.db.autoTurnIn and "ON" or "off", Luna.db.autoAccept and "ON" or "off"), 0.7, 0.7, 0.7)
    GameTooltip:AddLine("Drag: move this button", 0.7, 0.7, 0.7)
    GameTooltip:Show()
  end)
  btn:SetScript("OnLeave", function() GameTooltip:Hide() end)

  updatePosition()
  btn:SetShown(Luna.db.minimap.show)
end

function M.SetShown(show)
  Luna.db.minimap.show = show and true or false
  if btn then
    btn:SetShown(Luna.db.minimap.show)
    if show then updatePosition() end
  end
end

function M.Toggle() M.SetShown(not Luna.db.minimap.show) end
