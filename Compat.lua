--[[ Luna - Compat.lua
  "Compatibility layer". WoW: Forever is vanilla content on the MODERN client,
  so some game functions exist in their old (Classic) form, some in their new
  (C_Something.Function) form, and some values may be "secret" (addons can't
  read them). Every game call that might fail goes through here, wrapped in
  pcall, so the rest of the addon never has to worry about it.

  /luna debug shows which of these APIs your client actually has.
]]
local _, Luna = ...
local API = {}
Luna.API = API

---------------------------------------------------------------------------
-- Secret values: on restricted modern clients some values are "secret" and
-- comparing them or doing math on them throws an error. We treat them as unknown.
---------------------------------------------------------------------------
function API.IsSecret(v)
  if issecretvalue then
    local ok, res = pcall(issecretvalue, v)
    return (ok and res) and true or false
  end
  return false
end

-- Returns v if it's safe to use, otherwise nil.
function API.Clean(v)
  if API.IsSecret(v) then return nil end
  return v
end

-- Calls fn(...) safely; returns its first result as a plain boolean.
local function pcallBool(fn, ...)
  if not fn then return false end
  local ok, res = pcall(fn, ...)
  return (ok and res and res ~= 0) and true or false
end

---------------------------------------------------------------------------
-- Addons
---------------------------------------------------------------------------
function API.IsAddOnLoaded(name)
  local fn = (C_AddOns and C_AddOns.IsAddOnLoaded) or IsAddOnLoaded
  return pcallBool(fn, name)
end

-- Why isn't an addon loaded? Returns e.g. "MISSING", "DISABLED", or nil.
function API.AddOnReason(name)
  local fn = (C_AddOns and C_AddOns.GetAddOnInfo) or GetAddOnInfo
  if not fn then return nil end
  local ok, _, _, _, _, reason = pcall(fn, name)
  if ok then return reason end
  return nil
end

---------------------------------------------------------------------------
-- Where am I?
---------------------------------------------------------------------------
local CONTINENT_TYPE = (Enum and Enum.UIMapType and Enum.UIMapType.Continent) or 2

function API.GetLocation()
  local loc = {}
  loc.zone = API.Clean(GetRealZoneText and GetRealZoneText()) or ""
  loc.subzone = API.Clean(GetSubZoneText and GetSubZoneText()) or ""

  if C_Map and C_Map.GetBestMapForUnit then
    local ok, mapID = pcall(C_Map.GetBestMapForUnit, "player")
    if ok then loc.mapID = API.Clean(mapID) end
  end

  if loc.mapID and C_Map then
    -- Map position (0..1 on the zone map). Can be nil inside instances.
    if C_Map.GetPlayerMapPosition then
      local ok, pos = pcall(C_Map.GetPlayerMapPosition, loc.mapID, "player")
      if ok and pos and pos.GetXY then
        local ok2, x, y = pcall(pos.GetXY, pos)
        if ok2 then loc.x, loc.y = API.Clean(x), API.Clean(y) end
      end
    end
    -- Walk up the map tree until we find the continent (Kalimdor / Eastern Kingdoms).
    if C_Map.GetMapInfo then
      local id = loc.mapID
      for _ = 1, 10 do
        local ok, info = pcall(C_Map.GetMapInfo, id)
        if not ok or not info then break end
        if info.mapType == CONTINENT_TYPE then loc.continent = info.name; break end
        if not info.parentMapID or info.parentMapID == 0 then break end
        id = info.parentMapID
      end
    end
  end
  return loc
end

