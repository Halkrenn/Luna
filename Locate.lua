--[[ Luna - Locate.lua
  "Where is this quest, and how far away is it?"

  Location sources, tried in order (first one that answers wins):
    1. QuestieDB (once it's installed and its real API is wired in)
    2. The game client's own quest map data (modern quest POI functions).
       Not every Forever build provides these - /luna debug shows which work.
  Distances are in yards, computed from map positions (no secret data needed).
]]
local _, Luna = ...
local API = Luna.API
local Loc = {}
Luna.Locate = Loc

---------------------------------------------------------------------------
-- Map position (0..1) -> world position (yards). Returns continentID, x, y.
---------------------------------------------------------------------------
local function toWorld(mapID, x, y)
  if not (mapID and x and y and C_Map and C_Map.GetWorldPosFromMapPos and CreateVector2D) then return nil end
  local ok, continentID, pos = pcall(C_Map.GetWorldPosFromMapPos, mapID, CreateVector2D(x, y))
  if not ok or not pos then return nil end
  local wx, wy = API.Clean(pos.x), API.Clean(pos.y)
  if not wx or not wy then return nil end
  return continentID, wx, wy
end

Loc.ToWorld = toWorld

-- Your current world position: { continent, x, y } or nil.
function Loc.PlayerWorld()
  local p = API.GetLocation()
  local c, x, y = toWorld(p.mapID, p.x, p.y)
  if not c then return nil end
  return { continent = c, x = x, y = y }
end

-- Distance in yards from a PlayerWorld() result to a target {mapID, x, y}.
-- Returns yards (or nil), and false if the target is on another continent.
function Loc.DistanceFrom(pw, t)
  if not pw or not t then return nil end
  local c, x, y = toWorld(t.mapID, t.x, t.y)
  if not c then return nil end
  if c ~= pw.continent then return nil, false end
  return math.sqrt((pw.x - x) ^ 2 + (pw.y - y) ^ 2), true
end

---------------------------------------------------------------------------
-- Zone name -> map ID, built from the game's own map tree (no hard-coded IDs).
---------------------------------------------------------------------------
local zoneIndex, zoneCount = {}, 0

function Loc.BuildZoneIndex()
  if zoneCount > 0 then return end
  if not (C_Map and C_Map.GetMapInfo and C_Map.GetMapChildrenInfo) then return end
  local loc = Luna.state.char.loc
  local top = loc and loc.mapID
  if not top then return end
  -- climb to the top-most map (the world)
  for _ = 1, 10 do
    local ok, info = pcall(C_Map.GetMapInfo, top)
    if not ok or not info or not info.parentMapID or info.parentMapID == 0 then break end
    top = info.parentMapID
  end
  local zoneType = (Enum and Enum.UIMapType and Enum.UIMapType.Zone) or 3
  local ok, children = pcall(C_Map.GetMapChildrenInfo, top, zoneType, true)
  if ok and type(children) == "table" then
    for _, info in ipairs(children) do
      local key = info.name and info.name:lower()
      if key and not zoneIndex[key] then
        zoneIndex[key] = info.mapID
        zoneCount = zoneCount + 1
      end
    end
  end
end

function Loc.MapIDForZone(name)
  if not name then return nil end
  Loc.BuildZoneIndex()
  return zoneIndex[name:lower()]
end

function Loc.ZoneIndexSize() return zoneCount end

-- Map ID -> zone name ("Wetlands"), cached.
local mapNames = {}
function Loc.MapName(mapID)
  if not mapID then return "?" end
  if mapNames[mapID] == nil then
    local ok, info = pcall(C_Map.GetMapInfo, mapID)
    mapNames[mapID] = (ok and info and info.name) or "?"
  end
  return mapNames[mapID]
end

---------------------------------------------------------------------------
-- Quest locations from the game client (cached per refresh)
---------------------------------------------------------------------------
local mapCache = {}

function Loc.BeginRefresh() wipe(mapCache) end

-- All quest markers the client shows on a map: list of {questID, x, y}.
local function questsOnMap(mapID)
  if not mapID then return nil end
  if mapCache[mapID] ~= nil then return mapCache[mapID] or nil end
  local list = false
  if C_QuestLog and C_QuestLog.GetQuestsOnMap then
    local ok, res = pcall(C_QuestLog.GetQuestsOnMap, mapID)
    if ok and type(res) == "table" then list = res end
  end
  mapCache[mapID] = list
  return list or nil
end

local function findOnMap(mapID, questID)
  local list = questsOnMap(mapID)
  if not list then return nil end
  for _, info in ipairs(list) do
    if info.questID == questID and API.Clean(info.x) and API.Clean(info.y) then
      return { mapID = mapID, x = info.x, y = info.y, source = "quest map marker" }
    end
  end
  return nil
end

-- Returns a target { mapID, x, y (0..1), source } for a quest, or nil.
function Loc.ForQuest(q)
  if not q or not q.questID then return nil end

  -- 1) QuestieDB (optional) or LunaDB clean-room recorder first
  local t = Luna.Questie.LocateQuest(q)
  if t then return t end
  t = Luna.DataStore and Luna.DataStore.LocateQuest and Luna.DataStore.LocateQuest(q)
  if t then return t end

  -- 2) Client (when QuestieDB is missing or doesn't know the quest):
  --    quest marker on your current map, then on the quest's zone map
  local here = Luna.state.char.loc and Luna.state.char.loc.mapID
  t = findOnMap(here, q.questID)
  if t then return t end
  local zoneMap = Loc.MapIDForZone(q.zone)
  if zoneMap and zoneMap ~= here then
    t = findOnMap(zoneMap, q.questID)
    if t then return t end
  end

  -- 3) Client: "next waypoint" (used by the game when the quest is on another map)
  if C_QuestLog and C_QuestLog.GetNextWaypoint then
    local ok, mapID, x, y = pcall(C_QuestLog.GetNextWaypoint, q.questID)
    if ok and API.Clean(mapID) and API.Clean(x) and API.Clean(y) then
      return { mapID = mapID, x = x, y = y, source = "next waypoint" }
    end
  end
  return nil
