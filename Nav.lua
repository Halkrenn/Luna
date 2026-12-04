--[[ Luna - Nav.lua
  The external navigation waypoint (alongside Luna's own on-screen Arrow.lua).
  It hands the target to one of these, best first:

    1. WaypointUI   - via its public API  WaypointUIAPI.Navigation.NewUserNavigation
                      (documented in WaypointUI\API.lua; x/y on a 0-100 scale)
    2. Built-in     - the game's own map pin + on-screen tracking
                      (C_Map.SetUserWaypoint + C_SuperTrack), no addon needed
    3. Quest track  - if we only know the quest (no coordinates), ask the game
                      to super-track that quest so its own navigation takes over

  "Follow" mode: after you click Arrow, Luna re-points the arrow whenever the
  next step changes (never during combat). Click again (Stop) to turn it off.
]]
local _, Luna = ...
local N = {}
Luna.Nav = N

N.following = false
local setNativePin  -- true if WE placed the built-in pin (so we only clear our own)

function N.HasWaypointUI()
  return WaypointUIAPI and WaypointUIAPI.Navigation and WaypointUIAPI.Navigation.NewUserNavigation and true or false
end

function N.HasNative()
  return C_Map and C_Map.SetUserWaypoint and UiMapPoint and UiMapPoint.CreateFromVector2D and CreateVector2D and true or false
end

function N.ProviderName()
  if N.HasWaypointUI() then return "WaypointUI" end
  if N.HasNative() then return "built-in map pin" end
  return "none"
end

local function placeNative(t)
  if C_Map.CanSetUserWaypointOnMap and not C_Map.CanSetUserWaypointOnMap(t.mapID) then
    return false
  end
  C_Map.SetUserWaypoint(UiMapPoint.CreateFromVector2D(t.mapID, CreateVector2D(t.x, t.y)))
  if C_SuperTrack and C_SuperTrack.SetSuperTrackedUserWaypoint then
    C_SuperTrack.SetSuperTrackedUserWaypoint(true)
  end
  setNativePin = true
  return true
end

local function resolveTarget(step)
  if not (step and step.target) then return nil end
  if Luna.Locate and Luna.Locate.ResolveEntrance then
    local ent = Luna.Locate.ResolveEntrance(step.target, step)
    if ent then return ent end
  end
  return step.target
end

-- Points the arrow at a step. Returns true on success.
function N.PointTo(step)
  if not step then return false end
  if Luna.inCombat then return false end
  local t, q = resolveTarget(step), step.quest

  if t then
    if N.HasWaypointUI() then
      -- WaypointUI returns the new waypoint, or nothing if it couldn't place one.
      local label = t.isEntrance and ("Enter: " .. (t.entranceName or "cave")) or q.title
      local ok, res = pcall(WaypointUIAPI.Navigation.NewUserNavigation, {
        name = label, mapID = t.mapID, x = t.x * 100, y = t.y * 100,
      })
      if ok and res then return true end
      if not ok then Luna.LogError("WaypointUI", res) end
    end
    if N.HasNative() then
      local ok, placed = pcall(placeNative, t)
      if ok and placed then return true end
      if not ok then Luna.LogError("built-in pin", placed) end
    end
  end

  -- No coordinates: let the game track the quest itself (except unaccepted bag-starter items).
  if step.kind ~= "use_item" and q and q.questID and C_SuperTrack and C_SuperTrack.SetSuperTrackedQuestID then
    local ok = pcall(C_SuperTrack.SetSuperTrackedQuestID, q.questID)
    if ok then return true end
  end
  return false
end

---------------------------------------------------------------------------
-- Follow mode: the arrow stays on and moves along your route by itself.
--  * It re-aims whenever the next step changes (new quest accepted, quest
--    finished, turned in...).
--  * The SAME step only re-aims if its target moved a lot (>50 yd), so the
--    arrow doesn't jitter while you walk.
--  * When WaypointUI's waypoint disappears because you ARRIVED, Luna re-plans
--    right away so the arrow jumps to the next step. If you cleared it yourself
--    far from the target, Luna takes that as "arrow off".
--  * On/off is saved, so it's still on after /reload or logging in.
---------------------------------------------------------------------------
N.REAIM_YARDS = 50     -- same step: re-aim only if the target moved this far
N.ARRIVED_YARDS = 40   -- waypoint vanished this close to the target = you arrived
N.WANDER_YARDS = 150   -- after arriving: re-aim the same step only if you wander this far
N.REPLAN_SECONDS = 20  -- while moving, re-plan the route at most this often...
N.REPLAN_YARDS = 200   -- ...and only after moving this far

local last = {}        -- what the arrow points at: { id, world, arrived, time }

function N.Clear()
  if Luna.inCombat then return end
  if N.HasWaypointUI() and WaypointUIAPI.Navigation.ClearUserNavigation then
    pcall(WaypointUIAPI.Navigation.ClearUserNavigation)
  end
  if setNativePin and C_Map and C_Map.ClearUserWaypoint then
    pcall(C_Map.ClearUserWaypoint)
    setNativePin = false
  end
  last = {}
end

local function stepId(step)
  if step.kind == "travel" then
    return "travel:" .. (step.useHearth and "hearth" or (step.text or ""))
  end
  return tostring(step.quest and step.quest.questID) .. ":" .. tostring(step.kind)
end

local function worldOf(t)
  if not t then return nil end
  local c, x, y = Luna.Locate.ToWorld(t.mapID, t.x, t.y)
  return c and { continent = c, x = x, y = y } or nil
end

local function yards(a, b)
  if not a or not b or a.continent ~= b.continent then return nil end
  return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
end

-- Called after every refresh. In follow mode, aims at the first step.
function N.OnStepsUpdated()
  if not N.following or Luna.inCombat then return end
  local top = Luna.state.steps and Luna.state.steps[1]
  if not top then return end
  local navT = resolveTarget(top)
  local id = stepId(top) .. ((navT and navT.isEntrance) and ":ent" or "")
  local w = worldOf(navT)

  if not navT and (top.kind == "use_item" or not (top.quest and top.quest.questID)) then
    if last.id ~= id then
      N.Clear()
      last = { id = id, world = nil, arrived = false, time = GetTime(), noPin = true }
    end
    return
  end

  if last.id == id then
    if last.arrived then
      -- Already there (e.g. killing mobs): only re-aim if you've wandered off.
      local d = yards(Luna.Locate.PlayerWorld(), w)
      if not (d and d > N.WANDER_YARDS) then return end
    else
      local moved = yards(last.world, w)
      if not w or not moved or moved < N.REAIM_YARDS then return end
    end
  end

  if N.PointTo(top) then
    last = { id = id, world = w, arrived = false, time = GetTime() }
    Luna.Debug("arrow ->", top.quest.title)
  end
end

-- Called every second by Core's ticker (cheap checks only).
local lastPlanPos, lastPlanTime = nil, 0
function N.Tick()
  if Luna.inCombat then return end
  local now = GetTime()
  local pw = Luna.Locate.PlayerWorld()

  -- 1) While you travel on foot/mount, re-plan now and then so "closest" stays true.
  --    Skip while riding a flight path (PLAYER_CONTROL_GAINED refreshes on landing).
  if pw and not (UnitOnTaxi and UnitOnTaxi("player")) and now - lastPlanTime >= N.REPLAN_SECONDS then
    local moved = yards(lastPlanPos, pw)
    if not lastPlanPos or not moved or moved >= N.REPLAN_YARDS then
      local prevPos = lastPlanPos
      lastPlanPos, lastPlanTime = pw, now
      if prevPos ~= nil then Luna.RequestRefresh("moved") end
    end
  end

  -- 2) Did WaypointUI's or the built-in waypoint disappear? (Give it 2 s after we set it.)
  if not (N.following and last.id and last.world and not last.arrived) then return end
  if now - (last.time or 0) < 2 then return end

  local tracked
  local nav = N.HasWaypointUI() and WaypointUIAPI.Navigation
  if nav and nav.IsUserNavigationTracked then
    local ok, res = pcall(nav.IsUserNavigationTracked)
    if not ok then return end
    tracked = res
  elseif setNativePin and C_Map and C_Map.HasUserWaypoint then
    local ok, res = pcall(C_Map.HasUserWaypoint)
    if not ok then return end
    tracked = res
  else
    return
  end
  if tracked then return end

  setNativePin = false
  local d = yards(pw, last.world)
  if d and d <= N.ARRIVED_YARDS then
    last.arrived = true
    Luna.RequestRefresh("arrived") -- next step may be ready; the arrow follows
  else
    N.SetFollowing(false)
    Luna.Print("Arrow off (the waypoint was cleared). Click Arrow to turn it back on.")
  end
