--[[ Luna - Prep.lua
  "Before you head out" reminders:
    * TRAINER  - new class spells to learn
    * SHOPPING - quest items you can buy (Auction House / vendor) instead
                 of farming them: an instant objective

  Trainer: there's no way to ask the game "do I have spells to learn?"
  without a trainer window open. So Luna LEARNS it at your class trainer:
  every time you open the trainer it notes
    - how many spells you could learn right then,
    - the lowest level of the spells you can't learn yet (= when to come back),
    - WHERE the trainer stands (so Luna can route you there).
  The reminder appears when you reach that level. Never visited a trainer
  with Luna? Then Luna doesn't remind you (it doesn't guess).

  In a town (resting) the reminders show in the panel; when the trainer is in
  the zone you're in, "Train" also becomes the first step with the arrow on
  the trainer. Skip on that step = remind me next level.

  Shopping: see the "Shopping list" section below. At the Auction House the
  full list is printed in chat.

  Game functions used (all standard; each is checked before use):
  GetNumTrainerServices, GetTrainerServiceInfo, GetTrainerServiceLevelReq,
  IsTradeskillTrainer, C_Item.GetItemCount (or GetItemCount), IsResting.
]]
local _, Luna = ...
local P = {}
Luna.Prep = P

local API = Luna.API

local function charKey()
  return (UnitName("player") or "?") .. "-" .. (GetRealmName and GetRealmName() or "?")
end

local function store()
  Luna.db.prep = Luna.db.prep or {}
  local key = charKey()
  Luna.db.prep[key] = Luna.db.prep[key] or {}
  return Luna.db.prep[key]
end

local function level() return Luna.state.char.level or 1 end

---------------------------------------------------------------------------
-- Trainer
---------------------------------------------------------------------------
local function trainersTable(s)
  s.trainers = s.trainers or {}
  if s.trainer and s.trainer.zone and not s.trainers[s.trainer.zone] then
    s.trainers[s.trainer.zone] = s.trainer
  end
  return s.trainers
end

local weaponSkillSet
local function isNonClassService(name)
  if type(name) ~= "string" then return false end
  if not weaponSkillSet then
    weaponSkillSet = {}
    for _, v in pairs((Luna.Scan and Luna.Scan.WEAPON_SKILL) or {}) do
      weaponSkillSet[v:lower()] = true
    end
  end
  local low = name:lower()
  return weaponSkillSet[low] or low:find("riding", 1, true) ~= nil
end

-- TRAINER_SHOW / TRAINER_UPDATE: read the trainer window.
function P.OnTrainer()
  if not (GetNumTrainerServices and GetTrainerServiceInfo) then return end
  if IsTradeskillTrainer then
    local ok, isTrade = pcall(IsTradeskillTrainer)
    if ok and isTrade then return end -- a profession trainer, not your class trainer
  end
  local okN, n = pcall(GetNumTrainerServices)
  n = okN and API.Clean(n) or 0
  if n == 0 then return end
  local avail, nextLevel, lvl = 0, nil, level()
  local namedCount, nonClassCount = 0, 0
  for i = 1, n do
    local ok, name, _, category = pcall(GetTrainerServiceInfo, i)
    if ok and name then
      namedCount = namedCount + 1
      if isNonClassService(name) then nonClassCount = nonClassCount + 1 end
      if category == "available" then
        avail = avail + 1
      elseif category == "unavailable" and GetTrainerServiceLevelReq then
        local ok2, req = pcall(GetTrainerServiceLevelReq, i)
        req = ok2 and API.Clean(req) or nil
        if req and req > lvl and (not nextLevel or req < nextLevel) then nextLevel = req end
      end
    end
  end
  if namedCount > 0 and nonClassCount == namedCount then return end -- weapon master or riding trainer
  local s = store()
  s.visitedAt = lvl
  s.available = avail
  s.nextLevel = nextLevel
  local here = API.GetLocation()
  if here.mapID and here.x and here.zone and here.zone ~= "" then
    local t = { mapID = here.mapID, x = here.x, y = here.y, zone = here.zone,
                name = UnitName and UnitName("npc") or nil }
    trainersTable(s)[here.zone] = t
    s.trainer = t
  end
  Luna.Debug("trainer:", avail, "to learn now, next at", tostring(nextLevel))
