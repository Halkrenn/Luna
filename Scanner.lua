--[[ Luna - Scanner.lua
  Reads your character: level, XP, rested, class/race/faction, location,
  bag space, talent points, equipped gear (+ weapon skill check) and quest log.
  Results go into Luna.state so the ranking and the panel can use them.
]]
local _, Luna = ...
local API = Luna.API
local Scan = {}
Luna.Scan = Scan

---------------------------------------------------------------------------
-- Quest colors (same rule as the game):
--   red    = 5+ levels above you
--   orange = 3-4 above
--   yellow = within 2 levels
--   green  = 3+ below, down to the game's "green range" (4 at low level,
--            grows at higher levels; we ask the game for its real value)
--   grey   = below that (almost no XP)
---------------------------------------------------------------------------
Luna.COLOR_CODES = {
  red = "|cffff2020", orange = "|cffff8040", yellow = "|cffffff00",
  green = "|cff40c040", grey = "|cff808080",
}

function Luna.QuestColor(questLevel, playerLevel)
  if not questLevel or not playerLevel or questLevel <= 0 then return "yellow" end -- unknown/scaling quest
  local diff = questLevel - playerLevel
  if diff >= 5 then return "red"
  elseif diff >= 3 then return "orange"
  elseif diff >= -2 then return "yellow"
  elseif -diff <= API.GetQuestGreenRange() then return "green"
  end
  return "grey"
end

---------------------------------------------------------------------------
-- Character
---------------------------------------------------------------------------
function Scan.Character()
  local c = Luna.state.char
  c.level = API.Clean(UnitLevel("player")) or c.level or 1
  c.xp = API.Clean(UnitXP("player")) or 0
  c.xpMax = API.Clean(UnitXPMax("player")) or 1
  c.rested = API.Clean(GetXPExhaustion and GetXPExhaustion()) or 0
  c.className, c.classFile = UnitClass("player")
  c.race = UnitRace("player")
  c.faction = UnitFactionGroup("player")
  c.factionCode = (c.faction == "Alliance" and "A") or (c.faction == "Horde" and "H") or "?"
  c.loc = API.GetLocation()
  c.bagFree, c.bagTotal = API.GetBagSpace()
  c.talentPoints = API.GetUnspentTalentPoints()
end

---------------------------------------------------------------------------
-- Gear
---------------------------------------------------------------------------
-- Equipment slots we care about (shirt = 4 and tabard = 19 are skipped).
Scan.SLOTS = {
  { id = 1, name = "Head" },      { id = 2, name = "Neck" },      { id = 3, name = "Shoulder" },
  { id = 15, name = "Back" },     { id = 5, name = "Chest" },     { id = 9, name = "Wrist" },
  { id = 10, name = "Hands" },    { id = 6, name = "Waist" },     { id = 7, name = "Legs" },
  { id = 8, name = "Feet" },      { id = 11, name = "Ring 1" },   { id = 12, name = "Ring 2" },
  { id = 13, name = "Trinket 1" },{ id = 14, name = "Trinket 2" },
  { id = 16, name = "Main Hand" },{ id = 17, name = "Off Hand" }, { id = 18, name = "Ranged" },
}

-- Weapon sub-type ID -> name of the skill in your Skills tab (English client).
-- Item class 2 = weapons. Fishing poles (20) and misc (14) have no skill check.
Scan.WEAPON_SKILL = {
  [0] = "Axes", [1] = "Two-Handed Axes", [2] = "Bows", [3] = "Guns",
  [4] = "Maces", [5] = "Two-Handed Maces", [6] = "Polearms", [7] = "Swords",
  [8] = "Two-Handed Swords", [10] = "Staves", [13] = "Fist Weapons",
  [15] = "Daggers", [16] = "Thrown", [18] = "Crossbows", [19] = "Wands",
}

-- Skill is "much lower than your level" if it's more than this many points
-- below the max for your level (max = level x 5). Edit to taste.
Scan.SKILL_LOW_MARGIN = 25

local CASTER_CLASSES = { MAGE = true, PRIEST = true, WARLOCK = true }