end

function N.SetFollowing(on)
  N.following = on and true or false
  Luna.db.arrow = N.following
  if not N.following then N.Clear() end
  if Luna.Panel then Luna.Panel.Update() end
end

-- At login: turn the arrow back on if it was on last time.
function N.Init()
  N.following = Luna.db.arrow and true or false
end

-- Arrow button / /luna arrow
function N.Toggle()
  if Luna.inCombat then
    Luna.Print("In combat - try again after the fight.")
    return
  end
  if N.following then
    N.SetFollowing(false)
    Luna.Print("Arrow off.")
    return
  end
  local top = Luna.state.steps and Luna.state.steps[1]
  if not top then
    Luna.Print("No next step to point at yet.")
    return
  end
  N.following = true
  last = {}
  N.OnStepsUpdated()
  if last.id then
    N.SetFollowing(true)
    if top.useHearth then
      Luna.Print("Arrow on (following your route). Use your Hearthstone first.")
    elseif top.kind == "use_item" then
      Luna.Print("Arrow on (following your route). Right-click the quest item in your bags first.")
    else
      Luna.Print(("Arrow on (via %s). It follows your route by itself - no need to click again."):format(
        top.target and N.ProviderName() or "game quest tracking"))
    end
  else
    N.SetFollowing(false)
    Luna.Print("Couldn't place an arrow for this step (no location data). /luna errors may say why.")
  end
end
