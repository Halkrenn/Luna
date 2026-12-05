--[[ Luna - Ranking.lua
  Phase 1 zone ranking. Scores every zone in Data/Zones.lua for your
  character and keeps them sorted best-first in Luna.state.ranking.

  What counts (Phase 1 - before QuestieDB data is hooked up):
    + your level fits the zone's range (best at ~1/3 into the range)
    + quests in your log for that zone (yellow/orange best, ready-to-turn-in good)
    - red quests, group/elite quests ("skip unless grouped")
    + you're already there / same continent;  - other continent (boat/zeppelin)
  Phase 2 adds: available (not yet picked up) quests from QuestieDB, and real distances.

  All the weights are in WEIGHTS below so you can tune them.
]]
local _, Luna = ...
local R = {}
Luna.Ranking = R

R.WEIGHTS = {
  levelFit = 40,       -- max points for a perfect level match
  perLevelOff = 5,     -- minus this per level away from the sweet spot
  belowMinPenalty = 6, -- extra minus per level you're BELOW the zone's minimum
  -- Quests already in your log count MORE than ones you could pick up:
  -- no trip to the quest giver, and often half done. Finish what you started.
  goodQuest = 10,      -- per yellow/orange quest in your log there
  greenQuest = 5,      -- per green quest
  redQuest = -5,       -- per red quest
  groupQuest = -2,     -- per group/elite quest
  turnIn = 6,          -- per quest ready to turn in there
  pickupGood = 2,      -- per yellow/orange quest you could pick up there (QuestieDB)
  pickupGreen = 1,     -- per green quest you could pick up there
  pickupGoodCap = 10,  -- count at most this many (a huge list shouldn't outweigh
  pickupGreenCap = 5,  --   quests you already have)
  hereBonus = 12,      -- you're standing in this zone
  unfinishedBonus = 10,-- extra if you're here AND still have doable quests here
  stickyBonus = 15,    -- the zone Luna recommended last time keeps this bonus, so the
                       -- pick only changes when another zone is CLEARLY better (no flip-flopping)
  travelPer1000 = 4,   -- minus this per 1000 yards from you to the zone's middle...
  travelMax = 24,      -- ...but never more than this (a long trip is a long trip)
  sameContinent = 5,
  otherContinent = -8,
}

---------------------------------------------------------------------------
-- Steering Luna. Nothing here is tied to a particular zone: every action works
-- on whatever zone Luna is recommending at the moment you press the button.
--
--  * Too hard : set the recommended zone aside until level X (or until you
--               bring it back). It comes back on its own at that level.
--  * Stay     : pin the recommended zone until level X (or until you unpin).
--               Luna then plans only that zone's quests (+ turn-ins anywhere).
--  * Difficulty (Relaxed / Normal / Push): Luna plans as if you were 2 levels
--               lower (Relaxed) or 2 levels higher (Push).
--
-- Too hard and Stay are saved per character:
--   LunaDB.avoid["Name-Realm"]["wetlands"] = { name = "Wetlands", untilLevel = 28 }
--   LunaDB.pin["Name-Realm"] = { name = "Duskwood", untilLevel = 30 }
-- untilLevel = nil means "until I change it myself".
---------------------------------------------------------------------------
R.DIFFICULTY_OFFSET = { Relaxed = -2, Normal = 0, Push = 2 }

local function charKey()
  return (UnitName("player") or "?") .. "-" .. (GetRealmName and GetRealmName() or "?")
end

local function avoidList()
  Luna.db.avoid = Luna.db.avoid or {}
  local key = charKey()
  Luna.db.avoid[key] = Luna.db.avoid[key] or {}
  return Luna.db.avoid[key]
end
R.AvoidList = avoidList

local function realLevel() return Luna.state.char.level or 1 end

-- The level Luna plans with: your level + the difficulty offset.
function Luna.PlanLevel()
  return realLevel() + (R.DIFFICULTY_OFFSET[Luna.db.difficulty] or 0)
end

-- Quest colour used for DECISIONS (skip / count / rank).
-- The "too hard" side (orange/red) follows the difficulty setting;
-- the "too easy" side (green/grey) always uses your real level, so Relaxed
-- never sends you to grey quests and Push never skips your yellow ones.
function Luna.PlanColor(questLevel)
  local real = Luna.QuestColor(questLevel, realLevel())
  if real == "green" or real == "grey" then return real end
  local plan = Luna.QuestColor(questLevel, Luna.PlanLevel())
  if plan == "green" or plan == "grey" then return "yellow" end
  return plan
end

