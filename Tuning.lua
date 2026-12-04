--[[ Luna - Tuning.lua
  Lightweight route telemetry and tuning collector.
  Records how closely your actual gameplay matches Luna's planned route:
    * Step adherence (followed #1, did #2+ out of order, or did an off-route quest)
    * Route flips (top step changed without an explicit quest/user change)
    * Skips by step kind, travel snoozes/flights, and zone overrides
  Stored in LunaDB.tuning; view/copy via /luna tuning or Menu > Copy tuning data.
]]
local _, Luna = ...
local Tu = {}
Luna.Tuning = Tu

local MAX_EVENTS = 50
local EXPLICIT_REASONS = {
  skip = true, back = true, pin = true, unpin = true, avoid = true,
  ["avoid clear"] = true, unavoid = true, difficulty = true, style = true,
  focus = true, unfocus = true,
  QUEST_TURNED_IN = true, QUEST_ACCEPTED = true, PLAYER_LEVEL_UP = true,
  login = true, reset = true, ["pickup scan"] = true, unignore = true,
  ["not offered"] = true,
}

local prevTop          -- { questID, kind, title, distance }
local lastSnapshot = {}-- questID -> { rank, kind, title, distance, section }
local lastSkipped = {} -- questID -> true
local lastTravelShown  -- key of last travel step seen at steps[1]
local firstCompute = true

local function store()
  Luna.db.tuning = Luna.db.tuning or {}
  local t = Luna.db.tuning
  t.stats = t.stats or {}
  local s = t.stats
  s.followed       = s.followed or 0
  s.outOfOrder     = s.outOfOrder or 0
  s.offRoute       = s.offRoute or 0
  s.flips          = s.flips or 0
  s.skips          = s.skips or 0
  s.skipsByKind    = s.skipsByKind or {}
  s.travelShown    = s.travelShown or 0
  s.travelSnoozed  = s.travelSnoozed or 0
  s.flightsTaken   = s.flightsTaken or 0
  s.zoneOverrides  = s.zoneOverrides or 0
  s.routesComputed = s.routesComputed or 0
  s.totalStopsSum  = s.totalStopsSum or 0
  s.totalYardsSum  = s.totalYardsSum or 0
  t.events = t.events or {}
  return t, s
end

local function logEvent(kind, msg)
  local t = store()
  local list = t.events
  list[#list + 1] = ("%s [%s] %s"):format(date("%H:%M"), kind, msg)
  while #list > MAX_EVENTS do table.remove(list, 1) end
end

local function topContentStep(steps)
  for _, s in ipairs(steps or {}) do
    if s.kind ~= "travel" and s.kind ~= "train" then
      return s
    end
  end
  return nil
end

--- Updates route metrics, travel counts, and flip detection after Steps.Compute.
function Tu.OnStepsComputed(steps, reason)
  if not Luna.db then return end
  local _, s = store()
  steps = steps or {}

  -- Travel suggestion shown
  local first = steps[1]
  if first and first.kind == "travel" then
    local key = first.text or "travel"
    if key ~= lastTravelShown then
      lastTravelShown = key
      s.travelShown = s.travelShown + 1
    end
  else
    lastTravelShown = nil
  end

  -- Route size & walking yards across active inRoute stops
  local inRouteStops, yards = 0, 0
  for _, st in ipairs(steps) do
    if st.inRoute then
      inRouteStops = inRouteStops + 1
      yards = yards + (st.leg or 0)
    end
  end
  s.routesComputed = s.routesComputed + 1
  s.totalStopsSum = s.totalStopsSum + inRouteStops
  s.totalYardsSum = s.totalYardsSum + math.floor(yards + 0.5)

  -- Detect route flips when the previous #1 step is still active in steps
  local curTop = topContentStep(steps)
  local curQid = curTop and curTop.quest and curTop.quest.questID
  if not firstCompute and prevTop and prevTop.questID and curQid
     and (curQid ~= prevTop.questID or curTop.kind ~= prevTop.kind)
     and not EXPLICIT_REASONS[reason or ""] and not lastSkipped[prevTop.questID] then
    local stillPresent = false
    for _, st in ipairs(steps) do
      if st.quest and st.quest.questID == prevTop.questID and st.kind == prevTop.kind and not st.section then
        stillPresent = true
        break
      end
    end
    if stillPresent then
      s.flips = s.flips + 1
      local zone = (Luna.state.char and Luna.state.char.loc and Luna.state.char.loc.zone) or "?"
      logEvent("flip", ("%s (%s) -> %s (%s) [by %s in %s]"):format(
        prevTop.title or "?", prevTop.kind,
        (curTop.quest and curTop.quest.title) or "?", curTop.kind,
        tostring(reason or "?"), zone))
    end
  end
  firstCompute = false

  -- Snapshot ranked content steps (1 = first non-travel/non-train step)
  local snap = {}
  local rank = 0
  for _, st in ipairs(steps) do
    if st.kind ~= "travel" and st.kind ~= "train" then
      rank = rank + 1
      local qid = st.quest and st.quest.questID
      if qid and not snap[qid] then
        snap[qid] = {
          rank = rank,
          kind = st.kind,
          title = (st.quest and st.quest.title) or "?",
          distance = st.distance,
          section = st.section,
        }
      end
    end
  end
  lastSnapshot = snap

  local sk = {}
  for _, k in ipairs(Luna.state.skipped or {}) do
    if k.quest and k.quest.questID then sk[k.quest.questID] = true end
  end
  lastSkipped = sk

  if curTop and curTop.quest then
    prevTop = {
      questID = curTop.quest.questID,
      kind = curTop.kind,
      title = curTop.quest.title,
      distance = curTop.distance,
    }
  else
    prevTop = nil
  end
end

--- Records whether a quest accept/completion/turn-in followed #1 or diverged.
function Tu.OnQuestEvent(action, questID, title)
  if not Luna.db or not questID then return end
  local _, s = store()
  local entry = lastSnapshot[questID]
  local topTitle = (prevTop and prevTop.title) or "none"
  local topDist = (prevTop and prevTop.distance and ("%d yd"):format(prevTop.distance)) or "?"
  local qTitle = title or (entry and entry.title) or ("Quest " .. tostring(questID))

  if entry and entry.rank == 1 and not entry.section then
    s.followed = s.followed + 1
  elseif entry and not entry.section then
    s.outOfOrder = s.outOfOrder + 1
    local dStr = entry.distance and ("%d yd"):format(entry.distance) or "?"
    logEvent("override", ("%s #%d '%s' instead of #1 '%s' (%s vs %s)"):format(
      action, entry.rank, qTitle, topTitle, dStr, topDist))
  else
    s.offRoute = s.offRoute + 1
    local was = (entry and entry.section) or (lastSkipped[questID] and "skipped") or "unlisted"
    logEvent("offRoute", ("%s '%s' (was %s) while #1 was '%s'"):format(
      action, qTitle, was, topTitle))
  end
end

--- Records a user skip from panel, map pin, or slash command.
function Tu.OnSkip(step, permanent)
  if not Luna.db or not step then return end
  local _, s = store()
  local kind = step.kind or "unknown"
  s.skips = s.skips + 1
  s.skipsByKind[kind] = (s.skipsByKind[kind] or 0) + 1
  local title = (step.quest and step.quest.title) or "?"
  local dStr = step.distance and ("%d yd"):format(step.distance) or "?"
  logEvent("skip", ("%s '%s' (%s, perm=%s)"):format(kind, title, dStr, tostring(permanent and true or false)))
end

--- Records snoozing a travel suggestion.
function Tu.OnTravelSnooze()
  if not Luna.db then return end
  local _, s = store()
  s.travelSnoozed = s.travelSnoozed + 1
  logEvent("travel", "snoozed travel suggestion")
end

--- Records taking a flight path.
function Tu.OnFlightStart()
  if not Luna.db then return end
  local _, s = store()
  s.flightsTaken = s.flightsTaken + 1
end

--- Records user zone steering (avoid or pin).
function Tu.OnZoneOverride(action, name)
  if not Luna.db then return end
  local _, s = store()
  s.zoneOverrides = s.zoneOverrides + 1
  logEvent("zone", ("%s %s"):format(tostring(action), tostring(name or "?")))
end

--- Short summary line for /luna debug and Copy report.
function Tu.SummaryLine()
  if not Luna.db then return "Tuning: not initialized" end
  local _, s = store()
  local totalAct = s.followed + s.outOfOrder + s.offRoute
  local pct = totalAct > 0 and math.floor((s.followed / totalAct) * 100 + 0.5) or 0
  return ("Tuning: %d%% adherence (%d #1, %d out-of-order, %d off-route) | flips: %d | skips: %d | flights: %d | travel snoozed: %d/%d"):format(
    pct, s.followed, s.outOfOrder, s.offRoute, s.flips, s.skips, s.flightsTaken, s.travelSnoozed, s.travelShown)
end

--- Full copyable telemetry and tuning hints report (/luna tuning).
function Tu.BuildReport()
  local t, s = store()
  local totalAct = s.followed + s.outOfOrder + s.offRoute
  local function pct(n) return totalAct > 0 and math.floor((n / totalAct) * 100 + 0.5) or 0 end
  local avgStops = s.routesComputed > 0 and (s.totalStopsSum / s.routesComputed) or 0
  local avgYards = s.routesComputed > 0 and (s.totalYardsSum / s.routesComputed) or 0

  local skipParts = {}
  for k, v in pairs(s.skipsByKind) do skipParts[#skipParts + 1] = k .. "=" .. v end
  table.sort(skipParts)

  local hints = {}
  if s.routesComputed >= 10 and s.flips / s.routesComputed > 0.15 then
    hints[#hints + 1] = "- High flip rate (>15% of recomputes): consider raising S.STICKY_STEP_BONUS or N.REPLAN_YARDS."
  end
  if totalAct >= 8 and pct(s.outOfOrder + s.offRoute) > 35 then
    hints[#hints + 1] = "- Frequent overrides/off-route actions (>35%): review [override]/[offRoute] events below to tune bonuses or travel detours."
  end
  if (s.skipsByKind.pickup or 0) >= 5 then
    hints[#hints + 1] = "- Many pickup skips: check [skip] logs for unobtainable or undesired quest givers."
  end
  if s.travelShown >= 4 and s.travelSnoozed / s.travelShown > 0.4 then
    hints[#hints + 1] = "- Travel tips snoozed often (>40%): consider raising Travel.MIN_SAVING / MIN_DIRECT."
  end
  if #hints == 0 then
    hints[#hints + 1] = "- Keep playing to gather more route samples (or no obvious imbalances detected yet)."
  end

  local out = {
    "Luna " .. Luna.VERSION .. " Tuning & Route Telemetry",
    "",
    "== Adherence ==",
    ("Actions tracked: %d (followed #1: %d / %d%%, out-of-order: %d / %d%%, off-route: %d / %d%%)"):format(
      totalAct, s.followed, pct(s.followed), s.outOfOrder, pct(s.outOfOrder), s.offRoute, pct(s.offRoute)),
    ("Route computations: %d (avg %.1f in-route stops, avg %.0f yd total walk)"):format(
      s.routesComputed, avgStops, avgYards),
    ("Unexpected route flips: %d | Zone overrides (stay/avoid): %d"):format(s.flips, s.zoneOverrides),
    ("Skips: %d (%s)"):format(s.skips, #skipParts > 0 and table.concat(skipParts, ", ") or "none"),
    ("Travel: shown %d, snoozed %d, flights taken %d"):format(s.travelShown, s.travelSnoozed, s.flightsTaken),
    "",
    "== Tuning hints ==",
  }
  for _, h in ipairs(hints) do out[#out + 1] = h end
  out[#out + 1] = ""
  out[#out + 1] = ("== Recent events (%d/%d) =="):format(#t.events, MAX_EVENTS)
  if #t.events == 0 then
    out[#out + 1] = "none yet"
  else
    for _, ev in ipairs(t.events) do out[#out + 1] = ev end
  end
  return table.concat(out, "\n")
end

--- Resets stored tuning statistics and event history.
function Tu.Clear()
  if Luna.db then Luna.db.tuning = nil end
  prevTop, lastSnapshot, lastSkipped, lastTravelShown = nil, {}, {}, nil
  firstCompute = true
  Luna.Print("Tuning data cleared.")
end