end

function P.SnoozeTrain()
  store().snoozeLevel = level()
  Luna.Print("OK - Luna reminds you about the trainer again next level.")
  Luna.RequestRefresh("train snooze")
end

-- The spellbook: modern clients list spells you haven't learned yet
-- ("future spells") with the level you can learn them at. If this client
-- does that, Luna knows about new spells WITHOUT a trainer visit.
-- Returns: learnable now, lowest future level, how many future spells seen, API used.
function P.ScanSpellbook()
  local lvl = level()
  local getLevel = GetSpellLevelLearned or (C_Spell and C_Spell.GetSpellLevelLearned)
  local now, nextL, seen, api = 0, nil, 0, "none"
  local function count(spellID)
    seen = seen + 1
    if not (getLevel and spellID) then return end
    local ok, L = pcall(getLevel, spellID)
    L = ok and API.Clean(L) or nil
    if not L or L <= 0 then return end
    if L <= lvl then now = now + 1
    elseif not nextL or L < nextL then nextL = L end
  end
  local SB = C_SpellBook
  if SB and SB.GetNumSpellBookSkillLines and SB.GetSpellBookSkillLineInfo and SB.GetSpellBookItemInfo then
    api = "C_SpellBook"
    local bank = (Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player) or 0
    local future = Enum and Enum.SpellBookItemType and Enum.SpellBookItemType.FutureSpell
    local okN, nLines = pcall(SB.GetNumSpellBookSkillLines)
    for line = 1, (okN and API.Clean(nLines) or 0) do
      local ok, info = pcall(SB.GetSpellBookSkillLineInfo, line)
      if ok and info and not info.shouldHide and not (info.offSpecID and info.offSpecID ~= 0) then
        local first = (info.itemIndexOffset or 0) + 1
        for i = first, first + (info.numSpellBookItems or 0) - 1 do
          local ok2, item = pcall(SB.GetSpellBookItemInfo, i, bank)
          if ok2 and item and future and item.itemType == future then count(item.spellID or item.actionID) end
        end
      end
    end
  elseif GetNumSpellTabs and GetSpellTabInfo and GetSpellBookItemInfo then
    api = "spell tabs"
    local okN, nTabs = pcall(GetNumSpellTabs)
    for tab = 1, (okN and API.Clean(nTabs) or 0) do
      local ok, _, _, offset, num = pcall(GetSpellTabInfo, tab)
      if ok and offset and num then
        for i = offset + 1, offset + num do
          local ok2, kind, id = pcall(GetSpellBookItemInfo, i, BOOKTYPE_SPELL or "spell")
          if ok2 and kind == "FUTURESPELL" then count(id) end
        end
      end
    end
  end
  P.spellbook = { now = now, nextLevel = nextL, seen = seen, api = api }
  return P.spellbook
end

-- Spells waiting at the trainer? Returns a short reason, or nil.
function P.TrainerDue()
  local s = store()
  local lvl = level()
  if s.snoozeLevel and s.snoozeLevel >= lvl then return nil end
  -- 1) The spellbook knows (best: no visit needed).
  local sb = P.spellbook or P.ScanSpellbook()
  if sb and sb.seen > 0 then
    if sb.now > 0 then return ("%d new spell(s) to learn"):format(sb.now) end
    return nil
  end
  -- 2) What Luna saw at your last trainer visit.
  if not s.visitedAt then return nil end
  if s.visitedAt == lvl and (s.available or 0) > 0 then
    return ("%d spell(s) you haven't learned"):format(s.available) -- left without training (gold?)
  end
  if s.nextLevel and lvl >= s.nextLevel then
    return ("new spells at level %d"):format(s.nextLevel)
  end
  -- The trainer didn't list future spells (its "unavailable" filter was off):
  -- most classes get something new every 2 levels, so look again then.
  if not s.nextLevel and lvl >= s.visitedAt + 2 then
    return ("probably new spells (last visit at level %d)"):format(s.visitedAt)
  end
  return nil
