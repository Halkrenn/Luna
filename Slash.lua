--[[ Luna - Slash.lua
  Chat commands.  /luna  (short form: /fc)

    /luna            show / hide the panel
    /luna rank       print the top 3 zones with reasons
    /luna status     print everything Luna knows about your character
    /luna setup      open the settings window
    /luna debug      turn debug messages on/off + show a diagnostics report
    /luna errors     show caught errors in a copyable window
    /luna errors clear
    /luna reset      reset all Luna settings and the panel position
]]
local _, Luna = ...
local API = Luna.API

local function line(text) DEFAULT_CHAT_FRAME:AddMessage("  " .. text) end

local function colorCounts(counts)
  local CC = Luna.COLOR_CODES
  return ("%s%d red|r, %s%d orange|r, %s%d yellow|r, %s%d green|r, %s%d grey|r"):format(
    CC.red, counts.red or 0, CC.orange, counts.orange or 0, CC.yellow, counts.yellow or 0,
    CC.green, counts.green or 0, CC.grey, counts.grey or 0)
end

function Luna.PrintStatus()
  Luna.Refresh() -- make sure it's up to date
  local c, g, qs = Luna.state.char, Luna.state.gear, Luna.state.quests
  local loc = c.loc or {}
  Luna.Print("Status")
  line(("Level %d %s %s (%s) - XP %d / %d, rested %d"):format(
    c.level or 0, tostring(c.race), tostring(c.className), tostring(c.faction),
    c.xp or 0, c.xpMax or 0, c.rested or 0))
  line(("Zone: %s / %s  (continent: %s, map %s, pos %s)"):format(
    loc.zone or "?", loc.subzone ~= "" and loc.subzone or "-", tostring(loc.continent),
    tostring(loc.mapID),
    loc.x and ("%.1f, %.1f"):format(loc.x * 100, loc.y * 100) or "unknown"))
  line(("Bags: %s free of %s   Unspent talent points: %s"):format(
    tostring(c.bagFree), tostring(c.bagTotal), c.talentPoints and tostring(c.talentPoints) or "can't read"))

  -- Gear
  line(("Gear: average item level %s, lowest durability %s, empty slots: %s"):format(
    g.avgIlvl and ("%.1f"):format(g.avgIlvl) or "?",
    g.minDurability and (g.minDurability .. "%") or "?",
    (g.empty and #g.empty > 0) and table.concat(g.empty, ", ") or "none"))
  for _, slotID in ipairs({ 16, 17, 18 }) do
    local it = g.items and g.items[slotID]
    if it and it.weaponSkill then
      line(("  %s: %s (%s%s)"):format(it.slot, it.name, it.weaponSkill,
        it.skillRank and (" " .. it.skillRank .. "/" .. it.skillCap) or ""))
    end
  end
  if not g.skillsReadable then line("  |cff888888(this Forever client doesn't let addons read weapon skills - check your Skills tab yourself)|r") end
  for _, w in ipairs(g.warnings or {}) do line("|cffff8040! " .. w .. "|r") end
  if g.pending then line("|cff888888Some items still loading - try again in a moment.|r") end

  -- Quests
  line(("Quests: %d in log, %d ready to turn in, %d group/elite"):format(#(qs.list or {}), qs.complete or 0, qs.group or 0))
  line("  " .. colorCounts(qs.counts or {}))
  if (qs.collapsedHeaders or 0) > 0 then
    line(("|cffff8040%d quest log header(s) are collapsed - quests under them are hidden from Luna. Expand them.|r"):format(qs.collapsedHeaders))
  end
  line("QuestieDB: " .. Luna.Questie.StatusText())
end

local function buildDebugReport()
  local c, qs = Luna.state.char, Luna.state.quests
  local out = {
    "Luna " .. Luna.VERSION,
    API.BuildString(),
    "Debug messages: " .. (Luna.db.debug and "ON" or "OFF"),
    "",
    "== Game API availability ==",
  }
  for _, l in ipairs(API.Report()) do out[#out + 1] = l end
  out[#out + 1] = "Unknown events: " .. (#Luna.unknownEvents > 0 and table.concat(Luna.unknownEvents, ", ") or "none")
  out[#out + 1] = ""
  out[#out + 1] = "== Other addons =="
  out[#out + 1] = "QuestieDB: " .. Luna.Questie.StatusText()
  if Luna.DataStore and Luna.DataStore.StatusText then
    out[#out + 1] = "LunaDB recorder: " .. Luna.DataStore.StatusText()
  end
  local seenLevels = 0
  for _ in pairs(Luna.db.mobLevels or {}) do seenLevels = seenLevels + 1 end
  out[#out + 1] = "Mob levels (safer spots): " .. tostring(Luna.Questie.mobMapState) .. ", " .. seenLevels .. " real levels seen in game"
  do
    local n = 0
    for _ in pairs(Luna.Questie.MissingGivers and Luna.Questie.MissingGivers() or {}) do n = n + 1 end
    out[#out + 1] = "Quest givers marked missing (Skip at the spot): " .. n
  end
  if Luna.Travel then
    local ok, line = pcall(Luna.Travel.ReportLine)
    out[#out + 1] = ok and line or ("Travel: error " .. tostring(line))
  end
  if Luna.Prep then
    local ok, line = pcall(Luna.Prep.ReportLine)
    out[#out + 1] = ok and line or ("Prep: error " .. tostring(line))
  end
  if Luna.Tuning then
    local ok, line = pcall(Luna.Tuning.SummaryLine)
    out[#out + 1] = ok and line or ("Tuning: error " .. tostring(line))
  end
  out[#out + 1] = "WaypointUI API present: " .. (Luna.Nav.HasWaypointUI() and "yes" or "no")
  out[#out + 1] = "Arrow will use: " .. Luna.Nav.ProviderName() .. (Luna.Nav.following and " (following)" or "")
  Luna.Locate.BuildZoneIndex()
  out[#out + 1] = "Zone index (zone name -> map ID): " .. Luna.Locate.ZoneIndexSize() .. " zones"
  out[#out + 1] = ""
  out[#out + 1] = "== Character =="
  out[#out + 1] = ("level %s, faction %s, zone '%s', subzone '%s', continent '%s', mapID %s"):format(
    tostring(c.level), tostring(c.faction), tostring(c.loc and c.loc.zone), tostring(c.loc and c.loc.subzone),
    tostring(c.loc and c.loc.continent), tostring(c.loc and c.loc.mapID))
  out[#out + 1] = ("quest log source: %s, quests: %d, collapsed headers: %d"):format(
    tostring(qs.source), #(qs.list or {}), qs.collapsedHeaders or 0)
  out[#out + 1] = "Quest log headers not in Data/Zones.lua: " ..
    ((Luna.state.unknownHeaders and #Luna.state.unknownHeaders > 0) and table.concat(Luna.state.unknownHeaders, ", ") or "none")
  out[#out + 1] = ""
  local pin, pinUntil = Luna.Ranking.PinnedZone()
  local rt = Luna.state.route
  local chLabel = rt and rt.chapter and (rt.chapter.label or rt.chapter.zone) or "-"
  out[#out + 1] = ("Difficulty: %s (planning as level %d) | Route: %s (%s) | Staying in: %s | Set aside: %s"):format(
    Luna.db.difficulty or "Normal", Luna.PlanLevel(),
    Luna.Ranking.RouteMode(), chLabel,
    pin and (pin .. (pinUntil and (" until " .. pinUntil) or "")) or "-", Luna.Ranking.AvoidText() or "-")
  out[#out + 1] = ("Auto turn-in: %s | Auto accept: %s | Auto-sell junk: %s | Min durability: %s"):format(
    tostring(Luna.db.autoTurnIn), tostring(Luna.db.autoAccept), tostring(Luna.db.autoSellJunk),
    Luna.state.gear and Luna.state.gear.minDurability and (Luna.state.gear.minDurability .. "%") or "?")
  out[#out + 1] = "Auto-quest functions: " .. Luna.Auto.Report()
  out[#out + 1] = "== Next steps (style: " .. Luna.db.questStyle .. ") =="
  out[#out + 1] = ("pickups available: %d total from QuestieDB, %d in your zone / top zone and wanted; %d dungeon quests set aside"):format(
    #(Luna.Questie.available or {}), Luna.state.pickupCount or 0, #(Luna.Questie.dungeonAvailable or {}))
  do -- finished quests waiting in other zones (Steps.lua, step 2b)
    local b = Luna.state.backlog
    if b then
      local z = {}
      for name, n in pairs(b.zones) do z[#z + 1] = name .. " " .. n end
      out[#out + 1] = ("Backlog: %d finished quest(s) elsewhere (%s) | %d on the route now (%s)"):format(
        b.count, #z > 0 and table.concat(z, ", ") or "-", b.moved, b.mode)
    end
  end
  for i, s in ipairs(Luna.state.steps or {}) do
    local title = s.quest.title or "?"
    if s.kind == "travel" or s.kind == "train" then -- show what the step says, minus colours
      title = (s.text or title):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") .. (s.note and (" - " .. s.note) or "")
    end
    out[#out + 1] = ("%d. [%s] %s (%s) from you %s, from previous stop %s, loc %s"):format(i, s.kind,
      title, s.quest.zone or "?", Luna.Steps.DistanceText(s),
      s.leg and ("%d yd"):format(s.leg) or "-", (s.target and s.target.source or "none") .. (s.section and (" [" .. s.section .. (s.note and (": " .. s.note) or "") .. "]") or ""))
  end
  for _, k in ipairs(Luna.state.skipped or {}) do
    out[#out + 1] = ("skipped: %s - %s"):format(k.quest.title or "?", k.reason)
  end
  out[#out + 1] = ""
  out[#out + 1] = "== Location probe (what each game function says, per quest) =="
  for i, q in ipairs(qs.list or {}) do
    if i > 8 then break end
    out[#out + 1] = ("%s [id %s, %s]: %s"):format(q.title or "?", tostring(q.questID), q.zone or "?", Luna.Locate.Probe(q))
  end
  out[#out + 1] = ""
  out[#out + 1] = "== Ranking (all scored zones) =="
  for i, r in ipairs(Luna.state.ranking or {}) do
    out[#out + 1] = ("%d. %s (%d-%d) score %.1f - %s"):format(i, r.name, r.zone.min, r.zone.max, r.score, table.concat(r.reasons, "; "))
  end
  return table.concat(out, "\n")
end

-- Report button: diagnostics + caught errors in one copy window.
function Luna.ShowReport()
  Luna.Refresh()
  local text = buildDebugReport()
  local errs = Luna.db.errors
  text = text .. "\n\n== Caught errors (" .. #errs .. ") ==\n" .. (#errs > 0 and table.concat(errs, "\n\n") or "none")
  Luna.Panel.ShowCopyWindow("Luna report", text)
end

-- Style button: Balanced -> Speed ("Fastest") -> Slow ("Every Quest") -> Balanced ...
Luna.STYLE_LABEL = { ["Fastest"] = "Speed", ["Balanced"] = "Balanced", ["Every Quest"] = "Slow" }
local STYLE_CYCLE = { ["Balanced"] = "Fastest", ["Fastest"] = "Every Quest", ["Every Quest"] = "Balanced" }

function Luna.SetStyle(styleKey)
  if not Luna.STYLE_LABEL[styleKey] then return end
  local wasSlow = Luna.db.questStyle == "Every Quest"
  local isSlow = styleKey == "Every Quest"
  Luna.db.questStyle = styleKey
  Luna.Print("Quest pacing: " .. (Luna.STYLE_LABEL[styleKey] or styleKey))
  if Luna.Steps and Luna.Steps.ClearSticky then Luna.Steps.ClearSticky() end
  if wasSlow ~= isSlow and Luna.Questie and Luna.Questie.RequestScan then
    Luna.Questie.RequestScan()
  end
  Luna.RequestRefresh("style")
end

function Luna.CycleStyle()
  Luna.SetStyle(STYLE_CYCLE[Luna.db.questStyle] or "Balanced")
end

function Luna.ToggleClassPriority(val)
  if val ~= nil then
    Luna.db.prioritizeClassQuests = val and true or false
  else
    Luna.db.prioritizeClassQuests = (Luna.db.prioritizeClassQuests == false)
  end
  Luna.Print("Prioritize class quests: " .. (Luna.db.prioritizeClassQuests and "ON" or "OFF"))
  if Luna.Steps and Luna.Steps.ClearSticky then Luna.Steps.ClearSticky() end
  Luna.RequestRefresh("classPriority")
end

function Luna.ShowErrors()
  local errs = Luna.db.errors
  if #errs == 0 then
    Luna.Print("No errors caught. Nice!")
    return
  end
  local text = "Luna " .. Luna.VERSION .. " | " .. API.BuildString() .. "\n\n" .. table.concat(errs, "\n\n")
  Luna.Panel.ShowCopyWindow(("Luna errors (%d)"):format(#errs), text)
end

function Luna.ShowTuning()
  if not Luna.Tuning then return end
  Luna.Panel.ShowCopyWindow("Luna tuning data", Luna.Tuning.BuildReport())
end

-- Privacy-safe bug & feedback bundle for GitHub issues (no character or realm name).
local function buildBugReport()
  Luna.Refresh()
  local c = Luna.state.char or {}
  local loc = c.loc or {}
  local qs = Luna.state.quests or {}
  local okT, travelLine = false, nil
  if Luna.Travel and Luna.Travel.ReportLine then
    okT, travelLine = pcall(Luna.Travel.ReportLine)
  end
  local okTu, tuningLine = false, nil
  if Luna.Tuning and Luna.Tuning.SummaryLine then
    okTu, tuningLine = pcall(Luna.Tuning.SummaryLine)
  end

  local out = {
    "### Describe what happened",
    "- Expected: ",
    "- Actual: ",
    "",
    "### Environment",
    "- Luna: `" .. tostring(Luna.VERSION) .. "` | Client: `" .. API.BuildString() .. "`",
    ("- Character: level %s %s (%s) in `%s` (%s, mapID %s)"):format(
      tostring(c.level or 0), tostring(c.className or c.classFile or "?"), tostring(c.faction or "?"),
      tostring(loc.zone or "?"), (loc.subzone and loc.subzone ~= "") and loc.subzone or "-",
      tostring(loc.mapID or "?")),
    ("- Mode: style=`%s`, difficulty=`%s`, route=`%s` (%s), autoTurnIn=`%s`, autoAccept=`%s`"):format(
      tostring(Luna.STYLE_LABEL[Luna.db.questStyle] or Luna.db.questStyle),
      tostring(Luna.db.difficulty or "Normal"),
      tostring(Luna.Ranking and Luna.Ranking.RouteMode and Luna.Ranking.RouteMode() or "Planned"),
      tostring((Luna.state.route and Luna.state.route.chapter and Luna.state.route.chapter.id) or "-"),
      tostring(Luna.db.autoTurnIn), tostring(Luna.db.autoAccept)),
    ("- Data sources: QuestieDB=%s | Arrow=%s | %s | Quests in log=%d"):format(
      Luna.Questie and (Luna.Questie.ready and "ready" or (Luna.Questie.problem or "unavailable")) or "none",
      Luna.Nav and Luna.Nav.ProviderName() or "none",
      Luna.DataStore and ("LunaDB=" .. Luna.DataStore.StatusText()) or "LunaDB=none",
      #(qs.list or {})),
  }
  if okT and travelLine then out[#out + 1] = "- " .. travelLine:gsub("\n", "\n  - ") end
  if okTu and tuningLine then out[#out + 1] = "- " .. tuningLine end

  out[#out + 1] = ""
  out[#out + 1] = "### Top route steps"
  local steps = Luna.state.steps or {}
  if #steps == 0 then
    out[#out + 1] = "- (none)"
  else
    for i = 1, math.min(5, #steps) do
      local s = steps[i]
      local qTitle = (s.quest and s.quest.title) or s.text or "?"
      local qId = s.quest and s.quest.questID and (" #" .. tostring(s.quest.questID)) or ""
      local z = (s.quest and s.quest.zone) or "?"
      local src = (s.target and s.target.source) or "none"
      out[#out + 1] = ("%d. `[%s]` %s%s (%s) - loc: %s"):format(i, s.kind or "?", qTitle, qId, z, src)
    end
  end

  local missingNpcs = {}
  for npcID, rec in pairs(Luna.db.missingNpcs or {}) do
    missingNpcs[#missingNpcs + 1] = { id = tonumber(npcID) or 0, rec = rec }
  end
  if #missingNpcs > 0 then
    table.sort(missingNpcs, function(a, b) return a.id < b.id end)
    out[#out + 1] = ""
    out[#out + 1] = "### Missing quest-giver NPCs flagged via Skip (" .. #missingNpcs .. ")"
    for i = 1, math.min(25, #missingNpcs) do
      local m = missingNpcs[i].rec
      local pos = (m.x and m.y) and (" @ " .. m.x .. "," .. m.y) or ""
      out[#out + 1] = ("- NPC %d (`%s`) for `%s` (#%s) in %s%s (x%d)"):format(
        missingNpcs[i].id, tostring(m.name or "?"), tostring(m.questTitle or "?"),
        tostring(m.questID or "?"), tostring(m.zone or "?"), pos, m.count or 1)
    end
  end

  local errs = Luna.db.errors or {}
  out[#out + 1] = ""
  if #errs == 0 then
    out[#out + 1] = "### Errors\nnone"
  else
    local counts, order = {}, {}
    for _, raw in ipairs(errs) do
      local norm = raw:gsub("^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d ", "")
      if not counts[norm] then
        counts[norm] = 1
        order[#order + 1] = norm
      else
        counts[norm] = counts[norm] + 1
      end
    end
    out[#out + 1] = ("### Errors (%d total, %d unique)"):format(#errs, #order)
    out[#out + 1] = "```"
    for i = 1, math.min(10, #order) do
      local body = order[i]
      if counts[body] > 1 then
        out[#out + 1] = ("[x%d] %s"):format(counts[body], body)
      else
        out[#out + 1] = body
      end
      if i < math.min(10, #order) then out[#out + 1] = "" end
    end
    out[#out + 1] = "```"
  end

  out[#out + 1] = ""
  out[#out + 1] = "_Optional: to help grow clean-room LunaDB or tune routes, attach `WTF/Account/<YOU>/SavedVariables/Luna.lua`._"
  return table.concat(out, "\n")
end

function Luna.ShowBugReport()
  Luna.Panel.ShowCopyWindow("Report a bug / feedback", buildBugReport(), Luna.ISSUES_URL)
end

function Luna.HandleSlash(msg)
  local cmd, rest = (msg or ""):lower():match("^%s*(%S*)%s*(.-)%s*$")

  if cmd == "" or cmd == "toggle" then
    Luna.Panel.Toggle()
  elseif cmd == "help" then
    Luna.Print("Commands:")
    line("/luna - show/hide panel   (/fc works too)")
    line("/luna scale 1.3 - make the panel bigger/smaller (or drag its corner)")
    line("/luna minimap - hide/show the minimap button")
    line("/luna rank - top 3 zones with reasons")
    line("/luna guide [planned|dynamic|next|reset|list] - 1-60 leveling route roadmap")
    line("/luna next - your next 12 steps + what's skipped and why")
    line("/luna dungeons - dungeons for your level + available quests")
    line("/luna buy [zone] - quest & zone AH / vendor shopping list (/luna ah, /luna shop)")
    line("/luna map - open the World Map on your current step")
    line("/luna route - toggle numbered route pins on the World Map")
    line("/luna flights [import|clear] - view or import known flight paths (/luna fp)")
    line("/luna arrow - arrow on/off (same as the panel button)")
    line("/luna skip - skip the current step for good (/luna skip clear to undo)")
    line("/luna back - un-skip the last step you skipped (same as the Back button)")
    line("/luna avoid [levels|forever|clear] - set the shown zone aside (Too hard button)")
    line("/luna stay [zone] [level] - keep questing in a zone, e.g. /luna stay duskwood 30 (/luna stay off)")
    line("/luna focus [quest name | off] - stay on one quest until done (/luna focus shadowfang)")
    line("/luna difficulty relaxed|normal|push - plan 2 levels lower / normal / 2 higher")
    line("/luna auto turnin | accept | junk | off - auto quest & junk selling (Shift pauses)")
    line("/luna pointer - show/hide Luna's own on-screen arrow")
    line("/luna pointer style - change the arrow's look")
    line("/luna pointer size [16-128] - arrow size (or scroll the mouse wheel on the arrow)")
    line("/luna pointer text [50-200] - arrow text size in % (or Shift + mouse wheel on the arrow)")
    line("/luna style speed|balanced|slow - quest pacing (normal/fastest/every also work)")
    line("/luna class [on|off] - toggle prioritizing class quests")
    line("/luna status - what Luna knows about you")
    line("/luna setup - settings")
    line("/luna bug - copy a privacy-safe bug report for GitHub (/luna feedback)")
    line("/luna dev [on|off] - show/hide developer tools in Menu")
    line("/luna tuning [clear] - view/copy route tuning data")
    line("/luna db [export] - view or export recorded clean-room LunaDB quest data")
    line("/luna debug - debug on/off + diagnostics report")
    line("/luna errors - copyable error log  (/luna errors clear)")
    line("/luna refresh - re-read QuestieDB (completed quests, pickups, mob levels)")
    line("/luna reset - reset settings and panel position")
  elseif cmd == "scale" then
    local n = tonumber(rest)
    if not n then
      Luna.Print(("Panel scale is %.2f. Example: /luna scale 1.3 (range 0.7 - 2)"):format(Luna.db.panel.scale or 1))
    else
      Luna.db.panel.scale = math.max(0.7, math.min(2, n))
      Luna.Panel.ApplyScale()
      Luna.Print(("Panel scale set to %.2f"):format(Luna.db.panel.scale))
    end
  elseif cmd == "rank" then
    Luna.Refresh()
    Luna.Ranking.Print()
  elseif cmd == "guide" or cmd == "roadmap" then
    if rest == "planned" or rest == "dynamic" then
      Luna.Ranking.SetRouteMode(rest)
    elseif rest == "next" then
      Luna.Ranking.NextChapter()
    elseif rest == "reset" then
      Luna.Ranking.ResetRoute()
    elseif rest == "list" or rest == "all" then
      Luna.Refresh()
      Luna.Ranking.PrintRoute(true)
    else
      Luna.Refresh()
      Luna.Ranking.PrintRoute(false)
    end
  elseif cmd == "next" then
    Luna.Refresh()
    Luna.Steps.Print()
  elseif cmd == "dungeons" or cmd == "dungeon" then
    Luna.Refresh()
    Luna.Steps.PrintDungeons()
  elseif cmd == "buy" or cmd == "shop" or cmd == "ah" then
    Luna.Refresh()
    if Luna.Prep and Luna.Prep.PrintShoppingList then
      Luna.Prep.PrintShoppingList(rest ~= "" and rest or nil)
    end
  elseif cmd == "map" then
    Luna.Refresh()
    Luna.Panel.OpenMapForStep()
  elseif cmd == "route" or cmd == "maproute" then
    Luna.MapRoute.Toggle()
  elseif cmd == "flights" or cmd == "fp" then
    if rest == "import" then
      Luna.Travel.ImportFromAddons(false)
    elseif rest == "clear" then
      Luna.Travel.ClearNodes()
    else
      Luna.Travel.PrintKnown()
    end
  elseif cmd == "bug" or cmd == "feedback" then
    Luna.ShowBugReport()
  elseif cmd == "tuning" then
    if rest == "clear" then
      Luna.Tuning.Clear()
    else
      Luna.ShowTuning()
    end
  elseif cmd == "db" then
    if rest == "export" then
      Luna.Panel.ShowCopyWindow("LunaDB export", Luna.DataStore.ExportText())
    else
      Luna.Print("LunaDB recorder: " .. Luna.DataStore.StatusText() .. " (/luna db export to copy)")
    end
  elseif cmd == "skip" then
    local list = Luna.Questie.IgnoreList()
    if rest == "clear" then
      wipe(list)
      wipe(Luna.Questie.MissingGivers())
      Luna.Questie.ResetNotOffered()
      Luna.Print("Skip list cleared (and missing quest givers forgotten).")
      Luna.Questie.RequestScan()
      Luna.RequestRefresh("skip")
    else
      Luna.Steps.SkipCurrent(true) -- same as shift-clicking the Skip button
    end
  elseif cmd == "back" then
    Luna.Steps.Back()
  elseif cmd == "avoid" or cmd == "hard" then
    -- /luna avoid [levels]  |  /luna avoid forever  |  /luna avoid clear
    if rest == "clear" then Luna.Ranking.ClearAvoid()
    elseif rest == "forever" then Luna.Ranking.AvoidTop(nil)
    else Luna.Ranking.AvoidTop(tonumber(rest) or 3) end
  elseif cmd == "pointer" then
    if rest == "style" then Luna.Arrow.NextStyle()
    elseif rest:match("^text") then
      local n = tonumber(rest:match("^text%s+(%d+)"))
      if n then
        Luna.Arrow.SetTextSize(n)
        Luna.Print("Arrow text size: " .. Luna.Arrow.TextSizeName())
      else
        Luna.Arrow.ShowSizeSlider()
      end
    elseif rest:match("^size") then
      local n = tonumber(rest:match("^size%s+(%d+)"))
      if n then
        Luna.Arrow.SetArrowSize(n)
        Luna.Print("Arrow size: " .. Luna.Arrow.SizeName())
      else
        Luna.Arrow.ShowSizeSlider()
      end
    else
      Luna.Arrow.Toggle()
      Luna.Print("Luna arrow " .. (Luna.db.arrowFrame.show and "shown" or "hidden") .. ".")
    end
  elseif cmd == "auto" then
    -- /luna auto turnin | accept | junk | off
    if rest == "turnin" or rest == "accept" or rest == "junk" then Luna.Auto.Toggle(rest)
    elseif rest == "off" then
      Luna.Auto.Set("turnin", false); Luna.Auto.Set("accept", false); Luna.Auto.Set("junk", false)
    else Luna.Auto.Set() end -- just show the current state
  elseif cmd == "stay" or cmd == "pin" then
    -- /luna stay [zone] [level]  |  /luna stay off
    -- e.g. /luna stay  |  /luna stay 30  |  /luna stay duskwood  |  /luna stay duskwood 30
    if rest == "off" or rest == "clear" then Luna.Ranking.Unpin()
    else
      local zoneText, lvl = rest:match("^(.-)%s*(%d*)$")
      lvl = tonumber(lvl)
      if zoneText ~= "" then
        local name = Luna.Ranking.FindZone(zoneText)
        if name then Luna.Ranking.PinZone(name, lvl)
        else Luna.Print("No zone called '" .. zoneText .. "' in Data\\Zones.lua.") end
      else
        Luna.Ranking.PinTop(lvl)
      end
    end
  elseif cmd == "focus" then
    if rest == "off" or rest == "clear" then
      Luna.Steps.UnfocusQuest()
    elseif rest ~= "" then
      Luna.Steps.FocusByName(rest)
    else
      local st1 = Luna.state.steps and Luna.state.steps[1]
      if st1 and st1.quest and st1.quest.questID then
        Luna.Steps.FocusQuest(st1.quest.questID, st1.quest.title)
      else
        Luna.Print("Use: /luna focus <quest name> or /luna focus off")
      end
    end
  elseif cmd == "difficulty" or cmd == "diff" then
    local map = { relaxed = "Relaxed", normal = "Normal", push = "Push" }
    if map[rest] then Luna.Ranking.SetDifficulty(map[rest])
    else Luna.Print("Difficulty is " .. (Luna.db.difficulty or "Normal") .. ". Use: /luna difficulty relaxed|normal|push") end
  elseif cmd == "minimap" then
    Luna.Minimap.Toggle()
    Luna.Print("Minimap button " .. (Luna.db.minimap.show and "shown" or "hidden") .. ".")
  elseif cmd == "arrow" then
    Luna.Nav.Toggle()
  elseif cmd == "style" then
    local styles = {
      speed = "Fastest", fastest = "Fastest",
      normal = "Balanced", balanced = "Balanced",
      slow = "Every Quest", every = "Every Quest",
    }
    if styles[rest] then
      Luna.SetStyle(styles[rest])
    else
      local cur = Luna.STYLE_LABEL[Luna.db.questStyle] or Luna.db.questStyle
      Luna.Print("Quest pacing is " .. tostring(cur) .. ". Use /luna style speed | balanced | slow")
    end
  elseif cmd == "class" then
    if rest == "on" then Luna.ToggleClassPriority(true)
    elseif rest == "off" then Luna.ToggleClassPriority(false)
    else Luna.ToggleClassPriority() end
  elseif cmd == "status" then
    Luna.PrintStatus()
  elseif cmd == "setup" or cmd == "settings" then
    Luna.Panel.ShowSettings()
  elseif cmd == "dev" then
    if rest == "on" then Luna.db.devMode = true
    elseif rest == "off" then Luna.db.devMode = false
    else Luna.db.devMode = not Luna.db.devMode end
    Luna.Print("Developer menu tools: " .. (Luna.db.devMode and "ON" or "OFF"))
  elseif cmd == "debug" then
    Luna.db.debug = not Luna.db.debug
    Luna.Print("Debug messages " .. (Luna.db.debug and "ON" or "OFF"))
    Luna.Refresh()
    Luna.Panel.ShowCopyWindow("Luna diagnostics", buildDebugReport())
  elseif cmd == "refresh" or cmd == "rebuild" then
    Luna.Questie.Rebuild()
  elseif cmd == "errors" then
    if rest == "clear" then
      wipe(Luna.db.errors)
      Luna._errorWarned = false
      Luna.Print("Error log cleared.")
    else
      Luna.ShowErrors()
    end
  elseif cmd == "reset" then
    Luna.ResetDB()
    Luna.Print("All settings reset.")
    Luna.RequestRefresh("reset")
  else
    Luna.Print("Unknown command '" .. cmd .. "'. Type /luna help")
  end
end

SLASH_LUNA1 = "/luna"
SLASH_LUNA2 = "/fc"
SlashCmdList["LUNA"] = function(msg)
  Luna.SafeCall("slash", Luna.HandleSlash, msg)
end
