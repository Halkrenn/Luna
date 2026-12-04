--[[ Luna - QuestieBridge.lua
  The ONLY place Luna talks to QuestieDB. QuestieDB is a separate addon (GPL);
  we never copy its code or data - we only call its PUBLIC API while the game
  is running. Everything used here is documented in QuestieDB's own files:
    * QuestieDB\src\api.lua            (globals QuestDB/NpcDB/ObjectDB/ItemDB,
                                        LibQuestieDB.RequireContract, .Support, .Enum)
    * QuestieDB\Types\*.t.lua          (field names and data shapes)

  Data shapes we rely on (from Types\General.t.lua):
    spawns      = { [areaId] = { {x, y, phase?}, ... } }   x/y are 0-100
    startedBy   = { [1] = npcIds, [2] = objectIds, [3] = itemIds }
    finishedBy  = { [1] = npcIds, [2] = objectIds }
    objectives  = { [1] = creatures {npcId,..}, [2] = objects {objId,..},
                    [3] = items {itemId,..}, [5] = killCredit {npcIds,..} }

  What Luna uses it for:
    1. Turn-in locations  (who finishes the quest, and where they stand)
    2. Objective locations when the game shows no quest marker
    3. "Pick up" suggestions: quests you could start right now
]]
local _, Luna = ...
local API = Luna.API
local B = {}
Luna.Questie = B

B.FOLDER = "QuestieDB"
B.CONTRACT = 4          -- QuestieDB API version Luna was written against
B.MAX_POINTS = 360      -- cap on spawn points looked at per quest (keeps it fast)
local OBJ_MAX_POINTS = 120 -- per-objective cap so later objectives aren't starved by a noisy first one
B.ready = false
B.available = {}        -- result of the pickup scan (normal quests)
B.dungeonAvailable = {} -- dungeon quests you could pick up (for Phase 3 dungeon suggestions)
B.zoneBuyQuests = {}    -- [zoneLower] = { { questID, level, title, zone, isChain } } for item-buy & chain quests
B.itemDropQuests = {}   -- quests begun by focused mob/object item drops (startedBy[3])

---------------------------------------------------------------------------
-- Startup
---------------------------------------------------------------------------
function B.Detect()
  return API.IsAddOnLoaded(B.FOLDER)
end

-- QuestieDB keeps its zone -> map table as Lua text; it's the documented
-- Support data (Support.Get("ZoneDB").private.areaIdToUiMapId). We load it read-only.
local areaToMap = {}
local function loadMapTables()
  local support = LibQuestieDB.Support
  local zdb = support and support.Get and support.Get("ZoneDB")
  local priv = zdb and zdb.private
  if not priv then return 0 end
  local count = 0
  local function merge(src)
    if type(src) == "string" then
      local fn = loadstring(src)
      if not fn then return end
      local ok, tbl = pcall(fn)
      src = ok and tbl or nil
    end
    if type(src) ~= "table" then return end
    for area, map in pairs(src) do
      if map and map ~= 0 then areaToMap[area] = map; count = count + 1
      else areaToMap[area] = nil end -- 0 = "don't show" in QuestieDB
    end
  end
  merge(priv.areaIdToUiMapId)
  merge(priv.areaIdToUiMapIdOverride)
  return count
end

-- Pickup filters, built from QuestieDB's own constants (src\corrections\enum\quests.lua)
-- and its dungeon table (support\Forever\Zones\dungeons.lua). Read by NAME, so if a
-- name ever disappears from QuestieDB it is simply ignored.
B.SKIP_SORT_NAMES = {
  -- holidays & world events (only available part of the year)
  "WINTER_VEIL", "HARVEST_FESTIVAL", "CHILDRENS_WEEK", "LOVE_IS_IN_THE_AIR", "PILGRIMS_BOUNTY",
  "NOBLEGARDEN", "BREWFEST", "MIDSUMMER", "LUNAR_FESTIVAL", "DARKMOON_FAIRE", "DAY_OF_THE_DEAD",
  "SEASONAL", "HALLOWS_END", "INVASION", "AHN_QIRAJ_WAR", "TOURNAMENT", "BATTLEGROUNDS",
  -- special categories that aren't normal leveling quests
  "SPECIALTEMP", "LEGENDARY", "SPECIAL", "EPIC", "REPUTATION", "TREASURE_MAP",
  -- professions
  "RIDING", "FIRST_AID", "COOKING", "TAILORING", "ENGINEERING", "LEATHERWORKING",
  "ALCHEMY", "BLACKSMITHING", "FISHING", "HERBALISM",
}
B.skipSorts, B.dungeonAreas, B.dungeonEntrances = {}, {}, {}
B.skipFlagMask, B.repeatableFlag = 0, 0

