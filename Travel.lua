--[[ Luna - Travel.lua
  "Smart travel": when your next step is far away, is it quicker to FLY
  (walk to a flight master, fly, walk the rest) or to use your HEARTHSTONE?
  If so, Luna puts a travel step in front of your route:
      Fly: flight master -> Darkshire        (the arrow points at the flight master)
      Hearth to Darkshire                     (Hearthstone ready)
  Once you're on the flight, or have landed / hearthed, the normal step is back.

  What Luna needs to know (all learned in game, nothing hard-coded):
    * Your flight paths. Luna learns them every time you open a flight
      master's map (C_TaxiMap.GetAllTaxiNodes, only works while it's open).
      Newer clients can also tell Luna which ones you know without that
      (C_TaxiMap.GetTaxiNodesForMap -> isUndiscovered). Saved per character.
    * Where your hearthstone goes. Luna reads the inn's name (GetBindLocation)
      and remembers WHERE you were when the name changed, i.e. at the
      innkeeper. Until then the hearthstone isn't suggested.

  "Cost" is measured in yards of walking. Flying counts as a quarter of the
  distance (plus a bit for talking to the flight master); hearthing counts as
  a fixed 150 yards (the cast). A travel tip is only shown when it saves at
  least 30% and 500 yards. Skip on a travel step hides tips for 10 minutes.
]]
local _, Luna = ...
local T = {}
Luna.Travel = T

T.FLY_FACTOR = 0.25      -- flying 100 yd "costs" like walking 25 yd
T.FLY_OVERHEAD = 120     -- talking to the flight master, take-off, landing
T.HEARTH_COST = 150      -- 10 s cast + loading screen
T.MIN_DIRECT = 1000      -- don't bother below this walking distance
T.MIN_SAVING = 500       -- yards saved, at least...
T.MIN_SAVING_PCT = 0.30  -- ...and at least this share of the walk
T.SNOOZE_SECONDS = 600
T.HEARTHSTONE = 6948     -- the Hearthstone item ID

local API = Luna.API
local snoozeUntil = 0
T.last = "not checked yet" -- why the last check did / didn't suggest travel (Report)

local function charKey()
  return (UnitName("player") or "?") .. "-" .. (GetRealmName and GetRealmName() or "?")
end

local nodeWorld = {}
local catalog = {}       -- runtime catalog [nodeID] = { id, name, mapID, x, y, faction }
local catalogLoaded = {} -- [contMapID] = true
local lastTravel = nil   -- { how, fromID, toID } for hysteresis

T.CATALOG_MAPS = { 1414, 1415 } -- Kalimdor, Eastern Kingdoms

local function isJunkNode(name)
  if type(name) ~= "string" or name == "" then return true end
  return name:lower():match("^zzold") ~= nil
end

local migrateStore -- forward declaration

-- Saved per character: { v = 2, nodes = { [nodeID] = { name, mapID, x, y, source } }, hearth = { name, mapID, x, y }, unreachableFrom = {} }
local function store()
  Luna.db.travel = Luna.db.travel or {}
  local key = charKey()
  Luna.db.travel[key] = Luna.db.travel[key] or { nodes = {} }
  local s = Luna.db.travel[key]
  s.nodes = s.nodes or {}
  s.unreachableFrom = s.unreachableFrom or {}
  migrateStore(s)
  return s
end

-- Clean up nodes polluted by older builds on clients where GetTaxiNodesForMap
-- returned isUndiscovered=false for every flight master on the continent.
migrateStore = function(s)
  if (s.v or 0) >= 2 then return end
  local everUnreachable = {}
  for _, tbl in pairs(s.unreachableFrom or {}) do
    if type(tbl) == "table" then
      for bid, flag in pairs(tbl) do
        if flag then everUnreachable[bid] = true end
      end
    end
  end
  for id, n in pairs(s.nodes) do
    if type(n) ~= "table" or isJunkNode(n.name) or everUnreachable[id] or n.mapID == 1414 or n.mapID == 1415 then
      s.nodes[id] = nil
    else
      n.source = n.source or "taximap"
    end
  end
  wipe(nodeWorld)
  s.v = 2
end

local function myFactionOk(nodeFaction)
  -- Enum.FlightPathFaction: Neutral 0, Horde 1, Alliance 2 (nil = unknown -> allow)
  if nodeFaction == nil or nodeFaction == 0 then return true end
  local f = UnitFactionGroup("player")
  return (f == "Horde" and nodeFaction == 1) or (f == "Alliance" and nodeFaction == 2)
end

local function xyOf(pos)
  if not pos then return nil end
  local x, y = pos.x, pos.y
  if (not x or not y) and pos.GetXY then
    local ok, a, b = pcall(pos.GetXY, pos)
    if ok then x, y = a, b end
  end
  x, y = API.Clean(x), API.Clean(y)
  if not x or not y then return nil end
  return x, y
end

-- The continent map (e.g. Eastern Kingdoms) above a zone map.
local contCache = {}
local function continentMap(mapID)
  if not mapID then return nil end
  if contCache[mapID] ~= nil then return contCache[mapID] or nil end
  local contType = (Enum and Enum.UIMapType and Enum.UIMapType.Continent) or 2
  local m, found = mapID, false
  for _ = 1, 10 do
    local ok, info = pcall(C_Map.GetMapInfo, m)
    if not ok or not info then break end
    if info.mapType == contType then found = m; break end
    if not info.parentMapID or info.parentMapID == 0 then break end
    m = info.parentMapID
  end
  contCache[mapID] = found
  return found or nil