---------------------------------------------------------------------------
-- Quest log. Returns: list of quests, number of collapsed headers, which API was used.
-- Each quest: { title, level, questID, header (= zone name usually),
--               isComplete, isFailed, suggestedGroup, index }
---------------------------------------------------------------------------
function API.GetQuestLog()
  local quests, collapsed, header = {}, 0, nil

  if C_QuestLog and C_QuestLog.GetInfo and C_QuestLog.GetNumQuestLogEntries then
    -- Modern API
    local ok, n = pcall(C_QuestLog.GetNumQuestLogEntries)
    n = (ok and API.Clean(n)) or 0
    for i = 1, n do
      local ok2, info = pcall(C_QuestLog.GetInfo, i)
      if ok2 and info then
        if info.isHeader then
          header = info.title
          if info.isCollapsed then collapsed = collapsed + 1 end
        elseif not info.isHidden then
          quests[#quests + 1] = {
            title = info.title, level = API.Clean(info.level), questID = info.questID,
            header = header, suggestedGroup = API.Clean(info.suggestedGroup) or 0, index = i,
            isComplete = info.questID and pcallBool(C_QuestLog.IsComplete, info.questID) or false,
            isFailed = info.questID and pcallBool(C_QuestLog.IsFailed, info.questID) or false,
          }
        end
      end
    end
    return quests, collapsed, "C_QuestLog.GetInfo"

  elseif GetNumQuestLogEntries and GetQuestLogTitle then
    -- Classic API
    local ok, n = pcall(GetNumQuestLogEntries)
    n = (ok and API.Clean(n)) or 0
    for i = 1, n do
      local ok2, title, level, suggestedGroup, isHeader, isCollapsed, isComplete, _, questID = pcall(GetQuestLogTitle, i)
      if ok2 and title then
        if isHeader then
          header = title
          if isCollapsed then collapsed = collapsed + 1 end
        else
          quests[#quests + 1] = {
            title = title, level = API.Clean(level), questID = questID,
            header = header, suggestedGroup = API.Clean(suggestedGroup) or 0, index = i,
            isComplete = (isComplete == 1 or isComplete == true),
            isFailed = (isComplete == -1),
          }
        end
      end
    end
    return quests, collapsed, "GetQuestLogTitle"
  end

  return quests, 0, "none"
end

