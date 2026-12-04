--[[ Luna - AutoQuest.lua
  Optional automation when you talk to a quest NPC. Both are OFF by default:
    * Auto turn-in : hands in finished quests for you. If the quest lets you
                     CHOOSE a reward, Luna stops and lets you pick.
    * Auto accept  : accepts quests the NPC offers, except ones you told Luna
                     to skip and red ones (5+ levels above you).
  Hold SHIFT while talking to an NPC to pause both for that conversation.
  Turn them on/off: right-click the minimap button, or /luna auto turnin | accept

  Every game function is checked before use and called through pcall, so a
  function this client doesn't have just means "do nothing", never an error.
  These are ordinary (non-protected) quest functions; no secure frames touched.
]]
local _, Luna = ...
local A = {}
Luna.Auto = A

-- Calls a global or C_ function if it exists. Returns ok, results...
local function try(fn, ...)
  if type(fn) ~= "function" then return false end
  return pcall(fn, ...)
end

local function paused() return IsShiftKeyDown and IsShiftKeyDown() end

local function tooHard(level)
  return level and level > 0 and Luna.QuestColor(level, Luna.state.char.level or 1) == "red"
end

local function wanted(questID, level)
  if questID and Luna.Questie.IsBlocked(questID) then return false end -- you skipped it / NPC check
  if questID and Luna.Steps and Luna.Steps.IsSessionSkipped and Luna.Steps.IsSessionSkipped(questID) then return false end
  if questID and Luna.Steps and Luna.Steps.TediousSkipReason then
    local title = Luna.Questie and Luna.Questie.QuestTitle and Luna.Questie.QuestTitle(questID)
    if Luna.Steps.TediousSkipReason(questID, title) then return false end
  end
  return not tooHard(level)
end

---------------------------------------------------------------------------
-- Talking to an NPC with a list of quests (two window styles exist).
-- We pick ONE quest per event; the game shows the list again afterwards,
-- which fires the event again for the next one.
---------------------------------------------------------------------------
local function onGossip()
  local G = C_GossipInfo
  if not G then return end
  if Luna.db.autoTurnIn then
    local ok, list = try(G.GetActiveQuests)
    if ok and type(list) == "table" then
      for _, q in ipairs(list) do
        if q.isComplete and q.questID then try(G.SelectActiveQuest, q.questID); return end
      end
    end
  end
  if Luna.db.autoAccept then
    local ok, list = try(G.GetAvailableQuests)
    if ok and type(list) == "table" then
      for _, q in ipairs(list) do
        if q.questID and wanted(q.questID, q.questLevel) then try(G.SelectAvailableQuest, q.questID); return end
      end
    end
  end
end

-- Older "greeting" window (some NPCs and objects use it).
local function onGreeting()
  if Luna.db.autoTurnIn then
    local ok, n = try(GetNumActiveQuests)
    n = ok and Luna.API.Clean(n) or 0
    for i = 1, n do
      local okT, _, isComplete = try(GetActiveTitle, i)
      if okT and isComplete then try(SelectActiveQuest, i); return end
    end
  end
  if Luna.db.autoAccept then
    local ok, n = try(GetNumAvailableQuests)
    n = ok and Luna.API.Clean(n) or 0
    for i = 1, n do
      local qid, qlvl
      if GetAvailableQuestInfo then
        local okI, _, _, _, _, id = try(GetAvailableQuestInfo, i)
        if okI then qid = Luna.API.Clean(id) end
      end
      if GetAvailableLevel then
        local okL, lvl = try(GetAvailableLevel, i)
        if okL then qlvl = Luna.API.Clean(lvl) end
      end
      if wanted(qid, qlvl) then try(SelectAvailableQuest, i); return end
    end
  end
end

-- The "accept this quest?" window.
local function onDetail()
  if not Luna.db.autoAccept then return end
  local ok, id = try(GetQuestID)
  id = ok and Luna.API.Clean(id) or nil
  local qlvl = id and Luna.Questie and Luna.Questie.QuestLevel and Luna.Questie.QuestLevel(id)
  if not qlvl and id and C_QuestLog and C_QuestLog.GetQuestDifficultyLevel then
    local okL, lvl = try(C_QuestLog.GetQuestDifficultyLevel, id)
    if okL then qlvl = Luna.API.Clean(lvl) end
  end
  if not wanted(id, qlvl) then return end
  try(AcceptQuest)
end

-- "Do you have the items?" window: hand in if it's finished and costs no gold.
local function onProgress()
  if not Luna.db.autoTurnIn then return end
  local okC, completable = try(IsQuestCompletable)
  completable = okC and Luna.API.Clean(completable)
  if not completable then return end
  local okM, money = try(GetQuestMoneyToGet)
  money = okM and Luna.API.Clean(money) or 0
  if type(money) == "number" and money > 0 then return end -- quest costs gold: you decide
  try(CompleteQuest)
end

-- Reward window: take it if there's nothing to choose.
local function onComplete()
  if not Luna.db.autoTurnIn then return end
  local ok, choices = try(GetNumQuestChoices)
  if not ok then return end
  choices = Luna.API.Clean(choices) or 0
  if type(choices) == "number" and choices > 1 then
    Luna.Print("Pick your reward - Luna doesn't choose for you.")
    return
  end
  try(GetQuestReward, (choices == 1) and 1 or nil)