-- Lower-case set of every zone in Data/Zones.lua.
local knownLower
function R.IsKnownZone(name)
  if not name then return false end
  if not knownLower then
    knownLower = {}
    for n in pairs(Luna.Data.Zones) do knownLower[n:lower()] = true end
  end
  return knownLower[name:lower()] or false
end

local function untilText(untilLevel)
  return untilLevel and ("until level %d"):format(untilLevel) or "until you change it"
end

-- Returns true, untilLevel if this zone is set aside, else nil.
function R.IsAvoided(zoneName)
  if not zoneName then return nil end
  local e = avoidList()[zoneName:lower()]
  if e then return true, e.untilLevel end
  return nil
end

function R.TopZone() return Luna.state.ranking and Luna.state.ranking[1] end

-- Sets aside the zone Luna is recommending. levels = 3 / 5 / nil (= until you undo).
function R.AvoidTop(levels)
  local top = R.TopZone()
  if not top then Luna.Print("No zone to set aside."); return end
  local untilLevel = levels and (realLevel() + levels) or nil
  avoidList()[top.name:lower()] = { name = top.name, untilLevel = untilLevel }
  if R.PinnedZone() == top.name then R.Unpin(true) end
  R.SetLastTop(nil) -- no "sticky" bonus for the zone you just left
  if Luna.Steps and Luna.Steps.ClearSticky then Luna.Steps.ClearSticky() end
  if Luna.Tuning and Luna.Tuning.OnZoneOverride then
    Luna.SafeCall("Tuning zone", Luna.Tuning.OnZoneOverride, "avoid", top.name)
  end
  Luna.Print(("%s set aside %s. Turn-ins there stay on your route."):format(top.name, untilText(untilLevel)))
  Luna.RequestRefresh("avoid")
end

function R.ClearAvoid()
  wipe(avoidList())
  Luna.Print("All zones are back on the list.")
  Luna.RequestRefresh("avoid clear")
end

function R.UnavoidZone(name)
  if not name then return end
  local avoid = avoidList()
  local key = name:lower()
  if not avoid[key] then return end
  local proper = avoid[key].name or name
  avoid[key] = nil
  Luna.Print(("%s is back on the list."):format(proper))
  Luna.RequestRefresh("unavoid")
end