end

function P.Trainer(zone)
  local s = store()
  local trainers = trainersTable(s)
  if zone and trainers[zone] then return trainers[zone] end
  local here = API.GetLocation()
  if here and here.zone and trainers[here.zone] then return trainers[here.zone] end
  return s.trainer
end

-- A "Train" step for the front of the route: only in a town (resting) in the
-- same zone as a remembered trainer, so it never pulls you out of a questing zone.
function P.TrainStep()
  local why = P.TrainerDue()
  if not why then return nil end
  if not (IsResting and IsResting()) then return nil end
  local here = API.GetLocation()
  if not here.zone or here.zone == "" then return nil end
  local t = trainersTable(store())[here.zone]
  if not t then return nil end
  local s = {
    kind = "train", bonus = 0, sameContinent = true,
    quest = { title = "Class trainer", zone = t.zone },
    text = "|cff66ccffTrain:|r " .. why .. (t.name and (" (" .. t.name .. ")") or ""),
    target = { mapID = t.mapID, x = t.x, y = t.y, source = "your class trainer" },
    note = "Skip = remind me next level",
  }
  s.distance, s.sameContinent = Luna.Locate.DistanceFrom(Luna.Locate.PlayerWorld(), s.target)
  return s
end

---------------------------------------------------------------------------
-- Shopping list: quest items you can BUY instead of farming
---------------------------------------------------------------------------
-- Some quests ask for items that other players sell on the Auction House
-- (cloth, herbs, spider silk...) or that a vendor sells. Buying them turns a
-- 20-minute farm into an instant turn-in.
--
-- Which quests: the ones in your log, plus the ones you can pick up in the
-- zone Luna recommends. QuestieDB says which items each quest needs
-- (Luna.Questie.QuestItems); quest-only items (soulbound, "Quest Item")
-- can't be traded, so they're left out.
-- How many: for quests in your log the game's own progress line says it
-- ("Silk Cloth: 3/10" -> 7 more). For quests not picked up yet the number
-- isn't known: the item is listed without one, unless you already carry some.

local function itemCount(itemID)
  local f = (C_Item and C_Item.GetItemCount) or GetItemCount
  if not f then return 0 end
  local ok, n = pcall(f, itemID)
  return ok and API.Clean(n) or 0
end

-- The game's progress for an item objective of a quest in your log:
-- returns how many more you need (0 = done), or nil if not found.
local function stillNeeded(questID, itemName)
  if not (C_QuestLog and C_QuestLog.GetQuestObjectives and itemName) then return nil end
  local ok, list = pcall(C_QuestLog.GetQuestObjectives, questID)
  if not ok or type(list) ~= "table" then return nil end
  for _, o in ipairs(list) do
    local text = API.Clean(o.text)
    if type(text) == "string" and text:find(itemName, 1, true) then
      if API.Clean(o.finished) then return 0 end
      local req, have = API.Clean(o.numRequired), API.Clean(o.numFulfilled)
      if type(req) == "number" and type(have) == "number" then return math.max(0, req - have) end
      return nil
    end
  end
  return nil
end

local function ahPrice(itemID)
  local a = rawget(_G, "Auctionator")
  local fn = a and a.API and a.API.v1 and a.API.v1.GetAuctionPriceByItemID
  if not fn then return nil end
  local ok, copper = pcall(fn, "Luna", itemID)
  copper = ok and API.Clean(copper) or nil
  if type(copper) == "number" and copper > 0 then return copper end
  return nil
end

local function formatCopper(c)
  if type(c) ~= "number" or c <= 0 then return nil end
  local g = math.floor(c / 10000)
  local s = math.floor((c % 10000) / 100)
  local cp = c % 100
  if g > 0 then return s > 0 and ("%dg %ds"):format(g, s) or ("%dg"):format(g) end
  if s > 0 then return ("%ds"):format(s) end
  return ("%dc"):format(cp)