local function buildFilters()
  local E = LibQuestieDB.Enum or {}
  local sk = E.sortKeys or {}
  for _, name in ipairs(B.SKIP_SORT_NAMES) do
    if sk[name] then B.skipSorts[sk[name]] = name end
  end
  local qf = E.questFlags or {}
  B.skipFlagMask = (qf.DAILY or 0) + (qf.WEEKLY or 0) + (qf.MONTHLY or 0) + (qf.RAID or 0)
  B.repeatableFlag = (E.specialFlags and E.specialFlags.REPEATABLE) or 0
  -- dungeon area IDs (+ alternative IDs) -> dungeon name + entrance coordinates
  local zdb = LibQuestieDB.Support and LibQuestieDB.Support.Get and LibQuestieDB.Support.Get("ZoneDB")
  local dungeons = zdb and zdb.private and zdb.private.dungeons
  if type(dungeons) == "table" then
    for area, entry in pairs(dungeons) do
      B.dungeonAreas[area] = entry[1]
      for _, alt in ipairs(entry[2] or {}) do B.dungeonAreas[alt] = entry[1] end
      local ent = {}
      for _, loc in ipairs(entry[4] or {}) do
        local pMap = loc[1] and areaToMap[loc[1]]
        if pMap and loc[2] and loc[3] and loc[2] >= 0 and loc[3] >= 0 then
          ent[#ent + 1] = { mapID = pMap, x = loc[2] / 100, y = loc[3] / 100, dungeon = entry[1] }
        end
      end
      if #ent == 0 and Luna.Data and Luna.Data.Dungeons and entry[1] then
        local d = Luna.Data.Dungeons[entry[1]]
        local zMap = d and d.zone and Luna.Locate and Luna.Locate.MapIDForZone and Luna.Locate.MapIDForZone(d.zone)
        if zMap and d.x and d.y then
          ent[1] = { mapID = zMap, x = d.x, y = d.y, dungeon = entry[1] }
        end
      end
      if #ent > 0 then
        B.dungeonEntrances[area] = ent
        for _, alt in ipairs(entry[2] or {}) do B.dungeonEntrances[alt] = ent end
      end
    end
  end
end

function B.Init()
  B.ready, B.problem = false, nil
  if not B.Detect() then
    -- Say WHY it isn't loaded (the game knows: disabled, missing, etc.).
    local reason = API.AddOnReason(B.FOLDER)
    if reason == "DISABLED" then
      B.problem = "installed but DISABLED for this character - tick it on the AddOns screen"
    elseif reason == "MISSING" or reason == nil then
      B.problem = "not installed"
    else
      B.problem = "not loaded (" .. tostring(reason) .. ")"
    end
    return false
  end
  if not (LibQuestieDB and QuestDB and NpcDB and ObjectDB and ItemDB) then
    B.problem = "loaded, but its API globals are missing"
    return false
  end
  local ok, msg = LibQuestieDB.RequireContract(B.CONTRACT)
  if not ok then B.problem = msg; return false end
  local okMaps, n = pcall(loadMapTables)
  B.mapCount = okMaps and n or 0
  if B.mapCount == 0 then B.problem = "couldn't read its zone -> map table"; return false end
  local okF, errF = pcall(buildFilters)
  if not okF then Luna.LogError("QuestieDB filters", errF) end
  B.ready = true
  return true
end

function B.StatusText()
  if B.ready then
    return ("ready (contract %d, %d zone maps, %s; completed quests via %s%s)"):format(B.CONTRACT, B.mapCount or 0,
      B.scanning and "scanning for pickups..."
        or (B.completedSource == "none" and "pickup scan hasn't run yet - it starts ~5 seconds after login"
        or (#B.available .. " quests available to pick up")),
      B.completedSource, B.completedCount and (" = " .. B.completedCount) or "")
  end
  if B.problem then return B.problem end
  local reason = API.AddOnReason(B.FOLDER)
  if reason == "DISABLED" then return "installed but DISABLED - enable it on the AddOns screen" end
  return reason and ("not loaded (" .. tostring(reason) .. ")") or "not installed"
end

function B.CheckOnLogin()
  B.Init()
  if B.ready then
    C_Timer.After(3, function() B.RequestScan() end) -- let the login settle first
  else
    Luna.Print("|cffb48cffStandalone mode:|r using native quest map + LunaDB recorder (optional QuestieDB: " .. B.StatusText() .. ").")
  end
end

---------------------------------------------------------------------------
-- Spawn points -> map targets
---------------------------------------------------------------------------
-- How strong an NPC is, as a level. Elites count as 3 levels higher
-- (QuestieDB rank: 0 normal, 1 elite, 2 rare elite, 3 boss, 4 rare).
local function effectiveLevel(npcId)
  local okL, lvl = pcall(NpcDB.maxLevel, npcId)
  if not okL or type(lvl) ~= "number" or lvl <= 0 then return nil end
  local okR, rank = pcall(NpcDB.rank, npcId)
  if okR and type(rank) == "number" and rank > 0 and rank ~= 4 then lvl = lvl + 3 end
  return lvl
end

-- Real levels seen in game (nameplates, target, mouseover) beat QuestieDB's:
-- WoW: Forever changed some mobs (e.g. Duskwood graveyard mobs are higher).
-- Saved in LunaDB.mobLevels[npcId] for every character (it's world data).
local dbLevel = {}   -- npcId -> level from QuestieDB (cached), false if unknown
local function levelOf(npcId)
  local learned = Luna.db and Luna.db.mobLevels and Luna.db.mobLevels[npcId]
  if learned then return learned, true end
  local l = dbLevel[npcId]
  if l == nil then l = effectiveLevel(npcId) or false; dbLevel[npcId] = l end
  return l or nil, false
end
B.LevelOf = levelOf

local function addDungeonEntrance(points, areaId, npc)
  local ents = areaId and B.dungeonEntrances[areaId]
  if not ents then return false end
  for _, e in ipairs(ents) do
    if #points >= B.MAX_POINTS then return true end
    local dup = false
    for _, p in ipairs(points) do
      if p.mapID == e.mapID and p.x == e.x and p.y == e.y then dup = true; break end
    end
    if not dup then
      points[#points + 1] = { mapID = e.mapID, x = e.x, y = e.y, npc = npc, dungeon = e.dungeon }
    end
  end
  return true
end

-- Adds every usable spawn of a spawn list to `points` as {mapID, x, y} (0..1).
-- npc (optional) = which mob stands at these points (to look up its level).
-- allowDungeon = when true, maps inside-instance spawns to their dungeon entrance.
local function addSpawns(points, spawns, npc, allowDungeon, maxPoints)
  if type(spawns) ~= "table" then return end
  local cap = maxPoints or B.MAX_POINTS
  for areaId, coords in pairs(spawns) do
    if allowDungeon and B.dungeonEntrances[areaId] then
      addDungeonEntrance(points, areaId, npc)
    else
      local mapID = areaToMap[areaId]
      local addedWorld = false
      if mapID and type(coords) == "table" then
        for _, c in ipairs(coords) do
          if #points >= cap then return end
          local x, y = c[1], c[2]
          if x and y and x >= 0 and y >= 0 then -- -1,-1 means "inside an instance"
            points[#points + 1] = { mapID = mapID, x = x / 100, y = y / 100, npc = npc }
            addedWorld = true
          end
        end
      end
      if allowDungeon and not addedWorld then
        addDungeonEntrance(points, areaId, npc)
      end
    end
  end
end

-- withLevel = also remember which mob is on each point (quest objectives).
local function addNpc(points, npcId, withLevel, allowDungeon, maxPoints)
  local before = #points
  local ok, spawns = pcall(NpcDB.spawns, npcId)
  if ok then addSpawns(points, spawns, withLevel and npcId or nil, allowDungeon, maxPoints) end
  if allowDungeon and #points == before and NpcDB.zoneID then
    local okZ, zid = pcall(NpcDB.zoneID, npcId)
    if okZ and zid then addDungeonEntrance(points, zid, withLevel and npcId or nil) end
  end
end

local function addObject(points, objId, allowDungeon, maxPoints)
  local before = #points
  local ok, spawns = pcall(ObjectDB.spawns, objId)
  if ok then addSpawns(points, spawns, nil, allowDungeon, maxPoints) end
  if allowDungeon and #points == before and ObjectDB.zoneID then
    local okZ, zid = pcall(ObjectDB.zoneID, objId)
    if okZ and zid then addDungeonEntrance(points, zid, nil) end
  end
end

-- Picks the point closest to you: same map first, otherwise by world distance.
function B.Nearest(points)
  if not points or #points == 0 then return nil end
  local loc = Luna.state.char.loc or {}
  local best, bestD
  if loc.mapID and loc.x then
    for _, p in ipairs(points) do
      if p.mapID == loc.mapID then
        local d = (p.x - loc.x) ^ 2 + (p.y - loc.y) ^ 2
        if not bestD or d < bestD then best, bestD = p, d end
      end
    end
    if best then return best end
  end
  local pw = Luna.Locate.PlayerWorld()
  if pw then
    for i, p in ipairs(points) do
      if i > 25 then break end
      local d = Luna.Locate.DistanceFrom(pw, p)
      if d and (not bestD or d < bestD) then best, bestD = p, d end
    end
  end
  return best or points[1]
end

---------------------------------------------------------------------------
-- Quest locations (points are cached forever - spawns don't move)
---------------------------------------------------------------------------
local pointCache = {}

local function friendlyNpc(npcId)
  local ok, f = pcall(NpcDB.friendlyToFaction, npcId)
  if not ok or not f then return true end -- unknown: assume fine
  return f:find(Luna.state.char.factionCode or "?", 1, true) ~= nil
end

local function firstName(db, id)
  local ok, n = pcall(db.name, id)
  return ok and n or nil
end

-- Where the quest is handed in.
local function finisherPoints(id)
  local ok, fb = pcall(QuestDB.finishedBy, id)
  if not ok or type(fb) ~= "table" then return nil end
  local points, label = {}, nil
  for _, npc in ipairs(fb[1] or {}) do addNpc(points, npc); label = label or firstName(NpcDB, npc) end
  for _, obj in ipairs(fb[2] or {}) do addObject(points, obj); label = label or firstName(ObjectDB, obj) end
  return points, label
end

-- Which objective lines the game says are finished / still open for a quest
-- (C_QuestLog.GetQuestObjectives: "Skeletal Horror slain: 15/15", finished = true).
-- Returns { done = {lower-case texts}, open = {...}, openTypes = {...}, doneTypes = {...}, hasTypes = bool } or nil.
local function objectiveState(questID)
  local list = API.GetQuestObjectives and API.GetQuestObjectives(questID)
  if not list then return nil end
  local state = { done = {}, open = {}, openTypes = {}, doneTypes = {}, hasTypes = false }
  for _, o in ipairs(list) do
    local text = o.text
    if type(text) == "string" and text ~= "" then
      local into = o.finished and state.done or state.open
      into[#into + 1] = text:lower()
    end
    if type(o.type) == "string" and o.type ~= "" then
      state.hasTypes = true
      local t = o.type:lower()
      if o.finished then state.doneTypes[t] = true
      else state.openTypes[t] = true end
    end
  end
  return state
end

local function typeOpen(state, ...)
  if not state or not state.hasTypes or #state.done == 0 or #state.open == 0 then return true end
  for i = 1, select("#", ...) do
    local t = select(i, ...)
    if state.openTypes[t] then return true end
  end
  return false
end

local function mentions(texts, name)
  if type(name) ~= "string" or name == "" then return false end
  name = name:lower()
  for _, t in ipairs(texts) do
    if t:find(name, 1, true) then return true end
  end
  return false
end

-- True when the game says this objective is already finished: a finished
-- line mentions one of its names and no open line does. When unsure: false
-- (keep it), so a name mismatch never hides something you still need.
local function isFinished(state, ...)
  if not state or #state.done == 0 then return false end
  local found = false
  for i = 1, select("#", ...) do
    local n = select(i, ...)
    if mentions(state.open, n) then return false end
    if mentions(state.done, n) then found = true end
  end
  return found
end

-- Where the objectives are (mobs to kill, objects to click, item droppers).
-- state (optional, from objectiveState) = leave out the parts you've finished,
-- e.g. The Night Watch: Horrors 15/15 done -> only point at the Fiends.
local function objectivePoints(id, state)
  local ok, ob = pcall(QuestDB.objectives, id)
  if not ok or type(ob) ~= "table" then return nil end
  local points, label = {}, nil
  local okZs, zs = pcall(QuestDB.zoneOrSort, id)
  local questMap = (okZs and zs and zs > 0) and areaToMap[zs] or nil
  local here = Luna.state.char.loc and Luna.state.char.loc.mapID
  local top = Luna.Ranking and Luna.Ranking.TopZone and Luna.Ranking.TopZone()
  local topMap = top and Luna.Locate and Luna.Locate.MapIDForZone and Luna.Locate.MapIDForZone(top.name)

  local function addItemSources(outPts, itemID, textHint, maxPoints)
    local name = firstName(ItemDB, itemID)
    local handledVendor = false
    local okCls, cls = pcall(ItemDB.class, itemID)
    if not (okCls and cls == 12) then
      local okV, vendors = pcall(ItemDB.vendors, itemID)
      if okV and type(vendors) == "table" and #vendors > 0 then
        local vLocal, vFallback = {}, {}
        for i, vid in ipairs(vendors) do
          if i > 120 then break end
          if friendlyNpc(vid) then
            local okS, spawns = pcall(NpcDB.spawns, vid)
            local isLocal = false
            if okS and type(spawns) == "table" then
              for areaId in pairs(spawns) do
                local m = areaToMap[areaId]
                if m and (m == here or m == questMap or m == topMap) then isLocal = true; break end
              end
            end
            if isLocal then
              vLocal[#vLocal + 1] = vid
              if #vLocal >= 8 then break end
            elseif #vFallback < 6 then
              vFallback[#vFallback + 1] = vid
            end
          end
        end
        local vUse = #vLocal > 0 and vLocal or vFallback
        if #vUse > 0 then
          for _, vid in ipairs(vUse) do addNpc(outPts, vid, false, false) end
          handledVendor = true
          return "Buy " .. (textHint or name or "item")
        end
      end
    end

    if not handledVendor then
      local function addBestDroppers(list, db, addFn, withLvl)
        local inQuest, inNear, fallback = {}, {}, {}
        for i, did in ipairs(list) do
          if i > 120 then break end
          local okS, spawns = pcall(db.spawns, did)
          local hitQuest, hitNear = false, false
          if okS and type(spawns) == "table" then
            for areaId in pairs(spawns) do
              local m = areaToMap[areaId]
              if m then
                if questMap and m == questMap then hitQuest = true; break end
                if m == here or m == topMap then hitNear = true end
              else
                local ents = B.dungeonEntrances[areaId]
                if ents then
                  for _, e in ipairs(ents) do
                    if questMap and e.mapID == questMap then hitQuest = true; break end
                    if e.mapID == here or e.mapID == topMap then hitNear = true end
                  end
                  if hitQuest then break end
                end
              end
            end
          elseif db.zoneID then
            local okZ, zid = pcall(db.zoneID, did)
            local ents = okZ and zid and B.dungeonEntrances[zid]
            if ents then
              for _, e in ipairs(ents) do
                if questMap and e.mapID == questMap then hitQuest = true; break end
                if e.mapID == here or e.mapID == topMap then hitNear = true end
              end
            end
          end
          if hitQuest then
            inQuest[#inQuest + 1] = did
            if #inQuest >= 8 then break end
          elseif hitNear and #inNear < 8 then
            inNear[#inNear + 1] = did
          elseif #fallback < 5 then
            fallback[#fallback + 1] = did
          end
        end
        local chosen = #inQuest > 0 and inQuest or (#inNear > 0 and inNear or fallback)
        for _, did in ipairs(chosen) do
          if withLvl then addFn(outPts, did, true, true, maxPoints) else addFn(outPts, did, true, maxPoints) end
        end
      end
      local okN, npcs = pcall(ItemDB.npcDrops, itemID)
      if okN and type(npcs) == "table" then addBestDroppers(npcs, NpcDB, addNpc, true) end
      local okO, objs = pcall(ItemDB.objectDrops, itemID)
      if okO and type(objs) == "table" then addBestDroppers(objs, ObjectDB, addObject, false) end
      return textHint or name
    end
  end

  -- Prerequisite items (bait, keys, summoning items) needed before the main objective.
  if QuestDB.requiredSourceItems then
    local okReq, reqItems = pcall(QuestDB.requiredSourceItems, id)
    if okReq and type(reqItems) == "table" and #reqItems > 0 then
      local srcId
      if QuestDB.sourceItemId then
        local okS, v = pcall(QuestDB.sourceItemId, id)
        if okS and type(v) == "number" then srcId = v end
      end
      for _, reqId in ipairs(reqItems) do
        if type(reqId) == "number" and reqId > 0 and reqId ~= srcId and API.GetItemCount(reqId) == 0 then
          local reqPts = {}
          local reqLbl = addItemSources(reqPts, reqId, firstName(ItemDB, reqId), OBJ_MAX_POINTS)
          if #reqPts > 0 then
            return reqPts, "Need: " .. (reqLbl or ("Item " .. reqId))
          end
        end
      end
    end
  end

  local objIdx = 0
  local function addObjective(fn)
    objIdx = objIdx + 1
    local before = #points
    local cap = math.min(B.MAX_POINTS, before + OBJ_MAX_POINTS)
    fn(cap)
    for k = before + 1, #points do
      points[k].obj = objIdx
    end
  end

  if typeOpen(state, "monster", "event") then
    for _, o in ipairs(ob[1] or {}) do
      local name = firstName(NpcDB, o[1])
      if not isFinished(state, o[2], name) then
        addObjective(function(cap) addNpc(points, o[1], true, true, cap) end)
        label = label or o[2] or name
      end
    end
  end
  if typeOpen(state, "object", "event") then
    for _, o in ipairs(ob[2] or {}) do
      local name = firstName(ObjectDB, o[1])
      if not isFinished(state, o[2], name) then
        addObjective(function(cap) addObject(points, o[1], true, cap) end)
        label = label or o[2] or name
      end
    end
  end
  if typeOpen(state, "item") then
    for _, o in ipairs(ob[3] or {}) do
      local name = firstName(ItemDB, o[1])
      if not isFinished(state, o[2], name) then
        local lbl
        addObjective(function(cap) lbl = addItemSources(points, o[1], o[2], cap) end)
        label = label or lbl or name
      end
    end
  end
  if typeOpen(state, "monster", "event") then
    for _, o in ipairs(ob[5] or {}) do
      local main = type(o[2]) == "number" and firstName(NpcDB, o[2]) or nil
      if not isFinished(state, o[3], main) then
        addObjective(function(cap)
          for _, npc in ipairs(o[1] or {}) do addNpc(points, npc, true, true, cap) end
        end)
        label = label or o[3] or main
      end
    end
  end
  if typeOpen(state, "event") then
    local okT, trig = pcall(QuestDB.triggerEnd, id) -- "explore this area" quests
    if okT and type(trig) == "table" and not isFinished(state, trig[1]) then
      addObjective(function(cap) addSpawns(points, trig[2], nil, true, cap) end)
      label = label or trig[1]
    end
  end
  if #points == 0 and QuestDB.extraObjectives then
    local okEo, extras = pcall(QuestDB.extraObjectives, id)
    if okEo and type(extras) == "table" then
      for _, eo in ipairs(extras) do
        if type(eo) == "table" and not isFinished(state, eo[3]) then
          addObjective(function(cap)
            if type(eo[1]) == "table" then addSpawns(points, eo[1], nil, true, cap) end
            if type(eo[5]) == "table" then
              for _, ref in ipairs(eo[5]) do
                if type(ref) == "table" then
                  if ref[1] == "monster" and type(ref[2]) == "number" then addNpc(points, ref[2], true, true, cap)
                  elseif ref[1] == "object" and type(ref[2]) == "number" then addObject(points, ref[2], true, cap) end
                end
              end
            end
          end)
          if type(eo[3]) == "string" and eo[3] ~= "" then label = label or eo[3] end
        end
      end
    end
  end
  return points, label
end

-- Quest items you could BUY (Auction House / vendor) instead of farming.
-- From QuestieDB: objectives[3] = { {itemId, text, count}, ... },
--   ItemDB.class (12 = "Quest" items, never tradeable), ItemDB.vendors.
-- From the game: GetItemInfo's bindType (0 = not bound, 2 = on equip,
--   3 = on use -> tradeable; 1 = on pickup, 4 = quest item -> not).
-- An item the game hasn't loaded yet is requested and checked again on the
-- next refresh.
local QUEST_ITEM_CLASS = 12
local tradeCache, tradePending = {}, {}   -- itemID -> {ok, name, link, vendor} / true
local function tradeInfo(itemID)
  local c = tradeCache[itemID]
  if c then return c end
  local okC, cls = pcall(ItemDB.class, itemID)
  if okC and cls == QUEST_ITEM_CLASS then
    c = { ok = false }
    tradeCache[itemID] = c
    return c
  end
  local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  if not getInfo then return nil end
  local ok, name, link, _, _, _, _, _, _, _, _, _, _, _, bindType = pcall(getInfo, itemID)
  if not ok or not name then
    tradePending[itemID] = true
    if C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, itemID) end
    return nil
  end
  tradePending[itemID] = nil
  bindType = API.Clean(bindType)
  local okV, vendors = pcall(ItemDB.vendors, itemID)
  c = { ok = (bindType == 0 or bindType == 2 or bindType == 3), name = name, link = link,
        vendor = okV and type(vendors) == "table" and #vendors > 0 or false }
  tradeCache[itemID] = c
  return c
end

function B.HasPendingItems()
  return next(tradePending) ~= nil
end

function B.QuestLevel(questID)
  if not B.ready or not questID then return nil end
  local ok, ql = pcall(QuestDB.questLevel, questID)
  if ok and type(ql) == "number" and ql > 0 then return ql end
  return nil
end

-- The buyable items a quest asks for: { {itemID, raw, est, name, link, vendor}, ... }
local rawOf = {} -- itemID -> QuestieDB's 3rd objective field (Report only)
local questItemsCache = {} -- questID -> { {itemID, raw}, ... } (QuestieDB data never changes)

local function escapePat(s)
  return (s:gsub("[%(%)%.%%%+%-%*%?%[%]%^%$]", "%%%1"))
end

local function estimateItemCount(questID, itemName, rawCount)
  if type(rawCount) == "number" and rawCount > 0 then return rawCount end
  if type(itemName) ~= "string" or itemName == "" then return nil end
  local ok, ot = pcall(QuestDB.objectivesText, questID)
  if not ok or type(ot) ~= "table" then return nil end
  local parts = {}
  for _, line in ipairs(ot) do
    if type(line) == "string" and line ~= "" then parts[#parts + 1] = line:lower() end
  end
  if #parts == 0 then return nil end
  local text = table.concat(parts, " ")
  local low = itemName:lower()
  local variants = { low }
  local stem = low:gsub("s$", "")
  if stem ~= low and #stem >= 3 then variants[#variants + 1] = stem end
  for _, v in ipairs(variants) do
    local p = escapePat(v)
    local n = text:match("(%d+)%s+" .. p)
    if n then return tonumber(n) end
    if text:match("%f[%a]an?%s+" .. p) or text:match("%f[%a]some%s+" .. p) then return 1 end
  end
  return nil
end

function B.QuestItems(questID)
  if not B.ready or not questID then return nil end
  local items = questItemsCache[questID]
  if not items then
    items = {}
    local ok, ob = pcall(QuestDB.objectives, questID)
    if ok and type(ob) == "table" then
      for _, o in ipairs(ob[3] or {}) do
        if type(o[1]) == "number" then
          rawOf[o[1]] = o[3]
          items[#items + 1] = { itemID = o[1], raw = o[3] } -- raw: meaning unclear, Report only
        end
      end
    end
    questItemsCache[questID] = items
  end
  local out = {}
  for _, it in ipairs(items) do
    local t = tradeInfo(it.itemID)
    if t and t.ok then
      out[#out + 1] = {
        itemID = it.itemID,
        raw = it.raw,
        est = estimateItemCount(questID, t.name, it.raw),
        name = t.name,
        link = t.link,
        vendor = t.vendor,
      }
    end
  end
  return out
end

-- A class quest (only one class can take it: totems, forms, pets...)?
-- QuestieDB's requiredClasses is a bitmask of the classes allowed; 0 = all.
local classQuestCache = {}
function B.IsClassQuest(questID)
  if not B.ready or not questID then return false end
  local v = classQuestCache[questID]
  if v == nil then
    local ok, rc = pcall(QuestDB.requiredClasses, questID)
    v = ok and type(rc) == "number" and rc ~= 0 or false
    classQuestCache[questID] = v
  end
  return v
end

-- A profession quest (needs Blacksmithing, Tailoring...)? Not for leveling.
function B.IsProfessionQuest(questID)
  if not B.ready or not questID then return false end
  local ok, skill = pcall(QuestDB.requiredSkill, questID)
  return ok and type(skill) == "table" and skill[1] ~= nil and skill[1] ~= 0 or false
end

function B.IsDungeonQuest(questID)
  if not B.ready or not questID then return false end
  local ok, zs = pcall(QuestDB.zoneOrSort, questID)
  return ok and zs ~= nil and B.dungeonAreas[zs] ~= nil or false
end

function B.DungeonForQuest(questID)
  if not B.ready or not questID then return nil end
  local ok, zs = pcall(QuestDB.zoneOrSort, questID)
  return ok and zs and B.dungeonAreas[zs] or nil
end

-- For the Report: how many objective items were checked.
function B.ItemCheckStats()
  local buy, bound, pending, names = 0, 0, 0, {}
  local count = (C_Item and C_Item.GetItemCount) or GetItemCount
  for id, c in pairs(tradeCache) do
    if c.ok then
      buy = buy + 1
      local okN, n = false, nil
      if count then okN, n = pcall(count, id) end
      names[#names + 1] = ("%s (have %s, db %s)"):format(c.name or id, okN and tostring(API.Clean(n)) or "?",
        tostring(rawOf[id]))
    else
      bound = bound + 1
    end
  end
  for _ in pairs(tradePending) do pending = pending + 1 end
  return ("%d buyable, %d quest-only, %d still loading | buyable: %s"):format(buy, bound, pending,
    #names > 0 and table.concat(names, ", ") or "none")
end

-- Where the quest is picked up (only NPCs friendly to you, and objects).
-- Also returns which NPC / object IDs give it, so we can check at the NPC.
local function starterPoints(id)
  local ok, sb = pcall(QuestDB.startedBy, id)
  if not ok or type(sb) ~= "table" then return nil end
  local points, label, ids = {}, nil, { npcs = {}, objs = {} }
  for _, npc in ipairs(sb[1] or {}) do
    if friendlyNpc(npc) then
      addNpc(points, npc); ids.npcs[npc] = true
      label = label or firstName(NpcDB, npc)
    end
  end
  for _, obj in ipairs(sb[2] or {}) do
    addObject(points, obj); ids.objs[obj] = true
    label = label or firstName(ObjectDB, obj)
  end
  return points, label, ids
end

local function cached(kind, id, fn)
  local key = kind .. id
  local entry = pointCache[key]
  if entry == nil then
    local points, label, ids = fn(id)
    entry = (points and #points > 0) and { points = points, label = label, ids = ids } or false
    pointCache[key] = entry
  end
  return entry or nil
end

---------------------------------------------------------------------------
-- Mob levels: send you to the part of a zone where the mobs fit your level.
-- QuestieDB knows every NPC's level and where it spawns. Once per session
-- (a few seconds, in small batches after login) we sort every hostile spawn
-- into a coarse grid per map: 50 x 50 cells, each cell = 2% of the map.
-- When a quest's mobs live in several places, Luna then prefers a spot that
-- is close AND not surrounded by mobs far above your level.
---------------------------------------------------------------------------
local CELL = 2                -- cell size in map percent
local DANGER_YARDS = 40       -- each "danger point" counts as this many extra yards of walking
local OWN_LEVEL_YARDS = 120   -- per level the quest's own mob is above you (+1), extra yards
local DENSITY_RADIUS = 200    -- yards around a spawn used to measure camp density & objective overlap
local DENSITY_YARDS = 220     -- yard penalty per ln(maxDensity / density) for sparser camps
local OBJ_COVERAGE_YARDS = 500 -- yard penalty per missing open objective vs best overlapping camp
local mobGrid = {}            -- [mapID] = { [cell] = { [npcId] = count } }
local spawnTotal = 0
B.mobMapState = "not built"

local function hostile(npcId)
  local ok, f = pcall(NpcDB.friendlyToFaction, npcId)
  if not ok then return false end
  if not f then return true end -- no friendly faction = monster
  return not f:find(Luna.state.char.factionCode or "?", 1, true)
end

local function addToGrid(npcId)
  if not hostile(npcId) then return end
  if not levelOf(npcId) then return end
  local ok, spawns = pcall(NpcDB.spawns, npcId)
  if not ok or type(spawns) ~= "table" then return end
  for areaId, coords in pairs(spawns) do
    local mapID = areaToMap[areaId]
    if mapID and type(coords) == "table" then
      local grid = mobGrid[mapID]
      if not grid then grid = {}; mobGrid[mapID] = grid end
      for n, c in ipairs(coords) do
        if n > 60 then break end -- plenty to know an area is busy
        local x, y = c[1], c[2]
        if x and y and x >= 0 and y >= 0 then
          local key = math.floor(x / CELL) * 100 + math.floor(y / CELL)
          local cell = grid[key]
          if not cell then cell = {}; grid[key] = cell end
          cell[npcId] = (cell[npcId] or 0) + 1
          spawnTotal = spawnTotal + 1
        end
      end
    end
  end
end

-- Builds the grid in batches of 150 NPCs (no freeze). Runs once per session.
function B.BuildMobMap()
  if not B.ready or B.mobMapState ~= "not built" then return end
  local okIds, ids = pcall(NpcDB.GetAllIds)
  if not okIds or type(ids) ~= "table" then B.mobMapState = "unavailable"; return end
  B.mobMapState = "building..."
  local i = 1
  local function batch()
    local stop = math.min(i + 149, #ids)
    for k = i, stop do addToGrid(ids[k]) end
    i = stop + 1
    if i <= #ids then
      C_Timer.After(0.02, function()
        if not Luna.SafeCall("mob levels", batch) then B.mobMapState = "failed (see /luna errors)" end
      end)
    else
      B.mobMapState = ("ready (%d mob spawns)"):format(spawnTotal)
      Luna.RequestRefresh("mob levels")
    end
  end
  if not Luna.SafeCall("mob levels", batch) then B.mobMapState = "failed (see /luna errors)" end
end

-- How dangerous the area around a point is for you (0 = fine), plus the
-- lowest/highest mob level there. Looks at the point's cell and its 8 neighbours
-- (roughly 50-100 yards around it in a normal zone).
local function dangerAt(mapID, x, y, plan)
  local grid = mobGrid[mapID]
  if not grid then return 0 end
  local cx, cy = math.floor(x * 100 / CELL), math.floor(y * 100 / CELL)
  local danger, lo, hi, guessed = 0, nil, nil, false
  for dx = -1, 1 do
    for dy = -1, 1 do
      local cell = grid[(cx + dx) * 100 + (cy + dy)]
      if cell then
        for npc, n in pairs(cell) do
          local lvl, seen = levelOf(npc)
          if lvl then
            local d = lvl - plan
            if d >= 5 then danger = danger + 4 * n      -- skull-ish: avoid
            elseif d >= 3 then danger = danger + 2 * n  -- red
            elseif d >= 2 then danger = danger + 0.5 * n end -- orange: a little
            if not lo or lvl < lo then lo = lvl end
            if not hi or lvl > hi then hi = lvl end
            if not seen then guessed = true end
          end
        end
      end
    end
  end
  return math.min(danger, 30), lo, hi, guessed
end

-- Yards across a map (width, height), from the game's own map data. Cached.
local mapSize = {}
local function yardsAcross(mapID)
  local s = mapSize[mapID]
  if s == nil then
    s = false
    local toWorld = Luna.Locate.ToWorld
    local c0, x0, y0 = toWorld(mapID, 0, 0)
    local c1, x1, y1 = toWorld(mapID, 1, 0)
    local c2, x2, y2 = toWorld(mapID, 0, 1)
    if c0 and c1 and c2 then
      s = { w = math.sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2), h = math.sqrt((x2 - x0) ^ 2 + (y2 - y0) ^ 2) }
    end
    mapSize[mapID] = s
  end
  return s or nil
end

-- Computes local spawn density and open-objective overlap per point (cached on `points`).
local function ensureClusterStats(points)
  if not points or points._clustered then return end
  points._clustered = true
  local byMap = {}
  for _, p in ipairs(points) do
    if p.mapID and p.x and p.y then
      local list = byMap[p.mapID]
      if not list then list = {}; byMap[p.mapID] = list end
      list[#list + 1] = p
    end
  end
  local r2 = DENSITY_RADIUS * DENSITY_RADIUS
  local clusters = {}
  for mapID, list in pairs(byMap) do
    local size = yardsAcross(mapID)
    local w = (size and size.w > 0) and size.w or 3000
    local h = (size and size.h > 0) and size.h or 2000
    local cellW, cellH = DENSITY_RADIUS / w, DENSITY_RADIUS / h
    local grid = {}
    for _, p in ipairs(list) do
      local gx, gy = math.floor(p.x / cellW), math.floor(p.y / cellH)
      local ck = gx * 10000 + gy
      local cell = grid[ck]
      if not cell then cell = {}; grid[ck] = cell end
      cell[#cell + 1] = p
    end
    local cellBest = {}
    for _, p in ipairs(list) do
      local gx, gy = math.floor(p.x / cellW), math.floor(p.y / cellH)
      local seenPos, seenObj = {}, {}
      local dens, objs = 0, 0
      for dx = -1, 1 do
        for dy = -1, 1 do
          local cell = grid[(gx + dx) * 10000 + (gy + dy)]
          if cell then
            for _, q in ipairs(cell) do
              local ddx = (q.x - p.x) * w
              local ddy = (q.y - p.y) * h
              if ddx * ddx + ddy * ddy <= r2 then
                local posKey = math.floor(q.x * 1000 + 0.5) * 10000 + math.floor(q.y * 1000 + 0.5)
                if not seenPos[posKey] then
                  seenPos[posKey] = true
                  dens = dens + 1
                end
                local ok = q.obj or 1
                if not seenObj[ok] then
                  seenObj[ok] = true
                  objs = objs + 1
                end
              end
            end
          end
        end
      end
      p.density = math.max(1, dens)
      p.objCount = math.max(1, objs)
      local ck = gx * 10000 + gy
      local cur = cellBest[ck]
      if not cur or p.objCount > cur.objCount or (p.objCount == cur.objCount and p.density > cur.density) then
        cellBest[ck] = p
      end
    end
    for _, p in pairs(cellBest) do
      clusters[#clusters + 1] = p
    end
  end
  points._clusters = clusters
end

-- Picks the best spot for a quest objective:
-- cost = walking distance + nearby danger + own-level excess + sparse-camp & missing-objective penalties.
-- Keeps the previous pick unless a new one is clearly better, so the arrow doesn't flip-flop.
local lastPick = {}
function B.Safest(points, key)
  if not points or #points == 0 then return nil end
  ensureClusterStats(points)
  local loc = Luna.state.char.loc or {}
  local size = loc.mapID and loc.x and yardsAcross(loc.mapID)
  local plan = Luna.PlanLevel()
  local prev = lastPick[key]

  if size then
    local maxObj, maxLogDens, hasSameMap = 1, 0, false
    for _, p in ipairs(points) do
      if p.mapID == loc.mapID then
        hasSameMap = true
        if (p.objCount or 1) > maxObj then maxObj = p.objCount end
        local ld = math.log(math.max(1, p.density or 1))
        if ld > maxLogDens then maxLogDens = ld end
      end
    end
    if hasSameMap then
      local best, bestCost, prevCost
      for _, p in ipairs(points) do
        if p.mapID == loc.mapID then
          local dist = math.sqrt(((p.x - loc.x) * size.w) ^ 2 + ((p.y - loc.y) * size.h) ^ 2)
          local ownLvl = p.npc and levelOf(p.npc)
          local own = ownLvl and math.max(0, ownLvl - plan - 1) or 0
          local missingObj = (maxObj - (p.objCount or 1)) * OBJ_COVERAGE_YARDS
          local sparse = (maxLogDens - math.log(math.max(1, p.density or 1))) * DENSITY_YARDS
          local cost = dist + dangerAt(p.mapID, p.x, p.y, plan) * DANGER_YARDS + own * OWN_LEVEL_YARDS + missingObj + sparse
          if not bestCost or cost < bestCost then best, bestCost = p, cost end
          if p == prev then prevCost = cost end
        end
      end
      if prevCost and prevCost <= bestCost * 1.25 + 60 then best = prev end
      lastPick[key] = best
      return best
    end
  end

  local cand = (points._clusters and #points._clusters > 0) and points._clusters or points
  local nCand = math.min(#cand, 40)
  local maxObj, maxLogDens = 1, 0
  for i = 1, nCand do
    local p = cand[i]
    if (p.objCount or 1) > maxObj then maxObj = p.objCount end
    local ld = math.log(math.max(1, p.density or 1))
    if ld > maxLogDens then maxLogDens = ld end
  end
  local pw = Luna.Locate.PlayerWorld()
  local best, bestCost, prevCost
  for i = 1, nCand do
    local p = cand[i]
    local d = (pw and Luna.Locate.DistanceFrom(pw, p)) or 0
    local ownLvl = p.npc and levelOf(p.npc)
    local own = ownLvl and math.max(0, ownLvl - plan - 1) or 0
    local missingObj = (maxObj - (p.objCount or 1)) * OBJ_COVERAGE_YARDS
    local sparse = (maxLogDens - math.log(math.max(1, p.density or 1))) * DENSITY_YARDS
    local cost = d + dangerAt(p.mapID, p.x, p.y, plan) * DANGER_YARDS + own * OWN_LEVEL_YARDS + missingObj + sparse
    if not bestCost or cost < bestCost then best, bestCost = p, cost end
    if p == prev then prevCost = cost end
  end
  if best and prevCost and prevCost <= bestCost * 1.25 + 60 then best = prev end
  best = best or B.Nearest(points)
  lastPick[key] = best
  return best
end

-- Lowest / highest mob level around a target (nil if unknown), and
-- guessed = true if some of them come from QuestieDB, not seen in game yet.
function B.MobLevelsAt(t)
  if not t then return nil end
  local _, lo, hi, guessed = dangerAt(t.mapID, t.x, t.y, 0)
  if not lo then return nil end
  return lo, hi, guessed
end

-- Learn a mob's real level from the game (nameplate / target / mouseover).
-- unit = "target", "mouseover", "nameplate3"...  Cheap: a few API calls.
-- Returns true if Luna's picture changed by 2+ levels (worth re-planning).
local GUID_NPC = "^Creature%-%d+%-%d+%-%d+%-%d+%-(%d+)%-"
function B.LearnUnit(unit)
  if not unit or not UnitExists(unit) or UnitIsPlayer(unit) then return false end
  if UnitPlayerControlled and UnitPlayerControlled(unit) then return false end
  if UnitCanAttack and not UnitCanAttack("player", unit) then return false end
  local ok, guid = pcall(UnitGUID, unit)
  guid = ok and API.Clean(guid)
  if type(guid) ~= "string" then return false end
  local npcId = tonumber(guid:match(GUID_NPC))
  if not npcId then return false end
  local okL, lvl = pcall(UnitLevel, unit)
  lvl = okL and API.Clean(lvl)
  if type(lvl) ~= "number" or lvl == 0 then return false end
  if lvl < 0 then lvl = (Luna.state.char.level or 1) + 10 end -- "??" skull level
  local okC, class = pcall(UnitClassification, unit)
  class = okC and API.Clean(class)
  if class == "elite" or class == "rareelite" or class == "worldboss" then lvl = lvl + 3 end
  Luna.db.mobLevels = Luna.db.mobLevels or {}
  local old = Luna.db.mobLevels[npcId]
  if old and old >= lvl then return false end -- keep the highest seen
  local before = levelOf(npcId)
  Luna.db.mobLevels[npcId] = lvl
  return not before or math.abs(lvl - before) >= 2
end

-- The whole spawn camp around a chosen spot: every spawn of the same quest
-- mobs/objects within AREA_YARDS of it (max 40). The on-screen arrow uses this
-- so "kill here" means the AREA, not one exact point.
local AREA_YARDS = 200
local function areaAround(points, p)
  local size = yardsAcross(p.mapID)
  if not size then return nil end
  local area = {}
  for _, q in ipairs(points) do
    if q.mapID == p.mapID then
      local d = math.sqrt(((q.x - p.x) * size.w) ^ 2 + ((q.y - p.y) * size.h) ^ 2)
      if d <= AREA_YARDS then
        area[#area + 1] = q
        if #area >= 40 then break end
      end
    end
  end
  return area
end

local function target(entry, what, key)
  if not entry then return nil end
  local p = key and B.Safest(entry.points, key) or B.Nearest(entry.points)
  if not p then return nil end
  local mobLevel, mobSeen
  if p.npc then mobLevel, mobSeen = levelOf(p.npc) end
  local src = "QuestieDB " .. what .. (entry.label and (": " .. entry.label) or "")
  if p.dungeon then src = src .. (" (%s entrance)"):format(p.dungeon) end
  return { mapID = p.mapID, x = p.x, y = p.y,
           mobLevel = mobLevel, mobSeen = mobSeen,           -- the quest mob at this spot (Steps.lua)
           area = key and areaAround(entry.points, p) or nil, -- objectives only
           source = src }
end

-- Called by Locate.lua. Turn-in location for finished quests, objective
-- location otherwise. nil if QuestieDB doesn't know the quest.
function B.LocateQuest(q)
  if not B.ready or not q.questID then return nil end
  local okE, exists = pcall(QuestDB.Exists, q.questID)
  if not okE or not exists then return nil end
  if q.isComplete then
    return target(cached("end", q.questID, finisherPoints), "turn-in")
  end
  -- Only the parts you haven't finished yet. The cache key includes which lines
  -- are done, so finishing one part gives a fresh set of spots.
  local state = objectiveState(q.questID)
  local doneKey = state and (table.concat(state.done, "|") .. "#" .. #state.open) or ""
  local reqKey = ""
  if QuestDB.requiredSourceItems then
    local okR, reqs = pcall(QuestDB.requiredSourceItems, q.questID)
    if okR and type(reqs) == "table" and #reqs > 0 then
      local parts = {}
      for _, rid in ipairs(reqs) do
        if type(rid) == "number" then parts[#parts + 1] = API.GetItemCount(rid) > 0 and "1" or "0" end
      end
      if #parts > 0 then reqKey = "r" .. table.concat(parts) end
    end
  end
  local here = (Luna.state.char and Luna.state.char.loc and Luna.state.char.loc.mapID) or 0
  local entry = cached("obj" .. here .. ":" .. reqKey .. ":" .. doneKey .. "#", q.questID, function(id) return objectivePoints(id, state) end)
  if not entry and (not state or #state.done == 0 or #state.open == 0) then
    entry = cached("obj" .. here .. ":" .. reqKey .. ":", q.questID, objectivePoints)
  end
  return target(entry, "objective", "obj" .. q.questID)
end

-- Where a quest WILL be turned in (even before it's finished) - used to plan
-- "do the objectives, then hand everything in on one trip".
function B.LocateFinisher(questID)
  if not B.ready or not questID then return nil end
  local okE, exists = pcall(QuestDB.Exists, questID)
  if not okE or not exists then return nil end
  return target(cached("end", questID, finisherPoints), "turn-in")
end

function B.LocateStarter(questID)
  if not B.ready then return nil end
  return target(cached("start", questID, starterPoints), "quest giver")
end

function B.QuestTitle(questID)
  if not B.ready or not questID then return nil end
  return firstName(QuestDB, questID)
end

local BONUS_DROP_YARDS = 260
local function isQuestCompletedNow(qid)
  if not qid then return false end
  if C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted then
    local ok, v = pcall(C_QuestLog.IsQuestFlaggedCompleted, qid)
    if ok and API.Clean(v) then return true end
  elseif IsQuestFlaggedCompleted then
    local ok, v = pcall(IsQuestFlaggedCompleted, qid)
    if ok and API.Clean(v) then return true end
  end
  return false
end

-- Returns up to 2 hint lines when nearby mobs/objects at step.target drop an
-- unaccepted quest-starter item.
function B.BonusDropHints(step)
  if not B.ready or not step or step.kind ~= "objective" then return {} end
  local t = step.target
  if not (t and t.mapID and t.x and t.y) or #(B.itemDropQuests or {}) == 0 then return {} end
  local size = yardsAcross(t.mapID)
  if not size then return {} end

  local inLog = {}
  for _, q in ipairs((Luna.state.quests and Luna.state.quests.list) or {}) do
    if q.questID then inLog[q.questID] = true end
  end

  local out, maxSq = {}, BONUS_DROP_YARDS * BONUS_DROP_YARDS
  for _, d in ipairs(B.itemDropQuests) do
    if not inLog[d.questID]
       and not isQuestCompletedNow(d.questID)
       and not B.IsBlocked(d.questID)
       and not (Luna.Steps and Luna.Steps.IsSessionSkipped and Luna.Steps.IsSessionSkipped(d.questID))
       and (not d.itemID or API.GetItemCount(d.itemID) == 0) then
      local near = false
      for _, p in ipairs(d.points or {}) do
        if p.mapID == t.mapID then
          local dx, dy = (p.x - t.x) * size.w, (p.y - t.y) * size.h
          if dx * dx + dy * dy <= maxSq then near = true; break end
        end
      end
      if near then
        out[#out + 1] = ("|cffffd100Bonus drop:|r %s starts %s (%s)"):format(
          d.itemName or "Quest item", d.title or "?", d.dropperName or "nearby mobs")
        if #out >= 2 then break end
      end
    end
  end
  return out
end

-- Concise quest objective hints (drop source, boss/elite tag, finisher, starter, summary).
local questDetailsCache = {}

local function npcRankTag(npcId)
  if not (npcId and NpcDB.rank) then return nil end
  local okR, rank = pcall(NpcDB.rank, npcId)
  if not okR or type(rank) ~= "number" then return nil end
  if rank == 3 then return "Boss" end
  if rank == 1 or rank == 2 then return "Elite" end
  return nil
end

function B.QuestDetails(questID)
  if not B.ready or not questID then return nil end
  local c = questDetailsCache[questID]
  if c ~= nil then return c or nil end
  local okE, exists = pcall(QuestDB.Exists, questID)
  if not okE or not exists then questDetailsCache[questID] = false; return nil end

  local d = { itemSources = {}, objHints = {} }

  local okTxt, ot = pcall(QuestDB.objectivesText, questID)
  if okTxt and type(ot) == "table" then
    for _, line in ipairs(ot) do
      if type(line) == "string" then
        local clean = line:gsub("%s+", " "):match("^%s*(.-)%s*$")
        if clean and clean ~= "" then d.summary = clean; break end
      end
    end
  end

  local function actorName(tbl, onlyFriendly)
    if type(tbl) ~= "table" then return nil end
    for _, npc in ipairs(tbl[1] or {}) do
      if not onlyFriendly or friendlyNpc(npc) then
        local n = firstName(NpcDB, npc)
        if n and n ~= "" then return n, false end
      end
    end
    for _, obj in ipairs(tbl[2] or {}) do
      local n = firstName(ObjectDB, obj)
      if n and n ~= "" then return n, true end
    end
    return nil
  end

  local okF, fb = pcall(QuestDB.finishedBy, questID)
  if okF then
    local fn = actorName(fb, true)
    if not fn then fn = actorName(fb, false) end
    d.finisher = fn
  end
  local okS, sb = pcall(QuestDB.startedBy, questID)
  if okS then d.starter, d.starterIsObject = actorName(sb, true) end

  local function putHint(map, hint, ...)
    if not hint or hint == "" then return end
    for i = 1, select("#", ...) do
      local k = select(i, ...)
      if type(k) == "string" and k ~= "" then
        local lk = k:lower()
        if not map[lk] then map[lk] = hint end
      end
    end
  end

  local function resolveItemHint(itemID)
    local hint
    local okOD, objs = pcall(ItemDB.objectDrops, itemID)
    if okOD and type(objs) == "table" then
      for i, oid in ipairs(objs) do
        if i > 12 then break end
        local n = firstName(ObjectDB, oid)
        if n and n ~= "" then hint = "Loot " .. n; break end
      end
    end

    if not hint then
      local okND, npcs = pcall(ItemDB.npcDrops, itemID)
      if okND and type(npcs) == "table" then
        local firstNpc
        for i, nid in ipairs(npcs) do
          if i > 20 then break end
          local n = firstName(NpcDB, nid)
          if n and n ~= "" then
            if npcRankTag(nid) == "Boss" then
              hint = "Kill " .. n
              break
            elseif not firstNpc then
              firstNpc = n
            end
          end
        end
        if not hint and firstNpc then hint = firstNpc end
      end
    end

    if not hint and ItemDB.vendors then
      local okV, v = pcall(ItemDB.vendors, itemID)
      if okV and type(v) == "table" and #v > 0 then hint = "Vendor" end
    end

    if not hint then
      local t = tradeInfo(itemID)
      if t and t.ok then hint = t.vendor and "Vendor" or "Auction House" end
    end
    return hint
  end

  if QuestDB.sourceItemId then
    local okSrc, srcId = pcall(QuestDB.sourceItemId, questID)
    if okSrc and type(srcId) == "number" and srcId > 0 then
      d.sourceItemId = srcId
      d.sourceItemName = firstName(ItemDB, srcId)
    end
  end

  if QuestDB.requiredSourceItems then
    local okReq, reqs = pcall(QuestDB.requiredSourceItems, questID)
    if okReq and type(reqs) == "table" and #reqs > 0 then
      d.requiredSourceItems = {}
      for _, reqId in ipairs(reqs) do
        if type(reqId) == "number" and reqId > 0 and reqId ~= d.sourceItemId then
          d.requiredSourceItems[#d.requiredSourceItems + 1] = {
            itemID = reqId,
            name = firstName(ItemDB, reqId),
            hint = resolveItemHint(reqId),
          }
        end
      end
    end
  end

  if QuestDB.extraObjectives then
    local okEo, extras = pcall(QuestDB.extraObjectives, questID)
    if okEo and type(extras) == "table" and #extras > 0 then
      d.extraHints = {}
      for _, eo in ipairs(extras) do
        if type(eo) == "table" and type(eo[3]) == "string" then
          local clean = eo[3]:gsub("%s+", " "):match("^%s*(.-)%s*$")
          if clean and clean ~= "" then d.extraHints[#d.extraHints + 1] = clean end
        end
      end
    end
  end

  local okO, ob = pcall(QuestDB.objectives, questID)
  if okO and type(ob) == "table" then
    for _, o in ipairs(ob[1] or {}) do
      local name = firstName(NpcDB, o[1])
      putHint(d.objHints, npcRankTag(o[1]), name, o[2])
    end

    for _, o in ipairs(ob[3] or {}) do
      local itemID = o[1]
      local name = firstName(ItemDB, itemID)
      putHint(d.itemSources, resolveItemHint(itemID), name, o[2])
    end

    for _, o in ipairs(ob[5] or {}) do
      local firstNpc = type(o[1]) == "table" and o[1][1] or nil
      local mainName = type(o[2]) == "number" and firstName(NpcDB, o[2]) or nil
      putHint(d.objHints, firstNpc and npcRankTag(firstNpc) or nil, o[3], mainName)
    end
  end

  questDetailsCache[questID] = d
  return d
end

---------------------------------------------------------------------------
-- Pickup scan: which quests could you start right now?
-- Runs in small batches across several frames so the game never freezes.
---------------------------------------------------------------------------
-- Completed quests. We try the "give me all of them" functions first (fast),
-- then the one-at-a-time check. Which one worked shows in /luna debug.
local completedSet
B.completedSource = "none"
local function loadCompleted()
  completedSet = nil
  if C_QuestLog and C_QuestLog.GetAllCompletedQuestIDs then
    local ok, list = pcall(C_QuestLog.GetAllCompletedQuestIDs)
    if ok and type(list) == "table" then
      completedSet = {}
      for _, id in ipairs(list) do completedSet[id] = true end
      B.completedSource, B.completedCount = "GetAllCompletedQuestIDs", #list
      return
    end
  end
  if GetQuestsCompleted then
    local ok, tbl = pcall(GetQuestsCompleted)
    if ok and type(tbl) == "table" then
      completedSet, B.completedCount = tbl, 0
      for _ in pairs(tbl) do B.completedCount = B.completedCount + 1 end
      B.completedSource = "GetQuestsCompleted"
      return
    end
  end
  B.completedSource = (C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted) and "IsQuestFlaggedCompleted" or "none"
end

local function isCompleted(id)
  if completedSet then return completedSet[id] == true end
  if C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted then
    local ok, done = pcall(C_QuestLog.IsQuestFlaggedCompleted, id)
    return ok and done and true or false
  end
  return false
end

function B.IsQuestCompleted(questID)
  if not questID then return false end
  return isCompleted(questID)
end

function B.IsFollowUp(prevQuestID, questID)
  if not B.ready or not prevQuestID or not questID then return false end
  local okN, nq = pcall(QuestDB.nextQuestInChain, prevQuestID)
  if okN and nq == questID then return true end
  local okP, ps = pcall(QuestDB.preQuestSingle, questID)
  if okP and type(ps) == "table" then
    for _, pid in ipairs(ps) do
      if pid == prevQuestID then return true end
    end
  end
  local okG, pg = pcall(QuestDB.preQuestGroup, questID)
  if okG and type(pg) == "table" then
    for _, pid in ipairs(pg) do
      if pid == prevQuestID then return true end
    end
  end
  return false
end

-- Returns nextQuestID, title for a quest you just finished (if eligible for you).
function B.NextInChain(questID)
  if not B.ready or not questID then return nil end
  local c = Luna.state.char or {}
  local lvl = c.level or 1
  local _, _, raceID = UnitRace("player")
  local myRace = raceID and LibQuestieDB.Enum.raceMaskById and LibQuestieDB.Enum.raceMaskById[raceID]
  local myClass = c.classFile and LibQuestieDB.Enum.classKeys and LibQuestieDB.Enum.classKeys[c.classFile]

  local function eligible(nid)
    if not nid or nid <= 0 then return false end
    local okE, exists = pcall(QuestDB.Exists, nid)
    if not okE or not exists or isCompleted(nid) then return false end
    local okReq, req = pcall(QuestDB.requiredLevel, nid)
    if okReq and type(req) == "number" and req > lvl then return false end
    local okC, rc = pcall(QuestDB.requiredClasses, nid)
    if myClass and okC and type(rc) == "number" and rc ~= 0 and bit.band(rc, myClass) == 0 then return false end
    local okR, rr = pcall(QuestDB.requiredRaces, nid)
    if myRace and okR and type(rr) == "number" and rr ~= 0 and bit.band(rr, myRace) == 0 then return false end
    return true
  end

  local okN, nq = pcall(QuestDB.nextQuestInChain, questID)
  if okN and eligible(nq) then
    return nq, firstName(QuestDB, nq) or ("Quest " .. nq)
  end
  for _, list in ipairs({ B.available or {}, B.dungeonAvailable or {} }) do
    for _, a in ipairs(list) do
      local okP, ps = pcall(QuestDB.preQuestSingle, a.questID)
      if okP and type(ps) == "table" then
        for _, pid in ipairs(ps) do
          if pid == questID and eligible(a.questID) then
            return a.questID, a.title or ("Quest " .. a.questID)
          end
        end
      end
    end
  end
  return nil
end

---------------------------------------------------------------------------
-- Pickups that turned out NOT to be offered
--   * notOffered: you talked to the quest giver and the quest wasn't in the
--     list (this session; cleared when you turn in a quest or level up,
--     because that can unlock it)
--   * ignored:    you said /luna skip  (saved per character)
---------------------------------------------------------------------------
B.notOffered = {}

local function charKey()
  return (UnitName("player") or "?") .. "-" .. (GetRealmName and GetRealmName() or "?")
end

function B.IgnoreList()
  Luna.db.ignored = Luna.db.ignored or {}
  local key = charKey()
  Luna.db.ignored[key] = Luna.db.ignored[key] or {}
  return Luna.db.ignored[key]
end

function B.IsBlocked(questID)
  return questID and (B.notOffered[questID] or B.IgnoreList()[questID]) and true or false
end

local function qField(field, id)
  if not (QuestDB and QuestDB[field]) then return nil end
  local ok, v = pcall(QuestDB[field], id)
  if ok then return v end
  return nil
end

local function listHasId(list, target)
  if type(list) ~= "table" then return false end
  for _, v in ipairs(list) do if v == target then return true end end
  return false
end

local function unlockedBy(qid, turnedInID)
  if listHasId(qField("preQuestSingle", qid), turnedInID) then return true end
  if listHasId(qField("preQuestGroup", qid), turnedInID) then return true end
  if qField("availableStartingWith", qid) == turnedInID then return true end
  if qField("nextQuestInChain", turnedInID) == qid then return true end
  return false
end

function B.ResetNotOffered(turnedInQuestID)
  if not turnedInQuestID then
    wipe(B.notOffered)
    return
  end
  for qid in pairs(B.notOffered) do
    if unlockedBy(qid, turnedInQuestID) then
      B.notOffered[qid] = nil
    end
  end
end

-- "Missing quest givers": NPCs that QuestieDB puts somewhere, but who weren't
-- there when you went (on WoW: Forever some only appear later, or elsewhere).
-- You tell Luna by clicking Skip while standing at the pick-up spot. Saved
-- per character as  npcId -> level to look again  (2 levels later, in case
-- an earlier quest unlocks them). /luna skip clear forgets them all.
B.RECHECK_LEVELS = 2
function B.MissingGivers()
  Luna.db.missingGivers = Luna.db.missingGivers or {}
  local key = charKey()
  Luna.db.missingGivers[key] = Luna.db.missingGivers[key] or {}
  return Luna.db.missingGivers[key]
end

function B.MarkGiversMissing(npcs, questID, questTitle)
  local list, n = B.MissingGivers(), 0
  local again = (Luna.state.char.level or 1) + B.RECHECK_LEVELS
  Luna.db.missingNpcs = Luna.db.missingNpcs or {}
  local qt = questTitle or (questID and qField("name", questID)) or nil
  for npc in pairs(npcs or {}) do
    list[npc] = again
    n = n + 1
    local rec = Luna.db.missingNpcs[npc]
    if not rec then
      local pts = {}
      addNpc(pts, npc)
      local pt = B.Nearest(pts) or pts[1]
      Luna.db.missingNpcs[npc] = {
        npcID = npc,
        name = firstName(NpcDB, npc),
        questID = questID,
        questTitle = qt,
        mapID = pt and pt.mapID or nil,
        x = pt and math.floor(pt.x * 1000 + 0.5) / 10 or nil,
        y = pt and math.floor(pt.y * 1000 + 0.5) / 10 or nil,
        zone = pt and Luna.Locate and Luna.Locate.MapName and Luna.Locate.MapName(pt.mapID) or nil,
        count = 1,
      }
    else
      rec.count = (rec.count or 1) + 1
      if questID and not rec.questID then rec.questID = questID end
      if qt and not rec.questTitle then rec.questTitle = qt end
    end
  end
  return n
end

function B.UnmarkGivers(npcs)
  local list = B.MissingGivers()
  for npc in pairs(npcs or {}) do list[npc] = nil end
end

-- true if ALL of a quest's givers are NPCs marked missing (and it's not yet
-- time to look again). Quests also given by an object are never hidden.
local function giversMissing(ids)
  if not ids or next(ids.objs or {}) or not next(ids.npcs or {}) then return false end
  local list, level = B.MissingGivers(), Luna.state.char.level or 1
  for npc in pairs(ids.npcs) do
    if not list[npc] or level >= list[npc] then return false end
  end
  return true
end

-- "Creature-0-1-2-3-NPCID-SPAWN" -> NPCID (and whether it's an object)
local function idFromGUID(guid)
  if not guid or API.IsSecret(guid) then return nil end
  local kind, _, _, _, _, id = strsplit("-", guid)
  if kind == "Creature" or kind == "Vehicle" then return tonumber(id), false end
  if kind == "GameObject" then return tonumber(id), true end
  return nil
end

-- Which quests is this NPC offering right now? nil if we can't tell.
local function offeredQuests(event)
  local set
  if event == "GOSSIP_SHOW" and C_GossipInfo and C_GossipInfo.GetAvailableQuests then
    local ok, list = pcall(C_GossipInfo.GetAvailableQuests)
    if ok and type(list) == "table" then
      set = {}
      for _, info in ipairs(list) do if info.questID then set[info.questID] = true end end
    end
  elseif event == "QUEST_GREETING" and GetNumAvailableQuests and GetAvailableQuestInfo then
    local ok, n = pcall(GetNumAvailableQuests)
    n = ok and API.Clean(n) or nil
    if n and n > 0 then
      local found = {}
      for i = 1, n do
        local ok2, _, _, _, _, qid = pcall(GetAvailableQuestInfo, i)
        qid = ok2 and API.Clean(qid) or nil
        if qid then found[qid] = true end
      end
      if next(found) ~= nil then set = found end
    elseif n == 0 then
      set = {}
    end
  end
  return set
end

-- Called when you talk to an NPC (GOSSIP_SHOW / QUEST_GREETING).
function B.OnQuestNpc(event)
  if not B.ready then return end
  local offered = offeredQuests(event)
  if not offered then return end
  local id, isObj = idFromGUID(UnitGUID and UnitGUID("npc"))
  if not id then return end
  local inLog = {}
  for _, q in ipairs((Luna.state.quests and Luna.state.quests.list) or {}) do
    if q.questID then inLog[q.questID] = true end
  end
  local removed, haveAvail = {}, {}
  for _, a in ipairs(B.available) do
    if a.questID then haveAvail[a.questID] = true end
    local givers = a.ids and (isObj and a.ids.objs or a.ids.npcs)
    if givers and givers[id] and not inLog[a.questID] and not offered[a.questID] and not B.notOffered[a.questID] then
      B.notOffered[a.questID] = true
      removed[#removed + 1] = a.title
    end
  end
  for _, a in ipairs(B.dungeonAvailable) do
    if a.questID then haveAvail[a.questID] = true end
  end
  local added = false
  if B.EvalPickup and B.BuildScanContext then
    local ctx
    for qid in pairs(offered) do
      if not inLog[qid] and not haveAvail[qid] then
        B.notOffered[qid] = nil
        local okE, exists = pcall(QuestDB.Exists, qid)
        if okE and exists then
          ctx = ctx or B.BuildScanContext()
          local info, isDungeon = B.EvalPickup(qid, ctx)
          if info then
            if isDungeon then B.dungeonAvailable[#B.dungeonAvailable + 1] = info
            else B.available[#B.available + 1] = info end
            haveAvail[qid] = true
            added = true
          end
        end
      end
    end
  end
  if #removed > 0 then
    Luna.Print("Not offered here right now, taken off your route: " .. table.concat(removed, ", "))
    Luna.RequestRefresh("not offered")
  elseif added then
    Luna.RequestRefresh("npc offer")
  end
end

-- Called on TRAINER_SHOW: trainers with 0 available quests skip GOSSIP_SHOW,
-- so mark any pickup QuestieDB thinks this trainer offers (unless already in log).
function B.OnTrainerNpc()
  if not B.ready then return end
  local id, isObj = idFromGUID(UnitGUID and UnitGUID("npc"))
  if not id or isObj then return end
  local inLog = {}
  for _, q in ipairs((Luna.state.quests and Luna.state.quests.list) or {}) do
    if q.questID then inLog[q.questID] = true end
  end
  local removed = {}
  for _, a in ipairs(B.available) do
    local npcs = a.ids and a.ids.npcs
    if npcs and npcs[id] and not inLog[a.questID] and not B.notOffered[a.questID] then
      B.notOffered[a.questID] = true
      removed[#removed + 1] = a.title
    end
  end
  if #removed > 0 then
    Luna.Print("Not offered by this trainer right now, taken off your route: " .. table.concat(removed, ", "))
    Luna.RequestRefresh("not offered")
  end
end

local function anyCompleted(list)
  for _, id in ipairs(list or {}) do if isCompleted(id) then return true end end
  return false
end

local function allCompleted(list)
  for _, id in ipairs(list or {}) do if not isCompleted(id) then return false end end
  return true
end

-- Safe field read: returns nil instead of erroring.
local function Q(field, id)
  local ok, v = pcall(QuestDB[field], id)
  if ok then return v end
  return nil
end

---------------------------------------------------------------------------
-- Dungeon-chain index: quests that lead to a dungeon quest (via preQuest,
-- breadcrumbs, or parentQuest). Kept even when green/grey if the dungeon
-- itself is not grey for your level.
---------------------------------------------------------------------------
B.dungeonChains = {}
B.dungeonChainsReady = false
local buildingChains = false
local forwardChainCache = {}

local function forwardDungeonChain(questID)
  if not B.ready or not questID then return nil end
  local cachedChain = forwardChainCache[questID]
  if cachedChain ~= nil then return cachedChain or nil end
  local visited = { [questID] = true }
  local queue = { { id = questID, depth = 0 } }
  local head = 1
  local found
  while head <= #queue do
    local cur = queue[head]
    head = head + 1
    local zs = Q("zoneOrSort", cur.id)
    local dName = zs and B.dungeonAreas[zs]
    if dName then
      local ql = Q("questLevel", cur.id)
      if not ql or ql <= 0 then ql = Q("requiredLevel", cur.id) or 0 end
      if not found or ql > found.maxLevel then
        found = { dungeon = dName, maxLevel = ql }
      end
    end
    if cur.depth < 12 then
      local nexts = {}
      local nq = Q("nextQuestInChain", cur.id)
      if type(nq) == "number" and nq > 0 then nexts[#nexts + 1] = nq end
      local bc = Q("breadcrumbForQuestId", cur.id)
      if type(bc) == "number" and bc > 0 then nexts[#nexts + 1] = bc end
      local ch = Q("childQuests", cur.id)
      if type(ch) == "table" then
        for _, cid in ipairs(ch) do
          if type(cid) == "number" and cid > 0 then nexts[#nexts + 1] = cid end
        end
      end
      for _, nid in ipairs(nexts) do
        if not visited[nid] then
          visited[nid] = true
          queue[#queue + 1] = { id = nid, depth = cur.depth + 1 }
        end
      end
    end
  end
  forwardChainCache[questID] = found or false
  return found
end

local function buildDungeonChains(onDone)
  if B.dungeonChainsReady then
    if onDone then onDone() end
    return
  end
  if buildingChains then return end
  local okIds, ids = pcall(QuestDB.GetAllIds)
  if not okIds or type(ids) ~= "table" then
    B.dungeonChainsReady = true
    if onDone then onDone() end
    return
  end
  buildingChains = true
  local chains, dungeonQuests, i = {}, {}, 1

  local function finish()
    for _, dq in ipairs(dungeonQuests) do
      local visited = { [dq.id] = true }
      local queue = { { id = dq.id, depth = 0 } }
      local head = 1
      while head <= #queue do
        local cur = queue[head]
        head = head + 1
        local prev = chains[cur.id]
        if not prev or dq.level > prev.maxLevel then
          chains[cur.id] = { dungeon = dq.dungeon, maxLevel = dq.level }
        end
        if cur.depth < 12 then
          local preds = {}
          local function addList(list)
            if type(list) ~= "table" then return end
            for _, pid in ipairs(list) do
              if type(pid) == "number" and pid > 0 then preds[#preds + 1] = pid end
            end
          end
          addList(Q("preQuestSingle", cur.id))
          addList(Q("preQuestGroup", cur.id))
          addList(Q("breadcrumbs", cur.id))
          local pq = Q("parentQuest", cur.id)
          if type(pq) == "number" and pq > 0 then preds[#preds + 1] = pq end
          for _, pid in ipairs(preds) do
            if not visited[pid] then
              visited[pid] = true
              queue[#queue + 1] = { id = pid, depth = cur.depth + 1 }
            end
          end
        end
      end
    end
    B.dungeonChains = chains
    B.dungeonChainsReady = true
    buildingChains = false
    if onDone then onDone() end
  end

  local function batch()
    local stop = math.min(i + 399, #ids)
    for k = i, stop do
      local id = ids[k]
      local zs = Q("zoneOrSort", id)
      local dName = zs and B.dungeonAreas[zs]
      if dName then
        local ql = Q("questLevel", id)
        if not ql or ql <= 0 then ql = Q("requiredLevel", id) or 0 end
        dungeonQuests[#dungeonQuests + 1] = { id = id, dungeon = dName, level = ql }
      end
    end
    i = stop + 1
    if i <= #ids then
      C_Timer.After(0.02, function()
        if not Luna.SafeCall("dungeon chains", batch) then buildingChains = false end
      end)
    else
      finish()
    end
  end

  if not Luna.SafeCall("dungeon chains", batch) then buildingChains = false end
end

function B.DungeonChainInfo(questID)
  if not B.ready or not questID then return nil end
  if B.dungeonChainsReady then return B.dungeonChains[questID] end
  return forwardDungeonChain(questID)
end

function B.LeadsToDungeon(questID, playerLevel)
  local info = B.DungeonChainInfo(questID)
  if not info then return nil end
  local lvl = playerLevel or (Luna.state.char and Luna.state.char.level) or 1
  local targetLvl = (info.maxLevel and info.maxLevel > 0) and info.maxLevel
    or (Luna.Data and Luna.Data.Dungeons and Luna.Data.Dungeons[info.dungeon] and Luna.Data.Dungeons[info.dungeon].max)
    or 0
  if targetLvl > 0 and Luna.QuestColor(targetLvl, lvl) == "grey" then return nil end
  return info.dungeon
end

local scanPending, rescanQueued = false, false
function B.RequestScan()
  if not B.ready then return end
  if B.scanning then rescanQueued = true; return end
  if scanPending then return end
  scanPending = true
  C_Timer.After(2, function()
    scanPending = false
    B.Scan()
  end)
end

local function pickupZoneName(zs, points)
  if zs and zs > 0 and areaToMap[zs] then
    local name = Luna.Locate.MapName(areaToMap[zs])
    if name and name ~= "?" then return name end
  end
  local bestMap, bestName
  for _, p in ipairs(points or {}) do
    local name = p.mapID and Luna.Locate.MapName(p.mapID)
    if name and name ~= "?" and (not bestMap or p.mapID < bestMap) then
      bestMap, bestName = p.mapID, name
    end
  end
  return bestName or Luna.Locate.MapName(points and points[1] and points[1].mapID)
end

B.followUpsByPre = {}

local function knowsSpell(spellID)
  if IsPlayerSpell then
    local ok, res = pcall(IsPlayerSpell, spellID)
    if ok then return API.Clean(res) and true or false end
  end
  if IsSpellKnown then
    local ok, res = pcall(IsSpellKnown, spellID)
    if ok then return API.Clean(res) and true or false end
  end
  return nil
end

local function nonEmptyList(fn, arg)
  if not fn then return false end
  local ok, t = pcall(fn, arg)
  return ok and type(t) == "table" and #t > 0
end

local function hasUnobtainablePickupItem(id, doneOrInLog)
  local getItemCount = (C_Item and C_Item.GetItemCount) or GetItemCount
  local ob = Q("objectives", id)
  local items = type(ob) == "table" and ob[3]
  if type(items) ~= "table" or #items == 0 then return false end
  local ot = Q("objectivesText", id)
  local hasText = type(ot) == "table" and type(ot[1]) == "string" and ot[1] ~= ""
  for _, o in ipairs(items) do
    local itemID = type(o) == "table" and o[1]
    if type(itemID) == "number" then
      local count = 0
      if getItemCount then
        local okC, n = pcall(getItemCount, itemID)
        if okC then count = API.Clean(n) or 0 end
      end
      if count == 0
        and not nonEmptyList(ItemDB.npcDrops, itemID)
        and not nonEmptyList(ItemDB.objectDrops, itemID)
        and not nonEmptyList(ItemDB.vendors, itemID)
      then
        local okR, rewardsFrom = pcall(ItemDB.questRewards, itemID)
        if okR and type(rewardsFrom) == "table" and #rewardsFrom > 0 then
          local anySource = false
          for _, qid in ipairs(rewardsFrom) do
            if doneOrInLog(qid) then anySource = true; break end
          end
          if not anySource or not hasText then return true end
        end
      end
    end
  end
  return false
end

local function buildScanContext()
  local c = Luna.state.char or {}
  local level = c.level or 1
  local _, _, raceID = UnitRace("player")
  local myRace = raceID and LibQuestieDB.Enum.raceMaskById and LibQuestieDB.Enum.raceMaskById[raceID]
  local myClass = c.classFile and LibQuestieDB.Enum.classKeys and LibQuestieDB.Enum.classKeys[c.classFile]
  local inLog = {}
  for _, q in ipairs((Luna.state.quests and Luna.state.quests.list) or {}) do
    if q.questID then inLog[q.questID] = true end
  end
  return {
    level = level,
    myRace = myRace,
    myClass = myClass,
    green = API.GetQuestGreenRange(),
    inLog = inLog,
    doneNames = nil,
    wantGrey = Luna.db and Luna.db.questStyle == "Every Quest",
  }
end
B.BuildScanContext = buildScanContext

local function getDoneNames(ctx)
  if ctx.doneNames then return ctx.doneNames end
  local doneNames = {}
  for _, q in ipairs((Luna.state.quests and Luna.state.quests.list) or {}) do
    if q.title then doneNames[q.title:lower()] = true end
  end
  if completedSet then
    for id in pairs(completedSet) do
      local n = Q("name", id)
      if type(n) == "string" then doneNames[n:lower()] = true end
    end
  end
  ctx.doneNames = doneNames
  return doneNames
end

local function evalPickup(id, ctx, opts)
  local inLog = ctx.inLog
  if inLog[id] then return nil end
  local extra = opts and opts.extraCompleted
  local function done(qid)
    return qid and (isCompleted(qid) or (extra and extra[qid])) or false
  end
  local function doneOrInLog(qid)
    return qid and (inLog[qid] or done(qid)) or false
  end
  local function anyDone(list)
    for _, pid in ipairs(list or {}) do if done(pid) then return true end end
    return false
  end
  local function allDone(list)
    for _, pid in ipairs(list or {}) do if not done(pid) then return false end end
    return true
  end

  local level = ctx.level
  local req = Q("requiredLevel", id) or 1
  if req > level then return nil end
  local ql = Q("questLevel", id)
  if not ql or ql <= 0 then ql = req end
  local rc = Q("requiredClasses", id)
  if ctx.myClass and rc and rc ~= 0 and bit.band(rc, ctx.myClass) == 0 then return nil end
  local isClass = rc and rc ~= 0 -- class quest pickup
  if isClass then
    local pg, ps = Q("preQuestGroup", id), Q("preQuestSingle", id)
    local starts = not (type(pg) == "table" and #pg > 0) and not (type(ps) == "table" and #ps > 0)
    local n = starts and Q("name", id)
    if type(n) == "string" and getDoneNames(ctx)[n:lower()] then return nil end
  end
  local dChain = B.LeadsToDungeon(id, level)
  local diff = ql - level
  local tooHighForPickup = diff > 4
  if diff > 5 or (diff < -ctx.green and not dChain and not isClass and not ctx.wantGrey) then return nil end
  local maxL = Q("requiredMaxLevel", id)
  if maxL and maxL > 0 and level > maxL then return nil end
  local rr = Q("requiredRaces", id)
  if ctx.myRace and rr and rr ~= 0 and bit.band(rr, ctx.myRace) == 0 then return nil end
  local skill = Q("requiredSkill", id)
  if type(skill) == "table" and skill[1] and skill[1] ~= 0 then return nil end
  local rep = Q("requiredMinRep", id)
  if type(rep) == "table" and rep[1] and rep[1] ~= 0 then return nil end
  local zs = Q("zoneOrSort", id)
  if zs and B.skipSorts[zs] then return nil end
  local flags = Q("questFlags", id)
  if flags and B.skipFlagMask ~= 0 and bit.band(flags, B.skipFlagMask) ~= 0 then return nil end
  local sf = Q("specialFlags", id)
  if sf and B.repeatableFlag ~= 0 and bit.band(sf, B.repeatableFlag) ~= 0 then return nil end
  if done(id) then return nil end
  for _, exId in ipairs(Q("exclusiveTo", id) or {}) do
    if doneOrInLog(exId) then return nil end
  end
  local nq = Q("nextQuestInChain", id)
  if type(nq) == "number" and nq > 0 and doneOrInLog(nq) then return nil end
  local bc = Q("breadcrumbForQuestId", id)
  if type(bc) == "number" and bc > 0 and doneOrInLog(bc) then return nil end
  local au = Q("availableUntilCompleted", id)
  if type(au) == "number" and au > 0 and done(au) then return nil end
  local dbq = Q("disabledByQuest", id)
  if type(dbq) == "number" and dbq > 0 and inLog[dbq] then return nil end

  local single = Q("preQuestSingle", id)
  local group = Q("preQuestGroup", id)
  local prereqsOk = allDone(group) and (not single or #single == 0 or anyDone(single))
  local entry = cached("start", id, starterPoints)
  if not entry then
    local dropResults = opts and opts.dropResults
    if dropResults and not tooHighForPickup and prereqsOk and not (zs and B.dungeonAreas[zs]) then
      local sb = Q("startedBy", id)
      local itemId = type(sb) == "table" and type(sb[3]) == "table" and sb[3][1]
      if type(itemId) == "number" and itemId > 0 then
        local okN, npcs = pcall(ItemDB.npcDrops, itemId)
        local okO, objs = pcall(ItemDB.objectDrops, itemId)
        npcs = okN and type(npcs) == "table" and npcs or {}
        objs = okO and type(objs) == "table" and objs or {}
        if #npcs <= 25 and (#npcs > 0 or #objs > 0) then
          local pts, dropperName = {}, nil
          for k = 1, math.min(#npcs, 12) do
            addNpc(pts, npcs[k], false, false)
            dropperName = dropperName or firstName(NpcDB, npcs[k])
            if #pts >= 25 then break end
          end
          for k = 1, math.min(#objs, 8) do
            if #pts >= 25 then break end
            addObject(pts, objs[k], false)
            dropperName = dropperName or firstName(ObjectDB, objs[k])
          end
          if #pts > 0 then
            dropResults[#dropResults + 1] = {
              questID = id, level = ql, title = Q("name", id) or ("Quest " .. id),
              zone = pickupZoneName(zs, pts), itemID = itemId,
              itemName = firstName(ItemDB, itemId), dropperName = dropperName, points = pts,
            }
          end
        end
      end
    end
    return nil
  end
  if giversMissing(entry.ids) then return nil end
  if hasUnobtainablePickupItem(id, doneOrInLog) then return nil end
  local zName = pickupZoneName(zs, entry.points)

  local zoneBuyResults = opts and opts.zoneBuyResults
  if zoneBuyResults and not (zs and B.dungeonAreas[zs]) and zName and zName ~= "?" then
    local ob = Q("objectives", id)
    if type(ob) == "table" and type(ob[3]) == "table" and #ob[3] > 0 then
      local zk = zName:lower()
      zoneBuyResults[zk] = zoneBuyResults[zk] or {}
      local bucket = zoneBuyResults[zk]
      bucket[#bucket + 1] = {
        questID = id, level = ql, title = Q("name", id) or ("Quest " .. id),
        zone = zName, isChain = not prereqsOk,
      }
    end
  end

  local followUps = opts and opts.followUps
  if followUps then
    for _, list in ipairs({ single, group }) do
      if type(list) == "table" then
        for _, pid in ipairs(list) do
          if type(pid) == "number" and pid > 0 then
            local b = followUps[pid]
            if not b then b = {}; followUps[pid] = b end
            b[id] = true
          end
        end
      end
    end
  end

  if tooHighForPickup or not prereqsOk then return nil end
  local asw = Q("availableStartingWith", id)
  if type(asw) == "number" and asw > 0 and not doneOrInLog(asw) then return nil end
  local pq = Q("parentQuest", id)
  if type(pq) == "number" and pq > 0 and not inLog[pq] then return nil end
  local rs = Q("requiredSpell", id)
  if type(rs) == "number" and rs ~= 0 then
    local known = knowsSpell(math.abs(rs))
    if known ~= nil and ((rs > 0 and not known) or (rs < 0 and known)) then return nil end
  end
  local info = {
    questID = id, level = ql, title = Q("name", id) or ("Quest " .. id),
    zone = zName,
    ids = entry.ids,
    isClass = isClass or nil,
    dungeonChain = dChain or nil,
  }
  if zs and B.dungeonAreas[zs] then
    info.dungeon = B.dungeonAreas[zs]
    return info, true
  end
  return info, false
end
B.EvalPickup = evalPickup

-- Immediately unlocks follow-up quests when a quest is turned in (without waiting for the full scan).
function B.OnQuestTurnedIn(turnedInID)
  if not B.ready or not turnedInID then return end
  if completedSet then completedSet[turnedInID] = true end
  local candidates = {}
  local nq = Q("nextQuestInChain", turnedInID)
  if type(nq) == "number" and nq > 0 then candidates[nq] = true end
  local byPre = B.followUpsByPre[turnedInID]
  if byPre then
    for cid in pairs(byPre) do candidates[cid] = true end
  end
  if not next(candidates) then return end

  local seen = {}
  for _, a in ipairs(B.available) do if a.questID then seen[a.questID] = true end end
  for _, a in ipairs(B.dungeonAvailable) do if a.questID then seen[a.questID] = true end end
  local ctx = buildScanContext()
  local opts = { extraCompleted = { [turnedInID] = true } }
  for cid in pairs(candidates) do
    if not seen[cid] then
      B.notOffered[cid] = nil
      local okE, exists = pcall(QuestDB.Exists, cid)
      if okE and exists then
        local info, isDungeon = evalPickup(cid, ctx, opts)
        if info then
          if isDungeon then B.dungeonAvailable[#B.dungeonAvailable + 1] = info
          else B.available[#B.available + 1] = info end
        end
      end
    end
  end
end

-- True when QuestieDB says `questID` unlocks any follow-up or leads to a dungeon chain.
function B.HasFollowUp(questID)
  if not B.ready or not questID then return false end
  local nq = Q("nextQuestInChain", questID)
  if type(nq) == "number" and nq > 0 then return true end
  local byPre = B.followUpsByPre[questID]
  if byPre and next(byPre) ~= nil then return true end
  local ch = Q("childQuests", questID)
  if type(ch) == "table" and #ch > 0 then return true end
  if B.LeadsToDungeon and B.LeadsToDungeon(questID) then return true end
  return false
end

-- Returns sorted wanted follow-up quests offered by the same NPC where `questID` is turned in.
function B.SameNpcFollowUps(questID)
  if not B.ready or not questID then return nil end
  local okF, fb = pcall(QuestDB.finishedBy, questID)
  if not okF or type(fb) ~= "table" or type(fb[1]) ~= "table" or #fb[1] == 0 then return nil end
  local npcSet = {}
  for _, npc in ipairs(fb[1]) do npcSet[npc] = true end

  local candidates = {}
  local nq = Q("nextQuestInChain", questID)
  if type(nq) == "number" and nq > 0 then candidates[nq] = true end
  local byPre = B.followUpsByPre[questID]
  if byPre then
    for cid in pairs(byPre) do candidates[cid] = true end
  end
  if not next(candidates) then return nil end

  local style = (Luna.db and Luna.db.questStyle) or "Balanced"
  local prioClass = not (Luna.db and Luna.db.prioritizeClassQuests == false)
  local ctx = buildScanContext()
  local opts = { extraCompleted = { [questID] = true } }
  local out = {}
  for cid in pairs(candidates) do
    if not B.IsBlocked(cid) and not (Luna.Steps and Luna.Steps.IsSessionSkipped and Luna.Steps.IsSessionSkipped(cid)) then
      local okE, exists = pcall(QuestDB.Exists, cid)
      if okE and exists then
        local info = evalPickup(cid, ctx, opts)
        if info and info.ids and info.ids.npcs then
          local sameNpc = false
          for npc in pairs(info.ids.npcs) do
            if npcSet[npc] then sameNpc = true; break end
          end
          if sameNpc then
            local color = Luna.PlanColor(info.level)
            local isPriority = (prioClass and info.isClass) or info.dungeonChain
            local wanted = (isPriority and color ~= "orange" and color ~= "red")
              or (style == "Fastest" and color == "yellow")
              or (style == "Balanced" and (color == "yellow" or color == "green"))
              or (style == "Every Quest" and (color == "yellow" or color == "green" or color == "grey"))
            if wanted then
              local score = (prioClass and info.isClass and 50)
                or (info.dungeonChain and 40)
                or (color == "yellow" and 30)
                or (color == "green" and 20)
                or 10
              out[#out + 1] = {
                questID = cid, title = info.title, level = info.level,
                isClass = info.isClass, dungeonChain = info.dungeonChain, _score = score,
              }
            end
          end
        end
      end
    end
  end
  if #out == 0 then return nil end
  table.sort(out, function(a, b)
    if a._score ~= b._score then return a._score > b._score end
    return (a.level or 0) > (b.level or 0)
  end)
  return out
end

function B.Scan()
  if not B.ready then return end
  if B.scanning then rescanQueued = true; return end
  if not B.dungeonChainsReady then
    buildDungeonChains(function() B.Scan() end)
    return
  end

  local okIds, ids = pcall(QuestDB.GetAllIds)
  if not okIds or type(ids) ~= "table" then return end
  loadCompleted()

  B.scanning = true
  local ctx = buildScanContext()
  local results, dungeonResults, zoneBuyResults, dropResults, followUps, i = {}, {}, {}, {}, {}, 1
  local opts = { zoneBuyResults = zoneBuyResults, dropResults = dropResults, followUps = followUps }

  local function batch()
    local stop = math.min(i + 199, #ids)
    for k = i, stop do
      local info, isDungeon = evalPickup(ids[k], ctx, opts)
      if info then
        if isDungeon then dungeonResults[#dungeonResults + 1] = info
        else results[#results + 1] = info end
      end
    end
    i = stop + 1
    if i <= #ids then
      C_Timer.After(0.02, function()
        if not Luna.SafeCall("pickup scan", batch) then B.scanning = false end
      end)
    else
      B.scanning = false
      B.available = results
      B.dungeonAvailable = dungeonResults
      B.zoneBuyQuests = zoneBuyResults
      B.itemDropQuests = dropResults
      B.followUpsByPre = followUps
      Luna.Debug("pickup scan done:", #results, "quests available,", #dungeonResults, "dungeon quests")
      Luna.RequestRefresh("pickup scan")
      C_Timer.After(1, function() Luna.SafeCall("mob levels", B.BuildMobMap) end) -- once per session
      if rescanQueued then
        rescanQueued = false
        B.RequestScan()
      end
    end
  end
  if not Luna.SafeCall("pickup scan", batch) then B.scanning = false end
end

---------------------------------------------------------------------------
-- "Refresh quest data" (panel menu / /luna refresh): start over from QuestieDB.
-- Re-reads which quests you've completed, re-scans what you can pick up,
-- forgets cached spawn spots and rebuilds the mob-level map. Takes a few
-- seconds, in small batches (no freeze). Real mob levels you've seen are kept.
---------------------------------------------------------------------------
function B.Rebuild()
  if B.scanning or buildingChains or B.mobMapState == "building..." then
    Luna.Print("Still busy reading QuestieDB - try again in a few seconds.")
    return
  end
  B.Init()
  if not B.ready then
    Luna.Print("|cffff8800QuestieDB: " .. B.StatusText() .. "|r")
    return
  end
  wipe(pointCache)
  wipe(questDetailsCache)
  wipe(lastPick)
  wipe(mobGrid)
  wipe(B.dungeonChains)
  wipe(forwardChainCache)
  wipe(B.zoneBuyQuests)
  wipe(B.itemDropQuests)
  B.dungeonChainsReady = false
  spawnTotal = 0
  B.mobMapState = "not built"
  B.ResetNotOffered()
  B.Scan() -- the mob-level map is rebuilt automatically when this finishes
  Luna.Print("Refreshing quest data from QuestieDB... (a few seconds)")
end