end

---------------------------------------------------------------------------
-- Learning & importing flight paths
---------------------------------------------------------------------------
local function addKnownNode(nodeID, fallbackName, fallbackMapID, fallbackX, fallbackY, source)
  if type(nodeID) ~= "number" then return false end
  local cat = catalog[nodeID]
  if cat and not myFactionOk(cat.faction) then return false end
  local name = (cat and cat.name) or API.Clean(fallbackName)
  local mapID = (cat and cat.mapID) or fallbackMapID
  local x = (cat and cat.x) or fallbackX
  local y = (cat and cat.y) or fallbackY
  if not (mapID and x and y) or isJunkNode(name) then return false end
  local s = store()
  local cur = s.nodes[nodeID]
  if cur then
    if cat then
      cur.name = cat.name
      if cur.mapID ~= cat.mapID or cur.x ~= cat.x or cur.y ~= cat.y then
        cur.mapID, cur.x, cur.y = cat.mapID, cat.x, cat.y
        nodeWorld[nodeID] = nil
      end
    end
    if source == "taximap" or source == "manual" or not cur.source then
      cur.source = source
    end
    return false
  end
  s.nodes[nodeID] = { name = name, mapID = mapID, x = x, y = y, source = source }
  nodeWorld[nodeID] = nil
  return true
end