end

local TAG_RANK = { log = 1, pickup = 2, chain = 3 }

-- Returns a list of { itemID, name, link, need, est, have, vendor, price, tag,
-- quests = {titles} }. `opts` can be nil, a zone name string, or { zone, zoneOnly }.
function P.ShoppingList(opts)
  local B = Luna.Questie
  if not (B and B.ready and B.QuestItems) then return {} end
  if type(opts) == "string" then opts = { zone = opts, zoneOnly = true } end
  opts = opts or {}
  local zoneOnly = opts.zoneOnly and true or false
  local top = Luna.Ranking and Luna.Ranking.TopZone and Luna.Ranking.TopZone()
  local targetZone = opts.zone or (top and top.name)
  local targetLower = targetZone and targetZone:lower() or nil

  local byItem, order = {}, {}
  local function add(questID, title, inLog, tag)
    for _, it in ipairs(B.QuestItems(questID) or {}) do
      local need, est, have
      if inLog then
        need = stillNeeded(questID, it.name)
      else
        local cnt = itemCount(it.itemID)
        if cnt > 0 then have = cnt end
        if it.est and it.est > 0 then
          if cnt >= it.est then
            need = 0 -- already carrying enough in bags
          else
            est = it.est - cnt
          end
        end
      end
      if need ~= 0 then
        local e = byItem[it.itemID]
        if not e then
          e = {
            itemID = it.itemID,
            name = it.name,
            link = it.link,
            vendor = it.vendor,
            price = (not it.vendor) and ahPrice(it.itemID) or nil,
            tag = tag or (inLog and "log" or "pickup"),
            quests = {},
            questSet = {},
          }
          byItem[it.itemID] = e
          order[#order + 1] = e
        elseif tag and TAG_RANK[tag] and TAG_RANK[tag] < (TAG_RANK[e.tag] or 9) then
          e.tag = tag
        end
        if need then e.need = (e.need or 0) + need end
        if est then e.est = (e.est or 0) + est end
        if have and not e.have then e.have = have end
        local qTitle = title or ("Quest " .. questID)
        if not e.questSet[qTitle] then
          e.questSet[qTitle] = true
          e.quests[#e.quests + 1] = qTitle
        end
      end
    end
  end

  local skipped = {}
  for _, k in ipairs(Luna.state.skipped or {}) do
    if k.quest and k.quest.questID then skipped[k.quest.questID] = true end
  end

  -- 1) Quests in your log (all eligible when not zoneOnly, or matching zoneOnly).
  local inLog = {}
  for _, q in ipairs(Luna.state.quests.list or {}) do
    if q.questID then
      inLog[q.questID] = true
      local zoneMatch = not zoneOnly or not targetLower or (q.zone and q.zone:lower() == targetLower)
      if not zoneMatch and zoneOnly and targetLower and Luna.Locate and Luna.Locate.ForQuest then
        local t = Luna.Locate.ForQuest(q)
        if t and t.mapID and (Luna.Locate.MapName(t.mapID) or ""):lower() == targetLower then
          zoneMatch = true
        end
      end
      if zoneMatch and not q.isComplete and not q.isFailed and not skipped[q.questID]
         and not (B.IsProfessionQuest and B.IsProfessionQuest(q.questID)) then
        add(q.questID, q.title, true, "log")
      end
    end
  end

  -- 2) Zone pickups + follow-up chain item quests in the target zone.
  local style = Luna.db and Luna.db.questStyle or "Balanced"
  local prioClass = not (Luna.db and Luna.db.prioritizeClassQuests == false)
  if targetLower then
    local seenQ = {}
    local zoneList = B.zoneBuyQuests and B.zoneBuyQuests[targetLower]
    for _, a in ipairs(zoneList or {}) do
      seenQ[a.questID] = true
      local okSkip = not B.IsBlocked(a.questID)
        and not (Luna.Steps and Luna.Steps.IsSessionSkipped and Luna.Steps.IsSessionSkipped(a.questID))
      if not inLog[a.questID] and okSkip then
        local color = Luna.PlanColor(a.level)
        local wanted = color == "yellow" or color == "orange"
          or (style == "Balanced" and color == "green")
          or (style == "Every Quest" and (color == "green" or color == "grey"))
          or (prioClass and a.isClass and color ~= "red")
        if wanted then
          add(a.questID, a.title, false, a.isChain and "chain" or "pickup")
        end
      end
    end
    for _, a in ipairs(B.available or {}) do
      if not seenQ[a.questID] and not inLog[a.questID] and a.zone and a.zone:lower() == targetLower then
        local okSkip = not B.IsBlocked(a.questID)
          and not (Luna.Steps and Luna.Steps.IsSessionSkipped and Luna.Steps.IsSessionSkipped(a.questID))
        if okSkip then
          local color = Luna.PlanColor(a.level)
          local wanted = color == "yellow"
            or (style == "Balanced" and color == "green")
            or (style == "Every Quest" and (color == "green" or color == "grey"))
            or (((prioClass and a.isClass) or a.dungeonChain) and color ~= "orange" and color ~= "red")
          if wanted then
            add(a.questID, a.title, false, "pickup")
          end
        end
      end
    end
  end

  table.sort(order, function(a, b)
    local ra, rb = TAG_RANK[a.tag] or 9, TAG_RANK[b.tag] or 9
    if ra ~= rb then return ra < rb end
    local qa, qb = a.need or a.est or 0, b.need or b.est or 0
    if qa ~= qb then return qa > qb end
    return (a.name or "") < (b.name or "")
  end)
  return order
