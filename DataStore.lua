--[[ Luna - DataStore.lua
  Clean-room LunaDB quest recorder + standalone client pickup provider.

  When QuestieDB is installed, Luna uses it as an optional companion; when
  QuestieDB is absent (or doesn't know a custom quest), Luna falls back to:
    1. Live game map quest lines (C_QuestLine.GetAvailableQuestLines)
    2. LunaDB's own clean-room recorder (LunaDB.questData), populated solely
       from WoW client events and coordinates observed during normal play.

  All data recorded in LunaDB comes directly from the live game client — zero
  third-party addon databases or GPL data are ever read or copied into it.
]]
local _, Luna = ...
local API = Luna.API
local D = {}
Luna.DataStore = D

local MAX_OBJ_SPOTS = 8
local OBJ_MIN_SEP = 0.02
local NATIVE_CACHE_TTL = 15

local objProgress = {} -- [questID] = { [idx] = numFulfilled }
local lastTurnIn = nil -- { questID, npc, at }
local nativeCache, nativeCacheTime = {}, 0

local function store()
  Luna.db.questData = Luna.db.questData or { v = 1, quests = {} }
  Luna.db.questData.quests = Luna.db.questData.quests or {}
  return Luna.db.questData
end

local function isInInstanceNow()
  if not IsInInstance then return false end
  local ok, inInst = pcall(IsInInstance)
  return ok and API.Clean(inInst) and true or false
end

local function npcName()
  if not UnitName then return nil end
  local ok, n = pcall(UnitName, "npc")
  n = ok and API.Clean(n) or nil
  return (type(n) == "string" and n ~= "") and n or nil
end

local function findQuestInLog(questID)
  for _, q in ipairs((Luna.state.quests and Luna.state.quests.list) or {}) do
    if q.questID == questID then return q end
  end
  return nil
end

local function ensureQuest(questID)
  local quests = store().quests
  local rec = quests[questID]
  if not rec then
    rec = {}
    quests[questID] = rec
  end
  return rec
end

local function round4(n)
  return math.floor(n * 10000 + 0.5) / 10000
end

local function isQuestCompleted(questID)
  if C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted then
    local ok, done = pcall(C_QuestLog.IsQuestFlaggedCompleted, questID)
    if ok and API.Clean(done) then return true end
  end
  return false
end

local function factionMatches(recFaction)
  if not recFaction or recFaction == "C" then return true end
  local mine = Luna.state.char and Luna.state.char.factionCode
  return not mine or mine == "?" or recFaction == mine
end

---------------------------------------------------------------------------
-- Recording hooks (clean-room: live WoW client observations only)
---------------------------------------------------------------------------
function D.OnQuestAccepted(questID)
  if type(questID) ~= "number" or questID <= 0 then return end
  nativeCacheTime = 0
  local rec = ensureQuest(questID)
  local qLog = findQuestInLog(questID)
  if not rec.title then
    local t = qLog and qLog.title
    if (not t or t == "") and C_QuestLog and C_QuestLog.GetTitleForQuestID then
      local okT, qt = pcall(C_QuestLog.GetTitleForQuestID, questID)
      if okT then t = qt end
    end
    t = API.Clean(t)
    if type(t) == "string" and t ~= "" then rec.title = t end
  end
  if qLog and qLog.level and qLog.level > 0 then rec.level = qLog.level end
  if qLog and qLog.zone and qLog.zone ~= "" then rec.zone = qLog.zone end
  local fac = Luna.state.char and Luna.state.char.factionCode
  if fac and (not rec.faction or rec.faction ~= fac) then
    rec.faction = rec.faction and "C" or fac
  end

  local loc = API.GetLocation()
  local npc = npcName()
  if not isInInstanceNow() and loc and loc.mapID and loc.x and loc.y then
    rec.start = rec.start or { mapID = loc.mapID, x = round4(loc.x), y = round4(loc.y), npc = npc }
  elseif npc and rec.start and not rec.start.npc then
    rec.start.npc = npc
  end

  if lastTurnIn and lastTurnIn.questID ~= questID and (GetTime() - lastTurnIn.at) <= 10 then
    if npc and lastTurnIn.npc and npc == lastTurnIn.npc then
      local prev = store().quests[lastTurnIn.questID]
      if prev then prev.next = questID end
    end
  end
end

function D.OnQuestTurnedIn(questID)
  if type(questID) ~= "number" or questID <= 0 then return end
  nativeCacheTime = 0
  objProgress[questID] = nil
  local rec = ensureQuest(questID)
  local qLog = findQuestInLog(questID)
  if qLog then
    if not rec.title and qLog.title then rec.title = qLog.title end
    if not rec.level and qLog.level and qLog.level > 0 then rec.level = qLog.level end
    if not rec.zone and qLog.zone then rec.zone = qLog.zone end
  end
  local loc = API.GetLocation()
  local npc = npcName()
  if not isInInstanceNow() and loc and loc.mapID and loc.x and loc.y then
    rec.finish = { mapID = loc.mapID, x = round4(loc.x), y = round4(loc.y), npc = npc }
  elseif npc and rec.finish and not rec.finish.npc then
    rec.finish.npc = npc
  end
  lastTurnIn = { questID = questID, npc = npc, at = GetTime() }
end

function D.OnNpcQuests(event)
  if isInInstanceNow() then return end
  local loc = API.GetLocation()
  if not (loc and loc.mapID and loc.x and loc.y) then return end
  local npc = npcName()
  local fac = Luna.state.char and Luna.state.char.factionCode
  local list = {}

  if event == "GOSSIP_SHOW" and C_GossipInfo and C_GossipInfo.GetAvailableQuests then
    local ok, quests = pcall(C_GossipInfo.GetAvailableQuests)
    if ok and type(quests) == "table" then
      for _, info in ipairs(quests) do
        local qid = API.Clean(info.questID)
        if type(qid) == "number" and qid > 0 then
          list[#list + 1] = { questID = qid, title = API.Clean(info.title), level = API.Clean(info.questLevel) }
        end
      end
    end
  elseif event == "QUEST_GREETING" and GetNumAvailableQuests and GetAvailableQuestInfo then
    local okN, n = pcall(GetNumAvailableQuests)
    n = okN and API.Clean(n) or 0
    for i = 1, n do
      local ok, _, lvl, _, _, qid = pcall(GetAvailableQuestInfo, i)
      qid = ok and API.Clean(qid) or nil
      if type(qid) == "number" and qid > 0 then
        local title = GetAvailableTitle and select(2, pcall(GetAvailableTitle, i))
        list[#list + 1] = { questID = qid, title = API.Clean(title), level = API.Clean(lvl) }
      end
    end
  end

  for _, item in ipairs(list) do
    local rec = ensureQuest(item.questID)
    if type(item.title) == "string" and item.title ~= "" and not rec.title then rec.title = item.title end
    if type(item.level) == "number" and item.level > 0 and not rec.level then rec.level = item.level end
    if loc.zone and loc.zone ~= "" and not rec.zone then rec.zone = loc.zone end
    if fac then rec.faction = (rec.faction and rec.faction ~= fac) and "C" or fac end
    rec.start = rec.start or { mapID = loc.mapID, x = round4(loc.x), y = round4(loc.y), npc = npc }
  end
end

function D.OnQuestLogUpdate()
  if not (API.GetQuestObjectives and Luna.state.quests and Luna.state.quests.list) then return end
  local inInst = isInInstanceNow()
  local loc = not inInst and API.GetLocation() or nil
  local canRecordSpot = loc and loc.mapID and loc.x and loc.y

  for _, q in ipairs(Luna.state.quests.list) do
    local qid = q.questID
    if qid then
      local list = API.GetQuestObjectives(qid)
      if list then
        local prev = objProgress[qid]
        if not prev then
          prev = {}
          for i, o in ipairs(list) do
            prev[i] = o.numFulfilled or (o.finished and 1 or 0)
          end
          objProgress[qid] = prev
        else
          local advancedIdx = {}
          for i, o in ipairs(list) do
            local cur = o.numFulfilled or (o.finished and 1 or 0)
            if cur > (prev[i] or 0) then advancedIdx[#advancedIdx + 1] = i end
            prev[i] = cur
          end
          if #advancedIdx > 0 and canRecordSpot then
            local rec = ensureQuest(qid)
            if q.title and not rec.title then rec.title = q.title end
            if q.level and q.level > 0 and not rec.level then rec.level = q.level end
            if q.zone and q.zone ~= "" and not rec.zone then rec.zone = q.zone end
            rec.objs = rec.objs or {}
            for _, objIdx in ipairs(advancedIdx) do
              if #rec.objs >= MAX_OBJ_SPOTS then break end
              local farEnough = true
              for _, p in ipairs(rec.objs) do
                if p.mapID == loc.mapID and p.obj == objIdx and math.abs(p.x - loc.x) < OBJ_MIN_SEP and math.abs(p.y - loc.y) < OBJ_MIN_SEP then
                  farEnough = false
                  break
                end
              end
              if farEnough then
                rec.objs[#rec.objs + 1] = { mapID = loc.mapID, x = round4(loc.x), y = round4(loc.y), obj = objIdx }
              end
            end
          end
        end
      end
    end
  end
end

---------------------------------------------------------------------------
-- Query fallbacks (when QuestieDB isn't installed or misses a quest)
---------------------------------------------------------------------------
function D.LocateStarter(questID)
  local rec = questID and store().quests[questID]
  if not (rec and rec.start and rec.start.mapID) then return nil end
  local s = rec.start
  return {
    mapID = s.mapID,
    x = s.x,
    y = s.y,
    source = "LunaDB quest giver" .. (s.npc and (": " .. s.npc) or ""),
  }
end

function D.LocateFinisher(questID)
  local rec = questID and store().quests[questID]
  if not (rec and rec.finish and rec.finish.mapID) then return nil end
  local f = rec.finish
  return {
    mapID = f.mapID,
    x = f.x,
    y = f.y,
    source = "LunaDB turn-in" .. (f.npc and (": " .. f.npc) or ""),
  }
end

function D.LocateQuest(q)
  if not (q and q.questID) then return nil end
  if q.isComplete then return D.LocateFinisher(q.questID) end
  local rec = store().quests[q.questID]
  if not (rec and rec.objs and #rec.objs > 0) then return nil end
  local finishedObj, hasDone, hasOpen = {}, false, false
  local list = API.GetQuestObjectives and API.GetQuestObjectives(q.questID)
  if list then
    for i, o in ipairs(list) do
      if o.finished then
        finishedObj[i] = true
        hasDone = true
      else
        hasOpen = true
      end
    end
  end
  local pw = Luna.Locate and Luna.Locate.PlayerWorld and Luna.Locate.PlayerWorld()
  local best, bestD
  for _, pt in ipairs(rec.objs) do
    local skip = (pt.obj and finishedObj[pt.obj]) or (not pt.obj and hasDone and hasOpen)
    if not skip then
      local d = pw and Luna.Locate.DistanceFrom and Luna.Locate.DistanceFrom(pw, pt)
      if not best or (d and (not bestD or d < bestD)) then
        best, bestD = pt, d
      end
    end
  end
  if not best then return nil end
  return { mapID = best.mapID, x = best.x, y = best.y, source = "LunaDB objective" }
end

function D.NextInChain(questID)
  local rec = questID and store().quests[questID]
  local nid = rec and rec.next
  if type(nid) ~= "number" or nid <= 0 or isQuestCompleted(nid) then return nil end
  local nRec = store().quests[nid]
  return nid, (nRec and nRec.title) or ("Quest " .. nid)
end

-- Native standalone pickup list (C_QuestLine + LunaDB starters) used when QuestieDB is absent.
function D.NativeAvailable()
  local now = GetTime()
  if (now - nativeCacheTime) < NATIVE_CACHE_TTL and #nativeCache > 0 then
    return nativeCache
  end
  nativeCacheTime = now

  local inLog = {}
  for _, q in ipairs((Luna.state.quests and Luna.state.quests.list) or {}) do
    if q.questID then inLog[q.questID] = true end
  end

  local list, seen = {}, {}
  local lvl = (Luna.state.char and Luna.state.char.level) or 1
  local fac = Luna.state.char and Luna.state.char.factionCode
  local loc = Luna.state.char and Luna.state.char.loc

  -- Scan current map + up to 6 level-appropriate zones from Data\Zones.lua via C_QuestLine
  if C_QuestLine and C_QuestLine.GetAvailableQuestLines then
    local mapIDs, seenMaps = {}, {}
    local function queueMap(m)
      if m and not seenMaps[m] then
        seenMaps[m] = true
        mapIDs[#mapIDs + 1] = m
      end
    end
    queueMap(loc and loc.mapID)
    for zName, z in pairs(Luna.Data.Zones or {}) do
      if #mapIDs >= 7 then break end
      if (z.faction == "C" or z.faction == fac) and lvl >= (z.min - 2) and lvl <= (z.max + 2) then
        queueMap(Luna.Locate and Luna.Locate.MapIDForZone and Luna.Locate.MapIDForZone(zName))
      end
    end

    for _, mapID in ipairs(mapIDs) do
      local ok, lines = pcall(C_QuestLine.GetAvailableQuestLines, mapID)
      if ok and type(lines) == "table" then
        local zName = Luna.Locate and Luna.Locate.MapName and Luna.Locate.MapName(mapID) or "?"
        for _, info in ipairs(lines) do
          local qid = API.Clean(info.questID)
          local x, y = API.Clean(info.x), API.Clean(info.y)
          local hidden = API.Clean(info.isHidden)
          local daily = API.Clean(info.isDaily)
          if type(qid) == "number" and qid > 0 and x and y and not hidden and not daily
             and not inLog[qid] and not seen[qid] and not isQuestCompleted(qid) then
            local rec = store().quests[qid]
            seen[qid] = true
            list[#list + 1] = {
              questID = qid,
              level = (rec and rec.level) or lvl,
              title = API.Clean(info.questName) or (rec and rec.title) or ("Quest " .. qid),
              zone = zName,
              target = { mapID = mapID, x = x, y = y, source = "client map" },
            }
          end
        end
      end
    end
  end

  -- Supplement with LunaDB starters recorded on same faction / within level window
  local green = API.GetQuestGreenRange and API.GetQuestGreenRange() or 8
  for qid, rec in pairs(store().quests) do
    if type(qid) == "number" and rec.start and rec.start.mapID and not inLog[qid] and not seen[qid]
       and factionMatches(rec.faction) and not isQuestCompleted(qid) then
      local ql = rec.level or lvl
      if ql <= lvl + 4 and ql >= lvl - green then
        seen[qid] = true
        list[#list + 1] = {
          questID = qid,
          level = ql,
          title = rec.title or ("Quest " .. qid),
          zone = rec.zone or (Luna.Locate and Luna.Locate.MapName and Luna.Locate.MapName(rec.start.mapID)) or "?",
          target = {
            mapID = rec.start.mapID,
            x = rec.start.x,
            y = rec.start.y,
            source = "LunaDB quest giver" .. (rec.start.npc and (": " .. rec.start.npc) or ""),
          },
        }
      end
    end
  end

  nativeCache = list
  return nativeCache
end

function D.AvailablePickups()
  if Luna.Questie and Luna.Questie.ready then
    return Luna.Questie.available or {}
  end
  return D.NativeAvailable()
end

---------------------------------------------------------------------------
-- Inspection & export
---------------------------------------------------------------------------
function D.Count()
  local total, starters, finishers, objs = 0, 0, 0, 0
  for _, rec in pairs(store().quests) do
    total = total + 1
    if rec.start then starters = starters + 1 end
    if rec.finish then finishers = finishers + 1 end
    if rec.objs and #rec.objs > 0 then objs = objs + 1 end
  end
  return total, starters, finishers, objs
end

function D.StatusText()
  local total, s, f, o = D.Count()
  return ("%d quests recorded (%d starters, %d turn-ins, %d objectives)"):format(total, s, f, o)
end

local function quoteLua(s)
  return ("%q"):format(tostring(s))
end

function D.ExportText()
  local ids = {}
  local quests = store().quests
  for id in pairs(quests) do
    if type(id) == "number" then ids[#ids + 1] = id end
  end
  table.sort(ids)
  if #ids == 0 then
    return "-- LunaDB clean-room quest data: no quests recorded yet."
  end
  local out = { "-- LunaDB clean-room quest data (" .. #ids .. " quests)", "LunaDB_RecordedQuests = {" }
  for _, id in ipairs(ids) do
    local r = quests[id]
    local fields = {}
    if r.title then fields[#fields + 1] = "title = " .. quoteLua(r.title) end
    if r.level then fields[#fields + 1] = "level = " .. r.level end
    if r.zone then fields[#fields + 1] = "zone = " .. quoteLua(r.zone) end
    if r.faction then fields[#fields + 1] = "faction = " .. quoteLua(r.faction) end
    if r.next then fields[#fields + 1] = "next = " .. r.next end
    if r.start and r.start.mapID then
      fields[#fields + 1] = ("start = { mapID = %d, x = %.4f, y = %.4f%s }"):format(
        r.start.mapID, r.start.x, r.start.y, r.start.npc and (", npc = " .. quoteLua(r.start.npc)) or "")
    end
    if r.finish and r.finish.mapID then
      fields[#fields + 1] = ("finish = { mapID = %d, x = %.4f, y = %.4f%s }"):format(
        r.finish.mapID, r.finish.x, r.finish.y, r.finish.npc and (", npc = " .. quoteLua(r.finish.npc)) or "")
    end
    if r.objs and #r.objs > 0 then
      local pts = {}
      for _, p in ipairs(r.objs) do
        pts[#pts + 1] = ("{ %d, %.4f, %.4f }"):format(p.mapID, p.x, p.y)
      end
      fields[#fields + 1] = "objs = { " .. table.concat(pts, ", ") .. " }"
    end
    out[#out + 1] = ("  [%d] = { %s },"):format(id, table.concat(fields, ", "))
  end
  out[#out + 1] = "}"
  return table.concat(out, "\n")
end
