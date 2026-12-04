--[[ Luna - Steps.lua
  The "next step" engine. Plans a ROUTE through your quests so you don't run
  back and forth between the field and town.

  The stops on the route:
    * Objective      - a quest you're still working on
    * Turn in        - a finished quest
    * Turn in (later)- where an UNFINISHED quest will be handed in (from
                       QuestieDB). It can only come after that quest's
                       objective. This is what lets Luna plan "finish
                       everything out here, then go to town ONCE and hand
                       it all in" instead of a trip per quest.
    * Pick up        - a new quest (QuestieDB), only in your zone / the
                       recommended zone, closest 15, not when the log is full

  How the route is built:
    1. Greedy: from where you stand, repeatedly go to the cheapest stop
       that's allowed yet. cost = yards / 8 - bonus, +320 yd for changing zone.
       Bonuses are small tie-breakers (turn-in +10, yellow/orange +10,
       pickup -15), so DISTANCE decides.
    2. Clean-up ("2-opt"): try reversing pieces of the route and keep every
       change that makes the total walk shorter, as long as no turn-in ends
       up before its objective. Fixes the zig-zags greedy leaves behind.
    3. "While you're here": stops within 120 yd of you (and then of each
       other, e.g. every turn-in in town) are moved to the FRONT. Step 2
       may find a slightly shorter walk that leaves town and comes back,
       but nobody walks past an NPC they could hand a quest to right now.
    4. Steps with no location go after the route (your zone first), then
       steps on another continent.
    Several turn-ins at the same NPC end up next to each other (0 yd apart).

  What goes on the route (and what waits):
    * Yellow quests first (best XP for your time), green ones when they're
      on the way. Orange quests (3-4 levels above you) WAIT until you're
      within 2 levels, then come back by themselves. "Push" brings them back.
    * A quest whose mobs are 3+ levels above you (real levels Luna has seen,
      else QuestieDB's) waits too, even if the quest itself looks yellow.
    * Quests whose mobs share an area become ONE stop: "Do: A + B".
    * Turn-ins outside your zone (e.g. a Stormwind turn-in while you're in
      Duskwood) don't break up the route: they're listed under
      "Next time you're there". Same for objectives in another zone.
      That BACKLOG is handed in at natural moments (see step 2b): on the
      way when you travel, all at once when your zone is done or your log
      is nearly full. Quests 5+ levels below you are urgent (losing XP).

  Skipped (listed in /luna next, never suggested):
    * dungeon quests and group/elite quests unless you're in a group
    * red quests (5+ levels above you)
    * grey quests, unless quest pacing is Slow ("Every Quest")
    * green quests in Speed mode ("Fastest") - class quests & dungeon chains always stay
]]
local _, Luna = ...
local Loc = Luna.Locate
local S = {}
Luna.Steps = S

S.YARDS_PER_POINT = 8
S.BONUS_TURNIN = 10      -- small: planned future turn-ins already bring you back to town
S.BONUS_YELLOW = 15      -- yellow quests first: best XP for the time
S.BONUS_GREEN = 0        -- green: only when they're on the way
S.WAIT_WITHIN = 2        -- orange quests come back once they're this many levels above you (or less)
S.MOB_WAIT = 3           -- quest mobs this many levels above you -> the quest waits
S.GROUP_YARDS = 200      -- objectives this close together become one stop
S.BONUS_PICKUP = 0       -- a pickup's value comes from its chain (pick up -> do -> turn in)
S.MAX_LOG = 40           -- Forever's quest log size; no pickups suggested when (nearly) full
S.MAX_PICKUPS = 10       -- only the closest N pickups go into the route (each adds up to 3 stops)
S.MAX_PICKUPS_SLOW = 15  -- Slow mode keeps more pickups in the zone
S.SPEED_CLUSTER_YARDS = 450 -- Speed mode: skip isolated side pickups unless clustered
S.NORMAL_GREEN_YARDS = 500  -- Balanced mode: keep green pickups near hubs or yellow quests
S.ZONE_CHANGE_YARDS = 320 -- a stop in another zone counts as this much extra walking
S.OPT_MAX_STOPS = 90     -- skip the clean-up pass on huge routes (keeps it fast)
S.OPT_PASSES = 4
S.NEARBY_YARDS = 120     -- stops this close to you (hop by hop) are done first
S.NEARBY_PICKUP_YARDS = 80    -- pickups right next to you still beat a sticky step elsewhere
S.HERE_OBJECTIVE_YARDS = 45   -- objectives you are standing right on top of still happen before leaving
S.BACKLOG_DETOUR = 600   -- travelling: a turn-in elsewhere joins the route if it's at most this much extra walk
S.MAX_TURNIN_RUN_YARDS = 2000 -- lone turn-in farther than this waits unless 2+ turn-ins share the zone or log is full
S.CLASS_PULL_YARDS = 1500     -- pull in-log class quests onto the route only within this range (or current/focus zone)
S.NEARBY_TURNIN_YARDS = 1000  -- keep nearby cross-border turn-ins on the active route
S.XP_LOSS_GAP = 5        -- a quest this many levels below you loses XP each level: hand it in soon
S.LOG_SPARE = 5          -- log within this many of full = turn-in run now
S.BONUS_CLASS = 80       -- in-log class quests (totems, forms, pets...): high priority even when green/far
S.STICKY_STEP_BONUS = 40 -- hysteresis (~320 yd) so the active step doesn't flip-flop while walking

---------------------------------------------------------------------------
-- Skip / Back buttons. Skipping hides a quest from the route for this
-- session (until /reload or relog). Back un-skips the most recent one.
---------------------------------------------------------------------------
local sessionSkip, skipStack = {}, {}
local lastStepKey = nil

local function stepKey(s)
  if s and s.quest and s.quest.questID then
    return tostring(s.kind) .. ":" .. tostring(s.quest.questID)
  end
  return nil
end

local function matchesStepKey(s, key)
  if not key or not s then return false end
  if stepKey(s) == key then return true end
  if s.members then
    for _, m in ipairs(s.members) do
      if stepKey(m) == key then return true end
    end
  end
  return false
end

function S.ClearSticky() lastStepKey = nil end
function S.IsSessionSkipped(questID) return questID and sessionSkip[questID] or false end
function S.CanGoBack() return #skipStack > 0 end

-- Returns a skip reason for curated tedious dead-end quests in Speed/Balanced mode,
-- but never skips if the quest unlocks any follow-up, class quest, or dungeon chain.
function S.TediousSkipReason(questID, title, isClass, dungeonChain)
  if (Luna.db and Luna.db.questStyle) == "Every Quest" or isClass or dungeonChain then return nil end
  local tedious = Luna.Data and Luna.Data.TediousQuests
  local tediousTitles = Luna.Data and Luna.Data.TediousQuestTitles
  local why = (questID and tedious and tedious[questID])
    or (type(title) == "string" and tediousTitles and tediousTitles[title:lower()])
  if not why then return nil end
  if questID then
    if Luna.Questie and Luna.Questie.HasFollowUp and Luna.Questie.HasFollowUp(questID) then return nil end
    if Luna.DataStore and Luna.DataStore.NextInChain and Luna.DataStore.NextInChain(questID) then return nil end
  end
  return "tedious side quest (" .. why .. ") - switch to Slow to include"
end

-- Skip the current first step. permanent = true also adds it to /luna skip's list.
function S.SkipCurrent(permanent)
  local top = Luna.state.steps and Luna.state.steps[1]
  if top and top.kind == "travel" then
    Luna.Travel.Snooze() -- "I'll walk" - no travel tips for a while
    return
  end
  if top and top.kind == "train" then
    Luna.Prep.SnoozeTrain() -- "not now" - reminded again next level
    return
  end
  if not top or not top.quest.questID then
    Luna.Print("Nothing to skip.")
    return
  end
  local id, title = top.quest.questID, top.quest.title or "?"
  if permanent then
    Luna.Questie.IgnoreList()[id] = title
    Luna.Print(("Skipping '%s' for good. /luna skip clear to undo."):format(title))
  else
    sessionSkip[id] = true
    Luna.Print(("Skipped '%s' for now. Press Back to undo."):format(title))
  end
  -- Skipping a PICK UP usually means "the quest giver isn't here" (e.g. the
  -- NPC only appears later on this server). Then all their other quests are
  -- pointless too, so skip those for this session as well.
  local also, missing = {}, nil
  if top.kind == "pickup" and not permanent then
    local givers
    for _, a in ipairs(Luna.Questie.available or {}) do
      if a.questID == id then givers = a.ids and a.ids.npcs end
    end
    if givers and next(givers) then
      for _, a in ipairs(Luna.Questie.available or {}) do
        if a.questID ~= id and not sessionSkip[a.questID] and a.ids and a.ids.npcs then
          for npc in pairs(a.ids.npcs) do
            if givers[npc] then
              sessionSkip[a.questID] = true
              also[#also + 1] = a.questID
              break
            end
          end
        end
      end
    end
    if #also > 0 then
      Luna.Print(("Also skipped %d other quest(s) from the same quest giver. Back brings them all back."):format(#also))
    end
    -- Standing right at the spot = you've seen the giver isn't there.
    -- Remember that (also after /reload) until you're 2 levels higher.
    if givers and top.distance and top.distance < 40 and Luna.Questie.MarkGiversMissing(givers, id, title) > 0 then
      missing = givers
      Luna.Print(("Luna will remember this quest giver is missing and look again at level %d."):format(
        (Luna.state.char.level or 1) + Luna.Questie.RECHECK_LEVELS))
    end
  end
  skipStack[#skipStack + 1] = { id = id, title = title, permanent = permanent, also = also, missing = missing }
  if Luna.Tuning and Luna.Tuning.OnSkip then
    Luna.SafeCall("Tuning skip", Luna.Tuning.OnSkip, top, permanent)
  end
  S.ClearSticky()
  Luna.RequestRefresh("skip")
end

-- Undo the most recent skip.
function S.Back()
  local last = table.remove(skipStack)
  if not last then
    Luna.Print("Nothing to go back to.")
    return
  end
  sessionSkip[last.id] = nil
  for _, other in ipairs(last.also or {}) do sessionSkip[other] = nil end
  if last.missing then Luna.Questie.UnmarkGivers(last.missing) end
  if last.permanent then Luna.Questie.IgnoreList()[last.id] = nil end
  Luna.Print(("'%s' is back on your route."):format(last.title))
  S.ClearSticky()
  Luna.RequestRefresh("back")
end

-- Skip a specific quest for this session (used when Shift-clicking a map route pin).
function S.SkipQuest(questID, title)
  if not questID then return end
  local found
  for _, st in ipairs(Luna.state.steps or {}) do
    if st.quest and st.quest.questID == questID then found = st; break end
  end
  title = title or (found and found.quest and found.quest.title) or ("Quest " .. tostring(questID))
  sessionSkip[questID] = true
  skipStack[#skipStack + 1] = { id = questID, title = title, permanent = false }
  if Luna.Tuning and Luna.Tuning.OnSkip then
    Luna.SafeCall("Tuning skip", Luna.Tuning.OnSkip, found or { kind = "map", quest = { questID = questID, title = title } }, false)
  end
  Luna.Print(("Skipped '%s' for now. Press Back to undo."):format(title))
  S.ClearSticky()
  Luna.RequestRefresh("skip")
end

-- Lower-case dungeon names, so "The Stockade" headers can be recognised.
local dungeonLower
local function isDungeonHeader(header)
  if not header then return false end
  if not dungeonLower then
    dungeonLower = {}
    for name in pairs(Luna.Data.Dungeons) do dungeonLower[name:lower()] = true end
  end
  return dungeonLower[header:lower()] or false
end

local function charKey()
  return (UnitName("player") or "?") .. "-" .. (GetRealmName and GetRealmName() or "?")
end

function S.FocusedQuest()
  local f = Luna.db and Luna.db.focusQuest and Luna.db.focusQuest[charKey()]
  if f and f.questID then return f.questID, f.title end
  return nil
end

function S.FocusQuest(questID, title)
  if not questID then Luna.Print("This step has no quest to focus."); return end
  Luna.db.focusQuest = Luna.db.focusQuest or {}
  Luna.db.focusQuest[charKey()] = { questID = questID, title = title or ("Quest " .. questID) }
  S.ClearSticky()
  if Luna.Tuning and Luna.Tuning.OnZoneOverride then
    Luna.SafeCall("Tuning zone", Luna.Tuning.OnZoneOverride, "focus", title or tostring(questID))
  end
  Luna.Print(("Staying on '%s' until finished or unfocused."):format(title or ("Quest " .. questID)))
  Luna.RequestRefresh("focus")
end

function S.FocusByName(text)
  if not text or text == "" then Luna.Print("Type a quest name, e.g. /luna focus shadowfang"); return end
  local needle = text:lower()
  local function findIn(list)
    local best
    for _, q in ipairs(list or {}) do
      local t = q.title or ""
      local low = t:lower()
      if low == needle then return q end
      if not best and low:find(needle, 1, true) then best = q end
    end
    return best
  end
  local availList = (Luna.DataStore and Luna.DataStore.AvailablePickups and Luna.DataStore.AvailablePickups())
    or (Luna.Questie and Luna.Questie.available) or {}
  local m = findIn(Luna.state.quests and Luna.state.quests.list)
    or findIn(availList)
    or findIn(Luna.Questie and Luna.Questie.dungeonAvailable)
  if m and m.questID then
    S.FocusQuest(m.questID, m.title)
  else
    Luna.Print("No matching quest found for '" .. text .. "'.")
  end
end

function S.UnfocusQuest(quiet)
  local fqID = S.FocusedQuest()
  if not fqID then return end
  Luna.db.focusQuest[charKey()] = nil
  S.ClearSticky()
  if not quiet then Luna.Print("Unfocused quest - Luna is back to your normal route.") end
  Luna.RequestRefresh("unfocus")
end

function S.OnQuestTurnedIn(questID)
  local fqID, fqTitle = S.FocusedQuest()
  if not (fqID and questID and fqID == questID) then return end
  local nextID, nextTitle
  if Luna.Questie and Luna.Questie.NextInChain then
    nextID, nextTitle = Luna.Questie.NextInChain(questID)
  end
  if not nextID and Luna.DataStore and Luna.DataStore.NextInChain then
    nextID, nextTitle = Luna.DataStore.NextInChain(questID)
  end
  if nextID then
    local title = tostring(nextTitle or ("Quest " .. tostring(nextID)))
    Luna.db.focusQuest[charKey()] = { questID = nextID, title = title }
    S.ClearSticky()
    Luna.Print(("Focused next quest in chain: '%s'"):format(title))
  else
    S.UnfocusQuest(true)
    Luna.Print(("Finished focused quest '%s' - back to normal route."):format(tostring(fqTitle or ("Quest " .. questID))))
  end
end

local function dungeonEntranceTarget(q)
  if not q then return nil end
  local dName = isDungeonHeader(q.header) and q.header or nil
  if not dName and q.questID and Luna.Questie and Luna.Questie.DungeonForQuest then
    dName = Luna.Questie.DungeonForQuest(q.questID)
  end
  if not dName then return nil end
  local d
  for name, entry in pairs(Luna.Data.Dungeons or {}) do
    if name:lower() == dName:lower() then dName, d = name, entry; break end
  end
  if not (d and d.zone) then return nil end
  local mapID = Loc.MapIDForZone(d.zone)
  if not mapID then return nil end
  return { mapID = mapID, x = d.x or 0.5, y = d.y or 0.5, source = dName .. " entrance" }
end

-- Class quests (Call of Fire, Call of Water...) give class abilities, so
-- they matter whatever XP they give. Recognised by the quest log header
-- being your class name ("Shaman"), or QuestieDB saying only some classes
-- can take it. Works for every class.
local function isClassQuest(q)
  if q.isClass then return true end
  local cls = Luna.state.char.className
  if q.header and cls and q.header:lower() == cls:lower() then return true end
  return q.questID ~= nil and Luna.Questie.IsClassQuest and Luna.Questie.IsClassQuest(q.questID) or false
end
S.IsClassQuest = isClassQuest

local function isDungeonChain(q)
  if not q then return false end
  if q.dungeonChain then return true end
  return q.questID ~= nil and Luna.Questie.LeadsToDungeon and Luna.Questie.LeadsToDungeon(q.questID) ~= nil or false
end
S.IsDungeonChain = isDungeonChain

function S.UnignoreQuest(questID)
  if not questID then return end
  local list = Luna.Questie.IgnoreList()
  local title = list[questID]
  if not title then return end
  list[questID] = nil
  Luna.Print(("'%s' is back on the route."):format(tostring(title)))
  Luna.RequestRefresh("unignore")
end

local function prioClassQuests()
  return not (Luna.db and Luna.db.prioritizeClassQuests == false)
end

local function skipReason(q, style, grouped)
  if q.questID and Luna.Questie.IgnoreList()[q.questID] then return "you skipped it (/luna skip clear to undo)" end
  if q.questID and sessionSkip[q.questID] then return "skipped for now (Back button to undo)" end
  if q.isFailed then return "failed - abandon it and pick it up again" end
  if q.isComplete then return nil end -- turn-ins are never skipped
  local R = Luna.Ranking
  if R.IsAvoided(q.zone) then return "zone set aside as too hard" end
  local pin = R.PinnedZone()
  if pin and R.IsKnownZone(q.zone) and q.zone:lower() ~= pin:lower() then
    return "you're staying in " .. pin .. " (unpin to bring it back)"
  end
  if not grouped then
    if isDungeonHeader(q.header) or (Luna.Questie and Luna.Questie.IsDungeonQuest and Luna.Questie.IsDungeonQuest(q.questID)) then
      return "dungeon quest - do it with a group"
    end
    if q.isGroup then return "group quest - skip unless grouped" end
  end
  local color = Luna.PlanColor(q.level) -- your level +/- the difficulty setting
  if color == "red" then
    return q.color == "red" and "red - 5+ levels above you" or "too hard for Relaxed difficulty"
  end
  if prioClassQuests() and isClassQuest(q) then return nil end -- class abilities: never skipped in any mode
  if isDungeonChain(q) then return nil end -- leads to a relevant dungeon quest
  if color == "grey" and style ~= "Every Quest" then return "grey - skipped (switch to Slow to include)" end
  if color == "green" and style == "Fastest" then return "green - skipped in Speed mode (switch to Balanced or Slow)" end
  return nil
end

local function dist(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end

-- Should this (unfinished) quest wait until you're stronger? Returns a reason
-- like "orange (level 29) - back at level 27", or nil = do it now.
-- Uses the planning level (your level +/- difficulty), so Push lets more through.
local function waitReason(q, t)
  local real = Luna.state.char.level or 1
  local plan = Luna.PlanLevel()
  local offset = plan - real -- Relaxed -2, Normal 0, Push +2
  if q.level and q.level > 0 and q.level - plan > S.WAIT_WITHIN then
    return ("orange (level %d) - back at level %d"):format(q.level, q.level - S.WAIT_WITHIN - offset)
  end
  if t and t.mobLevel and t.mobLevel - plan >= S.MOB_WAIT then
    return ("its mobs are level %d%s - back at level %d"):format(t.mobLevel, t.mobSeen and "" or "?",
      t.mobLevel - S.MOB_WAIT + 1 - offset)
  end
  return nil
end

-- Walking cost between two route nodes, in yards (zone changes cost extra).
local function legYards(a, b)
  local d = dist(a.world, b.world)
  if a.mapID ~= b.mapID then d = d + S.ZONE_CHANGE_YARDS end
  return d
end

local KIND_TEXT = {
  objective    = "|cffffd100Do:|r ",
  turnin       = "|cff40ff40Turn in:|r ",
  turnin_later = "|cff40ff40Turn in:|r ",
  pickup       = "|cff66ccffPick up:|r ",
}

local function newStep(q, kind)
  local s = { quest = q, kind = kind }
  local color = Luna.PlanColor(q.level)
  s.bonus = ((kind == "turnin" or kind == "turnin_later") and S.BONUS_TURNIN or 0)
          + (color == "yellow" and S.BONUS_YELLOW or 0)
          + (color == "green" and S.BONUS_GREEN or 0)
          + (kind == "pickup" and S.BONUS_PICKUP or 0)
  if q.isClass or isClassQuest(q) then
    s.isClass = true
    if prioClassQuests() then
      if kind ~= "pickup" then
        s.bonus = s.bonus + S.BONUS_CLASS
        s.isClassPriority = true
      else
        s.bonus = s.bonus + 10
      end
    end
  elseif isDungeonChain(q) and (color == "green" or color == "grey") then
    s.isDungeonChain = true
  end
  local tag = s.isClass and " |cff66ccff(class quest)|r" or (s.isDungeonChain and " |cffb48cff(dungeon chain)|r" or "")
  s.text = KIND_TEXT[kind] .. (q.title or "?") .. tag
  return s
end

---------------------------------------------------------------------------
-- Route building
---------------------------------------------------------------------------
-- Greedy: always the cheapest allowed next stop. A "turn in later" stop is
-- only allowed once its objective is already on the route.
local function greedyRoute(stops, start)
  local inStops = {}
  for _, s in ipairs(stops) do inStops[s] = true end
  local remaining, placed, route = {}, {}, {}
  for i, s in ipairs(stops) do remaining[i] = s end
  local cur = start
  while #remaining > 0 do
    local bestI, bestCost
    for i, s in ipairs(remaining) do
      if not s.after or placed[s.after] or not inStops[s.after] then
        local cost = legYards(cur, s) / S.YARDS_PER_POINT - s.bonus
        if not bestCost or cost < bestCost then bestI, bestCost = i, cost end
      end
    end
    if not bestI then break end
    local s = table.remove(remaining, bestI)
    route[#route + 1] = s
    placed[s] = true
    cur = s
  end
  for _, s in ipairs(remaining) do route[#route + 1] = s end -- safety: anything left over
  return route
end

-- 2-opt clean-up: reverse route[i..j] whenever that shortens the total walk
-- and keeps every turn-in after its objective.
local function improveRoute(route, start)
  local n = #route
  if n < 3 or n > S.OPT_MAX_STOPS then return end
  local pos = {}
  for k, s in ipairs(route) do pos[s] = k end
  local function node(k) return k == 0 and start or route[k] end

  for _ = 1, S.OPT_PASSES do
    local improved = false
    for i = 1, n - 1 do
      for j = i + 1, n do
        local before = legYards(node(i - 1), route[i]) + (j < n and legYards(route[j], route[j + 1]) or 0)
        local after  = legYards(node(i - 1), route[j]) + (j < n and legYards(route[i], route[j + 1]) or 0)
        if after < before - 1 then
          -- reversing would flip a turn-in in front of its objective, push a non-class stop ahead of an active class quest,
          -- or demote the sticky active step unless an in-log class quest beats it?
          local ok = true
          if i == 1 and route[1].isSticky and not route[j].isClassPriority then ok = false end
          local seenClass = false
          for k = i, j do
            local a = route[k].after
            if a and pos[a] and pos[a] >= i and pos[a] <= j then ok = false; break end
            if route[k].isClassPriority then seenClass = true
            elseif seenClass then ok = false; break end
          end
          if ok then
            local lo, hi = i, j
            while lo < hi do
              route[lo], route[hi] = route[hi], route[lo]
              lo, hi = lo + 1, hi - 1
            end
            for k = i, j do pos[route[k]] = k end
            improved = true
          end
        end
      end
    end
    if not improved then break end
  end
end

-- "While you're here": starting at your position, take the closest stop
-- within NEARBY_YARDS, then the closest within NEARBY_YARDS of THAT one, and
-- so on (so a whole town's turn-ins chain together). Those go first; the
-- rest of the route keeps its order. A turn-in still never comes before its
-- objective.
local function nearbyFirst(route, start)
  local inRoute, moved, front = {}, {}, {}
  for _, s in ipairs(route) do inRoute[s] = true end
  local keepClass = route[1] and route[1].isClassPriority
  local keepSticky = route[1] and route[1].isSticky
  local topDist = route[1] and legYards(start, route[1]) or 1e9
  local cur = start
  while true do
    local best, bestD
    for _, s in ipairs(route) do
      if not moved[s] and (not s.after or moved[s.after] or not inRoute[s.after]) then
        local maxD = S.NEARBY_YARDS
        local allowed = true
        if keepClass then
          allowed = s.isClassPriority or s.kind == "turnin"
        elseif keepSticky then
          if s.isClassPriority or s.kind == "turnin" or s == route[1] then
            allowed = true
          elseif s.kind == "pickup" then
            maxD = (#front == 0) and S.NEARBY_PICKUP_YARDS or S.NEARBY_YARDS
          elseif s.kind == "objective" and #front == 0 and topDist > S.NEARBY_YARDS then
            maxD = S.HERE_OBJECTIVE_YARDS
          else
            allowed = false
          end
        end
        if allowed then
          local d = legYards(cur, s)
          if d <= maxD and (not bestD or d < bestD) then best, bestD = s, d end
        end
      end
    end
    if not best then break end
    moved[best] = true
    front[#front + 1] = best
    cur = best
  end
  if #front == 0 then return route end
  for _, s in ipairs(route) do
    if not moved[s] then front[#front + 1] = s end
  end
  return front
end

function S.Compute()
  local c, qs = Luna.state.char, Luna.state.quests
  local style = Luna.db.questStyle
  local grouped = (IsInGroup and IsInGroup()) or false
  local hereZone = ((c.loc and c.loc.zone) or ""):lower()
  local hereMap = c.loc and c.loc.mapID

  Loc.BeginRefresh()
  local pw = Loc.PlayerWorld()

  local fqID, fqTitle = S.FocusedQuest()
  if fqID then
    local fq
    for _, q in ipairs(qs.list or {}) do
      if q.questID == fqID then fq = q; break end
    end
    local function finishFocused(steps)
      if Luna.Travel then
        Luna.SafeCall("travel", Luna.Travel.CheckBind)
        local ok, travel = Luna.SafeCall("travel", Luna.Travel.Suggest, steps, pw)
        if ok and travel then table.insert(steps, 1, travel) end
      end
      lastStepKey = stepKey(steps[1])
      Luna.state.steps, Luna.state.skipped = steps, {}
      Luna.state.backlog = nil
      Luna.state.pickupCount = 0
    end
    local function attachCoords(s)
      if not s.target then return end
      s.distance, s.sameContinent = Loc.DistanceFrom(pw, s.target)
      local wc, wx, wy = Loc.ToWorld(s.target.mapID, s.target.x, s.target.y)
      if wc and pw then
        s.world, s.mapID = { continent = wc, x = wx, y = wy }, s.target.mapID
        s.inRoute = (wc == pw.continent)
      end
    end

    if fq then
      local s = newStep(fq, fq.isComplete and "turnin" or "objective")
      s.focused = true
      s.target = Loc.ForQuest(fq) or dungeonEntranceTarget(fq)
      attachCoords(s)
      local steps = { s }
      if not fq.isComplete then
        local ft = (Luna.Questie and Luna.Questie.LocateFinisher and Luna.Questie.LocateFinisher(fqID))
          or (Luna.DataStore and Luna.DataStore.LocateFinisher and Luna.DataStore.LocateFinisher(fqID))
        if ft then
          local f = newStep(fq, "turnin_later")
          f.focused = true
          f.target, f.after = ft, s
          attachCoords(f)
          steps[#steps + 1] = f
        end
      end
      finishFocused(steps)
      return
    else
      local done = Luna.Questie and Luna.Questie.IsQuestCompleted and Luna.Questie.IsQuestCompleted(fqID)
      if not done and C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted then
        local okF, flag = pcall(C_QuestLog.IsQuestFlaggedCompleted, fqID)
        done = okF and Luna.API and Luna.API.Clean and Luna.API.Clean(flag) and true or false
      end
      if done then
        local nextID, nextTitle
        if Luna.Questie.NextInChain then
          nextID, nextTitle = Luna.Questie.NextInChain(fqID)
        end
        if not nextID and Luna.DataStore and Luna.DataStore.NextInChain then
          nextID, nextTitle = Luna.DataStore.NextInChain(fqID)
        end
        if nextID then
          Luna.db.focusQuest[charKey()] = { questID = nextID, title = nextTitle or ("Quest " .. tostring(nextID)) }
          fqID, fqTitle = nextID, nextTitle
        else
          Luna.db.focusQuest[charKey()] = nil
          fqID = nil
        end
      end
    end

    if fqID then
      local st = (Luna.Questie and Luna.Questie.LocateStarter and Luna.Questie.LocateStarter(fqID))
        or (Luna.DataStore and Luna.DataStore.LocateStarter and Luna.DataStore.LocateStarter(fqID))
      if st then
        local lvl = (Luna.Questie and Luna.Questie.QuestLevel and Luna.Questie.QuestLevel(fqID)) or (c.level or 1)
        local qStub = { title = fqTitle or ("Quest " .. fqID), questID = fqID, level = lvl,
                        zone = Loc.MapName(st.mapID), isClass = Luna.Questie and Luna.Questie.IsClassQuest and Luna.Questie.IsClassQuest(fqID) }
        local p = newStep(qStub, "pickup")
        p.focused, p.target = true, st
        attachCoords(p)
        local steps = { p }
        local objT = (Luna.Questie and Luna.Questie.LocateQuest and Luna.Questie.LocateQuest({ questID = fqID }))
          or (Luna.DataStore and Luna.DataStore.LocateQuest and Luna.DataStore.LocateQuest({ questID = fqID }))
          or dungeonEntranceTarget(qStub)
        if objT then
          local obj = newStep(qStub, "objective")
          obj.focused, obj.target, obj.after = true, objT, p
          attachCoords(obj)
          steps[#steps + 1] = obj
        end
        local fin = (Luna.Questie and Luna.Questie.LocateFinisher and Luna.Questie.LocateFinisher(fqID))
          or (Luna.DataStore and Luna.DataStore.LocateFinisher and Luna.DataStore.LocateFinisher(fqID))
        if fin then
          local f = newStep(qStub, "turnin_later")
          f.focused, f.target, f.after = true, fin, steps[#steps]
          attachCoords(f)
          steps[#steps + 1] = f
        end
        finishFocused(steps)
        return
      else
        Luna.db.focusQuest[charKey()] = nil
      end
    end
  end

  local stops, noLocHere, noLocFocus, noLocElsewhere, farFocus, farOther, skipped = {}, {}, {}, {}, {}, {}, {}
  local later = {}   -- quests outside the recommended zone: listed after the route
  local waiting = {} -- too strong for now (orange / strong mobs): listed after "later"
  local there = {}   -- turn-ins in another zone: "next time you're there"

  -- The route follows the zone pick. Only these go on the route:
  --   * quests in the recommended zone (#1 in the ranking, or your pinned zone)
  --   * finished quests (turn-ins are quick XP wherever they are)
  -- Everything else waits in "later", so standing in a city doesn't make
  -- Luna send you around that city while the panel says "Go to Duskwood".
  local top = Luna.state.ranking and Luna.state.ranking[1]
  local focus = top and top.name:lower()
  local function inFocus(q, target)
    if not focus then return true end
    if (q.zone or ""):lower() == focus then return true end
    return target ~= nil and target.mapID ~= nil and (Loc.MapName(target.mapID) or ""):lower() == focus
  end

  -- Is a spot in the zone you're questing in (or the one you're standing in)?
  -- Everything else doesn't belong on THIS trip's route.
  local function isLocal(t)
    if not focus or not t or not t.mapID then return true end
    local name = (Loc.MapName(t.mapID) or ""):lower()
    return name == focus or name == hereZone
  end
  local function setAside(s, bucket, section, note)
    s.section, s.note = section, note
    if s.target then s.distance, s.sameContinent = Loc.DistanceFrom(pw, s.target) end
    if bucket == later and s.sameContinent == false then
      farOther[#farOther + 1] = s
      return
    end
    bucket[#bucket + 1] = s
  end

  -- Puts a step with a target into the route (same continent) or farFocus/farOther.
  local function place(s)
    s.distance, s.sameContinent = Loc.DistanceFrom(pw, s.target)
    local wc, wx, wy = Loc.ToWorld(s.target.mapID, s.target.x, s.target.y)
    if not wc or not pw then return false end
    s.world, s.mapID = { continent = wc, x = wx, y = wy }, s.target.mapID
    if wc == pw.continent then
      stops[#stops + 1] = s
      s.inRoute = true
    elseif inFocus(s.quest, s.target) then
      s.sameContinent = false
      farFocus[#farFocus + 1] = s
    else
      s.sameContinent = false
      farOther[#farOther + 1] = s
    end
    return true
  end

  -- 1) Quests in your log
  for _, q in ipairs(qs.list or {}) do
    local why = skipReason(q, style, grouped)
    if why then
      skipped[#skipped + 1] = { quest = q, reason = why }
    else
      local s = newStep(q, q.isComplete and "turnin" or "objective")
      s.target = Loc.ForQuest(q)
      local wait = not q.isComplete and waitReason(q, s.target)
      if not grouped and q.isComplete and not s.target
         and (isDungeonHeader(q.header) or (Luna.Questie.IsDungeonQuest and Luna.Questie.IsDungeonQuest(q.questID))) then
        skipped[#skipped + 1] = { quest = q, reason = "dungeon turn-in inside instance - do it with a group" }
      elseif wait then
        setAside(s, waiting, "wait", wait)
      else
        local classNear = false
        if s.isClassPriority then
          local d = s.target and pw and Loc.DistanceFrom(pw, s.target)
          classNear = not s.target or isLocal(s.target) or (d ~= nil and d <= S.CLASS_PULL_YARDS)
        end
        local nearbyTurnin = false
        if q.isComplete and s.target and pw then
          local d, sameC = Loc.DistanceFrom(pw, s.target)
          nearbyTurnin = (sameC == true and d ~= nil and d <= S.NEARBY_TURNIN_YARDS)
        end
        if not q.isComplete and not classNear and not inFocus(q, s.target) then
          s.later = true
          setAside(s, later, "later", nil)
        elseif s.target and not isLocal(s.target) and not classNear and not nearbyTurnin then
          -- e.g. a Stormwind turn-in while you quest in Duskwood
          local zone = Loc.MapName(s.target.mapID)
          if q.isComplete then setAside(s, there, "there", "in " .. zone)
          else s.later = true; setAside(s, later, "later", "objective is in " .. zone) end
        elseif not (s.target and place(s)) then
          if (q.zone or ""):lower() == hereZone then noLocHere[#noLocHere + 1] = s
          elseif inFocus(q, s.target) then noLocFocus[#noLocFocus + 1] = s
          else noLocElsewhere[#noLocElsewhere + 1] = s end
        end
        -- Plan the future turn-in of quests still in progress.
        if not q.isComplete and s.inRoute then
          local ft = (Luna.Questie and Luna.Questie.LocateFinisher and Luna.Questie.LocateFinisher(q.questID))
            or (Luna.DataStore and Luna.DataStore.LocateFinisher and Luna.DataStore.LocateFinisher(q.questID))
          if ft and (isLocal(ft) or classNear) then -- a turn-in in another zone waits for "next time you're there"
            local f = newStep(q, "turnin_later")
            f.target, f.after = ft, s
            place(f) -- (a far-away turn-in just goes to the end of the list)
          end
        end
      end
    end
  end

  -- 1b) Quests whose mobs share an area become ONE stop ("Do: A + B"), so
  --     the route never sends you back and forth between them.
  do
    local groups, out = {}, {}
    for _, st in ipairs(stops) do
      local g
      local groupable = st.kind == "objective" and not st.after and st.world ~= nil
      if groupable then
        for _, gr in ipairs(groups) do
          if gr.mapID == st.mapID and dist(gr.world, st.world) <= S.GROUP_YARDS then g = gr; break end
        end
      end
      if g then
        g.members[#g.members + 1] = st
        st.groupedInto = g
      else
        if groupable then
          st.members = { st }
          groups[#groups + 1] = st
        end
        out[#out + 1] = st
      end
    end
    for _, g in ipairs(groups) do
      if #g.members > 1 then
        local titles, area = {}, {}
        for _, m in ipairs(g.members) do
          titles[#titles + 1] = m.quest.title or "?"
          g.bonus = math.max(g.bonus, m.bonus)
          for _, pt in ipairs((m.target and m.target.area) or { m.target }) do area[#area + 1] = pt end
        end
        g.text = KIND_TEXT.objective .. table.concat(titles, " + ")
        local t = {}
        for k, v in pairs(g.target) do t[k] = v end
        t.area = area -- "In the area" counts for every quest's camp
        g.target = t
      end
    end
    -- turn-ins that waited for a merged objective now wait for the group
    for _, st in ipairs(out) do
      if st.after and st.after.groupedInto then st.after = st.after.groupedInto end
    end
    stops = out
  end

  -- 2) New quests to pick up (QuestieDB), closest first
  local logCount = #(qs.list or {})
  Luna.state.pickupCount = 0
  if pw and logCount < S.MAX_LOG - 2 then
    local inLog = {}
    for _, q in ipairs(qs.list or {}) do if q.questID then inLog[q.questID] = true end end
    -- Only quests FOR the recommended zone (their giver may stand elsewhere,
    -- e.g. a Duskwood quest handed out in Stormwind). Choosing the zone is the
    -- ranking's job. No ranking yet? Then your own zone.
    local allowedZone = {}
    if focus then allowedZone[focus] = true
    elseif not Luna.Ranking.IsAvoided(hereZone) then allowedZone[hereZone] = true end
    local pickups, farPickups, seenPickup = {}, {}, {}
    local prioClass = prioClassQuests()
    local avail = (Luna.DataStore and Luna.DataStore.AvailablePickups and Luna.DataStore.AvailablePickups())
      or (Luna.Questie and Luna.Questie.available) or {}
    for _, a in ipairs(avail) do
      if a.questID and not inLog[a.questID] and not seenPickup[a.questID]
         and not Luna.Questie.IsBlocked(a.questID) and not sessionSkip[a.questID]
         and (allowedZone[(a.zone or ""):lower()] or (prioClass and a.isClass)) then
        local color = Luna.PlanColor(a.level)
        local dChain = a.dungeonChain
        local isWanted = type(a.title) == "string" and a.title:lower():match("^wanted[:%s]") ~= nil
        local tediousWhy = S.TediousSkipReason(a.questID, a.title, a.isClass, dChain)
        local t
        if tediousWhy then
          skipped[#skipped + 1] = {
            quest = { title = a.title, questID = a.questID, level = a.level, zone = a.zone },
            reason = tediousWhy,
          }
        else
          local isPriority = (prioClass and a.isClass) or dChain
          -- Prioritized class quests and dungeon chains are included in all pacing modes.
          local wanted = isPriority and color ~= "orange" and color ~= "red"
          if not wanted then
            if style == "Fastest" then
              wanted = (color == "yellow")
            elseif style == "Balanced" then
              wanted = (color == "yellow" or color == "green")
            else
              wanted = (color == "yellow" or color == "green" or color == "grey")
            end
          end
          if not wanted and isWanted and color ~= "red" and (color ~= "grey" or style == "Every Quest") then
            wanted = true -- always grab Wanted Board quests in town (yellow/green/orange)
          end
          t = wanted and ((Luna.Questie and Luna.Questie.LocateStarter and Luna.Questie.LocateStarter(a.questID))
            or (Luna.DataStore and Luna.DataStore.LocateStarter and Luna.DataStore.LocateStarter(a.questID))
            or a.target)
        end
        if t and not isLocal(t) then
          if prioClass and a.isClass then
            -- a class quest giver in another zone (often a capital city):
            -- "next time you're there", and picked up on the way (step 2b)
            local cs = newStep({ title = a.title, questID = a.questID, level = a.level, color = color,
                                 zone = Loc.MapName(t.mapID), isClass = true }, "pickup")
            cs.target = t
            setAside(cs, there, "there", "class quest, in " .. (Loc.MapName(t.mapID) or "?"))
          end
          t = nil
        end
        local objT
        local pickupOnly = false
        if t then
          -- don't pick up quests whose mobs are too strong for you yet (Wanted: still grab at the board, wait to fight)
          objT = (Luna.Questie and Luna.Questie.LocateQuest and Luna.Questie.LocateQuest({ questID = a.questID }))
            or (Luna.DataStore and Luna.DataStore.LocateQuest and Luna.DataStore.LocateQuest({ questID = a.questID }))
          if waitReason({ level = a.level }, objT) then
            if isWanted then pickupOnly = true else t = nil end
          end
        end
        if t then
          seenPickup[a.questID] = true
          local s = newStep({ title = a.title, questID = a.questID, level = a.level, color = color,
                              zone = Loc.MapName(t.mapID), isClass = a.isClass, dungeonChain = dChain }, "pickup")
          s.target = t
          s.color = color
          s.isWanted = isWanted or nil
          s.pickupOnly = pickupOnly or nil
          s._objT = objT
          if objT and isLocal(objT) then
            local owc, owx, owy = Loc.ToWorld(objT.mapID, objT.x, objT.y)
            if owc == pw.continent then s._objWorld = { continent = owc, x = owx, y = owy } end
          end
          local wc, wx, wy = Loc.ToWorld(t.mapID, t.x, t.y)
          if wc == pw.continent then
            s.world, s.mapID = { continent = wc, x = wx, y = wy }, t.mapID
            s.distance, s.sameContinent = dist(pw, s.world), true
            pickups[#pickups + 1] = s
          elseif wc then
            s.world, s.mapID = { continent = wc, x = wx, y = wy }, t.mapID
            s.sameContinent = false
            farPickups[#farPickups + 1] = s
          end
        end
      end
    end

    -- Speed & Balanced modes also pick up local open-world dungeon quests so
    -- you have them ready whenever a group forms.
    if (style == "Fastest" or style == "Balanced" or grouped) and Luna.Questie and Luna.Questie.dungeonAvailable then
      for _, a in ipairs(Luna.Questie.dungeonAvailable) do
        if a.questID and not inLog[a.questID] and not seenPickup[a.questID]
           and not Luna.Questie.IsBlocked(a.questID) and not sessionSkip[a.questID] then
          local color = Luna.PlanColor(a.level)
          local okLvl = color ~= "red"
            and (color == "yellow" or color == "green" or (color == "orange" and not waitReason({ level = a.level }, nil)))
          local t = okLvl and Luna.Questie.LocateStarter and Luna.Questie.LocateStarter(a.questID)
          if t and isLocal(t) then
            local wc, wx, wy = Loc.ToWorld(t.mapID, t.x, t.y)
            if wc == pw.continent then
              seenPickup[a.questID] = true
              local s = newStep({ title = a.title, questID = a.questID, level = a.level, color = color,
                                  zone = Loc.MapName(t.mapID), isClass = a.isClass, dungeonChain = true,
                                  dungeon = a.dungeon }, "pickup")
              if a.dungeon then s.text = s.text .. " |cff66ccff(" .. a.dungeon .. ")|r" end
              s.target = t
              s.color = color
              s.isDungeonPickup = true
              s.world, s.mapID = { continent = wc, x = wx, y = wy }, t.mapID
              s.distance, s.sameContinent = dist(pw, s.world), true
              pickups[#pickups + 1] = s
            end
          end
        end
      end
    end

    local function nearAnyPoint(pt, anchors, radius)
      if not pt then return false end
      for _, ap in ipairs(anchors) do
        if ap.continent == pt.continent and dist(pt, ap) <= radius then return true end
      end
      return false
    end

    if style == "Fastest" and #pickups > 0 then
      local baseAnchors = { pw }
      for _, st in ipairs(stops) do
        if st.world then baseAnchors[#baseAnchors + 1] = st.world end
      end
      local filtered = {}
      for _, p in ipairs(pickups) do
        if (prioClass and p.quest.isClass) or p.quest.dungeonChain or p.isDungeonPickup or p.isWanted then
          filtered[#filtered + 1] = p
        elseif nearAnyPoint(p.world, baseAnchors, S.SPEED_CLUSTER_YARDS) then
          filtered[#filtered + 1] = p
        elseif p.world then
          local clustered = false
          for _, q in ipairs(pickups) do
            if q ~= p and q.world and q.world.continent == p.world.continent
               and dist(p.world, q.world) <= S.SPEED_CLUSTER_YARDS then
              clustered = true
              break
            end
          end
          if clustered then filtered[#filtered + 1] = p end
        end
      end
      if #filtered > 0 then
        pickups = filtered
      elseif #stops == 0 then
        table.sort(pickups, function(a, b) return a.distance < b.distance end)
        while #pickups > 3 do pickups[#pickups] = nil end
      else
        pickups = {}
      end
    elseif style == "Balanced" and #pickups > 0 then
      local yellowAnchors = { pw }
      for _, st in ipairs(stops) do
        if st.world then yellowAnchors[#yellowAnchors + 1] = st.world end
      end
      for _, p in ipairs(pickups) do
        if p.color ~= "green" or (prioClass and p.quest.isClass) or p.quest.dungeonChain or p.isDungeonPickup or p.isWanted then
          if p.world then yellowAnchors[#yellowAnchors + 1] = p.world end
          if p._objWorld then yellowAnchors[#yellowAnchors + 1] = p._objWorld end
        end
      end
      local filtered = {}
      for _, p in ipairs(pickups) do
        if p.color ~= "green" or (prioClass and p.quest.isClass) or p.quest.dungeonChain or p.isDungeonPickup or p.isWanted
           or nearAnyPoint(p.world, yellowAnchors, S.NORMAL_GREEN_YARDS)
           or nearAnyPoint(p._objWorld, yellowAnchors, S.NORMAL_GREEN_YARDS) then
          filtered[#filtered + 1] = p
        end
      end
      if #filtered > 0 or #stops > 0 then pickups = filtered end
    end

    table.sort(pickups, function(a, b) return a.distance < b.distance end)

    -- Adds a follow-up stop (same continent only). Returns it, or nil.
    local function chained(q, kind, t, after)
      if not t then return nil end
      local wc, wx, wy = Loc.ToWorld(t.mapID, t.x, t.y)
      if wc ~= pw.continent then return nil end
      local s = newStep(q, kind)
      s.target, s.after = t, after
      s.world, s.mapID = { continent = wc, x = wx, y = wy }, t.mapID
      s.distance, s.sameContinent = dist(pw, s.world), true
      s.inRoute = true
      stops[#stops + 1] = s
      return s
    end

    -- Each pickup becomes a little chain: pick up -> do it -> hand it in.
    -- That's what makes "grab everything in town first, then head out"
    -- the shortest plan, instead of treating a pickup as a pointless visit.
    local maxPickups = (style == "Every Quest") and S.MAX_PICKUPS_SLOW or S.MAX_PICKUPS
    for k = 1, math.min(maxPickups, #pickups) do
      local p = pickups[k]
      p.inRoute = true
      stops[#stops + 1] = p
      if not p.pickupOnly and (not p.isDungeonPickup or grouped) then
        local q = p.quest
        local objT = p._objT
        if not objT then
          objT = (Luna.Questie and Luna.Questie.LocateQuest and Luna.Questie.LocateQuest({ questID = q.questID }))
            or (Luna.DataStore and Luna.DataStore.LocateQuest and Luna.DataStore.LocateQuest({ questID = q.questID }))
        end
        local obj = chained(q, "objective", isLocal(objT) and objT or nil, p)
        local fin = (Luna.Questie and Luna.Questie.LocateFinisher and Luna.Questie.LocateFinisher(q.questID))
          or (Luna.DataStore and Luna.DataStore.LocateFinisher and Luna.DataStore.LocateFinisher(q.questID))
        chained(q, "turnin_later", isLocal(fin) and fin or nil, obj or p)
      end
    end
    if #stops == 0 and #farPickups > 0 then
      for k = 1, math.min(maxPickups, #farPickups) do
        farFocus[#farFocus + 1] = farPickups[k]
      end
    end
    Luna.state.pickupCount = #pickups + #farPickups
  end

  -- 2b) The BACKLOG: finished quests whose turn-in is in another zone.
  --     Left alone they pile up all over the map. Luna hands them in at
  --     the natural moments instead of interrupting your questing:
  --       * ON THE WAY: you're travelling (not in the zone you're questing
  --         in) and the turn-in is only a small detour -> it joins the route.
  --       * ZONE DONE: nothing left to do here -> a turn-in run (all of them
  --         on this continent; the travel tip offers flights / hearth).
  --       * LOG FULL: almost no room for new quests -> turn-in run now.
  --     Quests 5+ levels below you lose XP every level you gain: those count
  --     as URGENT and are allowed a bigger detour.
  do
    local lvl = c.level or 1
    local logFull = #(qs.list or {}) >= S.MAX_LOG - S.LOG_SPARE
    local pinned = Luna.Ranking and Luna.Ranking.PinnedZone() ~= nil
    local zoneDone = (#stops == 0 and #farFocus == 0 and not pinned)
    local travelling = focus ~= nil and hereZone ~= focus
    local focusW
    if travelling then
      local m = Loc.MapIDForZone(top.name)
      local wc, wx, wy
      if m then wc, wx, wy = Loc.ToWorld(m, 0.5, 0.5) end
      if wc then focusW = { continent = wc, x = wx, y = wy } end
    end
    local zoneCounts = {}
    for _, s in ipairs(there) do
      local zone = s.target and Loc.MapName(s.target.mapID) or "?"
      zoneCounts[zone] = (zoneCounts[zone] or 0) + 1
    end
    local info = { count = #there, urgent = {}, zones = {}, moved = 0, movedPickups = 0, movedTurnIns = 0,
                   movedTitles = {}, mode = "later", focus = top and top.name or nil }
    local keep = {}
    for _, s in ipairs(there) do
      local q = s.quest
      local losing = s.kind ~= "pickup" and q.level and q.level > 0 and lvl - q.level >= S.XP_LOSS_GAP
      if losing then info.urgent[#info.urgent + 1] = q.title or "?" end
      local urgent = losing or (prioClassQuests() and s.isClass) -- prioritized class quests are worth a bigger detour too
      local zone = s.target and Loc.MapName(s.target.mapID) or "?"
      info.zones[zone] = (info.zones[zone] or 0) + 1
      local wc, wx, wy
      if pw and s.target then wc, wx, wy = Loc.ToWorld(s.target.mapID, s.target.x, s.target.y) end
      local take = false
      if wc and wc == pw.continent then
        local w = { x = wx, y = wy }
        if logFull then
          take = true
        elseif zoneDone then
          take = dist(pw, w) <= S.MAX_TURNIN_RUN_YARDS or (zoneCounts[zone] or 0) >= 2
        elseif travelling and focusW and focusW.continent == pw.continent then
          local detour = dist(pw, w) + dist(w, focusW) - dist(pw, focusW)
          take = detour <= S.BACKLOG_DETOUR + (urgent and 400 or 0)
        end
      end
      if take and place(s) then
        s.section, s.note = nil, (s.isClass and "class quest") or (losing and "losing XP - hand in soon") or "on the way"
        info.moved = info.moved + 1
        if s.kind == "pickup" then info.movedPickups = info.movedPickups + 1
        else info.movedTurnIns = info.movedTurnIns + 1 end
        info.movedTitles[#info.movedTitles + 1] = q.title or "?"
      else
        keep[#keep + 1] = s
      end
    end
    if info.moved > 0 then
      info.mode = (zoneDone and "zone done") or (logFull and "log full") or "on the way"
    end
    there = keep
    Luna.state.backlog = info
  end

  -- 2c) If the zone's active route is empty (e.g. every located quest here is
  --     currently orange/"wait"), promote same-continent local waiting stops onto
  --     the route so the panel and World Map show an ordered path instead of empty.
  if #stops == 0 and #waiting > 0 then
    local keepWait = {}
    for _, s in ipairs(waiting) do
      local promoted = false
      if s.target and (inFocus(s.quest, s.target) or isLocal(s.target)) then
        s.isTough = true
        s.section = nil
        if place(s) and s.inRoute then
          promoted = true
          if not s.quest.isComplete then
            local ft = Luna.Questie and Luna.Questie.LocateFinisher and Luna.Questie.LocateFinisher(s.quest.questID)
            if ft and isLocal(ft) then
              local f = newStep(s.quest, "turnin_later")
              f.isTough = true
              f.target, f.after = ft, s
              place(f)
            end
          end
        else
          s.section = "wait"
          s.isTough = nil
        end
      end
      if not promoted then keepWait[#keepWait + 1] = s end
    end
    waiting = keepWait
  end

  -- 3) Plan the route (keep the previous active step sticky unless clearly beaten)
  if lastStepKey then
    for _, s in ipairs(stops) do
      if not s.after and matchesStepKey(s, lastStepKey) then
        s.bonus = s.bonus + S.STICKY_STEP_BONUS
        s.isSticky = true
        break
      end
    end
  end
  local steps = {}
  if pw then
    local start = { world = pw, mapID = hereMap }
    local route = greedyRoute(stops, start)
    improveRoute(route, start)
    route = nearbyFirst(route, start)
    local prev = start
    for _, s in ipairs(route) do
      s.leg = dist(prev.world, s.world) -- yards from the previous stop
      steps[#steps + 1] = s
      prev = s
    end
  else
    for _, s in ipairs(stops) do steps[#steps + 1] = s end
  end

  -- 4) Then: cross-continent focus steps first (so Travel can guide you there),
  --    no location in your zone, nearby backlog turn-ins, "later", no location
  --    elsewhere, far backlog turn-ins, waiting, other continent.
  local thereNear, thereFar = {}, {}
  for _, s in ipairs(there) do
    if s.distance and s.distance <= S.MAX_TURNIN_RUN_YARDS then
      thereNear[#thereNear + 1] = s
    else
      thereFar[#thereFar + 1] = s
    end
  end
  local function byBonus(a, b) return a.bonus > b.bonus end
  local function byDistance(a, b) return (a.distance or 1e9) < (b.distance or 1e9) end
  for _, bucket in ipairs({ farFocus, noLocHere, noLocFocus, thereNear, later, noLocElsewhere, thereFar, waiting, farOther }) do
    local sortDist = (bucket == later or bucket == thereNear or bucket == thereFar or bucket == waiting)
    table.sort(bucket, sortDist and byDistance or byBonus)
    for _, s in ipairs(bucket) do steps[#steps + 1] = s end
  end
  lastStepKey = stepKey(steps[1])

  -- 5) Far to walk? A flight or the hearthstone may be quicker (Travel.lua).
  if Luna.Travel then
    Luna.SafeCall("travel", Luna.Travel.CheckBind)
    local ok, travel = Luna.SafeCall("travel", Luna.Travel.Suggest, steps, pw)
    if ok and travel then table.insert(steps, 1, travel) end
  end
  -- 6) In town with spells to learn at your trainer here? That goes first (Prep.lua).
  if Luna.Prep then
    Luna.SafeCall("spellbook", Luna.Prep.ScanSpellbook)
    local ok, train = Luna.SafeCall("trainer", Luna.Prep.TrainStep)
    if ok and train then table.insert(steps, 1, train) end
  end
  -- 7) Quest-starter items waiting in your bags ("This Item Begins a Quest").
  if Luna.API and Luna.API.GetBagQuestStarters then
    local okB, bagStarters = pcall(Luna.API.GetBagQuestStarters)
    if okB and type(bagStarters) == "table" and #bagStarters > 0 then
      local inLog = {}
      for _, q in ipairs(qs.list or {}) do if q.questID then inLog[q.questID] = true end end
      local added = 0
      for _, st in ipairs(bagStarters) do
        if not inLog[st.questID]
           and not sessionSkip[st.questID]
           and not (Luna.Questie and Luna.Questie.IsBlocked and Luna.Questie.IsBlocked(st.questID)) then
          local qTitle = Luna.Questie and Luna.Questie.QuestTitle and Luna.Questie.QuestTitle(st.questID)
          local display = st.itemName or qTitle or ("Quest #" .. st.questID)
          local note = "Right-click in your bags to accept"
          if qTitle and st.itemName and qTitle ~= st.itemName then
            note = note .. " (" .. qTitle .. ")"
          end
          table.insert(steps, 1, {
            kind = "use_item",
            quest = { title = qTitle or display, questID = st.questID, zone = (c.loc and c.loc.zone) or "" },
            itemID = st.itemID,
            itemName = st.itemName,
            text = "|cff40ff40Start quest:|r " .. display,
            note = note,
            inRoute = true,
          })
          added = added + 1
          if added >= 2 then break end
        end
      end
    end
  end

  Luna.state.steps, Luna.state.skipped = steps, skipped
end

-- Distance as short text: "312 yd", "other continent", "Inside Shadowfang Keep", "no location data".
function S.DistanceText(s)
  if not s then return "--" end
  if s.kind == "use_item" then return "In your bags" end
  if s.sameContinent == false then return "other continent" end
  if s.distance then return ("%d yd"):format(s.distance) end
  if IsInInstance then
    local ok, inInst, instType = pcall(IsInInstance)
    if ok and inInst and (instType == "party" or instType == "raid") then
      local instName
      if GetInstanceInfo then
        local okI, n = pcall(GetInstanceInfo)
        instName = okI and Luna.API and Luna.API.Clean(n) or nil
      end
      return (instName and instName ~= "") and ("Inside " .. instName) or "Inside instance"
    end
  end
  if s.target then return "unknown" end
  return "no location data" .. (Luna.Questie.ready and "" or " (needs QuestieDB)")
end

local function truncateText(s, maxLen)
  if type(s) ~= "string" or #s <= maxLen then return s end
  return s:sub(1, maxLen - 3) .. "..."
end

local function findDetailHint(map, lowerText)
  if type(map) ~= "table" or type(lowerText) ~= "string" then return nil end
  local bestHint, bestLen = nil, 0
  for k, hint in pairs(map) do
    if #k > bestLen and lowerText:find(k, 1, true) then
      bestHint, bestLen = hint, #k
    end
  end
  return bestHint
end

-- Up to `maxLines` concise objective / guidance lines for the active step.
function S.ProgressLines(step, maxLines)
  if not step then return {} end
  local cap = maxLines or 4

  if step.kind == "travel" or step.kind == "train" or step.kind == "use_item" then
    if type(step.note) == "string" and step.note ~= "" then
      return { "|cff99ccff" .. step.note .. "|r" }
    end
    return {}
  end

  local qid = step.quest and step.quest.questID
  local details = qid and Luna.Questie and Luna.Questie.QuestDetails and Luna.Questie.QuestDetails(qid) or nil

  if step.kind == "turnin" or step.kind == "turnin_later" then
    local out = {}
    if details and details.finisher then
      out[#out + 1] = "|cff88dd88Turn in:|r " .. details.finisher
    end
    if step.kind == "turnin" and qid and Luna.Questie and Luna.Questie.SameNpcFollowUps and #out < cap then
      local ups = Luna.Questie.SameNpcFollowUps(qid)
      if ups and #ups > 0 then
        local extra = #ups > 1 and (" (+" .. (#ups - 1) .. " more)") or ""
        out[#out + 1] = "|cff66ccffFollow-up here:|r " .. (ups[1].title or "?") .. extra
      end
    end
    if #out < cap and step.target and Luna.Locate then
      local ent = Luna.Locate.ResolveEntrance and Luna.Locate.ResolveEntrance(step.target, step)
      if ent then
        out[#out + 1] = "|cff66ccffEnter " .. (ent.entranceKind or "cave") .. ":|r " .. (ent.entranceName or "entrance")
      elseif Luna.Locate.CaveHint then
        local hint = Luna.Locate.CaveHint(step, step.target)
        if hint then out[#out + 1] = "|cff66ccff" .. hint .. "|r" end
      end
    end
    return out
  end

  if step.kind == "pickup" then
    local out = {}
    if details and details.starter then
      local verb = details.starterIsObject and "Check:" or "Talk to:"
      out[#out + 1] = "|cff88ccff" .. verb .. "|r " .. details.starter
    end
    if #out < cap and step.target and Luna.Locate then
      local ent = Luna.Locate.ResolveEntrance and Luna.Locate.ResolveEntrance(step.target, step)
      if ent then
        out[#out + 1] = "|cff66ccffEnter " .. (ent.entranceKind or "cave") .. ":|r " .. (ent.entranceName or "entrance")
      elseif Luna.Locate.CaveHint then
        local hint = Luna.Locate.CaveHint(step, step.target)
        if hint then out[#out + 1] = "|cff66ccff" .. hint .. "|r" end
      end
    end
    return out
  end

  if step.kind ~= "objective" or not (Luna.API and Luna.API.GetQuestObjectives) then return {} end

  local members = step.members or { step }
  local multi = #members > 1
  local out = {}

  if step.target and Luna.Locate then
    local ent = Luna.Locate.ResolveEntrance and Luna.Locate.ResolveEntrance(step.target, step)
    if ent then
      out[#out + 1] = "|cff66ccffEnter " .. (ent.entranceKind or "cave") .. ":|r " .. (ent.entranceName or "entrance")
      if #out >= cap then return out end
    elseif Luna.Locate.CaveHint then
      local hint = Luna.Locate.CaveHint(step, step.target)
      if hint then
        out[#out + 1] = "|cff66ccff" .. hint .. "|r"
        if #out >= cap then return out end
      end
    end
  end

  for _, m in ipairs(members) do
    local mqid = m.quest and m.quest.questID
    local mDetails = mqid and Luna.Questie and Luna.Questie.QuestDetails and Luna.Questie.QuestDetails(mqid) or nil
    local list = mqid and Luna.API.GetQuestObjectives(mqid)
    if list then
      for _, o in ipairs(list) do
        if not o.finished and type(o.text) == "string" and o.text ~= "" then
          local lt = o.text:lower()
          local hint
          if mDetails then
            if o.type == "item" then
              hint = findDetailHint(mDetails.itemSources, lt)
            else
              hint = findDetailHint(mDetails.objHints, lt) or findDetailHint(mDetails.itemSources, lt)
            end
          end
          if hint and lt:find(hint:lower(), 1, true) then
            hint = nil -- skip redundant hint already stated in the objective text
          end
          local line = "|cffffffff" .. o.text .. "|r"
          if hint and hint ~= "" then
            line = line .. " |cff88aacc- " .. hint .. "|r"
          end
          out[#out + 1] = line
          if #out >= cap then return out end
        end
      end
    end
  end

  if not multi then
    if details and details.requiredSourceItems and #out < cap then
      for _, it in ipairs(details.requiredSourceItems) do
        if Luna.API.GetItemCount(it.itemID) == 0 then
          local line = "|cffffcc66Need first:|r " .. (it.name or ("Item " .. it.itemID))
          if it.hint and it.hint ~= "" then line = line .. " |cff88aacc- " .. it.hint .. "|r" end
          out[#out + 1] = line
          if #out >= cap then return out end
        end
      end
    end
    local qHint = qid and Luna.Data and Luna.Data.QuestHints and Luna.Data.QuestHints[qid]
    if qHint and #out < cap then
      out[#out + 1] = "|cff99ddffTip:|r " .. qHint
    elseif details and details.extraHints and details.extraHints[1] and #out < cap then
      out[#out + 1] = "|cff99ddffTip:|r " .. truncateText(details.extraHints[1], 76)
    end
    if not qHint and details and details.sourceItemId and #out < cap then
      if Luna.API.GetItemCount(details.sourceItemId) > 0 then
        local useText = Luna.API.GetItemUseText(details.sourceItemId)
        local itemName = details.sourceItemName
        if (not itemName or itemName == "") and C_Item and C_Item.GetItemNameByID then
          local okN, n = pcall(C_Item.GetItemNameByID, details.sourceItemId)
          itemName = okN and Luna.API.Clean(n) or nil
        end
        local line = "|cff99ddffUse:|r " .. (itemName or "Quest item")
        if useText and useText ~= "" then
          line = line .. " |cff88aacc- " .. truncateText(useText, 58) .. "|r"
        end
        out[#out + 1] = line
      end
    end
  end

  if #out < cap and Luna.Questie and Luna.Questie.BonusDropHints then
    for _, line in ipairs(Luna.Questie.BonusDropHints(step) or {}) do
      out[#out + 1] = line
      if #out >= cap then return out end
    end
  end

  if #out == 0 and not multi and details and details.summary and details.summary ~= "" then
    out[1] = "|cff999999" .. truncateText(details.summary, 70) .. "|r"
  end
  return out
end

-- Level-appropriate dungeons + quests in log & available pickups from QuestieDB.
function S.GetDungeonSummary()
  local c = Luna.state.char or {}
  local lvl = c.level or 1
  local fac = c.factionCode or "?"
  local list, byName = {}, {}
  for name, d in pairs(Luna.Data.Dungeons or {}) do
    if (d.faction == "C" or d.faction == fac) and lvl >= d.min - 3 and lvl <= d.max + 3 then
      local entry = { name = name, min = d.min, max = d.max, zone = d.zone, inLog = {}, pickups = {} }
      list[#list + 1] = entry
      byName[name:lower()] = entry
    end
  end
  for _, q in ipairs((Luna.state.quests and Luna.state.quests.list) or {}) do
    local d = q.header and byName[q.header:lower()]
    if d then d.inLog[#d.inLog + 1] = q end
  end
  for _, a in ipairs((Luna.Questie and Luna.Questie.dungeonAvailable) or {}) do
    local d = a.dungeon and byName[a.dungeon:lower()]
    if d and not Luna.Questie.IsBlocked(a.questID) and not sessionSkip[a.questID] then
      d.pickups[#d.pickups + 1] = a
    end
  end
  table.sort(list, function(a, b)
    if a.min ~= b.min then return a.min < b.min end
    return a.name < b.name
  end)
  return list
end

-- In Speed mode, surface a high-XP dungeon suggestion when 2+ quests are ready.
function S.DungeonCallout()
  if not (Luna.db and Luna.db.questStyle == "Fastest") then return nil end
  if IsInGroup and IsInGroup() then return nil end
  local lvl = (Luna.state.char and Luna.state.char.level) or 1
  local best, bestTotal, bestDiff = nil, 0, 99
  for _, d in ipairs(S.GetDungeonSummary()) do
    local total = #d.inLog + #d.pickups
    if lvl >= d.min and lvl <= d.max and total >= 2 then
      local mid = (d.min + d.max) / 2
      local diff = math.abs(lvl - mid)
      if total > bestTotal or (total == bestTotal and diff < bestDiff) then
        best, bestTotal, bestDiff = d, total, diff
      end
    end
  end
  if not best then return nil end
  return ("|cff66ccffDungeon XP: %s (%d-%d) - %d quest(s) ready (Menu > Dungeons)|r"):format(
    best.name, best.min, best.max, bestTotal)
end

function S.PrintDungeons()
  local list = S.GetDungeonSummary()
  if #list == 0 then
    Luna.Print("No dungeons in Data\\Zones.lua match your level right now.")
    return
  end
  Luna.Print("Dungeons for your level:")
  for _, d in ipairs(list) do
    local parts = {}
    if #d.inLog > 0 then parts[#parts + 1] = #d.inLog .. " in log" end
    if #d.pickups > 0 then parts[#parts + 1] = #d.pickups .. " to pick up" end
    local summary = #parts > 0 and table.concat(parts, ", ") or "no quests found"
    DEFAULT_CHAT_FRAME:AddMessage(("  |cffffd100%s|r (%d-%d, entrance in %s): %s"):format(
      d.name, d.min, d.max, d.zone or "?", summary))
    for _, q in ipairs(d.inLog) do
      DEFAULT_CHAT_FRAME:AddMessage(("    |cff40ff40[log]|r %s%s"):format(
        q.title or "?", q.isComplete and " (complete)" or ""))
    end
    for _, a in ipairs(d.pickups) do
      DEFAULT_CHAT_FRAME:AddMessage(("    |cff66ccff[pick up]|r %s (in %s)"):format(
        a.title or "?", a.zone or "?"))
    end
  end
end

-- /luna next
function S.Print()
  local steps = Luna.state.steps or {}
  if #steps == 0 then
    Luna.Print("No steps - your quest log is empty or everything is skipped. QuestieDB: " .. Luna.Questie.StatusText())
  else
    Luna.Print("Next steps (in route order):")
    local top = Luna.state.ranking and Luna.state.ranking[1]
    local HEADERS = {
      later = ("Later (not in %s):"):format(top and top.name or "the recommended zone"),
      there = "Next time you're there:",
      wait  = "Waiting until you're stronger:",
    }
    local section
    for i = 1, math.min(12, #steps) do
      local s = steps[i]
      if s.section and s.section ~= section then
        DEFAULT_CHAT_FRAME:AddMessage("  |cff888888" .. HEADERS[s.section] .. "|r")
      end
      section = s.section
      DEFAULT_CHAT_FRAME:AddMessage(("  %d. %s |cff888888(%s, %s%s)|r"):format(
        i, s.text, s.quest.zone or "?", S.DistanceText(s), s.note and ("; " .. s.note) or ""))
    end
  end
  local skipped = Luna.state.skipped or {}
  if #skipped > 0 then
    DEFAULT_CHAT_FRAME:AddMessage(("  |cff888888Skipped %d:|r"):format(#skipped))
    for _, k in ipairs(skipped) do
      DEFAULT_CHAT_FRAME:AddMessage(("    |cff888888- %s: %s|r"):format(k.quest.title or "?", k.reason))
    end
  end
end