end

local HANDLERS = {
  GOSSIP_SHOW = onGossip, QUEST_GREETING = onGreeting, QUEST_DETAIL = onDetail,
  QUEST_PROGRESS = onProgress, QUEST_COMPLETE = onComplete,
}
A.EVENTS = { "QUEST_DETAIL", "QUEST_PROGRESS", "QUEST_COMPLETE" } -- (gossip/greeting registered in Core)

function A.OnEvent(event)
  if not (Luna.db.autoTurnIn or Luna.db.autoAccept) or paused() then return end
  local h = HANDLERS[event]
  if h then h() end
end

local function formatMoney(copper)
  if GetCoinTextureString then
    local ok, s = pcall(GetCoinTextureString, copper)
    if ok and type(s) == "string" then return s end
  end
  local g = math.floor(copper / 10000)
  local s = math.floor((copper % 10000) / 100)
  local c = copper % 100
  local parts = {}
  if g > 0 then parts[#parts + 1] = g .. "g" end
  if s > 0 or g > 0 then parts[#parts + 1] = s .. "s" end
  parts[#parts + 1] = c .. "c"
  return table.concat(parts, " ")
end

-- MERCHANT_SHOW: optionally sell grey (Poor) junk items. Hold Shift to pause.
function A.OnMerchant()
  if not Luna.db.autoSellJunk or paused() or Luna.inCombat then return end
  local getNum = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
  local useItem = (C_Container and C_Container.UseContainerItem) or UseContainerItem
  local getInfo = C_Container and C_Container.GetContainerItemInfo
  local getItem = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  if not (getNum and useItem and getItem) then return end
  local sold, copper = 0, 0
  for bag = 0, 4 do
    local okN, slots = pcall(getNum, bag)
    slots = okN and Luna.API.Clean(slots) or 0
    for slot = 1, slots do
      local link, count, quality, noValue
      if getInfo then
        local okI, info = pcall(getInfo, bag, slot)
        if okI and type(info) == "table" then
          link = Luna.API.Clean(info.hyperlink)
          count = Luna.API.Clean(info.stackCount) or 1
          quality = Luna.API.Clean(info.quality)
          noValue = Luna.API.Clean(info.hasNoValue)
        end
      elseif GetContainerItemInfo then
        local okI, _, cnt, _, q, _, _, itemLink, _, noval = pcall(GetContainerItemInfo, bag, slot)
        if okI then
          link = Luna.API.Clean(itemLink)
          count = Luna.API.Clean(cnt) or 1
          quality = Luna.API.Clean(q)
          noValue = Luna.API.Clean(noval)
        end
      end
      if link and quality == 0 and not noValue then
        local okP, _, _, _, _, _, _, _, _, _, _, sellPrice = pcall(getItem, link)
        sellPrice = okP and Luna.API.Clean(sellPrice) or 0
        if sellPrice and sellPrice > 0 then
          pcall(useItem, bag, slot)
          sold = sold + count
          copper = copper + sellPrice * count
        end
      end
    end
  end
  if sold > 0 then
    Luna.Print(("Sold %d grey item(s) for %s."):format(sold, formatMoney(copper)))
  end
end

---------------------------------------------------------------------------
-- Settings
---------------------------------------------------------------------------
function A.Set(which, on)
  if which == "turnin" then Luna.db.autoTurnIn = on and true or false
  elseif which == "accept" then Luna.db.autoAccept = on and true or false
  elseif which == "junk" then Luna.db.autoSellJunk = on and true or false end
  Luna.Print(("Auto turn-in: %s  |  Auto accept: %s  |  Auto-sell junk: %s  (hold Shift to pause)"):format(
    Luna.db.autoTurnIn and "|cff40ff40ON|r" or "OFF",
    Luna.db.autoAccept and "|cff40ff40ON|r" or "OFF",
    Luna.db.autoSellJunk and "|cff40ff40ON|r" or "OFF"))
end
function A.Toggle(which)
  local cur = (which == "turnin" and Luna.db.autoTurnIn)
    or (which == "accept" and Luna.db.autoAccept)
    or (which == "junk" and Luna.db.autoSellJunk)
  A.Set(which, not cur)
end

-- For the Report: which of these functions exist on this client.
function A.Report()
  local G = C_GossipInfo or {}
  local function has(f) return type(f) == "function" and "yes" or "NO" end
  return ("gossip Active/SelectActive/Available/SelectAvailable: %s/%s/%s/%s | greeting: %s/%s/%s | IsQuestCompletable %s, GetQuestMoneyToGet %s, GetNumQuestChoices %s, GetQuestReward %s, GetQuestID %s"):format(
    has(G.GetActiveQuests), has(G.SelectActiveQuest), has(G.GetAvailableQuests), has(G.SelectAvailableQuest),
    has(GetNumActiveQuests), has(GetActiveTitle), has(SelectActiveQuest),
    has(IsQuestCompletable), has(GetQuestMoneyToGet), has(GetNumQuestChoices), has(GetQuestReward), has(GetQuestID))
end