-- How many levels below you a quest still counts as green (game's own value).
function API.GetQuestGreenRange()
  if GetQuestGreenRange then
    local ok, r = pcall(GetQuestGreenRange)
    if ok and API.Clean(r) then return r end
  end
  if UnitQuestTrivialLevelRange then
    local ok, r = pcall(UnitQuestTrivialLevelRange, "player")
    if ok and API.Clean(r) then return r end
  end
  return 4 -- fallback: "green = 3-4 levels below me"
end

---------------------------------------------------------------------------
-- Bags, talents, items, skills
---------------------------------------------------------------------------
-- Returns free, total slots in normal bags (ignores ammo/soul/herb bags). nil if unknown.
function API.GetBagSpace()
  local getFree = (C_Container and C_Container.GetContainerNumFreeSlots) or GetContainerNumFreeSlots
  local getNum = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
  if not getFree or not getNum then return nil, nil end
  local free, total = 0, 0
  for bag = 0, 4 do
    local ok, f, family = pcall(getFree, bag)
    local ok2, n = pcall(getNum, bag)
    f, n = ok and API.Clean(f), ok2 and API.Clean(n)
    if f and n and (family == nil or family == 0) then
      free, total = free + f, total + n
    end
  end
  return free, total
end

-- Scans bags (0..4) for items that start an unaccepted, uncompleted quest
-- ("This Item Begins a Quest", e.g. Illegible Recipe).
function API.GetBagQuestStarters()
  local getNum = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
  local getQuest = (C_Container and C_Container.GetContainerItemQuestInfo) or GetContainerItemQuestInfo
  local getInfo = C_Container and C_Container.GetContainerItemInfo
  if not (getNum and getQuest) then return {} end

  local found, seen = {}, {}
  for bag = 0, 4 do
    local okN, slots = pcall(getNum, bag)
    slots = okN and API.Clean(slots) or 0
    for slot = 1, slots do
      local qid, isActive
      if C_Container and C_Container.GetContainerItemQuestInfo then
        local okQ, qi = pcall(getQuest, bag, slot)
        if okQ and type(qi) == "table" then
          qid = API.Clean(qi.questID)
          isActive = API.Clean(qi.isActive)
        end
      else
        local okQ, _, id, active = pcall(getQuest, bag, slot)
        if okQ then
          qid = API.Clean(id)
          isActive = API.Clean(active)
        end
      end
      if type(qid) == "number" and qid > 0 and not isActive and not seen[qid] then
        local skip = false
        if C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted then
          local okC, done = pcall(C_QuestLog.IsQuestFlaggedCompleted, qid)
          if okC and API.Clean(done) then skip = true end
        elseif IsQuestFlaggedCompleted then
          local okC, done = pcall(IsQuestFlaggedCompleted, qid)
          if okC and API.Clean(done) then skip = true end
        end
        if not skip and C_QuestLog and C_QuestLog.IsOnQuest then
          local okO, onQ = pcall(C_QuestLog.IsOnQuest, qid)
          if okO and API.Clean(onQ) then skip = true end
        end
        if not skip then
          seen[qid] = true
          local itemID, itemName
          if getInfo then
            local okI, info = pcall(getInfo, bag, slot)
            if okI and type(info) == "table" then
              itemID = API.Clean(info.itemID)
              itemName = API.Clean(info.itemName)
            end
          elseif GetContainerItemID then
            local okI, id = pcall(GetContainerItemID, bag, slot)
            itemID = okI and API.Clean(id) or nil
          end
          if (not itemName or itemName == "") and itemID then
            if C_Item and C_Item.GetItemNameByID then
              local okM, n = pcall(C_Item.GetItemNameByID, itemID)
              itemName = okM and API.Clean(n) or nil
            elseif GetItemInfo then
              local okM, n = pcall(GetItemInfo, itemID)
              itemName = okM and API.Clean(n) or nil
            end
          end
          found[#found + 1] = {
            questID = qid, itemID = itemID, itemName = itemName, bag = bag, slot = slot,
          }
        end
      end
    end
  end
  return found
end

-- Unspent talent points, or nil if this client doesn't tell us.
function API.GetUnspentTalentPoints()
  if UnitCharacterPoints then
    local ok, pts = pcall(UnitCharacterPoints, "player")
    if ok then return API.Clean(pts) end
  end
  if GetUnspentTalentPoints then
    local ok, pts = pcall(GetUnspentTalentPoints)
    if ok then return API.Clean(pts) end
  end
  return nil
end

-- Safe wrapper around C_QuestLog.GetQuestObjectives(questID).
-- Returns a clean list of { text, type, finished, numRequired, numFulfilled }, or nil.
function API.GetQuestObjectives(questID)
  if not (questID and C_QuestLog and C_QuestLog.GetQuestObjectives) then return nil end
  local ok, list = pcall(C_QuestLog.GetQuestObjectives, questID)
  if not ok or type(list) ~= "table" then return nil end
  local out = {}
  for _, o in ipairs(list) do
    out[#out + 1] = {
      text = API.Clean(o.text),
      type = API.Clean(o.type),
      finished = API.Clean(o.finished) and true or false,
      numRequired = API.Clean(o.numRequired),
      numFulfilled = API.Clean(o.numFulfilled),
    }
  end
  return out
end

-- Lowest durability percentage (0..100 integer) across equipped items with durability, or nil.
function API.GetLowestDurability()
  if not GetInventoryItemDurability then return nil end
  local lowest
  for slot = 1, 18 do
    local ok, cur, max = pcall(GetInventoryItemDurability, slot)
    cur = ok and API.Clean(cur) or nil
    max = ok and API.Clean(max) or nil
    if type(cur) == "number" and type(max) == "number" and max > 0 then
      local pct = math.floor((cur / max) * 100 + 0.5)
      if not lowest or pct < lowest then lowest = pct end
    end
  end
  return lowest
end

-- Basic info about an item link. nil if the game hasn't loaded the item yet.
function API.GetItemBasics(link)
  local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  if not getInfo then return nil end
  local ok, name, _, quality, ilvl, minLevel, _, subType, _, equipLoc, _, _, classID, subclassID = pcall(getInfo, link)
  if not ok or not name then return nil end
  -- "Effective" item level, if the client supports it.
  local getDetailed = (C_Item and C_Item.GetDetailedItemLevelInfo) or GetDetailedItemLevelInfo
  if getDetailed then
    local ok2, eff = pcall(getDetailed, link)
    if ok2 and API.Clean(eff) then ilvl = eff end
  end
  return {
    name = name, link = link, quality = quality, ilvl = API.Clean(ilvl), minLevel = minLevel,
    subType = subType, equipLoc = equipLoc, classID = classID, subclassID = subclassID,
  }
end

-- Your skills (weapon skills etc.) as  skills["Swords"] = { rank = 45, max = 75 }.
-- Returns nil if this client has no Classic-style skill list.
-- Second return is true if any skill header is collapsed (hidden skills).
function API.GetSkills()
  if not (GetNumSkillLines and GetSkillLineInfo) then return nil, false end
  local ok, n = pcall(GetNumSkillLines)
  if not ok or not API.Clean(n) then return nil, false end
  local skills, collapsed = {}, false
  for i = 1, n do
    local ok2, name, isHeader, isExpanded, rank, _, _, maxRank = pcall(GetSkillLineInfo, i)
    if ok2 and name then
      if isHeader then
        if not isExpanded then collapsed = true end
      else
        skills[name] = { rank = API.Clean(rank) or 0, max = API.Clean(maxRank) or 0 }
      end
    end
  end
  return skills, collapsed
end

local getItemCountFn = (C_Item and C_Item.GetItemCount) or GetItemCount
function API.GetItemCount(itemID)
  if not itemID or not getItemCountFn then return 0 end
  local ok, n = pcall(getItemCountFn, itemID)
  n = ok and API.Clean(n) or 0
  return type(n) == "number" and n or 0
end

local itemUseCache = {}
function API.GetItemUseText(itemID)
  if not itemID then return nil end
  local cached = itemUseCache[itemID]
  if cached ~= nil then return cached or nil end
  if not (C_TooltipInfo and C_TooltipInfo.GetItemByID) then return nil end
  local ok, info = pcall(C_TooltipInfo.GetItemByID, itemID)
  if not ok or type(info) ~= "table" or type(info.lines) ~= "table" or #info.lines == 0 then
    return nil
  end
  for _, line in ipairs(info.lines) do
    local txt = API.Clean(line and line.leftText)
    if type(txt) == "string" then
      local useBody = txt:match("^[Uu]se:%s*(.+)$")
      if useBody and useBody ~= "" then
        useBody = useBody:gsub("%s+", " "):match("^%s*(.-)%s*$")
        itemUseCache[itemID] = useBody
        return useBody
      end
    end
  end
  itemUseCache[itemID] = false
  return nil
end

-- Client build info for /luna debug and /luna errors.
function API.BuildString()
  local ok, version, build, _, toc = pcall(GetBuildInfo)
  if not ok then return "unknown build" end
  return ("client %s (build %s), interface number %s"):format(tostring(version), tostring(build), tostring(toc))
end

-- Which game functions exist on this client? Shown in /luna debug so we know
-- what Phase 2/3 can rely on.
function API.Report()
  local function has(v) return v and "yes" or "NO" end
  return {
    "GetQuestLogTitle (classic quest log): " .. has(GetQuestLogTitle),
    "C_QuestLog.GetInfo (modern quest log): " .. has(C_QuestLog and C_QuestLog.GetInfo),
    "GetSkillLineInfo (weapon skills): " .. has(GetSkillLineInfo),
    "UnitCharacterPoints (talent points): " .. has(UnitCharacterPoints),
    "C_Map.GetPlayerMapPosition: " .. has(C_Map and C_Map.GetPlayerMapPosition),
    "C_Map.SetUserWaypoint (built-in pin): " .. has(C_Map and C_Map.SetUserWaypoint),
    "C_Container: " .. has(C_Container),
    "issecretvalue (secret values): " .. has(issecretvalue),
    "GetQuestGreenRange: " .. has(GetQuestGreenRange),
    "-- Phase 2/3 probes --",
    "C_QuestLog.GetQuestsOnMap (quest markers): " .. has(C_QuestLog and C_QuestLog.GetQuestsOnMap),
    "C_QuestLog.GetNextWaypoint: " .. has(C_QuestLog and C_QuestLog.GetNextWaypoint),
    "C_SuperTrack.SetSuperTrackedQuestID: " .. has(C_SuperTrack and C_SuperTrack.SetSuperTrackedQuestID),
    "C_Map.GetWorldPosFromMapPos (distances): " .. has(C_Map and C_Map.GetWorldPosFromMapPos),
    "C_Map.GetMapChildrenInfo (zone index): " .. has(C_Map and C_Map.GetMapChildrenInfo),
    "C_Navigation.GetDistance: " .. has(C_Navigation and C_Navigation.GetDistance),
    "GetPlayerFacing (own arrow): " .. has(GetPlayerFacing),
    "C_TaxiMap.GetTaxiNodesForMap (flight paths): " .. has(C_TaxiMap and C_TaxiMap.GetTaxiNodesForMap),
    "GetNumSkillLines: " .. has(GetNumSkillLines),
    "GetNumTalentTabs: " .. has(GetNumTalentTabs),
    "GetTalentTabInfo: " .. has(GetTalentTabInfo),
    "C_ClassTalents: " .. has(C_ClassTalents),
    "UnitQuestTrivialLevelRange: " .. has(UnitQuestTrivialLevelRange),
    "GetQuestDifficultyColor: " .. has(GetQuestDifficultyColor),
    "AcceptQuest / CompleteQuest (auto quests): " .. has(AcceptQuest) .. " / " .. has(CompleteQuest),
    "C_QuestLine.GetAvailableQuestLines (map '!' givers): " .. has(C_QuestLine and C_QuestLine.GetAvailableQuestLines),
    "C_TaskQuest / C_AreaPoiInfo: " .. has(C_TaskQuest) .. " / " .. has(C_AreaPoiInfo),
    "C_GossipInfo.GetAvailableQuests (NPC check): " .. has(C_GossipInfo and C_GossipInfo.GetAvailableQuests),
  }
end
