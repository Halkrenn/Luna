--[[ Luna - Panel.lua
  The small movable on-screen panel, its menus, and a copy-text window
  (used by "Copy diagnostics report" / "Copy errors" / "Export LunaDB").

  Look: flat dark panel with a thin purple border and flat buttons
  (no old-style red WoW buttons). Everything is drawn with plain colour
  textures, so no images or libraries are needed.

    Header : moon + "Luna", quest style, difficulty, Menu, close (x)
    Body   : recommended zone, facts, next step, distance, status, alert
    Footer : Arrow, Skip, Back, Too hard, Stay
    Menu   : every other action in one click (report, errors, choose a zone,
             refresh quest data, reload UI, on/off options)

  * Drag the panel with the left mouse button.
  * Drag the corner grip (bottom-right) to make it wider or narrower;
    the height always fits the text.
  * Right-click the panel to print the top zones.

  Only plain, non-secure frames are used here, so nothing can taint
  Blizzard's protected frames, and it's safe to update in combat.
]]
local _, Luna = ...
local P = {}
Luna.Panel = P
local frame

local MIN_WIDTH, MAX_WIDTH = 340, 700  -- 340 = room for the header and footer buttons
local HEADER = 24                       -- header bar height
local TEXT_LINES = { "zone", "reason", "step", "progress", "dist", "preview", "status", "alert" }
local DOT = " |cff666666·|r "            -- separator between short facts

-- Colours (r, g, b, alpha). Change these to re-theme Luna.
local C = {
  bg        = { 0.06, 0.06, 0.09, 0.92 },
  header    = { 0.14, 0.11, 0.22, 0.95 },
  border    = { 0.45, 0.35, 0.72, 0.85 },
  btn       = { 0.17, 0.15, 0.25, 1 },
  btnAccent = { 0.38, 0.27, 0.64, 1 },
  menuBg    = { 0.08, 0.07, 0.12, 0.97 },
}

local function panelWidth()
  return math.max(MIN_WIDTH, math.min(MAX_WIDTH, Luna.db.panel.width or MIN_WIDTH))
end

---------------------------------------------------------------------------
-- Look helpers
---------------------------------------------------------------------------
-- 1-pixel border around a frame.
local function addBorder(f, c)
  local function edge(p1, p2, w, h)
    local t = f:CreateTexture(nil, "BORDER")
    t:SetColorTexture(unpack(c))
    t:SetPoint(p1); t:SetPoint(p2)
    if w then t:SetWidth(w) else t:SetHeight(h) end
  end
  edge("TOPLEFT", "TOPRIGHT", nil, 1)
  edge("BOTTOMLEFT", "BOTTOMRIGHT", nil, 1)
  edge("TOPLEFT", "BOTTOMLEFT", 1, nil)
  edge("TOPRIGHT", "BOTTOMRIGHT", 1, nil)
end

-- Dark background + border.
local function skin(f, bg)
  local t = f:CreateTexture(nil, "BACKGROUND")
  t:SetAllPoints()
  t:SetColorTexture(unpack(bg or C.bg))
  addBorder(f, C.border)
end

-- Flat button: coloured block, lighter on mouse-over, faded when disabled.
-- b:SetAccent(true) makes it purple (used for "on" states, e.g. arrow following).
local function flatButton(parent, text, width, height)
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(width, height or 20)
  b.bg = b:CreateTexture(nil, "BACKGROUND")
  b.bg:SetAllPoints()
  b.bg:SetColorTexture(unpack(C.btn))
  local hl = b:CreateTexture(nil, "HIGHLIGHT") -- shown automatically on mouse-over
  hl:SetAllPoints()
  hl:SetColorTexture(1, 1, 1, 0.12)
  b:SetNormalFontObject("GameFontHighlightSmall")
  b:SetHighlightFontObject("GameFontHighlightSmall")
  b:SetDisabledFontObject("GameFontDisableSmall")
  b:SetText(text)
  b:SetPushedTextOffset(0, -1)
  if b.SetMotionScriptsWhileDisabled then b:SetMotionScriptsWhileDisabled(true) end
  b:SetScript("OnDisable", function(self) self.bg:SetAlpha(0.45) end)
  b:SetScript("OnEnable", function(self) self.bg:SetAlpha(1) end)
  function b:SetAccent(on) self.bg:SetColorTexture(unpack(on and C.btnAccent or C.btn)) end
  return b
end

local function tooltip(owner, title, lines)
  GameTooltip:SetOwner(owner, "ANCHOR_TOP")
  GameTooltip:SetText(title)
  for _, l in ipairs(lines) do GameTooltip:AddLine(l, 1, 1, 1, true) end
  GameTooltip:Show()
end