end

-- "1 Frost Oil (~45s)" / "~1 Gyrochronatom [chain]" / "2 Spider's Silk (vendor)"
local function itemText(e, useLink)
  local qty = e.need and (e.need .. " ") or (e.est and ("~" .. e.est .. " ") or "")
  local haveTxt = (not e.need and not e.est and e.have and e.have > 0) and (" (have %d)"):format(e.have) or ""
  local tagTxt = (e.tag == "chain") and " |cffb48cff[chain]|r" or ""
  local srcTxt = ""
  if e.vendor then
    srcTxt = " |cff88dd88(vendor)|r"
  elseif e.price then
    local pStr = formatCopper(e.price)
    if pStr then
      local unitNote = ((e.need or e.est or 1) > 1) and (pStr .. " ea") or pStr
      srcTxt = " |cffffd100(~" .. unitNote .. ")|r"
    end
  end
  return qty .. ((useLink and e.link) or e.name or ("item " .. e.itemID)) .. haveTxt .. srcTxt .. tagTxt
end
P.ItemText = itemText

function P.PrintItemLink(e)
  if not e then return end
  Luna.Print("  " .. itemText(e, true) .. "  |cff888888- " .. table.concat(e.quests, ", ") .. "|r")
end

local function resolveZoneName(query)
  if type(query) ~= "string" or query == "" then return nil end
  local q = query:lower()
  if Luna.Ranking and Luna.Ranking.FindZone then
    local z = Luna.Ranking.FindZone(query)
    if z then return z end
  end
  local B = Luna.Questie
  for zk, list in pairs(B and B.zoneBuyQuests or {}) do
    if zk == q or zk:find(q, 1, true) then
      return (list[1] and list[1].zone) or query
    end
  end
  return query
end

function P.PrintShoppingList(zoneQuery)
  local zName = resolveZoneName(zoneQuery)
  local list = zName and P.ShoppingList({ zone = zName, zoneOnly = true }) or P.ShoppingList()
  if #list == 0 then
    Luna.Print(zName and ("No AH / vendor quest items found for " .. zName .. ".")
      or "No AH / vendor quest items needed right now.")
    return
  end
  if zName then
    Luna.Print(("AH / Vendor buys for %s (Shift-click item to search AH):"):format(zName))
  else
    local top = Luna.Ranking and Luna.Ranking.TopZone and Luna.Ranking.TopZone()
    Luna.Print(("AH / Vendor buys%s (Shift-click item to search AH):"):format(
      top and top.name and (" (log + " .. top.name .. ")") or ""))
  end
  for _, e in ipairs(list) do
    P.PrintItemLink(e)
  end