local function checkWeaponSkill(g, info, skills, skillsCollapsed, level)
  local cls = Luna.state.char and Luna.state.char.classFile
  if cls == "DRUID" then return end
  if CASTER_CLASSES[cls] and info.subclassID ~= 19 then return end -- casters only care about Wands (19)

  local skillName = Scan.WEAPON_SKILL[info.subclassID]
  if not skillName then return end
  info.weaponSkill = skillName
  if not skills then return end -- this client has no Classic-style skill list

  local s = skills[skillName]
  if not s then
    if skillsCollapsed then
      g.warnings[#g.warnings + 1] = ("%s: can't see your %s skill - expand all headers in the Skills tab."):format(info.slot, skillName)
    else
      g.warnings[#g.warnings + 1] = ("%s (%s): you have NOT learned %s! Visit a weapon master."):format(info.slot, info.name, skillName)
    end
    return
  end

  local cap = (s.max and s.max > 0) and s.max or (level * 5)
  info.skillRank, info.skillCap = s.rank, cap
  if s.rank < cap - Scan.SKILL_LOW_MARGIN then
    g.warnings[#g.warnings + 1] = ("%s: %s skill is %d / %d - you'll miss a lot. Train it on easy mobs."):format(info.slot, skillName, s.rank, cap)
  end
end

function Scan.Gear()
  local level = Luna.state.char.level or 1
  local g = { items = {}, empty = {}, warnings = {}, pending = false }
  local skills, skillsCollapsed = API.GetSkills()
  g.skillsReadable = skills ~= nil
  local sum, count, mainIs2H = 0, 0, false

  for _, slot in ipairs(Scan.SLOTS) do
    local link = GetInventoryItemLink("player", slot.id)
    if link then
      local info = API.GetItemBasics(link)
      if info then
        info.slot = slot.name
        g.items[slot.id] = info
        if info.ilvl then sum, count = sum + info.ilvl, count + 1 end
        if slot.id == 16 and info.equipLoc == "INVTYPE_2HWEAPON" then mainIs2H = true end
        if info.classID == 2 then checkWeaponSkill(g, info, skills, skillsCollapsed, level) end
      else
        g.pending = true -- game hasn't loaded this item yet; we'll retry automatically
      end
    elseif not (slot.id == 17 and mainIs2H) then -- off hand is "empty" on purpose with a 2-hander
      g.empty[#g.empty + 1] = slot.name
    end
  end

  g.avgIlvl = (count > 0) and (sum / count) or nil
  g.minDurability = API.GetLowestDurability()
  Luna.state.gear = g
end

---------------------------------------------------------------------------
-- Quest log
---------------------------------------------------------------------------
-- Turns a quest-log header into a zone name from Data/Zones.lua.
--   "Wetlands" -> Wetlands,  "Excavation Site: Wetlands" -> Wetlands.
-- Returns nil for headers that aren't zones (class names, professions, dungeons).
local zoneLower -- lower-case name -> proper name, built on first use
function Luna.ZoneForHeader(header)
  if not header then return nil end
  if not zoneLower then
    zoneLower = {}
    for name in pairs(Luna.Data.Zones) do zoneLower[name:lower()] = name end
  end
  local h = header:lower()
  if zoneLower[h] then return zoneLower[h] end
  local after = h:match(":%s*(.+)$")
  if after and zoneLower[after] then return zoneLower[after] end
  local bestName, bestLen = nil, 0
  for low, name in pairs(zoneLower) do
    if #low > bestLen and h:find(low, 1, true) then
      bestName, bestLen = name, #low
    end
  end
  return bestName
end

function Scan.Quests()
  local level = Luna.state.char.level or 1
  local prevComplete = {}
  for _, pq in ipairs((Luna.state.quests and Luna.state.quests.list) or {}) do
    if pq.questID then prevComplete[pq.questID] = pq.isComplete and true or false end
  end
  local hasPrev = next(prevComplete) ~= nil
  local list, collapsed, source = API.GetQuestLog()
  local qs = {
    list = list, collapsedHeaders = collapsed, source = source,
    byZone = {}, -- lower-case header name -> list of quests
    counts = { red = 0, orange = 0, yellow = 0, green = 0, grey = 0 },
    complete = 0, group = 0,
  }
  for _, q in ipairs(list) do
    q.color = Luna.QuestColor(q.level, level)
    qs.counts[q.color] = qs.counts[q.color] + 1
    if q.isComplete then
      qs.complete = qs.complete + 1
      if hasPrev and q.questID and prevComplete[q.questID] == false and Luna.Tuning and Luna.Tuning.OnQuestEvent then
        Luna.SafeCall("Tuning complete", Luna.Tuning.OnQuestEvent, "completed", q.questID, q.title)
      end
    end
    if (q.suggestedGroup or 0) > 1 then q.isGroup = true; qs.group = qs.group + 1 end
    q.zone = Luna.ZoneForHeader(q.header) or q.header or "?"
    local key = q.zone:lower()
    qs.byZone[key] = qs.byZone[key] or {}
    table.insert(qs.byZone[key], q)
  end
  Luna.state.quests = qs
end

-- Run every scan. Each one is protected separately, so one failing doesn't stop the others.
function Scan.All()
  Luna.SafeCall("Scan.Character", Scan.Character)
  Luna.SafeCall("Scan.Gear", Scan.Gear)
  Luna.SafeCall("Scan.Quests", Scan.Quests)
end