-- Text like "Wetlands (until 28), Badlands (until you change it)" or nil.
function R.AvoidText()
  local parts = {}
  for _, e in pairs(avoidList()) do
    parts[#parts + 1] = ("%s (%s)"):format(e.name, e.untilLevel and ("until " .. e.untilLevel) or "until you undo it")
  end
  table.sort(parts)
  return #parts > 0 and table.concat(parts, ", ") or nil
end

-- Pin ("Stay") ------------------------------------------------------------
local function pinData()
  Luna.db.pin = Luna.db.pin or {}
  return Luna.db.pin[charKey()]
end

function R.PinnedZone()
  local p = pinData()
  return p and p.name or nil, p and p.untilLevel or nil
end

-- Finds a zone in Data/Zones.lua by name, ignoring case ("dusk" -> "Duskwood").
function R.FindZone(text)
  if not text or text == "" then return nil end
  text = text:lower()
  local best
  for name in pairs(Luna.Data.Zones) do
    local low = name:lower()
    if low == text then return name end
    if low:sub(1, #text) == text then best = best or name end
  end
  return best
end

-- Pins a zone by name. untilLevel = number or nil (= until you unpin).
function R.PinZone(name, untilLevel)
  if not name or not Luna.Data.Zones[name] then Luna.Print("Unknown zone: " .. tostring(name)); return end
  if untilLevel and untilLevel <= realLevel() then
    Luna.Print(("You're already level %d - pick a higher level."):format(realLevel()))
    return
  end
  Luna.db.pin = Luna.db.pin or {}
  Luna.db.pin[charKey()] = { name = name, untilLevel = untilLevel }
  avoidList()[name:lower()] = nil -- staying somewhere overrides "too hard"
  if Luna.Steps and Luna.Steps.ClearSticky then Luna.Steps.ClearSticky() end
  if Luna.Tuning and Luna.Tuning.OnZoneOverride then
    Luna.SafeCall("Tuning zone", Luna.Tuning.OnZoneOverride, "pin", name)
  end
  Luna.Print(("Staying in %s %s. Only quests there are planned (turn-ins anywhere)."):format(name, untilText(untilLevel)))
  Luna.RequestRefresh("pin")
end

-- Pins the zone Luna is recommending right now.
function R.PinTop(untilLevel)
  local top = R.TopZone()
  if not top then Luna.Print("No zone to stay in."); return end
  R.PinZone(top.name, untilLevel)
end

function R.Unpin(quiet)
  if not pinData() then return end
  Luna.db.pin[charKey()] = nil
  if Luna.Steps and Luna.Steps.ClearSticky then Luna.Steps.ClearSticky() end
  if not quiet then Luna.Print("Unpinned - Luna picks the best zone again.") end
  Luna.RequestRefresh("unpin")
end

-- Difficulty ----------------------------------------------------------------
local DIFF_ORDER = { "Normal", "Relaxed", "Push" }
function R.SetDifficulty(name)
  if not R.DIFFICULTY_OFFSET[name] then return end
  Luna.db.difficulty = name
  local help = {
    Relaxed = "plans as if you were 2 levels lower (orange quests skipped, easier zones)",
    Normal  = "plans for your real level",
    Push    = "plans as if you were 2 levels higher (harder zones, red-ish quests kept)",
  }
  Luna.Print(("Difficulty: %s - %s."):format(name, help[name]))
  R.SetLastTop(nil)
  if Luna.Steps and Luna.Steps.ClearSticky then Luna.Steps.ClearSticky() end
  Luna.RequestRefresh("difficulty")
end

function R.CycleDifficulty()
  local cur = Luna.db.difficulty or "Normal"
  for i, n in ipairs(DIFF_ORDER) do
    if n == cur then R.SetDifficulty(DIFF_ORDER[i % #DIFF_ORDER + 1]); return end
  end
  R.SetDifficulty("Normal")
end

-- Returns a result table, or nil if the zone is way off for your level.
-- Yards from you to the middle of a zone (same continent only), or nil.
-- Zone middles never move, so they're looked up once and kept.
local zoneMiddle = {}
local playerPos -- set at the start of each R.Compute

-- Same rule as the route (Steps.lua): an orange quest more than WAIT_WITHIN
-- levels above your planning level waits, so it shouldn't keep you in a zone.
local function tooHighForNow(questLevel, plan)
  return questLevel and questLevel > 0 and questLevel - plan > (Luna.Steps.WAIT_WITHIN or 2)
end

function R.ZoneDistance(name)
  if not playerPos then return nil end
  local m = zoneMiddle[name]
  if m == nil then
    local mapID = Luna.Locate.MapIDForZone(name)
    local c, x, y = Luna.Locate.ToWorld(mapID, 0.5, 0.5)
    m = c and { continent = c, x = x, y = y } or false
    if c then zoneMiddle[name] = m end -- (don't cache failures: the map index may not be ready yet)
  end
  if not m or m.continent ~= playerPos.continent then return nil end
  return math.sqrt((m.x - playerPos.x) ^ 2 + (m.y - playerPos.y) ^ 2)
end

-- The zone Luna recommended last time, saved per character so a /reload
-- or logging out doesn't make the pick jump to a different zone.
function R.GetLastTop()
  Luna.db.lastTop = Luna.db.lastTop or {}
  return Luna.db.lastTop[charKey()]
end
function R.SetLastTop(name)
  Luna.db.lastTop = Luna.db.lastTop or {}
  Luna.db.lastTop[charKey()] = name
end

-- Planned 1-60 route helpers ------------------------------------------------
local function routeStore()
  Luna.db.routeState = Luna.db.routeState or {}
  local key = charKey()
  local s = Luna.db.routeState[key]
  if type(s) ~= "table" then
    s = { skipped = {}, manualId = nil }
    Luna.db.routeState[key] = s
  end
  s.skipped = s.skipped or {}
  return s
end

local function raceMatches(races, raceName)
  if not races then return true end
  if not raceName or raceName == "" then return true end
  local low = raceName:lower()
  for _, r in ipairs(races) do
    if r:lower() == low then return true end
  end
  return false
end

local function chapterDoable(r)
  return (r and r.info and r.info.doable) or 0
end

function R.RouteMode()
  return (Luna.db and Luna.db.routeMode == "Dynamic") and "Dynamic" or "Planned"
end

function R.SetRouteMode(mode)
  local norm = type(mode) == "string" and mode:lower() or ""
  local nextMode = (norm == "dynamic" and "Dynamic") or (norm == "planned" and "Planned") or nil
  if not nextMode then return end
  Luna.db.routeMode = nextMode
  R.SetLastTop(nil)
  if Luna.Steps and Luna.Steps.ClearSticky then Luna.Steps.ClearSticky() end
  Luna.Print(nextMode == "Planned"
    and "Leveling route: Planned (1-60 chapters)."
    or "Leveling route: Dynamic (score-based).")
  Luna.RequestRefresh("routeMode")
end

function R.ToggleRouteMode()
  R.SetRouteMode(R.RouteMode() == "Planned" and "Dynamic" or "Planned")
end

function R.HasRouteOverrides()
  local st = routeStore()
  return st.manualId ~= nil or next(st.skipped) ~= nil
end

function R.IsChapterSkipped(chapterId)
  if not chapterId then return false end
  return routeStore().skipped[chapterId] == true
end

function R.EligibleChapters()
  local c = Luna.state.char or {}
  local faction = c.factionCode
  local race = c.race
  local hereLower = ((c.loc and c.loc.zone) or ""):lower()
  local routes = (Luna.Data and Luna.Data.Routes and faction and Luna.Data.Routes[faction]) or {}
  local out = {}
  for _, ch in ipairs(routes) do
    if ch.zone and Luna.Data.Zones[ch.zone] then
      local zLow = ch.zone:lower()
      local hereOk = (not ch.onlyIfHere) or (zLow == hereLower)
      local raceOk = raceMatches(ch.races, race) or (zLow == hereLower)
      if hereOk and raceOk then
        out[#out + 1] = ch
      end
    end
  end
  return out
end

function R.ActiveChapter()
  local rt = Luna.state.route
  if not rt then return nil, nil end
  return rt.chapter, rt.nextChapter
end

function R.NextChapter()
  local ch = R.ActiveChapter()
  if not ch then
    Luna.Print("No active route chapter to advance from.")
    return
  end
  local st = routeStore()
  st.skipped[ch.id] = true
  st.manualId = nil
  R.SetLastTop(nil)
  if Luna.Steps and Luna.Steps.ClearSticky then Luna.Steps.ClearSticky() end
  Luna.Print(("Moved past chapter: %s."):format(ch.label or ch.zone))
  Luna.RequestRefresh("routeNext")
end

function R.JumpToChapter(chapterId)
  local c = Luna.state.char or {}
  local routes = (Luna.Data and Luna.Data.Routes and c.factionCode and Luna.Data.Routes[c.factionCode]) or {}
  local target
  for _, ch in ipairs(routes) do
    if ch.id == chapterId then target = ch; break end
  end
  if not target then
    Luna.Print("Unknown route chapter: " .. tostring(chapterId))
    return
  end
  Luna.db.routeMode = "Planned"
  R.Unpin(true)
  avoidList()[target.zone:lower()] = nil
  local st = routeStore()
  st.skipped[chapterId] = nil
  st.manualId = chapterId
  R.SetLastTop(nil)
  if Luna.Steps and Luna.Steps.ClearSticky then Luna.Steps.ClearSticky() end
  Luna.Print(("Jumped to route chapter: %s."):format(target.label or target.zone))
  Luna.RequestRefresh("routeJump")
end

function R.ResetRoute()
  local st = routeStore()
  wipe(st.skipped)
  st.manualId = nil
  R.SetLastTop(nil)
  if Luna.Steps and Luna.Steps.ClearSticky then Luna.Steps.ClearSticky() end
  Luna.Print("Planned route progress reset.")
  Luna.RequestRefresh("routeReset")
end

function R.PrintRoute(showAll)
  local mode = R.RouteMode()
  local ch, nextCh = R.ActiveChapter()
  local eligible = R.EligibleChapters()
  Luna.Print(("Leveling route (%s):"):format(mode))
  if ch then
    local dng = ch.dungeon and (" |cffb48cff[Dungeon: " .. ch.dungeon .. "]|r") or ""
    DEFAULT_CHAT_FRAME:AddMessage(("  Active: |cffffd100%s|r%s"):format(ch.label or ch.zone, dng))
    if ch.tip then
      DEFAULT_CHAT_FRAME:AddMessage("  Tip: " .. ch.tip)
    end
    if nextCh then
      DEFAULT_CHAT_FRAME:AddMessage("  Next up: |cff888888" .. (nextCh.label or nextCh.zone) .. "|r")
    end
  elseif mode == "Planned" then
    DEFAULT_CHAT_FRAME:AddMessage("  No active chapter (falling back to Dynamic zone ranking).")
  else
    DEFAULT_CHAT_FRAME:AddMessage("  Using Dynamic score-based zone picking.")
  end
  local st = routeStore()
  local startIdx, stopIdx = 1, #eligible
  if not showAll and #eligible > 6 then
    local center = (Luna.state.route and Luna.state.route.index) or 1
    if not (Luna.state.route and Luna.state.route.index) then
      local lvl = Luna.PlanLevel()
      for i, e in ipairs(eligible) do
        if lvl >= e.min - 1 and lvl <= e.max + 1 then center = i; break end
      end
    end
    startIdx = math.max(1, center - 1)
    stopIdx = math.min(#eligible, startIdx + 5)
  end
  for i = startIdx, stopIdx do
    local e = eligible[i]
    local tag = (ch and ch.id == e.id and " |cff40ff40(current)|r")
      or (st.skipped[e.id] and " |cff888888(skipped)|r")
      or ""
    local dng = e.dungeon and (" |cff888888[" .. e.dungeon .. "]|r") or ""
    DEFAULT_CHAT_FRAME:AddMessage(("  %d. %s%s%s"):format(i, e.label or e.zone, dng, tag))
  end
end

local function selectChapter(eligible, level, getZoneResult, hereLower, avoid)
  local st = routeStore()
  local hasData = (Luna.Questie and Luna.Questie.ready) or false

  local function isUsable(ch, ignoreSkip)
    if not ch or not ch.zone then return false end
    if avoid[ch.zone:lower()] then return false end
    if not ignoreSkip and st.skipped[ch.id] then return false end
    return true
  end

  local function hasWork(ch)
    if not hasData then return true end
    return chapterDoable(getZoneResult(ch.zone)) > 0
  end

  local function nextUsableAfter(idx)
    for j = idx + 1, #eligible do
      local nxt = eligible[j]
      if isUsable(nxt) and hasWork(nxt) then return nxt end
    end
    for j = idx + 1, #eligible do
      local nxt = eligible[j]
      if isUsable(nxt) then return nxt end
    end
    return nil
  end

  -- Manual chapter override remains active until avoided, skipped, or outleveled.
  if st.manualId then
    for i, ch in ipairs(eligible) do
      if ch.id == st.manualId then
        if not avoid[ch.zone:lower()] and level <= ch.max + 2 then
          return ch, nextUsableAfter(i), i, #eligible
        end
        break
      end
    end
    st.manualId = nil
  end

  -- Pass 1: tight level bracket [min - 1, max] with doable work.
  local matches = {}
  for i, ch in ipairs(eligible) do
    if isUsable(ch) and hasWork(ch) and level >= ch.min - 1 and level <= ch.max then
      matches[#matches + 1] = { idx = i, ch = ch }
    end
  end
  if #matches > 0 then
    local chosen = matches[1]
    for _, m in ipairs(matches) do
      if m.ch.onlyIfHere and m.ch.zone:lower() == hereLower then
        chosen = m
        break
      end
    end
    if not chosen.ch.onlyIfHere then
      for _, m in ipairs(matches) do
        if m.ch.zone:lower() == hereLower then
          chosen = m
          break
        end
      end
    end
    return chosen.ch, nextUsableAfter(chosen.idx), chosen.idx, #eligible
  end

  -- Pass 2: graceful buffer [min - 2, max + 2] with doable work.
  for i, ch in ipairs(eligible) do
    if isUsable(ch) and hasWork(ch) and level >= ch.min - 2 and level <= ch.max + 2 then
      return ch, nextUsableAfter(i), i, #eligible
    end
  end

  -- Pass 3: closest usable chapter with doable work.
  local bestIdx, bestCh, bestDist = nil, nil, math.huge
  for i, ch in ipairs(eligible) do
    if isUsable(ch) and hasWork(ch) then
      local mid = (ch.min + ch.max) * 0.5
      local dist = math.abs(level - mid) - (ch.max >= level and 0.01 or 0)
      if dist < bestDist then
        bestIdx, bestCh, bestDist = i, ch, dist
      end
    end
  end
  if bestCh then
    return bestCh, nextUsableAfter(bestIdx), bestIdx, #eligible
  end

  -- Pass 4: first usable chapter in buffer even if all quests are cleared.
  for i, ch in ipairs(eligible) do
    if isUsable(ch) and level >= ch.min - 2 and level <= ch.max + 2 then
      return ch, nextUsableAfter(i), i, #eligible
    end
  end

  return nil, nil, nil, #eligible
end

-- level = the level Luna plans with (Luna.PlanLevel). force = score it even if
-- the level is way off (used for a pinned zone).
function R.ScoreZone(name, z, level, hereLower, continent, qs, force)
  if not force then
    if level > z.max + 2 then return nil end  -- everything there is grey for you
    if level < z.min - 5 then return nil end  -- far too dangerous
  end

  local W = R.WEIGHTS
  local score, reasons = 0, {}

  -- 1) Level fit. Sweet spot = about a third of the way into the range.
  local sweet = z.min + (z.max - z.min) * 0.35
  score = score + W.levelFit - W.perLevelOff * math.abs(level - sweet)
  if level < z.min then
    score = score - W.belowMinPenalty * (z.min - level)
    reasons[#reasons + 1] = ("A bit high for you (zone is %d-%d)"):format(z.min, z.max)
  elseif level >= z.max - 1 then
    reasons[#reasons + 1] = ("You're near the top of %d-%d; quests turning green"):format(z.min, z.max)
  else
    reasons[#reasons + 1] = ("Level range %d-%d fits you"):format(z.min, z.max)
  end

  -- 2) Quests already in your log for this zone.
  local zq = (R.whereZone or qs.byZone or {})[name:lower()]
  local doable = 0 -- quests here you can actually do or hand in right now
  -- Short facts for the panel ("12 quests · 2 to turn in"); reasons stay for /luna rank.
  local info = { quests = 0, done = 0, red = 0, pickups = 0, here = false, otherContinent = false }
  local grouped = (IsInGroup and IsInGroup()) or false
  local style = (Luna.db and Luna.db.questStyle) or "Balanced"
  if zq and #zq > 0 then
    local good, green, red, group, done, waiting = 0, 0, 0, 0, 0, 0
    for _, q in ipairs(zq) do
      local color = Luna.PlanColor(q.level) -- follows the difficulty setting
      if q.isComplete then done = done + 1
      elseif q.isGroup and not grouped then group = group + 1
      -- orange quests the route makes wait (Steps.lua) aren't "doable" here yet
      elseif tooHighForNow(q.level, level) then waiting = waiting + 1
      elseif color == "yellow" or color == "orange" then good = good + 1
      elseif color == "green" or color == "grey" then
        local prioClass = not (Luna.db and Luna.db.prioritizeClassQuests == false)
        local isSpecial = Luna.Steps and ((prioClass and Luna.Steps.IsClassQuest and Luna.Steps.IsClassQuest(q)) or (Luna.Steps.IsDungeonChain and Luna.Steps.IsDungeonChain(q)))
        if isSpecial or style == "Every Quest" or (style == "Balanced" and color == "green") then
          green = green + 1
        end
      elseif color == "red" then red = red + 1
      end
    end
    score = score + W.goodQuest * good + W.greenQuest * green + W.redQuest * red
                  + W.groupQuest * group + W.turnIn * done
    doable = good + green + done
    info.quests, info.done, info.red = #zq, done, red
    local txt = ("%d quest(s) in your log here"):format(#zq)
    if done > 0 then txt = txt .. (", %d ready to turn in"):format(done) end
    if red > 0 then txt = txt .. (", %d red"):format(red) end
    if waiting > 0 then txt = txt .. (", %d waiting until you're stronger"):format(waiting) end
    if group > 0 then txt = txt .. (", %d group (skip unless grouped)"):format(group) end
    reasons[#reasons + 1] = txt
  end

  -- 2b) New quests you could pick up there (from QuestieDB's scan).
  local pick = R.pickupsByZone and R.pickupsByZone[name:lower()]
  if pick and (pick.good + pick.green) > 0 then
    score = score + W.pickupGood * math.min(pick.good, W.pickupGoodCap)
                  + W.pickupGreen * math.min(pick.green, W.pickupGreenCap)
    reasons[#reasons + 1] = ("%d new quest(s) to pick up"):format(pick.good + pick.green)
    info.pickups = pick.good + pick.green
  end
  info.doable = doable + info.pickups -- 0 = nothing left for you here

  -- 3) Closeness.
  if name:lower() == hereLower then
    info.here = true
    score = score + W.hereBonus
    local unfin = (style == "Fastest" and 5) or (style == "Every Quest" and 22) or W.unfinishedBonus
    if doable > 0 or (style == "Every Quest" and info.pickups > 0) then
      score = score + unfin
      reasons[#reasons + 1] = "You're already here - finish these first"
    else
      reasons[#reasons + 1] = "You're already here"
    end
  elseif continent and z.continent == continent then
    score = score + W.sameContinent
    -- How far is it? Next door beats the other end of the continent.
    local yards = R.ZoneDistance(name)
    if yards then
      score = score - math.min(W.travelMax, W.travelPer1000 * yards / 1000)
      info.yards = yards
      reasons[#reasons + 1] = yards < 2500 and "Close by" or ("About %d yards away"):format(math.floor(yards / 100) * 100)
    else
      reasons[#reasons + 1] = "Same continent"
    end
  elseif continent then
    score = score + W.otherContinent
    reasons[#reasons + 1] = "Other continent (boat/zeppelin trip)"
    info.otherContinent = true
  end

  return { name = name, zone = z, score = score, reasons = reasons, info = info }
end

function R.Compute()
  local c, qs = Luna.state.char, Luna.state.quests
  local real = c.level or 1
  local level = Luna.PlanLevel() -- your level +/- the difficulty setting
  local hereLower = ((c.loc and c.loc.zone) or ""):lower()
  local continent = c.loc and c.loc.continent
  playerPos = Luna.Locate.PlayerWorld() -- for the travel-distance part of the score

  -- Count each quest in your log for the zone where you'll actually go for
  -- it: the turn-in NPC if it's done, else the objective. The quest log's
  -- header can be wrong for that: e.g. "An Old History Book" sits under
  -- Duskwood but is handed in in Stormwind, so it shouldn't keep you in
  -- Duskwood. No QuestieDB location -> the quest log header is used.
  R.whereZone = {}
  for _, q in ipairs(qs.list or {}) do
    local ignored = (q.questID and (Luna.Questie.IsBlocked(q.questID) or Luna.Steps.IsSessionSkipped(q.questID))) or q.isFailed
    if not ignored then
      local key = (q.zone or "?"):lower()
      if q.questID then
        local t
        if Luna.Questie.ready then
          local ok, res = pcall(Luna.Questie.LocateQuest, q)
          if ok then t = res end
        end
        if not t and Luna.DataStore and Luna.DataStore.LocateQuest then
          local ok, res = pcall(Luna.DataStore.LocateQuest, q)
          if ok then t = res end
        end
        local mapName = t and t.mapID and Luna.Locate.MapName(t.mapID)
        if mapName and mapName ~= "?" then key = mapName:lower() end
      end
      R.whereZone[key] = R.whereZone[key] or {}
      table.insert(R.whereZone[key], q)
    end
  end

  -- Count available pickups (QuestieDB or native client + LunaDB) per zone once, before scoring.
  local style = (Luna.db and Luna.db.questStyle) or "Balanced"
  local prioClass = not (Luna.db and Luna.db.prioritizeClassQuests == false)
  R.pickupsByZone = {}
  local avail = (Luna.DataStore and Luna.DataStore.AvailablePickups and Luna.DataStore.AvailablePickups())
    or (Luna.Questie and Luna.Questie.available) or {}
  for _, a in ipairs(avail) do
    -- leave out quests the NPC didn't offer, or that you skipped
    if not Luna.Questie.IsBlocked(a.questID)
       and not (Luna.Steps and Luna.Steps.IsSessionSkipped and Luna.Steps.IsSessionSkipped(a.questID))
       and not (Luna.Steps and Luna.Steps.TediousSkipReason and Luna.Steps.TediousSkipReason(a.questID, a.title, a.isClass, a.dungeonChain)) then
      local key = (a.zone or "?"):lower()
      local p = R.pickupsByZone[key] or { good = 0, green = 0 }
      local color = Luna.PlanColor(a.level)
      if tooHighForNow(a.level, level) then -- the route won't send you there yet
      elseif color == "yellow" or color == "orange" then p.good = p.good + 1
      elseif color == "green" or color == "grey" then
        if (prioClass and a.isClass) or a.dungeonChain or style == "Every Quest" or (style == "Balanced" and color == "green") then
          p.green = p.green + 1
        end
      end
      R.pickupsByZone[key] = p
    end
  end

  -- Zones you set aside come back once you've reached the level.
  local avoid = avoidList()
  for key, e in pairs(avoid) do
    if e.untilLevel and real >= e.untilLevel then
      avoid[key] = nil
      Luna.Print(("You're level %d - %s is back on the list."):format(real, e.name))
    end
  end
  -- A pin ends at its level, or if the zone no longer exists in the data file.
  local pinName, pinUntil = R.PinnedZone()
  if pinName and ((pinUntil and real >= pinUntil) or not Luna.Data.Zones[pinName]) then
    Luna.Print(("Done staying in %s - Luna picks the best zone again."):format(pinName))
    R.Unpin(true)
    pinName = nil
  end

  local results, byZone, pinned = {}, {}, nil
  for name, z in pairs(Luna.Data.Zones) do
    if (z.faction == "C" or z.faction == c.factionCode) and not avoid[name:lower()] then
      local isPin = (name == pinName)
      local r = R.ScoreZone(name, z, level, hereLower, continent, qs, isPin)
      if r then
        byZone[name:lower()] = r
        if isPin then
          r.pinned, r.info.pinned, r.info.pinUntil = true, true, pinUntil
          r.reasons[#r.reasons + 1] = "You chose to stay here " .. untilText(pinUntil)
          pinned = r
        else
          results[#results + 1] = r
        end
      end
    end
  end
  local function getZoneResult(zoneName)
    local key = zoneName and zoneName:lower()
    if not key then return nil end
    if byZone[key] then return byZone[key] end
    local z = Luna.Data.Zones[zoneName]
    if not z then return nil end
    local r = R.ScoreZone(zoneName, z, level, hereLower, continent, qs, true)
    if r then byZone[key] = r end
    return r
  end

  -- Stay with the previous pick unless something beats it by more than stickyBonus.
  -- (Not once there's nothing left to do there: then the best zone wins.)
  local lastTop = R.GetLastTop()
  if lastTop and not pinned and R.RouteMode() ~= "Planned" then
    local sticky = (style == "Fastest" and 8) or (style == "Every Quest" and 22) or R.WEIGHTS.stickyBonus
    for _, r in ipairs(results) do
      if r.name == lastTop and r.info.doable > 0 then
        r.score = r.score + sticky
        r.reasons[#r.reasons + 1] = "Your current pick (Luna doesn't switch for small differences)"
      end
    end
  end
  table.sort(results, function(a, b) return a.score > b.score end)

  local routeMode = R.RouteMode()
  if routeMode == "Planned" and not pinned then
    local eligible = R.EligibleChapters()
    local ch, nextCh, idx, total = selectChapter(eligible, level, getZoneResult, hereLower, avoid)
    Luna.state.route = { mode = "Planned", chapter = ch, nextChapter = nextCh, index = idx, total = total }
    if ch then
      local r = getZoneResult(ch.zone)
      if r then
        r.planned = true
        r.chapter = ch
        r.nextChapter = nextCh
        r.reasons[#r.reasons + 1] = ("Planned route (%s)"):format(ch.label or ch.zone)
        for i = #results, 1, -1 do
          if results[i].name == r.name then
            table.remove(results, i)
            break
          end
        end
        table.insert(results, 1, r)
      end
    end
  else
    Luna.state.route = { mode = routeMode, chapter = nil, nextChapter = nil }
  end

  if pinned then table.insert(results, 1, pinned) end -- a pinned zone is always #1
  if results[1] and results[1].name ~= lastTop then
    if lastTop then Luna.Debug("zone pick changed:", lastTop, "->", results[1].name) end
    R.SetLastTop(results[1].name)
  end
  Luna.state.ranking = results

  -- Quest-log headers that don't match any zone in Data/Zones.lua. Usually class
  -- headers ("Warrior") or NEW Forever zones you should add to the data file.
  local unknown = {}
  local known = {}
  for name in pairs(Luna.Data.Zones) do known[name:lower()] = true end
  for key in pairs(qs.byZone or {}) do
    if not known[key] then unknown[#unknown + 1] = key end
  end
  Luna.state.unknownHeaders = unknown
end

-- Prints the top 3 zones with reasons to chat (/luna rank).
function R.Print()
  local list = Luna.state.ranking or {}
  if #list == 0 then
    Luna.Print("No zone fits your level in Data/Zones.lua. Add or fix zones there.")
    return
  end
  local rt = Luna.state.route
  if rt and rt.chapter then
    Luna.Print(("Planned route: |cffb48cff%s|r%s"):format(
      rt.chapter.label or rt.chapter.zone,
      rt.chapter.tip and (" - " .. rt.chapter.tip) or ""))
  end
  Luna.Print("Best zones for you right now:")
  for i = 1, math.min(3, #list) do
    local r = list[i]
    local line = ("  %d. |cffffd100%s|r (%d-%d): %s"):format(i, r.name, r.zone.min, r.zone.max, table.concat(r.reasons, "; "))
    if Luna.db.debug then line = line .. (" |cff888888[score %.1f]|r"):format(r.score) end
    DEFAULT_CHAT_FRAME:AddMessage(line)
  end
  local diff = Luna.db.difficulty or "Normal"
  if diff ~= "Normal" then
    DEFAULT_CHAT_FRAME:AddMessage(("  |cff888888Difficulty: %s (planning as level %d)|r"):format(diff, Luna.PlanLevel()))
  end
  local avoided = R.AvoidText()
  if avoided then
    DEFAULT_CHAT_FRAME:AddMessage("  |cff888888Set aside (too hard): " .. avoided .. "|r")
  end
end