local function withTooltip(b, title, lines)
  b:SetScript("OnEnter", function(self)
    tooltip(self, title, type(lines) == "function" and lines() or lines)
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

---------------------------------------------------------------------------
-- Pop-up menu: a column of choices under the button you clicked.
-- choices = { { text = "...", fn = function() end }, { text = "Section", header = true }, ... }
-- Click a choice, click the same button again, or press Close to close it.
---------------------------------------------------------------------------
local MENU_W, MENU_MAX_W, ROW_H = 250, 440, 20
local menu

-- Reload UI: on this client an addon calling ReloadUI() is BLOCKED
-- (ADDON_ACTION_BLOCKED). What the game does allow: the player clicking a
-- secure button that runs the macro "/reload" - the same as typing it.
-- So an invisible secure button is laid over the "Reload UI" menu row.
-- It's parented to UIParent (not the menu), so the menu stays a normal
-- frame. Secure frames can't be shown/hidden in combat: it's only shown out
-- of combat and hidden when combat starts (PLAYER_REGEN_DISABLED fires just
-- before the lockdown, when hiding is still allowed).
local reloadBtn
local function getReloadButton()
  if reloadBtn then return reloadBtn end
  if InCombatLockdown and InCombatLockdown() then return nil end
  local ok, b = pcall(CreateFrame, "Button", "LunaReloadButton", UIParent, "SecureActionButtonTemplate")
  if not ok or not b then return nil end
  b:RegisterForClicks("AnyUp", "AnyDown") -- works with either "cast on key down" setting
  b:SetAttribute("type", "macro")
  b:SetAttribute("macrotext", "/reload")
  local hl = b:CreateTexture(nil, "HIGHLIGHT") -- hover glow, like the other rows
  hl:SetAllPoints()
  hl:SetColorTexture(1, 1, 1, 0.08)
  b:Hide()
  b:RegisterEvent("PLAYER_REGEN_DISABLED")
  b:SetScript("OnEvent", function(self) self:Hide() end)
  reloadBtn = b
  return b
end

-- Put the reload button over menu row `row` (nil = hide it).
local function placeReload(row)
  if InCombatLockdown and InCombatLockdown() then return end
  local b = getReloadButton()
  if not b then return end
  if not row then b:Hide(); return end
  b:ClearAllPoints()
  b:SetAllPoints(row)
  b:SetFrameStrata("FULLSCREEN_DIALOG") -- above the menu (DIALOG)
  b:Show()
end
local function showChoices(anchor, title, choices)
  if not menu then
    menu = CreateFrame("Frame", "LunaChoiceMenu", UIParent)
    menu:SetFrameStrata("DIALOG")
    menu:SetClampedToScreen(true)
    menu:EnableMouse(true)
    skin(menu, C.menuBg)
    menu.title = menu:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    menu.title:SetPoint("TOPLEFT", 8, -6)
    menu.title:SetPoint("TOPRIGHT", -8, -6)
    menu.title:SetJustifyH("LEFT")
    menu.title:SetWordWrap(false)
    menu.buttons = {}
    menu:SetScript("OnHide", function() placeReload(nil) end)
  end
  if menu:IsShown() and menu.owner == anchor then menu:Hide(); return end

  menu.owner = anchor
  menu.title:SetText(title)
  local list = {}
  for _, c in ipairs(choices) do list[#list + 1] = c end
  list[#list + 1] = { text = "|cff888888Close|r" }
  local maxW = (menu.title.GetUnboundedStringWidth and menu.title:GetUnboundedStringWidth() or menu.title:GetStringWidth() or 0) + 24
  local reloadRow
  for i, c in ipairs(list) do
    local b = menu.buttons[i]
    if not b then
      b = flatButton(menu, " ", MENU_W - 8, ROW_H)
      b:SetPoint("TOP", 0, -4 - (ROW_H + 1) * i)
      local fs = b:GetFontString() -- left-align and clamp text inside the menu row
      if fs then
        fs:ClearAllPoints()
        fs:SetPoint("LEFT", 8, 0)
        fs:SetPoint("RIGHT", -8, 0)
        fs:SetJustifyH("LEFT")
        fs:SetWordWrap(false)
      end
      menu.buttons[i] = b
    end
    b:SetText(c.header and ("|cffb48cff" .. c.text .. "|r") or c.text)
    local fs = b:GetFontString()
    if fs then
      local w
      if fs.GetUnboundedStringWidth then
        w = fs:GetUnboundedStringWidth()
      else
        b:SetWidth(MENU_MAX_W)
        w = fs:GetStringWidth() or 0
      end
      if (w + 28) > maxW then maxW = w + 28 end
    end
    b.bg:SetShown(not c.header)      -- section headers: no button background
    b:SetEnabled(not c.header)
    b:SetScript("OnClick", function()
      menu:Hide()
      if c.fn then Luna.SafeCall("menu", c.fn) end
    end)
    b:Show()
    if c.reload then reloadRow = b end
  end
  local menuW = math.max(MENU_W, math.min(MENU_MAX_W, math.ceil(maxW)))
  for i = 1, #list do menu.buttons[i]:SetWidth(menuW - 8) end
  for i = #list + 1, #menu.buttons do menu.buttons[i]:Hide() end
  menu:SetSize(menuW, 30 + (ROW_H + 1) * #list)
  menu:SetScale(Luna.db.panel.scale or 1)
  menu:ClearAllPoints()
  if frame and frame:IsShown() and anchor ~= LunaMinimapButton then
    -- Opened from the panel: sit NEXT TO the panel (right side, or left if
    -- there's no room on the right), lined up with its top edge.
    local right = (frame:GetRight() or 0) * frame:GetEffectiveScale()
    local need = menuW * menu:GetEffectiveScale() + 8
    local screen = UIParent:GetRight() * UIParent:GetEffectiveScale()
    if right + need <= screen then
      menu:SetPoint("TOPLEFT", frame, "TOPRIGHT", 4, 0)
    else
      menu:SetPoint("TOPRIGHT", frame, "TOPLEFT", -4, 0)
    end
  else
    menu:SetPoint("TOP", anchor, "BOTTOM", 0, -2) -- e.g. under the minimap button
  end
  menu:Show()
  placeReload(reloadRow)
end
P.ShowChoices = showChoices -- also used by the minimap button's right-click menu

-- "Choose a zone": the zones Luna scored for you; click one to quest there.
local function zoneMenu(anchor)
  local R = Luna.Ranking
  Luna.Refresh()
  local choices = {}
  local pin = R.PinnedZone()
  if pin then
    choices[#choices + 1] = { text = "|cff66ccffLet Luna choose again|r (stop staying in " .. pin .. ")",
                              fn = function() R.Unpin() end }
  end
  for i, r in ipairs(Luna.state.ranking or {}) do
    if i > 9 then break end
    local name = r.name
    choices[#choices + 1] = {
      text = ("%s |cff888888%d-%d|r%s"):format(name, r.zone.min, r.zone.max,
        r.pinned and " |cff66ccff(staying)|r" or (i == 1 and " |cff40ff40(Luna's pick)|r" or "")),
      fn = function() R.PinZone(name, nil) end,
    }
  end
  if #choices == 0 then choices[1] = { text = "No zones scored yet", header = true } end
  showChoices(anchor, "Quest in which zone?", choices)
end

local function dungeonMenu(anchor)
  Luna.Refresh()
  local list = Luna.Steps.GetDungeonSummary()
  local choices = {}
  for i, d in ipairs(list) do
    if i > 10 then break end
    local counts = {}
    if #d.inLog > 0 then counts[#counts + 1] = "|cff40ff40" .. #d.inLog .. " log|r" end
    if #d.pickups > 0 then counts[#counts + 1] = "|cff66ccff" .. #d.pickups .. " new|r" end
    local suffix = #counts > 0 and (" (" .. table.concat(counts, ", ") .. ")") or " |cff888888(none)|r"
    local entry = d
    choices[#choices + 1] = {
      text = ("%s |cff888888%d-%d|r%s"):format(d.name, d.min, d.max, suffix),
      fn = function()
        Luna.Print(("%s (%d-%d, entrance in %s):"):format(entry.name, entry.min, entry.max, entry.zone or "?"))
        for _, q in ipairs(entry.inLog) do
          DEFAULT_CHAT_FRAME:AddMessage(("  |cff40ff40[log]|r %s%s"):format(q.title or "?", q.isComplete and " (complete)" or ""))
        end
        for _, a in ipairs(entry.pickups) do
          DEFAULT_CHAT_FRAME:AddMessage(("  |cff66ccff[pick up]|r %s (in %s)"):format(a.title or "?", a.zone or "?"))
        end
        if #entry.inLog == 0 and #entry.pickups == 0 then
          DEFAULT_CHAT_FRAME:AddMessage("  |cff888888No quests in log or available pickups found.|r")
        end
      end,
    }
  end
  if #choices == 0 then choices[1] = { text = "No dungeons match your level", header = true } end
  showChoices(anchor, "Dungeons for your level", choices)
end

local function skippedMenu(anchor)
  local list = Luna.Questie.IgnoreList()
  local items = {}
  for id, title in pairs(list) do
    items[#items + 1] = { id = id, title = tostring(title) }
  end
  table.sort(items, function(a, b) return a.title < b.title end)
  local choices = {}
  for i, it in ipairs(items) do
    if i > 12 then break end
    local qid = it.id
    choices[#choices + 1] = {
      text = "Restore: " .. it.title,
      fn = function() Luna.Steps.UnignoreQuest(qid) end,
    }
  end
  if #items > 0 then
    choices[#choices + 1] = {
      text = "|cff66ccffClear all skipped quests|r",
      fn = function()
        wipe(list)
        wipe(Luna.Questie.MissingGivers())
        Luna.Questie.ResetNotOffered()
        Luna.Print("Skip list cleared.")
        Luna.Questie.RequestScan()
        Luna.RequestRefresh("skip clear")
      end,
    }
  else
    choices[1] = { text = "No skipped quests", header = true }
  end
  showChoices(anchor, "Skipped quests (click to restore)", choices)
end

local function avoidedMenu(anchor)
  local avoid = Luna.Ranking.AvoidList()
  local items = {}
  for _, e in pairs(avoid) do items[#items + 1] = e end
  table.sort(items, function(a, b) return (a.name or "") < (b.name or "") end)
  local choices = {}
  for _, e in ipairs(items) do
    local zName = e.name
    choices[#choices + 1] = {
      text = ("Restore: %s %s"):format(zName, e.untilLevel and ("|cff888888(until " .. e.untilLevel .. ")|r") or ""),
      fn = function() Luna.Ranking.UnavoidZone(zName) end,
    }
  end
  if #items > 0 then
    choices[#choices + 1] = { text = "|cff66ccffBring all zones back|r", fn = function() Luna.Ranking.ClearAvoid() end }
  else
    choices[1] = { text = "No avoided zones", header = true }
  end
  showChoices(anchor, "Avoided zones (click to restore)", choices)
end

local function questFocusMenu(anchor)
  Luna.Refresh()
  local choices = {}
  local fqID, fqTitle = Luna.Steps.FocusedQuest()
  if fqID then
    choices[#choices + 1] = {
      text = "|cff66ccffStop focusing|r (" .. tostring(fqTitle or fqID) .. ")",
      fn = function() Luna.Steps.UnfocusQuest() end,
    }
  end
  local items = {}
  for _, q in ipairs((Luna.state.quests and Luna.state.quests.list) or {}) do
    if q.questID then
      local isCls = Luna.Steps.IsClassQuest and Luna.Steps.IsClassQuest(q)
      local isDng = Luna.Questie and Luna.Questie.IsDungeonQuest and Luna.Questie.IsDungeonQuest(q.questID)
      items[#items + 1] = { q = q, isCls = isCls, isDng = isDng }
    end
  end
  table.sort(items, function(a, b)
    local pa = (a.isCls and 2 or 0) + (a.isDng and 1 or 0)
    local pb = (b.isCls and 2 or 0) + (b.isDng and 1 or 0)
    if pa ~= pb then return pa > pb end
    return (a.q.title or "") < (b.q.title or "")
  end)
  for i, it in ipairs(items) do
    if i > 16 then break end
    local q = it.q
    local tags = {}
    if it.isCls then tags[#tags + 1] = "|cff66ccffclass|r" end
    if it.isDng then tags[#tags + 1] = "|cffb48cffdungeon|r" end
    if q.isComplete then tags[#tags + 1] = "|cff40ff40done|r" end
    if fqID == q.questID then tags[#tags + 1] = "|cffffd100focused|r" end
    local suffix = #tags > 0 and (" (" .. table.concat(tags, ", ") .. ")") or ""
    local qid, title = q.questID, q.title
    choices[#choices + 1] = {
      text = (q.title or "?") .. suffix,
      fn = function() Luna.Steps.FocusQuest(qid, title) end,
    }
  end
  if #choices == 0 then choices[1] = { text = "No quests in log", header = true } end
  showChoices(anchor, "Stay on which quest?", choices)
end

local flightMenu -- forward declaration for Back button

local function flightContinentMenu(anchor, contMapID, page)
  if not (Luna.Travel and Luna.Travel.CatalogByContinent) then return end
  local targetCont
  for _, c in ipairs(Luna.Travel.CatalogByContinent()) do
    if c.mapID == contMapID then targetCont = c; break end
  end
  local choices = {}
  local pageSize = 16
  local p = math.max(1, page or 1)
  if targetCont and #targetCont.nodes > 0 then
    local total = #targetCont.nodes
    local pages = math.max(1, math.ceil(total / pageSize))
    if p > pages then p = pages end
    local startIdx = (p - 1) * pageSize + 1
    local stopIdx = math.min(total, startIdx + pageSize - 1)
    for i = startIdx, stopIdx do
      local n = targetCont.nodes[i]
      local nid = n.id
      local mark = n.known and "|cff40ff40[x]|r " or "|cff666666[ ]|r "
      choices[#choices + 1] = {
        text = mark .. (n.name or ("Flight " .. tostring(nid))),
        fn = function()
          Luna.Travel.ToggleNode(nid)
          flightContinentMenu(anchor, contMapID, p)
        end,
      }
    end
    if p > 1 then
      choices[#choices + 1] = {
        text = "<- Previous page",
        fn = function() flightContinentMenu(anchor, contMapID, p - 1) end,
      }
    end
    if p < pages then
      choices[#choices + 1] = {
        text = "Next page ->",
        fn = function() flightContinentMenu(anchor, contMapID, p + 1) end,
      }
    end
  else
    choices[1] = { text = "No flight paths found for this continent", header = true }
  end
  choices[#choices + 1] = {
    text = "|cff66ccff<- Back to Flight paths|r",
    fn = function() flightMenu(anchor) end,
  }
  local title = (targetCont and ("%s (%d/%d)"):format(targetCont.name or "Flight paths", targetCont.known, targetCont.total))
    or "Flight paths"
  showChoices(anchor, title, choices)
end

flightMenu = function(anchor)
  if not Luna.Travel then return end
  local choices = {
    { text = "|cff66ccffImport from addons|r (RXP / AzerothGPS)",
      fn = function() Luna.Travel.ImportFromAddons(false) end },
  }
  for _, cont in ipairs(Luna.Travel.CatalogByContinent()) do
    local cm = cont.mapID
    choices[#choices + 1] = {
      text = ("%s (%d/%d)..."):format(cont.name or "?", cont.known, cont.total),
      fn = function() flightContinentMenu(anchor, cm, 1) end,
    }
  end
  choices[#choices + 1] = { text = "Print known flight paths in chat", fn = function() Luna.Travel.PrintKnown() end }
  choices[#choices + 1] = { text = "|cffff8080Clear saved flight paths|r", fn = function() Luna.Travel.ClearNodes() end }
  showChoices(anchor, "Flight paths", choices)
end

local shoppingMenu -- forward declaration for Back button

local function zoneShoppingMenu(anchor, zoneName)
  if not (Luna.Prep and Luna.Prep.ShoppingList) then return end
  local list = Luna.Prep.ShoppingList({ zone = zoneName, zoneOnly = true })
  local choices = {}
  for i, e in ipairs(list) do
    if i > 12 then break end
    local entry = e
    choices[#choices + 1] = {
      text = Luna.Prep.ItemText(entry) .. " |cff888888- " .. (entry.quests[1] or "") .. "|r",
      fn = function() Luna.Prep.PrintItemLink(entry) end,
    }
  end
  if #list == 0 then
    choices[1] = { text = "No AH / vendor buys in " .. zoneName, header = true }
  else
    choices[#choices + 1] = {
      text = "|cff66ccffPrint " .. zoneName .. " list in chat|r",
      fn = function() Luna.Prep.PrintShoppingList(zoneName) end,
    }
  end
  choices[#choices + 1] = {
    text = "|cff66ccff<- Back to AH / Vendor buys|r",
    fn = function() shoppingMenu(anchor) end,
  }
  showChoices(anchor, "Buys: " .. zoneName, choices)
end

shoppingMenu = function(anchor)
  if not (Luna.Prep and Luna.Prep.ShoppingList) then return end
  local list = Luna.Prep.ShoppingList()
  local choices = {}
  if #list > 0 then
    choices[#choices + 1] = { text = "Click item to link in chat", header = true }
    for i, e in ipairs(list) do
      if i > 8 then break end
      local entry = e
      choices[#choices + 1] = {
        text = Luna.Prep.ItemText(entry) .. " |cff888888- " .. (entry.quests[1] or "") .. "|r",
        fn = function() Luna.Prep.PrintItemLink(entry) end,
      }
    end
    choices[#choices + 1] = {
      text = "|cff66ccffPrint full list in chat|r",
      fn = function() Luna.Prep.PrintShoppingList() end,
    }
  else
    choices[1] = { text = "No AH / vendor buys needed right now", header = true }
  end
  local zones = Luna.Prep.ZonesForShopping and Luna.Prep.ZonesForShopping() or {}
  if #zones > 0 then
    choices[#choices + 1] = { text = "By zone", header = true }
    for i, z in ipairs(zones) do
      if i > 6 then break end
      local zn = z.name
      choices[#choices + 1] = {
        text = ("%s |cff888888(%d)|r..."):format(zn, z.count),
        fn = function() zoneShoppingMenu(anchor, zn) end,
      }
    end
  end
  showChoices(anchor, "AH / Vendor buys", choices)
end

local function dataStoreMenu(anchor)
  if not Luna.DataStore then return end
  local total, s, f, o = Luna.DataStore.Count()
  local choices = {
    { text = ("%d quests (%d start, %d turn-in, %d obj)"):format(total, s, f, o), header = true },
    { text = "|cff66ccffExport LunaDB (copy Lua)|r", fn = function()
        Luna.Panel.ShowCopyWindow("LunaDB export", Luna.DataStore.ExportText())
      end },
    { text = "Print LunaDB stats in chat", fn = function()
        Luna.Print("LunaDB recorder: " .. Luna.DataStore.StatusText())
      end },
  }
  showChoices(anchor, "LunaDB recorder", choices)
end

-- Developer tools submenu (shown only when /luna dev is ON).
local function devToolsMenu(anchor)
  local nErr = #(Luna.db.errors or {})
  local nRec = (Luna.DataStore and Luna.DataStore.Count and Luna.DataStore.Count()) or 0
  showChoices(anchor, "Developer tools", {
    { text = "Diagnostics & tuning", header = true },
    { text = "Copy diagnostics report", fn = function() Luna.ShowReport() end },
    { text = "Copy tuning data", fn = function() Luna.ShowTuning() end },
    { text = "Clear tuning data", fn = function() Luna.Tuning.Clear() end },
    { text = nErr > 0 and ("Copy errors |cffff5555(%d)|r"):format(nErr) or "Copy errors |cff888888(none)|r",
      fn = function() Luna.ShowErrors() end },
    { text = "Clear errors", fn = function()
        wipe(Luna.db.errors); Luna._errorWarned = false; Luna.Print("Error log cleared."); P.Update()
      end },
    { text = "Data & chat dumps", header = true },
    { text = ("LunaDB recorder (%d)..."):format(nRec), fn = function() dataStoreMenu(anchor) end },
    { text = "Zone ranking (and why)", fn = function() Luna.Refresh(); Luna.Ranking.Print() end },
    { text = "Next steps list", fn = function() Luna.Refresh(); Luna.Steps.Print() end },
    { text = "Character info", fn = function() Luna.PrintStatus() end },
    { text = "Refresh quest data (QuestieDB)", fn = function() Luna.Questie.Rebuild() end },
  })
end

local function routeMenu(anchor)
  local R = Luna.Ranking
  Luna.Refresh()
  local mode = R.RouteMode()
  local ch, nextCh = R.ActiveChapter()
  local choices = {}
  if mode == "Planned" then
    choices[#choices + 1] = {
      text = ch and ("Active: " .. (ch.label or ch.zone)) or "Active: Dynamic fallback",
      header = true,
    }
    choices[#choices + 1] = {
      text = "Switch to Dynamic zone picking",
      fn = function() R.SetRouteMode("Dynamic") end,
    }
    if ch then
      local nextLabel = nextCh and (" -> " .. (nextCh.label or nextCh.zone)) or ""
      choices[#choices + 1] = {
        text = "Next chapter" .. (nextLabel ~= "" and (" |cff888888" .. nextLabel .. "|r") or ""),
        fn = function() R.NextChapter() end,
      }
    end
  else
    choices[#choices + 1] = { text = "Dynamic (score-based)", header = true }
    choices[#choices + 1] = {
      text = "Switch to Planned 1-60 route",
      fn = function() R.SetRouteMode("Planned") end,
    }
  end
  if R.HasRouteOverrides() then
    choices[#choices + 1] = {
      text = "|cff66ccffReset route overrides|r",
      fn = function() R.ResetRoute() end,
    }
  end

  local eligible = R.EligibleChapters()
  if #eligible > 0 then
    choices[#choices + 1] = { text = "Chapters near your level", header = true }
    local center = (Luna.state.route and Luna.state.route.index) or nil
    if not center then
      local lvl = Luna.PlanLevel()
      center = 1
      for i, e in ipairs(eligible) do
        if lvl >= e.min - 1 and lvl <= e.max + 1 then center = i; break end
      end
    end
    local startIdx = math.max(1, center - 2)
    local stopIdx = math.min(#eligible, startIdx + 7)
    if stopIdx - startIdx < 7 then
      startIdx = math.max(1, stopIdx - 7)
    end
    for i = startIdx, stopIdx do
      local e = eligible[i]
      local cid = e.id
      local isCur = (ch and ch.id == cid)
      local isSkip = R.IsChapterSkipped(cid)
      local dng = e.dungeon and (" |cff888888[" .. e.dungeon .. "]|r") or ""
      local suffix = (isCur and " |cff40ff40(current)|r") or (isSkip and " |cff888888(skipped)|r") or ""
      local label = isSkip and ("|cff888888" .. (e.label or e.zone) .. "|r") or (e.label or e.zone)
      choices[#choices + 1] = {
        text = label .. dng .. suffix,
        fn = function() R.JumpToChapter(cid) end,
      }
    end
  end
  showChoices(anchor, "Leveling route", choices)
end

-- The Menu button: every action in one click.
local function mainMenu(anchor)
  local function onOff(v) return v and "|cff40ff40ON|r" or "|cff888888off|r" end
  local nSkip, nAvoid = 0, 0
  for _ in pairs(Luna.Questie.IgnoreList()) do nSkip = nSkip + 1 end
  for _ in pairs(Luna.Ranking.AvoidList()) do nAvoid = nAvoid + 1 end
  local nFlights = (Luna.Travel and Luna.Travel.KnownCount and Luna.Travel.KnownCount()) or 0
  local nBuys = (Luna.Prep and Luna.Prep.ShoppingList) and #Luna.Prep.ShoppingList() or 0
  local choices = {
    { text = "Where to quest", header = true },
    { text = "Stay on a quest...", fn = function() questFocusMenu(anchor) end },
    { text = "Choose a zone...", fn = function() zoneMenu(anchor) end },
    { text = "Leveling route (" .. Luna.Ranking.RouteMode() .. ")...", fn = function() routeMenu(anchor) end },
    { text = "Dungeons for your level...", fn = function() dungeonMenu(anchor) end },
    { text = nBuys > 0 and ("AH / Vendor buys (%d)..."):format(nBuys) or "AH / Vendor buys...",
      fn = function() shoppingMenu(anchor) end },
    { text = "Show current step on map", fn = function() P.OpenMapForStep() end },
    { text = ("Flight paths (%d known)..."):format(nFlights), fn = function() flightMenu(anchor) end },
  }
  if nSkip > 0 then
    choices[#choices + 1] = { text = ("Skipped quests (%d)..."):format(nSkip), fn = function() skippedMenu(anchor) end }
  end
  if nAvoid > 0 then
    choices[#choices + 1] = { text = ("Avoided zones (%d)..."):format(nAvoid), fn = function() avoidedMenu(anchor) end }
  end
  local opts = {
    { text = "Options", header = true },
    { text = "Settings window...", fn = function() P.ShowSettings() end },
    { text = "Prioritize class quests: " .. onOff(Luna.db.prioritizeClassQuests ~= false), fn = function() Luna.ToggleClassPriority() end },
    { text = "Auto turn-in: " .. onOff(Luna.db.autoTurnIn), fn = function() Luna.Auto.Toggle("turnin") end },
    { text = "Auto accept: " .. onOff(Luna.db.autoAccept), fn = function() Luna.Auto.Toggle("accept") end },
    { text = "Auto-sell grey junk: " .. onOff(Luna.db.autoSellJunk), fn = function() Luna.Auto.Toggle("junk") end },
    { text = "Next steps preview: " .. onOff(Luna.db.panel.showSteps), fn = function()
        Luna.db.panel.showSteps = not Luna.db.panel.showSteps; P.Update()
      end },
    { text = "Map route pins: " .. onOff(Luna.db.mapRoute), fn = function() Luna.MapRoute.Toggle() end },
    { text = "On-screen arrow: " .. onOff(Luna.db.arrowFrame.show), fn = function() Luna.Arrow.Toggle() end },
    { text = "Arrow style: |cffd8c4ff" .. Luna.Arrow.StyleName() .. "|r", fn = function() Luna.Arrow.NextStyle() end },
    { text = ("Arrow & text size: |cffd8c4ff%s, %s|r"):format(Luna.Arrow.SizeName(), Luna.Arrow.TextSizeName()),
      fn = function() Luna.Arrow.ShowSizeSlider() end },
    { text = "Minimap button: " .. onOff(Luna.db.minimap.show), fn = function() Luna.Minimap.Toggle() end },
    { text = "Help", header = true },
    { text = "|cff66ccffReport a bug / feedback...|r", fn = function() Luna.ShowBugReport() end },
  }
  if Luna.db.devMode then
    opts[#opts + 1] = { text = "|cffffcc66Developer tools...|r", fn = function() devToolsMenu(anchor) end }
  end
  opts[#opts + 1] = { text = "Reload UI", reload = true, fn = function()
      -- Only reached when the secure button isn't there (e.g. in combat).
      Luna.Print("Can't reload from the menu right now (in combat?) - type /reload")
    end }
  for _, c in ipairs(opts) do choices[#choices + 1] = c end
  showChoices(anchor, "Luna " .. Luna.VERSION, choices)
end
P.ShowMenu = mainMenu

---------------------------------------------------------------------------
-- Text lines and sizing
---------------------------------------------------------------------------
-- Each line sits under the previous one, so long (wrapped) text pushes the
-- rest down instead of overlapping. anchor = the line above (nil = first line).
local function makeText(parent, font, anchor)
  local fs = parent:CreateFontString(nil, "OVERLAY", font)
  if anchor then
    fs:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -3)
  else
    fs:SetPoint("TOPLEFT", 10, -(HEADER + 6))
  end
  fs:SetJustifyH("LEFT")
  fs:SetWordWrap(true)
  return fs
end

-- Text width follows the panel width.
local function applyWidth()
  local w = frame:GetWidth()
  for _, key in ipairs(TEXT_LINES) do frame[key]:SetWidth(w - 20) end
end

-- Grow/shrink the panel's height to fit its text (+ the footer buttons).
local function fitHeight()
  local h = HEADER + 6
  for _, key in ipairs(TEXT_LINES) do
    local t = frame[key]:GetText()
    if t and t ~= "" then h = h + frame[key]:GetStringHeight() + 3 end
  end
  frame:SetHeight(h + 36)
end

-- Panel size: /luna scale 1.3  (saved). 1.0 = normal.
function P.ApplyScale()
  if frame then frame:SetScale(Luna.db.panel.scale or 1) end
  if Luna.Arrow and Luna.Arrow.ApplyScale then Luna.Arrow.ApplyScale() end
end

function P.OpenMapForStep(step)
  if Luna.inCombat then Luna.Print("In combat - try again after the fight."); return end
  step = step or (Luna.state.steps and Luna.state.steps[1])
  local mapID = step and step.target and step.target.mapID
  if not mapID then Luna.Print("No map location for this step."); return end
  if OpenWorldMap then
    pcall(OpenWorldMap, mapID)
  elseif WorldMapFrame then
    if not WorldMapFrame:IsShown() and ToggleWorldMap then pcall(ToggleWorldMap) end
    if WorldMapFrame.SetMapID then pcall(WorldMapFrame.SetMapID, WorldMapFrame, mapID) end
  end
end

---------------------------------------------------------------------------
-- The panel
---------------------------------------------------------------------------
function P.Create()
  if frame then return frame end

  frame = CreateFrame("Frame", "LunaPanel", UIParent)
  frame:SetSize(panelWidth(), 150)
  frame:SetFrameStrata("MEDIUM")
  frame:SetClampedToScreen(true)
  frame:SetMovable(true)
  frame:SetResizable(true)
  if frame.SetResizeBounds then
    frame:SetResizeBounds(MIN_WIDTH, 80, MAX_WIDTH, 1000)
  elseif frame.SetMinResize then
    frame:SetMinResize(MIN_WIDTH, 80)
    frame:SetMaxResize(MAX_WIDTH, 1000)
  end
  frame:EnableMouse(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", function(self) self:StartMoving() end)
  frame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    P.SavePosition()
  end)
  frame:SetScript("OnMouseUp", function(_, button)
    if button == "RightButton" then Luna.Ranking.Print() end
  end)
  skin(frame)

  -- Header bar: moon icon + name on the left, buttons on the right.
  local bar = frame:CreateTexture(nil, "BORDER")
  bar:SetPoint("TOPLEFT", 1, -1); bar:SetPoint("TOPRIGHT", -1, -1); bar:SetHeight(HEADER - 1)
  bar:SetColorTexture(unpack(C.header))
  local icon = frame:CreateTexture(nil, "ARTWORK")
  icon:SetTexture("Interface\\AddOns\\Luna\\Media\\LunaIcon.tga")
  icon:SetTexCoord(0, 1, 0, 1)
  icon:SetSize(18, 18)
  icon:SetPoint("TOPLEFT", 5, -3)
  local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  title:SetPoint("LEFT", icon, "RIGHT", 5, 0)
  title:SetText("|cffd8c4ffLuna|r")

  -- Header buttons, right to left.
  local prev
  local function headButton(text, width, tipTitle, tipLines, onClick)
    local b = flatButton(frame, text, width, 18)
    if prev then b:SetPoint("RIGHT", prev, "LEFT", -3, 0)
    else b:SetPoint("TOPRIGHT", -4, -3) end
    b:SetScript("OnClick", function(self) Luna.SafeCall("header:" .. text, onClick, self) end)
    withTooltip(b, tipTitle, tipLines)
    prev = b
    return b
  end
  headButton("x", 18, "Close", { "Hide Luna. /luna or the minimap button brings it back." },
    function() P.SetShown(false) end)
  frame.menuButton = headButton("Menu", 44, "Menu",
    { "Copy report / errors, choose a zone, refresh quest data, reload UI, options." },
    function(self) mainMenu(self) end)
  -- Difficulty: clicking opens a small list instead of cycling, because this
  -- button sits right next to "Menu" and a stray click used to switch you to
  -- Relaxed without noticing.
  frame.difficulty = headButton("Normal", 56, "Difficulty", {
      "Click to choose:",
      "Normal - plan for your level",
      "Relaxed - plan as if 2 levels lower (easier quests and mobs)",
      "Push - plan as if 2 levels higher" },
    function(self)
      local cur = Luna.db.difficulty or "Normal"
      local function pick(name, desc)
        local mark = (name == cur) and " |cff40ff40(current)|r" or ""
        return { text = name .. " |cff888888- " .. desc .. "|r" .. mark,
                 fn = function() Luna.Ranking.SetDifficulty(name) end }
      end
      showChoices(self, "Difficulty", {
        pick("Normal", "your level"),
        pick("Relaxed", "2 levels lower"),
        pick("Push", "2 levels higher"),
      })
    end)
  frame.style = headButton("Balanced", 62, "Quest pacing", {
      "Click to choose:",
      "Speed - fastest XP/hr: clustered yellow quests, class quests & dungeon focus",
      "Balanced - normal pace: yellow & nearby green quests, class & dungeon quests",
      "Slow - relaxed pace: all quests (yellow, green, grey) & class quests" },
    function(self)
      local cur = Luna.db.questStyle or "Balanced"
      local function pick(key, name, desc)
        local mark = (key == cur) and " |cff40ff40(current)|r" or ""
        return { text = name .. " |cff888888- " .. desc .. "|r" .. mark,
                 fn = function() Luna.SetStyle(key) end }
      end
      showChoices(self, "Quest pacing", {
        pick("Fastest",     "Speed",    "clustered yellow XP + class & dungeon focus"),
        pick("Balanced",    "Balanced", "variety: yellow & nearby green + class & dungeon quests"),
        pick("Every Quest", "Slow",     "all quests (yellow/green/grey) + class quests"),
      })
    end)
  frame.stepsBtn = headButton("v", 20, "Upcoming steps", { "Show or hide the next 4 upcoming steps." },
    function()
      Luna.db.panel.showSteps = not Luna.db.panel.showSteps
      P.Update()
    end)

  frame.zone     = makeText(frame, "GameFontHighlightLarge", nil)
  frame.reason   = makeText(frame, "GameFontHighlight", frame.zone)
  frame.step     = makeText(frame, "GameFontNormal", frame.reason)
  frame.progress = makeText(frame, "GameFontHighlightSmall", frame.step)
  frame.dist     = makeText(frame, "GameFontDisable", frame.progress)
  frame.preview  = makeText(frame, "GameFontDisableSmall", frame.dist)
  frame.status   = makeText(frame, "GameFontHighlight", frame.preview)
  frame.alert    = makeText(frame, "GameFontHighlight", frame.status)

  -- Resize grip in the bottom-right corner (width only; height fits the text).
  local grip = CreateFrame("Button", nil, frame)
  grip:SetSize(14, 14)
  grip:SetPoint("BOTTOMRIGHT", -2, 2)
  grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
  grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
  grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
  grip:SetScript("OnMouseDown", function() frame:StartSizing("RIGHT") end)
  grip:SetScript("OnMouseUp", function()
    frame:StopMovingOrSizing()
    Luna.db.panel.width = math.floor(frame:GetWidth() + 0.5)
    applyWidth()
    fitHeight()
    P.SavePosition()
  end)
  withTooltip(grip, "Resize", { "Drag to make Luna wider or narrower." })
  frame:SetScript("OnSizeChanged", function() applyWidth() end)

  -- Footer buttons, left to right.
  local last
  local function footButton(text, width, tipTitle, tipLines, onClick)
    local b = flatButton(frame, text, width, 20)
    if last then b:SetPoint("LEFT", last, "RIGHT", 4, 0)
    else b:SetPoint("BOTTOMLEFT", 8, 7) end
    b:SetScript("OnClick", onClick)
    withTooltip(b, tipTitle, tipLines)
    last = b
    return b
  end

  -- Arrow: points WaypointUI (or the built-in pin) at the next step.
  frame.arrow = footButton("Arrow", 58, "Navigation arrow", function()
      local lines = { "Uses: " .. Luna.Nav.ProviderName() }
      local top = Luna.state.steps and Luna.state.steps[1]
      if top then lines[#lines + 1] = "Location from: " .. (top.target and top.target.source or "game quest tracking") end
      lines[#lines + 1] = Luna.Nav.following and "Click to stop." or "Click to start; it follows your next steps."
      return lines
    end,
    function() Luna.SafeCall("arrow", Luna.Nav.Toggle) end)

  -- Skip: hide the current step for now. Shift-click: skip it for good.
  frame.skip = footButton("Skip", 46, "Skip step",
    { "Hides this step for now and moves on.", "Shift-click: skip it for good." },
    function() Luna.SafeCall("skip", Luna.Steps.SkipCurrent, IsShiftKeyDown()) end)

  -- Back: bring back the step you skipped last.
  frame.back = footButton("Back", 46, "Previous step",
    { "Brings back the last step you skipped." },
    function() Luna.SafeCall("back", Luna.Steps.Back) end)

  local R = Luna.Ranking
  local function level() return Luna.state.char.level or 1 end

  local avoidDlg
  local function showAvoidLevelsDialog(zoneName)
    if not avoidDlg then
      local dlg = CreateFrame("Frame", "LunaAvoidDialog", UIParent)
      dlg:SetSize(260, 134)
      dlg:SetPoint("CENTER")
      dlg:SetFrameStrata("DIALOG")
      dlg:SetClampedToScreen(true)
      dlg:SetMovable(true)
      dlg:EnableMouse(true)
      dlg:RegisterForDrag("LeftButton")
      dlg:SetScript("OnDragStart", dlg.StartMoving)
      dlg:SetScript("OnDragStop", dlg.StopMovingOrSizing)
      skin(dlg, C.menuBg)

      local bar = dlg:CreateTexture(nil, "BORDER")
      bar:SetPoint("TOPLEFT", 1, -1); bar:SetPoint("TOPRIGHT", -1, -1); bar:SetHeight(HEADER - 1)
      bar:SetColorTexture(unpack(C.header))
      dlg.title = dlg:CreateFontString(nil, "OVERLAY", "GameFontNormal")
      dlg.title:SetPoint("TOPLEFT", 10, -6)

      local xBtn = flatButton(dlg, "x", 18, 18)
      xBtn:SetPoint("TOPRIGHT", -4, -3)
      xBtn:SetScript("OnClick", function() dlg:Hide() end)

      local prompt = dlg:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      prompt:SetPoint("TOPLEFT", 14, -(HEADER + 10))
      prompt:SetText("Come back after how many levels?")

      local boxFrame = CreateFrame("Frame", nil, dlg)
      boxFrame:SetSize(64, 24)
      boxFrame:SetPoint("TOPLEFT", 14, -(HEADER + 32))
      skin(boxFrame, { 0.06, 0.05, 0.11, 1 })

      local eb = CreateFrame("EditBox", nil, boxFrame)
      eb:SetAllPoints()
      eb:SetNumeric(true)
      eb:SetMaxLetters(2)
      eb:SetAutoFocus(false)
      eb:SetFontObject(ChatFontNormal)
      eb:SetJustifyH("CENTER")
      dlg.edit = eb

      local preview = dlg:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
      preview:SetPoint("LEFT", boxFrame, "RIGHT", 10, 0)
      dlg.preview = preview

      local function refreshPreview()
        local n = tonumber(eb:GetText())
        if n and n >= 1 then
          preview:SetText(("Returns at level %d"):format(level() + n))
        else
          preview:SetText("Enter 1 - 99 levels")
        end
      end
      eb:SetScript("OnTextChanged", refreshPreview)

      local function submit()
        local n = tonumber(eb:GetText())
        if not n or n < 1 then
          Luna.Print("Enter how many levels to set the zone aside (1 or more).")
          return
        end
        dlg:Hide()
        R.AvoidTop(n)
      end
      eb:SetScript("OnEnterPressed", submit)
      eb:SetScript("OnEscapePressed", function() dlg:Hide() end)

      local okBtn = flatButton(dlg, "Set aside", 92, 22)
      okBtn:SetAccent(true)
      okBtn:SetPoint("BOTTOMLEFT", 14, 12)
      okBtn:SetScript("OnClick", submit)

      local cancelBtn = flatButton(dlg, "Cancel", 74, 22)
      cancelBtn:SetPoint("BOTTOMRIGHT", -14, 12)
      cancelBtn:SetScript("OnClick", function() dlg:Hide() end)

      dlg.Refresh = refreshPreview
      avoidDlg = dlg
    end
    avoidDlg.title:SetText("|cffd8c4ffSet aside " .. tostring(zoneName) .. "|r")
    avoidDlg.edit:SetText("2")
    avoidDlg.Refresh()
    avoidDlg:Show()
    avoidDlg.edit:SetFocus()
    avoidDlg.edit:HighlightText()
  end

  -- Too hard: stop recommending the shown zone (you choose for how long).
  -- Shift-click: bring back every zone you set aside.
  frame.hard = footButton("Too hard", 62, "Zone too hard?", function()
      local top = R.TopZone()
      local lines = {}
      if top then lines[#lines + 1] = ("Stop sending you to %s for a while. Turn-ins there stay on your route."):format(top.name) end
      local avoided = R.AvoidText()
      if avoided then
        lines[#lines + 1] = "Set aside: " .. avoided
        lines[#lines + 1] = "Shift-click: bring them all back."
      end
      return lines
    end,
    function(self)
      if IsShiftKeyDown() then Luna.SafeCall("avoid", R.ClearAvoid); return end
      local top = R.TopZone()
      if not top then return end
      showChoices(self, "Set aside " .. top.name, {
        { text = ("For 1 level (until %d)"):format(level() + 1), fn = function() R.AvoidTop(1) end },
        { text = ("For 2 levels (until %d)"):format(level() + 2), fn = function() R.AvoidTop(2) end },
        { text = ("For 3 levels (until %d)"):format(level() + 3), fn = function() R.AvoidTop(3) end },
        { text = ("For 5 levels (until %d)"):format(level() + 5), fn = function() R.AvoidTop(5) end },
        { text = "|cff66ccffCustom number of levels...|r", fn = function() showAvoidLevelsDialog(top.name) end },
        { text = "Until I bring it back", fn = function() R.AvoidTop(nil) end },
      })
    end)

  -- Stay: focus a single quest, or pin a zone. Click again to Unfocus / Unpin.
  frame.stay = footButton("Stay", 50, "Stay on quest or zone", function()
      local fqID, fqTitle = Luna.Steps.FocusedQuest()
      if fqID then
        return { ("Focusing on: %s"):format(fqTitle or ("Quest " .. fqID)),
                 "Only this quest is planned until done.",
                 "Click Unfocus to return to your normal route." }
      end
      local pin, untilLevel = R.PinnedZone()
      if pin then
        return { ("Staying in %s%s."):format(pin, untilLevel and (" until level " .. untilLevel) or ""),
                 "Click to unpin." }
      end
      local top = R.TopZone()
      return { ("Stay on a specific quest, or keep questing in %s."):format(top and top.name or "this zone"),
               "Click to choose a quest or zone." }
    end,
    function(self)
      if Luna.Steps.FocusedQuest() then Luna.SafeCall("unfocus", Luna.Steps.UnfocusQuest); return end
      if R.PinnedZone() then Luna.SafeCall("unpin", R.Unpin); return end
      local top = R.TopZone()
      local choices = {}
      local st1 = Luna.state.steps and Luna.state.steps[1]
      if st1 and st1.quest and st1.quest.questID then
        local qid, qtitle = st1.quest.questID, st1.quest.title
        choices[#choices + 1] = {
          text = "|cffd8c4ffStay on: " .. (qtitle or ("Quest " .. qid)) .. "|r",
          fn = function() Luna.Steps.FocusQuest(qid, qtitle) end,
        }
      end
      choices[#choices + 1] = { text = "|cffd8c4ffStay on a quest...|r", fn = function() questFocusMenu(self) end }
      if top then
        choices[#choices + 1] = { text = "Stay in " .. top.name, header = true }
        if top.zone.max > level() then
          choices[#choices + 1] = { text = ("Until level %d (zone max)"):format(top.zone.max),
                                    fn = function() R.PinTop(top.zone.max) end }
        end
        choices[#choices + 1] = { text = ("Until level %d"):format(level() + 2), fn = function() R.PinTop(level() + 2) end }
        choices[#choices + 1] = { text = "Until I unpin", fn = function() R.PinTop(nil) end }
      end
      choices[#choices + 1] = { text = "|cff66ccffA different zone...|r", fn = function() zoneMenu(self) end }
      showChoices(self, "Stay on quest or zone", choices)
    end)

  frame:HookScript("OnHide", function() if menu then menu:Hide() end end)

  P.ApplyScale()
  P.RestorePosition()
  applyWidth()
  frame:SetShown(Luna.db.panel.shown)
  return frame
end

-- Saved as "top-left corner", so when the text gets longer the panel grows
-- downward instead of jumping around.
function P.SavePosition()
  local left, top = frame:GetLeft(), frame:GetTop()
  if not left or not top then return end
  local p = Luna.db.panel
  p.point, p.relPoint, p.x, p.y = "TOPLEFT", "BOTTOMLEFT", left, top
end

function P.RestorePosition()
  if not frame then return end
  local p = Luna.db.panel
  frame:ClearAllPoints()
  frame:SetPoint(p.point or "CENTER", UIParent, p.relPoint or p.point or "CENTER", p.x or 0, p.y or 200)
  frame:SetWidth(panelWidth())
end

function P.SetShown(show)
  Luna.db.panel.shown = show and true or false
  if frame then frame:SetShown(Luna.db.panel.shown) end
  if show then P.Update() end
end

function P.Toggle()
  P.SetShown(not Luna.db.panel.shown)
end

-- Short facts about the recommended zone: "12 quests · 2 to turn in · 4 red"
local function zoneFacts(top)
  local i = top.info or {}
  local parts = {}
  if (i.quests or 0) > 0 then parts[#parts + 1] = i.quests .. " quests" end
  if (i.done or 0) > 0 then parts[#parts + 1] = "|cff40ff40" .. i.done .. " to turn in|r" end
  if (i.pickups or 0) > 0 then parts[#parts + 1] = "|cff66ccff" .. i.pickups .. " to pick up|r" end
  if (i.red or 0) > 0 then parts[#parts + 1] = "|cffff4040" .. i.red .. " red|r" end
  if i.otherContinent then parts[#parts + 1] = "boat/zeppelin" end
  return table.concat(parts, DOT)
end

-- Finished quests waiting in other zones (Steps.lua, "backlog"), e.g.
--   "On your way to Wetlands, also hand in: Call of Fire"
--   "Wetlands done - turn-in run: A, B, C"
--   "7 finished quests in other zones - Luna hands them in when you leave Wetlands"
-- nil when there's nothing waiting.
local function shortList(titles, max)
  local out = {}
  for i = 1, math.min(#titles, max) do out[i] = titles[i] end
  local more = #titles - max
  return table.concat(out, ", ") .. (more > 0 and (" +" .. more) or "")
end

local function backlogText()
  local b = Luna.state.backlog
  if not b or b.count == 0 then return nil end
  local line
  if b.moved > 0 then
    local verb = ((b.movedPickups or 0) > 0 and (b.movedTurnIns or 0) == 0 and "also pick up: ")
              or ((b.movedPickups or 0) > 0 and "also visit: ")
              or "also hand in: "
    local why = (b.mode == "zone done" and ((b.focus or "Zone") .. " done - turn-in run: "))
             or (b.mode == "log full" and "Quest log almost full - turn-in run: ")
             or ("On your way to " .. (b.focus or "your zone") .. ", " .. verb)
    line = "|cff40ff40" .. why .. "|r" .. shortList(b.movedTitles or {}, 3)
  else
    line = ("|cff40ff40%d quest(s) waiting in other zones|r - Luna fits them in when you leave %s"):format(
      b.count, b.focus or "this zone")
  end
  return line
end

local STYLE_LABEL = { ["Balanced"] = "Balanced", ["Fastest"] = "Speed", ["Every Quest"] = "Slow" }

-- Redraws the panel from Luna.state. Cheap; called after each refresh.
function P.Update()
  if not frame or not frame:IsShown() then return end
  local c, qs, gear = Luna.state.char, Luna.state.quests, Luna.state.gear

  if Luna.inCombat then
    frame.zone:SetText("|cffff5555In combat|r")
    frame.reason:SetText("")
    frame.progress:SetText("")
    frame.preview:SetText("")
    fitHeight()
    return
  end

  -- Zone / Focused quest header
  local fqID, fqTitle = Luna.Steps.FocusedQuest()
  local top = Luna.state.ranking and Luna.state.ranking[1]
  if fqID then
    frame.zone:SetText("Focus: |cffd8c4ff" .. (fqTitle or ("Quest " .. fqID)) .. "|r")
    frame.reason:SetText("Staying on this quest only" .. DOT .. "click Unfocus when done")
  elseif top then
    local zMin, zMax = top.zone.min, top.zone.max
    if top.planned and top.chapter then
      zMin, zMax = top.chapter.min, top.chapter.max
    end
    local range = (" |cff888888%d-%d|r"):format(zMin, zMax)
    if top.pinned then
      range = range .. " |cff66ccffstaying" .. (top.info.pinUntil and (" to " .. top.info.pinUntil) or "") .. "|r"
    elseif top.planned then
      range = range .. " |cffb48cffroute|r"
    end
    if top.info and top.info.here then
      frame.zone:SetText("|cffffd100" .. top.name .. "|r" .. range)
    else
      frame.zone:SetText("Go to |cffffd100" .. top.name .. "|r" .. range)
    end
    local facts = zoneFacts(top)
    if top.planned and top.chapter and top.chapter.tip then
      local tipLine = "|cffb48cffRoute:|r " .. top.chapter.tip
      facts = facts ~= "" and (facts .. "\n" .. tipLine) or tipLine
    end
    frame.reason:SetText(facts)
  else
    frame.zone:SetText("No zone fits - check Data\\Zones.lua")
    frame.reason:SetText("")
  end

  -- Next step (zone only shown when it's somewhere else).
  local step = Luna.state.steps and Luna.state.steps[1]
  if step then
    local here = c.loc and c.loc.zone
    local where = ""
    if step.quest.zone and step.quest.zone ~= here then
      where = step.kind == "travel" and (" |cff888888(for " .. step.quest.zone .. ")|r")
        or (" |cff888888(" .. step.quest.zone .. ")|r")
    end
    local text = step.text .. where
    -- A travel / train step: also say what it's FOR (the step after it).
    local nxt = Luna.state.steps[2]
    if step.kind == "travel" or step.kind == "train" then
      if nxt and nxt.text then
        text = text .. "\n|cff888888then:|r " .. nxt.text
      elseif step.quest.zone then
        text = text .. "\n|cff888888then:|r quest in " .. step.quest.zone
      end
    end
    frame.step:SetText(text)
    if Luna.Steps.ProgressLines then
      local prog = Luna.Steps.ProgressLines(step, 4)
      frame.progress:SetText(#prog > 0 and ("  " .. table.concat(prog, "\n  ")) or "")
    else
      frame.progress:SetText("")
    end
  else
    frame.step:SetText("|cff888888Nothing to do - Menu > Choose a zone|r")
    frame.progress:SetText("")
  end

  local steps = Luna.state.steps or {}
  if Luna.db.panel.showSteps and #steps > 1 then
    local prevLines = { "|cff888888Next up:|r" }
    for i = 2, math.min(5, #steps) do
      local st = steps[i]
      local d = st.distance and ("%d yd"):format(st.distance) or (st.quest and st.quest.zone or "?")
      prevLines[#prevLines + 1] = ("  %d. %s |cff888888(%s)|r"):format(i, st.text, d)
    end
    frame.preview:SetText(table.concat(prevLines, "\n"))
  else
    frame.preview:SetText("")
  end
  frame.stepsBtn:SetText(Luna.db.panel.showSteps and "^" or "v")
  frame.stepsBtn:SetAccent(Luna.db.panel.showSteps)

  frame.arrow:SetText(Luna.Nav.following and "Stop" or "Arrow")
  frame.arrow:SetAccent(Luna.Nav.following)
  frame.arrow:SetEnabled(step ~= nil)
  frame.skip:SetEnabled(step ~= nil and (step.quest.questID ~= nil or step.kind == "travel" or step.kind == "train" or step.kind == "use_item"))
  frame.back:SetEnabled(Luna.Steps.CanGoBack())
  frame.style:SetText(STYLE_LABEL[Luna.db.questStyle] or "Balanced")
  -- Anything other than Normal shows in orange so it's easy to spot.
  local diff = Luna.db.difficulty or "Normal"
  frame.difficulty:SetText(diff == "Normal" and diff or ("|cffffa040" .. diff .. "|r"))
  local pinned = Luna.Ranking.PinnedZone()
  frame.stay:SetText((fqID and "Unfocus") or (pinned and "Unpin") or "Stay")
  frame.stay:SetAccent(fqID ~= nil or pinned ~= nil)
  frame.stay:SetEnabled(fqID ~= nil or top ~= nil or (#(qs.list or {}) > 0))
  frame.hard:SetEnabled(top ~= nil)
  local nErr = #(Luna.db.errors or {})
  frame.menuButton:SetText(nErr > 0 and "|cffff5555Menu|r" or "Menu") -- red = errors caught

  -- Status: "Lvl 24 · 89% +10% rested · Bags 17 · 20 quests"
  local xpPct = (c.xpMax and c.xpMax > 0) and math.floor((c.xp or 0) / c.xpMax * 100) or 0
  local restPct = (c.rested and c.rested > 0 and c.xpMax and c.xpMax > 0) and math.floor(c.rested / c.xpMax * 100) or 0
  local rested = restPct >= 1 and (" |cff66ccff+%d%% rested|r"):format(restPct) or ""
  frame.status:SetText(("Lvl %d" .. DOT .. "%d%%%s" .. DOT .. "Bags %s" .. DOT .. "%d quests"):format(
    c.level or 0, xpPct, rested, c.bagFree and tostring(c.bagFree) or "?", #(qs.list or {})))

  -- Alerts: the most important one only (no spam).
  local alert = ""
  local prep = Luna.Prep and Luna.Prep.AlertText() -- train / quest items to buy (Prep.lua)
  if top and top.pinned and (top.info.doable or 0) == 0 then
    alert = ("|cffff8040Nothing left in %s - click Unpin|r"):format(top.name)
  elseif nErr > 0 then
    alert = ("|cffff5555%d error(s) caught - %s|r"):format(nErr, Luna.db.devMode and "Menu > Developer tools" or "Menu > Report a bug")
  elseif gear.warnings and #gear.warnings > 0 then
    alert = ("|cffff8040%d gear warning(s) - /luna status|r"):format(#gear.warnings)
  elseif c.talentPoints and c.talentPoints > 0 then
    alert = ("|cff40c0ff%d talent point(s) to spend|r"):format(c.talentPoints)
  elseif not prep and c.bagFree and c.bagFree <= 3 then
    alert = "|cffff8040Bags almost full|r"
  elseif not prep and backlogText() then
    alert = backlogText()
  elseif not prep and top and top.planned and (top.info.doable or 0) == 0 and Luna.Questie and Luna.Questie.ready then
    alert = "|cffb48cffChapter looks clear - Menu > Leveling route > Next chapter|r"
  elseif not prep and Luna.Steps and Luna.Steps.DungeonCallout and Luna.Steps.DungeonCallout() then
    alert = Luna.Steps.DungeonCallout()
  elseif not prep and (qs.collapsedHeaders or 0) > 0 then
    alert = "|cff888888Quest log has collapsed headers|r"
  end
  -- Prep (trainer + the full shopping list) always shows in town, under
  -- any other warning: you need the whole list at the Auction House.
  if prep then alert = (alert ~= "" and (alert .. "\n") or "") .. prep end
  frame.baseAlert = alert
  frame.alert:SetText(alert)
  P.UpdateDistance() -- may swap in the "quest giver not here?" hint
  fitHeight()
end

-- Standing at a pick-up spot? Then the most useful hint is what to do if the
-- quest giver isn't there (on WoW: Forever some NPCs only appear later).
local GIVER_HINT = "|cffffd100Quest giver not here? Click Skip|r |cff888888(skips all their quests for now)|r"
local function pickupHint(step)
  if step and step.kind == "pickup" and step.distance and step.distance < 25 then return GIVER_HINT end
  return nil
end

-- Called every second by Core's ticker: only refreshes the distance line.
function P.UpdateDistance()
  if not frame or not frame:IsShown() or Luna.inCombat then return end
  local step = Luna.state.steps and Luna.state.steps[1]
  if step and step.target then
    local navT = (Luna.Locate.ResolveEntrance and Luna.Locate.ResolveEntrance(step.target, step)) or step.target
    step.distance, step.sameContinent = Luna.Locate.DistanceFrom(Luna.Locate.PlayerWorld(), navT)
  end
  frame.dist:SetText(step and Luna.Steps.DistanceText(step) or "")
  local alert = pickupHint(step) or frame.baseAlert or ""
  if (frame.alert:GetText() or "") ~= alert then
    frame.alert:SetText(alert)
    fitHeight()
  end
end

---------------------------------------------------------------------------
-- Copy window: the text is already selected when it opens - just press
-- Ctrl+C (WoW doesn't let addons put text on your clipboard themselves).
---------------------------------------------------------------------------
local copy
function P.ShowCopyWindow(titleText, text, footerUrl)
  if not copy then
    copy = CreateFrame("Frame", "LunaCopyFrame", UIParent)
    copy:SetSize(580, 360)
    copy:SetPoint("CENTER")
    copy:SetFrameStrata("DIALOG")
    copy:SetMovable(true)
    copy:EnableMouse(true)
    copy:RegisterForDrag("LeftButton")
    copy:SetScript("OnDragStart", copy.StartMoving)
    copy:SetScript("OnDragStop", copy.StopMovingOrSizing)
    skin(copy, C.menuBg)
    local bar = copy:CreateTexture(nil, "BORDER")
    bar:SetPoint("TOPLEFT", 1, -1); bar:SetPoint("TOPRIGHT", -1, -1); bar:SetHeight(HEADER - 1)
    bar:SetColorTexture(unpack(C.header))

    copy.title = copy:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    copy.title:SetPoint("TOPLEFT", 10, -6)

    local close = flatButton(copy, "x", 18, 18)
    close:SetPoint("TOPRIGHT", -4, -3)
    close:SetScript("OnClick", function() copy:Hide() end)

    local again = flatButton(copy, "Select all", 76, 20)
    again:SetPoint("BOTTOMRIGHT", -8, 6)
    again:SetScript("OnClick", function() copy.edit:SetFocus(); copy.edit:HighlightText() end)

    local hint = copy:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    hint:SetPoint("BOTTOMLEFT", 10, 10)
    hint:SetPoint("RIGHT", again, "LEFT", -8, 0)
    hint:SetJustifyH("LEFT")
    copy.hint = hint

    local scroll = CreateFrame("ScrollFrame", "LunaCopyScroll", copy, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 10, -(HEADER + 6))
    scroll:SetPoint("BOTTOMRIGHT", -30, 32)

    local edit = CreateFrame("EditBox", nil, scroll)
    edit:SetMultiLine(true)
    edit:SetAutoFocus(false)
    edit:SetFontObject(ChatFontNormal)
    edit:SetWidth(530)
    edit:SetHeight(300)
    edit:SetScript("OnEscapePressed", function() copy:Hide() end)
    scroll:SetScrollChild(edit)
    copy.edit = edit
  end
  if footerUrl and footerUrl ~= "" then
    copy.hint:SetText("|cff40ff40Ctrl+C|r to copy -> |cff66ccff" .. footerUrl .. "|r")
  else
    copy.hint:SetText("|cff40ff40Text is selected - press Ctrl+C|r to copy.")
  end
  copy.title:SetText(titleText)
  copy.edit:SetText(text)
  copy:Show()
  copy.edit:SetFocus()
  copy.edit:HighlightText()
end

---------------------------------------------------------------------------
-- Settings window (/luna setup / Menu > Settings window)
---------------------------------------------------------------------------
local settingsWin
function P.ShowSettings()
  if not settingsWin then
    local w = CreateFrame("Frame", "LunaSettingsWindow", UIParent)
    w:SetSize(320, 438)
    w:SetPoint("CENTER")
    w:SetFrameStrata("DIALOG")
    w:SetClampedToScreen(true)
    w:SetMovable(true)
    w:EnableMouse(true)
    w:RegisterForDrag("LeftButton")
    w:SetScript("OnDragStart", w.StartMoving)
    w:SetScript("OnDragStop", w.StopMovingOrSizing)
    skin(w, C.menuBg)

    local bar = w:CreateTexture(nil, "BORDER")
    bar:SetPoint("TOPLEFT", 1, -1); bar:SetPoint("TOPRIGHT", -1, -1); bar:SetHeight(HEADER - 1)
    bar:SetColorTexture(unpack(C.header))
    local title = w:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOPLEFT", 10, -6)
    title:SetText("|cffd8c4ffLuna Settings|r")

    local close = flatButton(w, "x", 18, 18)
    close:SetPoint("TOPRIGHT", -4, -3)
    close:SetScript("OnClick", function() w:Hide() end)

    local rows = {}
    local y = -(HEADER + 10)
    local function addRow(labelText, btnTextFn, onClick, isAccentFn)
      local lbl = w:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
      lbl:SetPoint("TOPLEFT", 12, y - 3)
      lbl:SetText(labelText)
      local b = flatButton(w, " ", 112, 20)
      b:SetPoint("TOPRIGHT", -12, y)
      b:SetScript("OnClick", function()
        Luna.SafeCall("settings:" .. labelText, onClick)
        w.UpdateFromDB()
      end)
      rows[#rows + 1] = function()
        b:SetText(btnTextFn())
        if isAccentFn then b:SetAccent(isAccentFn()) end
      end
      y = y - 26
    end

    local function onOff(v) return v and "|cff40ff40ON|r" or "|cff888888OFF|r" end
    addRow("Quest pacing", function() return STYLE_LABEL[Luna.db.questStyle] or "Balanced" end,
      function() Luna.CycleStyle() end)
    addRow("Difficulty", function() return Luna.db.difficulty or "Normal" end,
      function() Luna.Ranking.CycleDifficulty() end)
    addRow("Leveling route", function() return Luna.Ranking.RouteMode() end,
      function() Luna.Ranking.ToggleRouteMode() end, function() return Luna.Ranking.RouteMode() == "Planned" end)
    addRow("Prioritize class quests", function() return onOff(Luna.db.prioritizeClassQuests ~= false) end,
      function() Luna.ToggleClassPriority() end, function() return Luna.db.prioritizeClassQuests ~= false end)
    addRow("Auto turn-in", function() return onOff(Luna.db.autoTurnIn) end,
      function() Luna.Auto.Toggle("turnin") end, function() return Luna.db.autoTurnIn end)
    addRow("Auto accept", function() return onOff(Luna.db.autoAccept) end,
      function() Luna.Auto.Toggle("accept") end, function() return Luna.db.autoAccept end)
    addRow("Auto-sell grey junk", function() return onOff(Luna.db.autoSellJunk) end,
      function() Luna.Auto.Toggle("junk") end, function() return Luna.db.autoSellJunk end)
    addRow("On-screen arrow", function() return onOff(Luna.db.arrowFrame.show) end,
      function() Luna.Arrow.Toggle() end, function() return Luna.db.arrowFrame.show end)
    addRow("Arrow style", function() return Luna.Arrow.StyleName() end,
      function() Luna.Arrow.NextStyle() end)
    addRow("Arrow & text size", function() return Luna.Arrow.SizeName() .. ", " .. Luna.Arrow.TextSizeName() end,
      function() Luna.Arrow.ShowSizeSlider() end)
    addRow("Minimap button", function() return onOff(Luna.db.minimap.show) end,
      function() Luna.Minimap.Toggle() end, function() return Luna.db.minimap.show end)
    addRow("Next steps preview", function() return onOff(Luna.db.panel.showSteps) end,
      function() Luna.db.panel.showSteps = not Luna.db.panel.showSteps; P.Update() end,
      function() return Luna.db.panel.showSteps end)
    addRow("Map route pins", function() return onOff(Luna.db.mapRoute) end,
      function() Luna.MapRoute.Toggle() end, function() return Luna.db.mapRoute end)

    local scaleLbl = w:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    scaleLbl:SetPoint("TOPLEFT", 12, y - 4)
    local sl = CreateFrame("Slider", nil, w)
    sl:SetOrientation("HORIZONTAL")
    sl:SetPoint("TOPLEFT", 14, y - 22)
    sl:SetPoint("TOPRIGHT", -14, y - 22)
    sl:SetHeight(16)
    sl:SetMinMaxValues(0.7, 2.0)
    sl:SetValueStep(0.05)
    if sl.SetObeyStepOnDrag then sl:SetObeyStepOnDrag(true) end
    local track = sl:CreateTexture(nil, "BACKGROUND")
    track:SetPoint("LEFT"); track:SetPoint("RIGHT"); track:SetHeight(4)
    track:SetColorTexture(1, 1, 1, 0.18)
    sl:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
    sl:SetScript("OnValueChanged", function(_, val)
      if w.updating then return end
      val = math.floor(val / 0.05 + 0.5) * 0.05
      Luna.db.panel.scale = math.max(0.7, math.min(2.0, val))
      P.ApplyScale()
      scaleLbl:SetText(("Panel & arrow scale: |cffd8c4ff%.2f|r"):format(Luna.db.panel.scale))
    end)
    rows[#rows + 1] = function()
      local sc = Luna.db.panel.scale or 1
      sl:SetValue(sc)
      scaleLbl:SetText(("Panel & arrow scale: |cffd8c4ff%.2f|r"):format(sc))
    end

    function w.UpdateFromDB()
      w.updating = true
      for _, r in ipairs(rows) do r() end
      w.updating = false
    end
    table.insert(UISpecialFrames, "LunaSettingsWindow")
    settingsWin = w
  end
  settingsWin.UpdateFromDB()
  settingsWin:Show()
end