end

-- One line per location function, for /luna debug. Shows what each one says.
function Loc.Probe(q)
  local parts = {}
  local here = Luna.state.char.loc and Luna.state.char.loc.mapID
  local zoneMap = Loc.MapIDForZone(q.zone)
  local function fmt(t) return t and ("%d @ %.1f,%.1f"):format(t.mapID, t.x * 100, t.y * 100) or "nil" end
  parts[#parts + 1] = "here:" .. fmt(findOnMap(here, q.questID))
  parts[#parts + 1] = "zoneMap(" .. tostring(zoneMap) .. "):" .. fmt(zoneMap and findOnMap(zoneMap, q.questID))
  if C_QuestLog and C_QuestLog.GetNextWaypoint then
    local ok, m, x, y = pcall(C_QuestLog.GetNextWaypoint, q.questID)
    parts[#parts + 1] = "nextWaypoint:" .. (ok and tostring(m) .. "," .. tostring(x) .. "," .. tostring(y) or "error")
  else
    parts[#parts + 1] = "nextWaypoint:no-API"
  end
  -- QuestieDB's answer, to compare against the game's marker (checks coordinates line up)
  local qt = Luna.Questie.LocateQuest(q)
  parts[#parts + 1] = "questie:" .. fmt(qt) .. (qt and (" (" .. qt.source .. ")") or "")
  return table.concat(parts, " | ")
end

---------------------------------------------------------------------------
-- Cave / mine / barrow entrances & indoors hints
---------------------------------------------------------------------------
local function findMatchingEntrance(mapID, x, y)
  local zoneName = Loc.MapName(mapID)
  local zKey = zoneName and zoneName:lower()
  local lists = {}
  if zKey and Luna.Data and Luna.Data.Entrances and Luna.Data.Entrances[zKey] then
    lists[#lists + 1] = Luna.Data.Entrances[zKey]
  end
  if Luna.db and Luna.db.learnedEntrances and Luna.db.learnedEntrances[mapID] then
    lists[#lists + 1] = Luna.db.learnedEntrances[mapID]
  end
  local best, bestD2
  for _, list in ipairs(lists) do
    for _, e in ipairs(list) do
      local r = e.ir or 0.05
      local dx, dy = x - e.ix, y - e.iy
      local d2 = dx * dx + dy * dy
      if d2 <= r * r and (not bestD2 or d2 < bestD2) then
        best, bestD2 = e, d2
      end
    end
  end
  return best
end

-- Returns an entrance target { mapID, x, y, isEntrance, entranceName, entranceKind }
-- when you are outdoors and the step target lies inside a known cave/mine,
-- or nil once you're at the mouth (~22 yd), already near quest mobs outdoors, or indoors.
function Loc.ResolveEntrance(t, step)
  if not t or not t.mapID or not t.x or not t.y then return nil end
  if IsIndoors and IsIndoors() then return nil end
  local e = findMatchingEntrance(t.mapID, t.x, t.y)
  if not e then return nil end
  local ent = {
    mapID = t.mapID, x = e.ex, y = e.ey,
    isEntrance = true, entranceName = e.name or "Cave", entranceKind = e.kind or "cave",
  }
  local pw = Loc.PlayerWorld()
  if pw then
    local td = Loc.DistanceFrom(pw, t)
    if td and td <= 40 then return nil end
    if type(t.area) == "table" then
      for _, p in ipairs(t.area) do
        local ad = Loc.DistanceFrom(pw, p)
        if ad and ad <= 40 then return nil end
      end
    end
    local d = Loc.DistanceFrom(pw, ent)
    if d and d <= 22 then return nil end
  end
  return ent
end

local caveHintCache = {}
local CAVE_PATTERNS = {
  { pat = "%f[%a]barrow%f[%A]",            label = "Inside barrow den" },
  { pat = "%f[%a]crypts?%f[%A]",           label = "Inside crypt" },
  { pat = "%f[%a]tombs?%f[%A]",            label = "Inside tomb" },
  { pat = "%f[%a]mines?%f[%A]",            label = "Inside mine" },
  { pat = "%f[%a]grotto%f[%A]",            label = "Inside grotto" },
  { pat = "%f[%a]caverns?%f[%A]",          label = "Inside cavern" },
  { pat = "%f[%a]tunnels?%f[%A]",          label = "Inside tunnel" },
  { pat = "%f[%a]underground%f[%A]",       label = "Underground" },
  { pat = "boulderfist hall",              label = "Inside cave (Boulderfist Hall)" },
  { pat = "%f[%a]caves?%f[%A]",            label = "Inside cave" },
}

-- Keyword-based cave/mine hint for unmapped caves while outdoors.
function Loc.CaveHint(step, t)
  if IsIndoors and IsIndoors() then return nil end
  local q = step and step.quest
  local qid = q and q.questID
  if not qid then return nil end
  if caveHintCache[qid] ~= nil then return caveHintCache[qid] or nil end
  local chunks = {}
  if type(q.title) == "string" then chunks[#chunks + 1] = q.title end
  if Luna.Questie and Luna.Questie.QuestDetails then
    local d = Luna.Questie.QuestDetails(qid)
    if d then
      if type(d.summary) == "string" then chunks[#chunks + 1] = d.summary end
      for _, h in ipairs(d.extraHints or {}) do chunks[#chunks + 1] = h end
      for k in pairs(d.objHints or {}) do chunks[#chunks + 1] = k end
      for k in pairs(d.itemSources or {}) do chunks[#chunks + 1] = k end
    end
  end
  local hay = table.concat(chunks, " "):lower()
  local found = false
  for _, rule in ipairs(CAVE_PATTERNS) do
    if hay:find(rule.pat) then
      found = rule.label
      break
    end
  end
  caveHintCache[qid] = found
  return found or nil
end

local wasIndoors = false
-- Learns cave entrances automatically when transitioning outdoors -> indoors near an objective.
function Loc.OnIndoorsChanged()
  local nowIn = (IsIndoors and IsIndoors()) and true or false
  local entered = nowIn and not wasIndoors
  wasIndoors = nowIn
  if not entered or not Luna.db then return end
  if IsResting and IsResting() then return end -- skip inns, taverns, and capital buildings
  local step = Luna.state.steps and Luna.state.steps[1]
  local t = step and step.target
  if not (step and t and t.mapID and t.x and t.y) then return end
  if step.kind ~= "objective" then return end
  local loc = API.GetLocation()
  if not (loc and loc.mapID == t.mapID and loc.x and loc.y) then return end
  local pw = Loc.PlayerWorld()
  local d = pw and Loc.DistanceFrom(pw, t)
  if not d or d < 15 or d > 300 then return end
  if findMatchingEntrance(t.mapID, t.x, t.y) then return end

  Luna.db.learnedEntrances = Luna.db.learnedEntrances or {}
  local list = Luna.db.learnedEntrances[loc.mapID]
  if not list then list = {}; Luna.db.learnedEntrances[loc.mapID] = list end
  for _, e in ipairs(list) do
    local dx, dy = loc.x - e.ex, loc.y - e.ey
    if (dx * dx + dy * dy) <= (0.03 * 0.03) then return end
  end
  if #list >= 50 then table.remove(list, 1) end
  local sub = (GetMinimapZoneText and API.Clean(GetMinimapZoneText())) or "Cave"
  list[#list + 1] = {
    name = sub, ex = loc.x, ey = loc.y, ix = t.x, iy = t.y, ir = 0.045, kind = "cave",
  }
  Luna.Debug("learned cave entrance:", sub)
end