-- Populate runtime flight master catalog from C_TaxiMap.GetTaxiNodesForMap.
-- Only auto-learns nodes when the client reports BOTH true and false for
-- isUndiscovered (WoW: Forever 1.60.1 returns false for every node).
local function loadCatalogForMap(contMapID)
  if not contMapID or catalogLoaded[contMapID] then return end
  catalogLoaded[contMapID] = true
  if not (C_TaxiMap and C_TaxiMap.GetTaxiNodesForMap) then return end
  local ok, nodes = pcall(C_TaxiMap.GetTaxiNodesForMap, contMapID)
  if not ok or type(nodes) ~= "table" then return end
  local seenDiscovered, seenUndiscovered = false, false
  local entries = {}
  for _, node in ipairs(nodes) do
    local x, y = xyOf(node.position)
    if node.nodeID and x and y and myFactionOk(node.faction) and not isJunkNode(node.name) then
      local cleanName = API.Clean(node.name) or ("Flight " .. tostring(node.nodeID))
      catalog[node.nodeID] = {
        id = node.nodeID,
        name = cleanName,
        mapID = contMapID,
        x = x,
        y = y,
        faction = node.faction,
      }
      entries[#entries + 1] = { id = node.nodeID, name = cleanName, x = x, y = y, isUndiscovered = node.isUndiscovered }
      if node.isUndiscovered == false then seenDiscovered = true
      elseif node.isUndiscovered == true then seenUndiscovered = true end
    end
  end
  if seenDiscovered and seenUndiscovered then
    for _, e in ipairs(entries) do
      if e.isUndiscovered == false then
        addKnownNode(e.id, e.name, contMapID, e.x, e.y, "client")
      end
    end
  end
end

local function ensureCatalog(extraContMapID)
  for _, cm in ipairs(T.CATALOG_MAPS) do
    loadCatalogForMap(cm)
  end
  if extraContMapID then loadCatalogForMap(extraContMapID) end
end

-- TAXIMAP_OPENED: you're at a flight master. Every node that isn't
-- "Unreachable" is one you know.
function T.OnTaxiMapOpened()
  if not (C_TaxiMap and C_TaxiMap.GetAllTaxiNodes and GetTaxiMapID) then return end
  local loc = API.GetLocation()
  ensureCatalog(continentMap(loc and loc.mapID))
  local okM, mapID = pcall(GetTaxiMapID)
  mapID = okM and API.Clean(mapID) or nil
  if not mapID then return end
  local ok, nodes = pcall(C_TaxiMap.GetAllTaxiNodes, mapID)
  if not ok or type(nodes) ~= "table" then return end
  local current = (Enum and Enum.FlightPathState and Enum.FlightPathState.Current) or 0
  local unreachable = (Enum and Enum.FlightPathState and Enum.FlightPathState.Unreachable) or 2
  local s = store()
  local before = 0
  for _ in pairs(s.nodes) do before = before + 1 end

  local curID, blocked, n = nil, {}, 0
  for _, node in ipairs(nodes) do
    local x, y = xyOf(node.position)
    if node.nodeID then
      if node.state == current then curID = node.nodeID end
      if node.state == unreachable then
        blocked[#blocked + 1] = node.nodeID
      elseif x then
        addKnownNode(node.nodeID, node.name, mapID, x, y, "taximap")
        n = n + 1
      end
    end
  end

  local after = 0
  for _ in pairs(s.nodes) do after = after + 1 end
  if after > before then wipe(s.unreachableFrom) end
  if curID then
    local rec = {}
    for _, bid in ipairs(blocked) do rec[bid] = true end
    s.unreachableFrom[curID] = rec
  end

  lastTravel = nil
  T.lastLearned = n
  Luna.Debug("flight paths learned:", n)
end

-- Match current character inside AzerothGPSDB.chars cleanly.
local function findAzerothGPSChar(agps)
  if type(agps) ~= "table" or type(agps.chars) ~= "table" then return nil end
  local pName = (UnitName("player") or ""):lower()
  if pName == "" then return nil end
  local realm = (GetRealmName and GetRealmName() or ""):lower()

  local function keyMatchesPlayer(k)
    if type(k) ~= "string" then return false end
    local cname = (k:match("^[^%-]*%-(.+)$") or ""):lower()
    return cname == pName or cname:sub(1, #pName + 1) == pName .. " "
  end

  if type(agps.lastChar) == "string" and agps.chars[agps.lastChar] and keyMatchesPlayer(agps.lastChar) then
    return agps.chars[agps.lastChar]
  end

  local bestRec, bestCount = nil, -1
  for k, rec in pairs(agps.chars) do
    if type(rec) == "table" and keyMatchesPlayer(k) then
      local kRealm = (k:match("^([^%-]*)%-") or ""):lower()
      if kRealm == realm or kRealm == "?" or kRealm == "" then
        local c = 0
        for _, entry in pairs(type(rec.taxiNodes) == "table" and rec.taxiNodes or {}) do
          for _, n in ipairs(type(entry) == "table" and entry.nodes or {}) do
            if n.known == true then c = c + 1 end
          end
        end
        if c > bestCount then bestRec, bestCount = rec, c end
      end
    end
  end
  return bestRec
end

-- Import known flight paths from other installed addons (read-only).
function T.ImportFromAddons(silent)
  local loc = API.GetLocation()
  ensureCatalog(continentMap(loc and loc.mapID))
  local added, rxpAdded, agpsAdded = 0, 0, 0
  local rxpFound, agpsFound = 0, 0

  local rxp = rawget(_G, "RXPCData")
  if type(rxp) == "table" and type(rxp.flightPaths) == "table" then
    for nodeID, val in pairs(rxp.flightPaths) do
      if type(nodeID) == "number" and val then
        rxpFound = rxpFound + 1
        if addKnownNode(nodeID, type(val) == "string" and val or nil, nil, nil, nil, "rxp") then
          added = added + 1
          rxpAdded = rxpAdded + 1
        end
      end
    end
  end

  local agps = rawget(_G, "AzerothGPSDB")
  local agpsRec = findAzerothGPSChar(agps)
  if agpsRec and type(agpsRec.taxiNodes) == "table" then
    for _, entry in pairs(agpsRec.taxiNodes) do
      for _, n in ipairs(type(entry) == "table" and entry.nodes or {}) do
        if n.known == true and type(n.nodeID) == "number" then
          agpsFound = agpsFound + 1
          if addKnownNode(n.nodeID, n.name, nil, nil, nil, "azerothgps") then
            added = added + 1
            agpsAdded = agpsAdded + 1
          end
        end
      end
    end
  end

  local sources = {}
  if rxpAdded > 0 then sources[#sources + 1] = "RXPGuides (" .. rxpAdded .. ")" end
  if agpsAdded > 0 then sources[#sources + 1] = "AzerothGPS (" .. agpsAdded .. ")" end

  if added > 0 then
    wipe(store().unreachableFrom)
    lastTravel = nil
    Luna.RequestRefresh("flight import")
  end

  if not silent then
    local knownTotal = T.KnownCount()
    if added > 0 then
      Luna.Print(("Imported %d new flight path(s) from %s (%d total known)."):format(
        added, table.concat(sources, ", "), knownTotal))
    elseif rxpFound > 0 or agpsFound > 0 then
      Luna.Print(("Flight paths already up to date (%d known from RXP/AzerothGPS & flight masters)."):format(knownTotal))
    else
      Luna.Print(("No flight path data found in RXPGuides or AzerothGPS (%d known). Open any flight master or toggle in Menu -> Flight paths."):format(knownTotal))
    end
  end
  return added, sources
end

function T.Init()
  local s = store()
  local loc = API.GetLocation()
  ensureCatalog(continentMap(loc and loc.mapID))
  -- Upgrade surviving taximap-level nodes to exact continent catalog coordinates.
  for id, n in pairs(s.nodes) do
    local cat = catalog[id]
    if cat then
      n.name = cat.name
      if n.mapID ~= cat.mapID or n.x ~= cat.x or n.y ~= cat.y then
        n.mapID, n.x, n.y = cat.mapID, cat.x, cat.y
        nodeWorld[id] = nil
      end
    end
  end
  T.ImportFromAddons(true)
  -- Some addons (e.g. AzerothGPS) populate their DB on PLAYER_LOGIN; re-check briefly after login.
  C_Timer.After(1.5, function()
    Luna.SafeCall("travel import", T.ImportFromAddons, true)
  end)
end

-- Learn immediately when right-clicking a new flight master triggers "New flight path discovered!".
function T.OnInfoMessage(msg)
  if type(msg) ~= "string" then return end
  if UnitOnTaxi and UnitOnTaxi("player") then return end
  local errNew = rawget(_G, "ERR_NEWTAXIPATH")
  if msg ~= errNew and not msg:lower():find("new flight path", 1, true) then return end
  local loc = API.GetLocation()
  ensureCatalog(continentMap(loc and loc.mapID))
  local pw = Luna.Locate.PlayerWorld()
  if not pw then return end
  local best, bestD
  for _, cat in pairs(catalog) do
    local wc, wx, wy = Luna.Locate.ToWorld(cat.mapID, cat.x, cat.y)
    if wc == pw.continent then
      local d = math.sqrt((pw.x - wx) ^ 2 + (pw.y - wy) ^ 2)
      if d <= 250 and (not bestD or d < bestD) then
        best, bestD = cat, d
      end
    end
  end
  if best and addKnownNode(best.id, best.name, best.mapID, best.x, best.y, "discovered") then
    wipe(store().unreachableFrom)
    lastTravel = nil
    Luna.Print("Learned new flight path: " .. (best.name or "?"))
    Luna.RequestRefresh("flight discovered")
  end
end

function T.ToggleNode(nodeID)
  local loc = API.GetLocation()
  ensureCatalog(continentMap(loc and loc.mapID))
  local s = store()
  local cur = s.nodes[nodeID]
  local cat = catalog[nodeID]
  local name = (cat and cat.name) or (cur and cur.name) or ("Flight " .. tostring(nodeID))
  local isNowKnown
  if cur then
    s.nodes[nodeID] = nil
    nodeWorld[nodeID] = nil
    isNowKnown = false
  else
    isNowKnown = addKnownNode(nodeID, name, nil, nil, nil, "manual")
  end
  wipe(s.unreachableFrom)
  lastTravel = nil
  Luna.RequestRefresh("flight toggle")
  return isNowKnown, name
end

function T.ClearNodes()
  local s = store()
  wipe(s.nodes)
  wipe(s.unreachableFrom)
  wipe(nodeWorld)
  lastTravel = nil
  Luna.Print("Cleared saved flight paths for this character.")
  Luna.RequestRefresh("flight clear")
end

function T.KnownCount()
  local loc = API.GetLocation()
  ensureCatalog(continentMap(loc and loc.mapID))
  local k, t = 0, 0
  for _ in pairs(store().nodes) do k = k + 1 end
  for _ in pairs(catalog) do t = t + 1 end
  return k, t
end

function T.CatalogByContinent()
  local loc = API.GetLocation()
  ensureCatalog(continentMap(loc and loc.mapID))
  local s = store()
  local byCont = {}
  local seen = {}

  local function bucketFor(cm)
    if not byCont[cm] then
      byCont[cm] = {
        mapID = cm,
        name = Luna.Locate.MapName(cm),
        known = 0,
        total = 0,
        nodes = {},
      }
    end
    return byCont[cm]
  end

  for id, cat in pairs(catalog) do
    local b = bucketFor(cat.mapID)
    local isKnown = s.nodes[id] ~= nil
    b.total = b.total + 1
    if isKnown then b.known = b.known + 1 end
    b.nodes[#b.nodes + 1] = { id = id, name = cat.name, known = isKnown }
    seen[id] = true
  end

  for id, n in pairs(s.nodes) do
    if not seen[id] then
      local cm = continentMap(n.mapID) or n.mapID or 0
      local b = bucketFor(cm)
      b.total = b.total + 1
      b.known = b.known + 1
      b.nodes[#b.nodes + 1] = { id = id, name = n.name or ("Flight " .. tostring(id)), known = true }
    end
  end

  local list = {}
  for _, b in pairs(byCont) do
    table.sort(b.nodes, function(a, c) return (a.name or "") < (c.name or "") end)
    list[#list + 1] = b
  end
  table.sort(list, function(a, c) return (a.name or "") < (c.name or "") end)
  return list
end

function T.PrintKnown()
  local k, t = T.KnownCount()
  Luna.Print(("Flight paths known: %d%s"):format(k, t > 0 and (" / " .. t) or ""))
  for _, cont in ipairs(T.CatalogByContinent()) do
    local names = {}
    for _, n in ipairs(cont.nodes) do
      if n.known then names[#names + 1] = n.name end
    end
    DEFAULT_CHAT_FRAME:AddMessage(("  |cffb48cff%s|r (%d/%d): %s"):format(
      cont.name or "?", cont.known, cont.total,
      #names > 0 and table.concat(names, ", ") or "|cff888888none|r"))
  end
end

---------------------------------------------------------------------------
-- Hearthstone
---------------------------------------------------------------------------
-- Called on every refresh: if the inn name changed while you stand there,
-- this is where the hearthstone goes now.
function T.CheckBind()
  if not GetBindLocation then return end
  local ok, bind = pcall(GetBindLocation)
  bind = ok and API.Clean(bind) or nil
  if not bind or bind == "" then return end
  local s = store()
  if s.hearth and s.hearth.name == bind then return end
  local here = API.GetLocation()
  -- just bound = you're standing in the inn's subzone (or zone)
  if here and here.mapID and here.x and (here.subzone == bind or here.zone == bind) then
    s.hearth = { name = bind, mapID = here.mapID, x = here.x, y = here.y }
    return
  end
  -- Not standing there: a flight master with the same town name is close
  -- enough ("Darkshire" -> "Darkshire, Duskwood").
  local b = bind:lower()
  for _, n in pairs(s.nodes) do
    local town = n.name and (n.name:match("^([^,]+)") or n.name):lower()
    -- "Darkshire" = "Darkshire, Duskwood";  "Stormwind City" starts with "Stormwind"
    if town and (town == b or b:sub(1, #town) == town or town:sub(1, #b) == b) then
      s.hearth = { name = bind, mapID = n.mapID, x = n.x, y = n.y }
      return
    end
  end
  s.hearth = nil -- we don't know where it goes: don't guess
end

function T.HearthName()
  local s = store()
  if s.hearth then return s.hearth.name end
  local ok, bind = pcall(GetBindLocation)
  return ok and API.Clean(bind) or nil
end

-- Hearthstone in your bags and off cooldown?
local function hearthReady()
  local count = 0
  if C_Item and C_Item.GetItemCount then
    local ok, n = pcall(C_Item.GetItemCount, T.HEARTHSTONE)
    count = ok and API.Clean(n) or 0
  elseif GetItemCount then
    local ok, n = pcall(GetItemCount, T.HEARTHSTONE)
    count = ok and API.Clean(n) or 0
  end
  if not count or count < 1 then return false end
  local getCD = (C_Container and C_Container.GetItemCooldown) or GetItemCooldown
  if not getCD then return true end
  local ok, start, duration = pcall(getCD, T.HEARTHSTONE)
  start, duration = ok and API.Clean(start), ok and API.Clean(duration)
  if not start or not duration then return true end
  return start == 0 or (start + duration - GetTime()) <= 5
end

---------------------------------------------------------------------------
-- The suggestion
---------------------------------------------------------------------------
function T.Snooze()
  snoozeUntil = GetTime() + T.SNOOZE_SECONDS
  lastTravel = nil
  if Luna.Tuning and Luna.Tuning.OnTravelSnooze then
    Luna.SafeCall("Tuning travel", Luna.Tuning.OnTravelSnooze)
  end
  Luna.Print("Travel tips hidden for 10 minutes.")
  Luna.RequestRefresh("travel snooze")
end

local function yards(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end

local function worldOf(mapID, x, y)
  local c, wx, wy = Luna.Locate.ToWorld(mapID, x, y)
  if not c then return nil end
  return { continent = c, x = wx, y = wy }
end

-- Known flight masters on this continent, in world yards.
local function knownNodes(continent)
  local list = {}
  for id, n in pairs(store().nodes) do
    -- world position cached for the session (not saved: it's worked out again)
    if nodeWorld[id] == nil then nodeWorld[id] = worldOf(n.mapID, n.x, n.y) or false end
    local w = nodeWorld[id]
    if w and w.continent == continent then
      list[#list + 1] = { id = id, name = n.name, mapID = n.mapID, x = n.x, y = n.y, world = w }
    end
  end
  return list
end

local function isUnreachable(sData, fromID, toID)
  local uf = sData and sData.unreachableFrom
  if not uf then return false end
  return (uf[fromID] and uf[fromID][toID]) or (uf[toID] and uf[toID][fromID]) or false
end

-- Best flight pair (from -> to) on the same continent, avoiding redundant detours.
local function bestFlight(origin, target, nodes, sData)
  local direct = yards(origin, target)
  local best
  for _, from in ipairs(nodes) do
    local dFrom = yards(origin, from.world)
    if dFrom < direct then
      for _, to in ipairs(nodes) do
        if from.id ~= to.id and not isUnreachable(sData, from.id, to.id) then
          local dTo = yards(to.world, target)
          if dTo < direct - 250 and (dFrom + dTo) < direct * 0.90 then
            local cost = dFrom + yards(from.world, to.world) * T.FLY_FACTOR + T.FLY_OVERHEAD + dTo
            if not best or cost < best.cost then
              best = { from = from, to = to, cost = cost, dFrom = dFrom, dTo = dTo }
            end
          end
        end
      end
    end
  end
  return best
end

-- Best cost (walking only vs walking + flight) between two world points on the same continent.
local function continentTravelCost(origin, target, nodes, sData)
  local direct = yards(origin, target)
  local fl = bestFlight(origin, target, nodes, sData)
  if fl and fl.cost < direct then
    return fl.cost, fl
  end
  return direct, nil
end

-- Where is Luna sending you? The first step on the route; with no route,
-- the zone you're questing in (when you're not there yet).
local function destination(steps)
  if steps[1] and steps[1].focused and steps[1].target and steps[1].target.mapID then
    local t = steps[1].target
    local w = worldOf(t.mapID, t.x, t.y)
    if w then return w, t, (Luna.Locate.MapName(t.mapID)) end
  end
  for _, s in ipairs(steps) do
    if s.inRoute and s.world then
      return s.world, s.target, (Luna.Locate.MapName(s.target.mapID))
    end
  end
  -- No route stop: then the step the arrow points at, e.g. a turn-in in
  -- another town ("there": The Legend of Stalvan in Stormwind while you're
  -- in Goldshire). Not a "wait" step (that's for later, not now).
  local first = steps[1]
  local pin = Luna.Ranking and Luna.Ranking.PinnedZone and Luna.Ranking.PinnedZone()
  local pinOk = not pin or (first and first.target and first.target.mapID
    and (Luna.Locate.MapName(first.target.mapID) or ""):lower() == pin:lower())
    or (first and first.quest and first.quest.zone and first.quest.zone:lower() == pin:lower())
  if first and first.target and first.section ~= "wait" and first.section ~= "later" and pinOk and first.target.mapID then
    local w = worldOf(first.target.mapID, first.target.x, first.target.y)
    if w then return w, first.target, (Luna.Locate.MapName(first.target.mapID)) end
  end
  local top = Luna.state.ranking and Luna.state.ranking[1]
  local here = ((Luna.state.char.loc or {}).zone or ""):lower()
  if top and top.name:lower() ~= here and (top.info and top.info.doable or 0) > 0 then
    local mapID = Luna.Locate.MapIDForZone(top.name)
    local w = mapID and worldOf(mapID, 0.5, 0.5)
    if w then return w, { mapID = mapID, x = 0.5, y = 0.5 }, top.name end
  end
  return nil
end

-- Converts a continent-level coordinate to its local zone map + 0..1 position
-- when the client supports it, so native map pins work on flight master targets.
local function zoneTargetFor(mapID, x, y)
  if not (mapID and x and y and C_Map and C_Map.GetMapInfoAtPosition and C_Map.GetMapPosFromWorldPos and CreateVector2D) then
    return mapID, x, y
  end
  local ok, info = pcall(C_Map.GetMapInfoAtPosition, mapID, x, y)
  if not ok or not info or not info.mapID or info.mapID == mapID then return mapID, x, y end
  local c, wx, wy = Luna.Locate.ToWorld(mapID, x, y)
  if not c then return mapID, x, y end
  local ok2, _, pos = pcall(C_Map.GetMapPosFromWorldPos, c, CreateVector2D(wx, wy), info.mapID)
  local zx, zy
  if ok2 and pos then zx, zy = xyOf(pos) end
  if zx and zy then return info.mapID, zx, zy end
  return mapID, x, y
end

-- Cross-continent boat / zeppelin connections (resolved dynamically via zone map IDs).
T.PORTS = {
  { kind = "boat",     faction = "A", a = { name = "Menethil Harbor", zone = "Wetlands",           x = 0.050, y = 0.635 },
                                      b = { name = "Theramore Isle",  zone = "Dustwallow Marsh",   x = 0.716, y = 0.564 } },
  { kind = "boat",     faction = "A", a = { name = "Menethil Harbor", zone = "Wetlands",           x = 0.046, y = 0.571 },
                                      b = { name = "Auberdine",       zone = "Darkshore",          x = 0.324, y = 0.438 } },
  { kind = "boat",     faction = "C", a = { name = "Booty Bay",       zone = "Stranglethorn Vale", x = 0.258, y = 0.731 },
                                      b = { name = "Ratchet",         zone = "The Barrens",        x = 0.637, y = 0.386 } },
  { kind = "zeppelin", faction = "H", a = { name = "Undercity",       zone = "Tirisfal Glades",    x = 0.607, y = 0.588 },
                                      b = { name = "Orgrimmar",       zone = "Durotar",            x = 0.508, y = 0.138 } },
  { kind = "zeppelin", faction = "H", a = { name = "Grom'gol",          zone = "Stranglethorn Vale", x = 0.314, y = 0.301 },
                                      b = { name = "Orgrimmar",         zone = "Durotar",            x = 0.506, y = 0.126 } },
  -- WoW: Forever routes
  { kind = "boat",     faction = "A", a = { name = "Stormwind Harbor",  zone = "Stormwind City",     x = 0.218, y = 0.569 },
                                      b = { name = "Auberdine",         zone = "Darkshore",          x = 0.305, y = 0.409 } },
  { kind = "boat",     faction = "C", a = { name = "Steamwheedle Port", zone = "Tanaris",            x = 0.686, y = 0.230 },
                                      b = { name = "Eastwind Shore",    zone = "Riverglades",        x = 0.806, y = 0.546 } },
  { kind = "zeppelin", faction = "C", a = { name = "Old Dalaran Ruins", zone = "Alterac Mountains",  x = 0.128, y = 0.512 },
                                      b = { name = "Valanaar Skydocks", zone = "Zephras Isle",       x = 0.658, y = 0.838 } },
  { kind = "zeppelin", faction = "H", a = { name = "Camp Gev'rek",      zone = "Mulgore",            x = 0.343, y = 0.261 },
                                      b = { name = "Fairweather Stables", zone = "Zephras Isle",     x = 0.578, y = 0.810 } },
}

local function bestCrossContinentPort(pw, dest, srcNodes, destNodes, sData)
  local fac = (Luna.state.char and Luna.state.char.factionCode) or "?"
  local bestLeg, bestTotal
  for _, port in ipairs(T.PORTS) do
    if port.faction == "C" or port.faction == fac then
      for _, pair in ipairs({ { port.a, port.b }, { port.b, port.a } }) do
        local fromEnd, toEnd = pair[1], pair[2]
        local fromMap = Luna.Locate.MapIDForZone(fromEnd.zone)
        local toMap = Luna.Locate.MapIDForZone(toEnd.zone)
        local fromW = fromMap and worldOf(fromMap, fromEnd.x, fromEnd.y)
        local toW = toMap and worldOf(toMap, toEnd.x, toEnd.y)
        if fromW and toW and fromW.continent == pw.continent and toW.continent == dest.continent then
          local dWalk = yards(pw, fromW)
          local approach, approachFly = continentTravelCost(pw, fromW, srcNodes, sData)
          local destCost, destFly = continentTravelCost(toW, dest, destNodes, sData)
          local total = approach + 500 + destCost
          if not bestTotal or total < bestTotal then
            bestTotal = total
            bestLeg = {
              kind = port.kind, fromName = fromEnd.name, toName = toEnd.name,
              fromMap = fromMap, fromX = fromEnd.x, fromY = fromEnd.y,
              dWalk = dWalk, fly = approachFly, destFly = destFly, total = total,
            }
          end
        end
      end
    end
  end
  return bestLeg
end

local function shortTown(name)
  return (name or "?"):match("^([^,]+)") or name or "?"
end

-- Returns a travel step for the front of the route, or nil.
function T.Suggest(steps, pw)
  if not pw then lastTravel = nil; T.last = "your position is unknown"; return nil end
  if GetTime() < snoozeUntil then lastTravel = nil; T.last = "tips snoozed (Skip on a travel step)"; return nil end
  if UnitOnTaxi and UnitOnTaxi("player") then lastTravel = nil; T.last = "already on a flight"; return nil end -- already flying
  local loc = API.GetLocation()
  ensureCatalog(continentMap(loc and loc.mapID))

  local dest, destTarget, destName = destination(steps)
  if not dest then
    lastTravel = nil
    T.last = "no destination"
    return nil
  end
  local sData = store()
  local h = sData.hearth
  local hw = h and worldOf(h.mapID, h.x, h.y)
  local nodes = knownNodes(pw.continent)

  if dest.continent ~= pw.continent then
    local destNodes = knownNodes(dest.continent)
    local leg = bestCrossContinentPort(pw, dest, nodes, destNodes, sData)
    if hw and hw.continent == dest.continent and hearthReady() then
      local hearthTotal, hearthFly = continentTravelCost(hw, dest, destNodes, sData)
      hearthTotal = T.HEARTH_COST + hearthTotal
      if not leg or hearthTotal <= leg.total - 200 then
        lastTravel = { how = "hearth" }
        T.last = ("next stop on other continent (%s) -> suggest hearth to %s"):format(destName or "?", h.name)
        local note = ("Hearthstone ready - saves a boat/zeppelin trip to %s"):format(destName or "?")
        if hearthFly then
          note = note .. (" (then fly to %s)"):format(shortTown(hearthFly.to.name))
        end
        return {
          kind = "travel", bonus = 0, sameContinent = false, useHearth = true,
          quest = { title = "Travel", zone = destName },
          text = ("|cff66ccffHearth|r to %s"):format(h.name),
          note = note,
          destTarget = destTarget,
        }
      end
    end
    if leg then
      local sameFly = lastTravel and lastTravel.how == "fly" and leg.fly
        and lastTravel.fromID == leg.fly.from.id and lastTravel.toID == leg.fly.to.id
      local minSave = sameFly and (T.MIN_SAVING * 0.6) or T.MIN_SAVING
      local minPct = sameFly and (T.MIN_SAVING_PCT * 0.6) or T.MIN_SAVING_PCT
      if leg.fly and leg.dWalk >= T.MIN_DIRECT
         and (leg.dWalk - leg.fly.cost) >= minSave
         and (leg.dWalk - leg.fly.cost) >= leg.dWalk * minPct then
        local toName = shortTown(leg.fly.to.name)
        local fMap, fx, fy = zoneTargetFor(leg.fly.from.mapID, leg.fly.from.x, leg.fly.from.y)
        lastTravel = { how = "fly", fromID = leg.fly.from.id, toID = leg.fly.to.id }
        T.last = ("cross-continent %s (%s -> %s) -> fly to %s first"):format(leg.kind, leg.fromName, leg.toName, toName)
        local note = ("then take the %s to %s (for %s)"):format(leg.kind, leg.toName, destName or "?")
        if leg.destFly then
          note = note .. (" and fly to %s"):format(shortTown(leg.destFly.to.name))
        end
        return {
          kind = "travel", bonus = 0, sameContinent = true,
          quest = { title = "Travel", zone = destName },
          text = ("|cff66ccffFly:|r flight master -> %s"):format(toName),
          target = { mapID = fMap, x = fx, y = fy, source = "flight master" },
          distance = leg.fly.dFrom,
          note = note,
          destTarget = destTarget,
        }
      end
      local tag = leg.kind == "zeppelin" and "Take zeppelin:" or "Take boat:"
      lastTravel = { how = leg.kind, port = leg.fromName .. "->" .. leg.toName }
      T.last = ("cross-continent %s: %s -> %s"):format(leg.kind, leg.fromName, leg.toName)
      local note = ("to reach %s"):format(destName or "?")
      if leg.destFly then
        note = ("then fly to %s (for %s)"):format(shortTown(leg.destFly.to.name), destName or "?")
      end
      return {
        kind = "travel", bonus = 0, sameContinent = true,
        quest = { title = "Travel", zone = destName },
        text = ("|cff66ccff%s|r %s -> %s"):format(tag, leg.fromName, leg.toName),
        target = { mapID = leg.fromMap, x = leg.fromX, y = leg.fromY, source = leg.kind .. " dock" },
        distance = leg.dWalk,
        note = note,
        destTarget = destTarget,
      }
    end
    lastTravel = nil
    T.last = "next stop is on another continent"
    return nil
  end
  local direct = yards(pw, dest)
  if direct < T.MIN_DIRECT then
    lastTravel = nil
    T.last = ("next stop only %d yd away (%s)"):format(direct, destName or "?")
    return nil
  end
  local why = { ("walk %d yd to %s"):format(direct, destName or "?") }

  local best, bestCost = nil, direct
  -- Option 1: fly (best non-redundant pair among known nodes)
  local fl = bestFlight(pw, dest, nodes, sData)
  if #nodes == 0 then
    why[#why + 1] = "no known flight paths here"
  elseif fl then
    why[#why + 1] = ("fly %s -> %s costs %d (walk %d + land-walk %d)"):format(
      fl.from.name or "?", fl.to.name or "?", fl.cost, fl.dFrom, fl.dTo)
    if fl.cost < bestCost then
      best, bestCost = { how = "fly", from = fl.from, to = fl.to, dFrom = fl.dFrom, dTo = fl.dTo }, fl.cost
    end
  else
    why[#why + 1] = "no flight saves walking here"
  end
  -- Option 2: hearthstone (then fly or walk)
  if hw and hw.continent == pw.continent and hearthReady() then
    local hContCost, hFly = continentTravelCost(hw, dest, nodes, sData)
    local cost = T.HEARTH_COST + hContCost
    why[#why + 1] = ("hearth costs %d%s"):format(cost, hFly and (" (then fly -> " .. shortTown(hFly.to.name) .. ")") or "")
    if cost < bestCost then best, bestCost = { how = "hearth", name = h.name, thenFly = hFly }, cost end
  end

  local sameAsLast = best and lastTravel and best.how == lastTravel.how
    and (best.how ~= "fly" or (best.from.id == lastTravel.fromID and best.to.id == lastTravel.toID))
  local minSave = sameAsLast and (T.MIN_SAVING * 0.6) or T.MIN_SAVING
  local minPct = sameAsLast and (T.MIN_SAVING_PCT * 0.6) or T.MIN_SAVING_PCT
  if not best or direct - bestCost < minSave or (direct - bestCost) < direct * minPct then
    lastTravel = nil
    T.last = table.concat(why, "; ") .. " -> not worth it"
    return nil
  end
  lastTravel = best.how == "fly" and { how = "fly", fromID = best.from.id, toID = best.to.id } or { how = "hearth" }
  T.last = table.concat(why, "; ") .. " -> suggest " .. best.how
  local s = {
    kind = "travel", bonus = 0, sameContinent = true,
    quest = { title = "Travel", zone = destName },
    section = nil,
  }
  if best.how == "fly" then
    local toName = shortTown(best.to.name) -- "Darkshire, Duskwood" -> "Darkshire"
    local fMap, fx, fy = zoneTargetFor(best.from.mapID, best.from.x, best.from.y)
    s.text = ("|cff66ccffFly:|r flight master -> %s"):format(toName)
    s.target = { mapID = fMap, x = fx, y = fy, source = "flight master" }
    s.distance = best.dFrom
    s.note = ("saves about %d yd of walking to %s"):format(direct - bestCost, destName or "?")
  else
    s.text = ("|cff66ccffHearth|r to %s"):format(best.name)
    s.distance = nil
    s.note = ("Hearthstone ready - saves about %d yd"):format(direct - bestCost)
    if best.thenFly then
      s.note = s.note .. (" (then fly to %s)"):format(shortTown(best.thenFly.to.name))
    end
    s.useHearth = true
  end
  s.destTarget = destTarget
  return s
end

-- One line for the Report.
function T.ReportLine()
  local k, t = T.KnownCount()
  local h = store().hearth
  return ("Travel: %d/%d flight paths known%s | hearth: %s%s | GetTaxiNodesForMap isUndiscovered: %s" ..
    "\nTravel: last check: %s"):format(
    k, t, k == 0 and " (open a flight master or /luna flights import)" or "",
    h and h.name or (T.HearthName() and (T.HearthName() .. " (location not learned yet - bind at an inn)") or "none"),
    h and (hearthReady() and ", ready" or ", on cooldown") or "",
    T.probeUndiscovered(), T.last)
end

-- Does this client reliably distinguish discovered vs undiscovered? (for the Report)
function T.probeUndiscovered()
  if not (C_TaxiMap and C_TaxiMap.GetTaxiNodesForMap) then return "no function" end
  local loc = API.GetLocation()
  local cm = continentMap(loc and loc.mapID)
  if not cm then return "no continent map" end
  local ok, nodes = pcall(C_TaxiMap.GetTaxiNodesForMap, cm)
  if not ok or type(nodes) ~= "table" then return "error" end
  if not nodes[1] then return "no nodes" end
  local seenTrue, seenFalse = false, false
  for _, n in ipairs(nodes) do
    if n.isUndiscovered == true then seenTrue = true
    elseif n.isUndiscovered == false then seenFalse = true end
  end
  if seenTrue and seenFalse then return "yes" end
  if seenFalse then return "no (returns false for all nodes - using flight masters & addon import)" end
  return "no (Luna learns at flight masters)"
end