end

function P.ZonesForShopping()
  local out, seen = {}, {}
  local function consider(zName)
    if type(zName) ~= "string" or zName == "" then return end
    local zk = zName:lower()
    if seen[zk] then return end
    seen[zk] = true
    local list = P.ShoppingList({ zone = zName, zoneOnly = true })
    if #list > 0 then
      out[#out + 1] = { name = zName, count = #list }
    end
  end
  for _, r in ipairs(Luna.state.ranking or {}) do
    if #out >= 10 then break end
    consider(r.name)
  end
  local B = Luna.Questie
  for _, list in pairs(B and B.zoneBuyQuests or {}) do
    if #out >= 10 then break end
    if list[1] and list[1].zone then consider(list[1].zone) end
  end
  return out
end

-- AUCTION_HOUSE_SHOW: print the full shopping list in chat (links can be
-- shift-clicked into the Auction House search box).
function P.OnAuctionHouse()
  local list = P.ShoppingList()
  if #list == 0 then return end
  Luna.Print("Shopping list - buying these finishes quest objectives instantly (Shift-click to search AH):")
  for _, e in ipairs(list) do
    P.PrintItemLink(e)
  end
end

---------------------------------------------------------------------------
-- For the panel and the report
---------------------------------------------------------------------------
-- One alert line, or nil. Only in a town (resting): that's where the
-- trainer and the Auction House are; out questing it would just nag.
-- The shopping list shows EVERY item, one per line with its quest, so you
-- can read it off while the Auction House is open:
--   Prep: train (...)
--   Buy for quests:
--     3 Silk Cloth - Items of Some Consequence
--     1 Bronze Tube (vendor) - Look to the Stars
function P.AlertText()
  if not (IsResting and IsResting()) then return nil end
  local lines = {}
  local dur = Luna.state.gear and Luna.state.gear.minDurability
  if dur and dur <= 30 then
    lines[#lines + 1] = ("|cffff8040Repair:|r gear at %d%% durability"):format(dur)
  end
  local due = P.TrainerDue()
  if due then
    local t = P.Trainer()
    lines[#lines + 1] = "|cff66ccffPrep:|r train (" .. due .. (t and t.zone and (", " .. t.zone) or "") .. ")"
  end
  local list = P.ShoppingList()
  if #list > 0 then
    lines[#lines + 1] = "|cff66ccffBuy for quests:|r"
    local shown = math.min(6, #list)
    for i = 1, shown do
      local e = list[i]
      lines[#lines + 1] = "  " .. itemText(e) .. " |cff888888- " .. table.concat(e.quests, ", ") .. "|r"
    end
    if #list > shown then
      lines[#lines + 1] = ("  |cff888888... +%d more (/luna buy)|r"):format(#list - shown)
    end
  end
  if #lines == 0 then return nil end
  return table.concat(lines, "\n")
end

function P.ReportLine()
  local s = store()
  local sb = P.ScanSpellbook()
  local t = P.Trainer()
  local trainer = s.visitedAt
    and ("last visit at level %d (%d to learn then), next new spells at level %s, trainer in %s"):format(
      s.visitedAt, s.available or 0, tostring(s.nextLevel or "?"), t and t.zone or "?")
    or "never opened with Luna"
  local shop = {}
  for _, e in ipairs(P.ShoppingList()) do
    shop[#shop + 1] = itemText(e) .. " for " .. table.concat(e.quests, " + ")
  end
  local B = Luna.Questie
  return ("Prep: trainer %s | spellbook (%s): %d future spells, %d learnable now, next at level %s | due: %s\nPrep: shopping list: %s | item checks: %s"):format(
    trainer, sb.api, sb.seen, sb.now, tostring(sb.nextLevel or "?"), tostring(P.TrainerDue() or "no"),
    #shop > 0 and table.concat(shop, "; ") or "nothing to buy",
    B and B.ItemCheckStats and B.ItemCheckStats() or "?")
end
