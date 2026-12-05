--[[ Luna - Core.lua
  This is the "brain stem" of the addon. It:
    * creates the shared table (Luna) that every other file adds to
    * loads your saved settings (SavedVariables: LunaDB)
    * listens to game events and asks for a refresh (throttled, never every frame)
    * catches errors so they go to /luna errors instead of popping up on screen
]]

-- Every .lua file listed in the .toc receives two values: the addon's folder
-- name, and a private table shared by all files of this addon. We call it Luna.
local ADDON_NAME, Luna = ...
_G.Luna = Luna -- also reachable in-game with /dump Luna.state (handy for debugging)

Luna.VERSION = "0.9.14-beta"
Luna.REPO_URL = "https://github.com/Halkrenn/Luna"
Luna.ISSUES_URL = "https://github.com/Halkrenn/Luna/issues/new"

-- Everything we've learned about your character lives here (filled by Scanner.lua).
Luna.state = { char = {}, gear = {}, quests = { list = {}, byZone = {}, counts = {} }, ranking = {} }
Luna.inCombat = false

-- Default settings. Anything missing from your saved settings is copied from here.
Luna.DEFAULTS = {
  panel = { shown = true, point = "CENTER", relPoint = "CENTER", x = 0, y = 200, scale = 1.1, width = 340, showSteps = false },
  minimap = { show = true, angle = 200 },  -- minimap button: visible, position around the edge
  arrow = true,            -- WaypointUI / map pin follows your next step (saved on/off)
  -- Luna's own on-screen arrow (Arrow.lua); x/y saved when dragged.
  -- style: nav / chevron / dart / classic, size: 48 / 64 / 84 (see Arrow.lua)
  arrowFrame = { show = true, style = "nav", size = 64, textSize = 100 },
  debug = false,
  devMode = false,         -- /luna dev: reveals diagnostics, tuning, errors, and LunaDB recorder in Menu
  questStyle = "Balanced", -- Fastest / Balanced / Every Quest (used from Phase 2 on)
  difficulty = "Normal",   -- Relaxed / Normal / Push: plan 2 levels lower / as-is / 2 higher
  routeMode = "Planned",   -- Planned (1-60 level-by-level chapters) or Dynamic (best zone by score)
  autoAccept = false,      -- Phase 3, OFF by default
  autoTurnIn = false,      -- Phase 3, OFF by default
  autoSellJunk = false,    -- Phase 3, OFF by default
  mapRoute = true,         -- numbered route pins on the World Map
  prioritizeClassQuests = true, -- prioritize class quests even when green/grey or in another zone
  errors = {},
}

---------------------------------------------------------------------------
-- Chat output helpers
---------------------------------------------------------------------------
local PREFIX = "|cffb48cffLuna|r: "

-- Luna.Print("a", 1, true) -> "Luna: a 1 true"
function Luna.Print(...)
  local parts = {}
  for i = 1, select("#", ...) do
    parts[#parts + 1] = tostring((select(i, ...)))
  end
  DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. table.concat(parts, " "))
end

-- Only prints when /luna debug is turned on.
function Luna.Debug(...)
  if Luna.db and Luna.db.debug then
    Luna.Print("|cff888888[debug]|r", ...)
  end
end

---------------------------------------------------------------------------
-- Error catching. Any function run through Luna.SafeCall that crashes is
-- logged (last 30 errors) instead of breaking the addon. /luna errors shows them.
---------------------------------------------------------------------------
Luna._earlyErrors = {} -- errors that happen before saved settings are loaded

function Luna.LogError(where, msg)
  local list = (Luna.db and Luna.db.errors) or Luna._earlyErrors
  list[#list + 1] = date("%Y-%m-%d %H:%M:%S") .. " [" .. tostring(where) .. "] " .. tostring(msg)
  while #list > 30 do table.remove(list, 1) end
  if not Luna._errorWarned then -- only tell you once per session (no spam)
    Luna._errorWarned = true
    Luna.Print("|cffff5555Caught an error.|r Type /luna errors to see it and copy it.")
  end
end

local function errorHandler(err)
  local stack = debugstack and debugstack(3, 8, 0) or ""
  return tostring(err) .. "\n" .. stack
end

-- Runs fn(...) safely. Returns true, result  or  false, nil.
function Luna.SafeCall(where, fn, ...)
  local n, args = select("#", ...), { ... }
  local ok, result = xpcall(function() return fn(unpack(args, 1, n)) end, errorHandler)
  if not ok then
    Luna.LogError(where, result)
    return false, nil
  end
  return true, result
end

---------------------------------------------------------------------------
-- Saved settings
---------------------------------------------------------------------------
-- Copies every default value that is missing in dst (works on nested tables).
local function copyDefaults(src, dst)
  for k, v in pairs(src) do
    if type(v) == "table" then
      if type(dst[k]) ~= "table" then dst[k] = {} end
      copyDefaults(v, dst[k])
    elseif dst[k] == nil then
      dst[k] = v
    end
  end
end

function Luna.InitDB()
  LunaDB = LunaDB or {}
  copyDefaults(Luna.DEFAULTS, LunaDB)
  Luna.db = LunaDB
  for _, e in ipairs(Luna._earlyErrors) do table.insert(Luna.db.errors, e) end
  wipe(Luna._earlyErrors)
end

-- /luna reset
function Luna.ResetDB()
  wipe(LunaDB)
  copyDefaults(Luna.DEFAULTS, LunaDB)
  Luna.db = LunaDB
  if Luna.Panel then Luna.Panel.ApplyScale(); Luna.Panel.RestorePosition(); Luna.Panel.SetShown(true) end
  if Luna.Arrow and Luna.Arrow.Reset then Luna.Arrow.Reset() end
  if Luna.Nav then Luna.Nav.Init() end
  if Luna.MapRoute then Luna.MapRoute.Update() end
  if Luna.Minimap then Luna.Minimap.SetShown(true) end
end

---------------------------------------------------------------------------
-- Refreshing. Many events fire in bursts (QUEST_LOG_UPDATE fires several
-- times in a row), so we wait 0.75 s and then do ONE refresh. No OnUpdate loop.
---------------------------------------------------------------------------
local refreshPending, refreshReason, refreshGen, refreshFast = false, nil, 0, false
local FAST_REASONS = {
  QUEST_TURNED_IN = true, QUEST_ACCEPTED = true,
  ["npc offer"] = true, ["not offered"] = true,
  skip = true, back = true,
}

function Luna.Refresh(reason)
  Luna.Scan.All()
  Luna.SafeCall("Ranking", Luna.Ranking.Compute)
  Luna.SafeCall("Steps", Luna.Steps.Compute)
  if Luna.Tuning and Luna.Tuning.OnStepsComputed then
    Luna.SafeCall("Tuning", Luna.Tuning.OnStepsComputed, Luna.state.steps, reason)
  end
  Luna.SafeCall("Nav", Luna.Nav.OnStepsUpdated)
  if Luna.MapRoute then Luna.SafeCall("MapRoute", Luna.MapRoute.Update) end
  if Luna.Panel then Luna.Panel.Update() end
end

function Luna.RequestRefresh(reason)
  if Luna.inCombat then return end -- paused in combat; we refresh when combat ends
  Luna.Debug("refresh requested by", reason)
  if reason then
    local keepPrev = refreshReason and Luna.Tuning and Luna.Tuning.IsExplicitReason
      and Luna.Tuning.IsExplicitReason(refreshReason)
      and not Luna.Tuning.IsExplicitReason(reason)
    if not keepPrev then refreshReason = reason end
  end
  local wantFast = FAST_REASONS[reason] == true
  if refreshPending and not (wantFast and not refreshFast) then return end
  refreshPending = true
  refreshFast = refreshFast or wantFast
  refreshGen = refreshGen + 1
  local gen = refreshGen
  C_Timer.After(wantFast and 0.15 or 0.75, function()
    if gen ~= refreshGen then return end
    local r = refreshReason
    refreshPending, refreshReason, refreshFast = false, nil, false
    if Luna.inCombat then return end
    Luna.SafeCall("Refresh", Luna.Refresh, r)
  end)
end

---------------------------------------------------------------------------
-- Peer-to-peer version check (guild / group addon messages)
---------------------------------------------------------------------------
local VER_PREFIX = "LunaVer"
local VER_COOLDOWN = 300
local lastVerSent = {}
local notifiedVersion = Luna.VERSION

local function parseVersion(v)
  if type(v) ~= "string" or #v > 24 or not v:match("^%d+%.%d+%.%d+[%-%.%w]*$") then return nil end
  local maj, min, pat, pre = v:match("^(%d+)%.(%d+)%.(%d+)%-?(.*)$")
  return tonumber(maj), tonumber(min), tonumber(pat), pre or ""
end

local function isNewerVersion(candidate, current)
  local a1, a2, a3, ap = parseVersion(candidate)
  local b1, b2, b3, bp = parseVersion(current)
  if not (a1 and b1) then return false end
  if a1 ~= b1 then return a1 > b1 end
  if a2 ~= b2 then return a2 > b2 end
  if a3 ~= b3 then return a3 > b3 end
  if ap == bp then return false end
  if ap == "" then return true end
  if bp == "" then return false end
  local at, an = ap:match("^(.-)(%d*)$")
  local bt, bn = bp:match("^(.-)(%d*)$")
  if at ~= bt then return at > bt end
  if an ~= "" and bn ~= "" then return tonumber(an) > tonumber(bn) end
  return ap > bp
end

local function sendVersion(channel)
  if Luna.inCombat or not channel then return end
  local now = GetTime and GetTime() or 0
  if lastVerSent[channel] and (now - lastVerSent[channel]) < VER_COOLDOWN then return end
  local sendFn = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
  if not sendFn then return end
  lastVerSent[channel] = now
  pcall(sendFn, VER_PREFIX, "V:" .. tostring(Luna.VERSION), channel)
end

function Luna.BroadcastVersion(scope)
  if scope == "all" and IsInGuild and IsInGuild() then
    sendVersion("GUILD")
  end
  if scope == "all" or scope == "group" then
    local ch
    if IsInGroup and LE_PARTY_CATEGORY_INSTANCE and IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then
      ch = "INSTANCE_CHAT"
    elseif IsInRaid and IsInRaid() then
      ch = "RAID"
    elseif IsInGroup and IsInGroup() then
      ch = "PARTY"
    end
    if ch then sendVersion(ch) end
  end
end

local function onVersionMessage(prefix, text, channel)
  local clean = Luna.API and Luna.API.Clean
  if clean then
    prefix, text, channel = clean(prefix), clean(text), clean(channel)
  end
  if prefix ~= VER_PREFIX or type(text) ~= "string" then return end
  local ver = text:match("^V:(.+)$")
  if not ver or not parseVersion(ver) then return end
  if isNewerVersion(ver, notifiedVersion) then
    notifiedVersion = ver
    Luna.state.latestVersion = ver
    Luna.Print(("Version %s is available (you have %s). Please update."):format(ver, Luna.VERSION))
  elseif isNewerVersion(Luna.VERSION, ver)
     and (channel == "GUILD" or channel == "PARTY" or channel == "RAID" or channel == "INSTANCE_CHAT") then
    sendVersion(channel)
  end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local eventFrame = CreateFrame("Frame")

-- Events that mean "something about you changed, re-check things".
local REFRESH_EVENTS = {
  "PLAYER_ENTERING_WORLD", "PLAYER_LEVEL_UP",
  "QUEST_LOG_UPDATE", "ZONE_CHANGED_NEW_AREA", "ZONE_CHANGED", "ZONE_CHANGED_INDOORS",
  "PLAYER_EQUIPMENT_CHANGED", "BAG_UPDATE_DELAYED", "SKILL_LINES_CHANGED",
  "CHARACTER_POINTS_CHANGED", "GET_ITEM_INFO_RECEIVED", "GROUP_ROSTER_UPDATE",
  "QUEST_ACCEPTED", "QUEST_TURNED_IN",
  "SPELLS_CHANGED", -- learned a spell (trainer reminder)
  "PLAYER_CONTROL_GAINED", "PLAYER_CONTROL_LOST", -- e.g. flight started / landed (travel tips)
  "UPDATE_INVENTORY_DURABILITY",
}

-- Registering an event the client doesn't know throws an error on modern
-- clients, so each one is wrapped in pcall. Unknown ones are listed in /luna debug.
Luna.unknownEvents = {}
local function safeRegister(event)
  local ok = pcall(eventFrame.RegisterEvent, eventFrame, event)
  if not ok then Luna.unknownEvents[#Luna.unknownEvents + 1] = event end
end

safeRegister("ADDON_LOADED")
safeRegister("PLAYER_LOGIN")
safeRegister("PLAYER_REGEN_DISABLED") -- entering combat
safeRegister("PLAYER_REGEN_ENABLED")  -- leaving combat
safeRegister("PLAYER_XP_UPDATE")      -- light UI update only (no route recompute)
safeRegister("UPDATE_EXHAUSTION")
safeRegister("GOSSIP_SHOW")           -- talking to an NPC: check which quests it really offers
safeRegister("QUEST_GREETING")
safeRegister("QUEST_DETAIL")          -- auto accept / turn-in windows (AutoQuest.lua, OFF by default)
safeRegister("QUEST_PROGRESS")
safeRegister("QUEST_COMPLETE")
safeRegister("NAME_PLATE_UNIT_ADDED")  -- learn real mob levels (WoW: Forever changed some)
safeRegister("PLAYER_TARGET_CHANGED")
safeRegister("UPDATE_MOUSEOVER_UNIT")
safeRegister("TAXIMAP_OPENED")         -- at a flight master: learn which flight paths you know
safeRegister("UI_INFO_MESSAGE")        -- "New flight path discovered!" when talking to a flight master
safeRegister("TRAINER_SHOW")           -- at your class trainer: learn when new spells come (Prep.lua)
safeRegister("TRAINER_UPDATE")
safeRegister("AUCTION_HOUSE_SHOW")     -- at the Auction House: print the quest shopping list (Prep.lua)
safeRegister("MERCHANT_SHOW")          -- at a vendor: optional auto-sell grey junk (AutoQuest.lua)
safeRegister("CHAT_MSG_ADDON")         -- peer-to-peer version check
for _, e in ipairs(REFRESH_EVENTS) do safeRegister(e) end

function Luna.OnLogin()
  Luna.inCombat = (InCombatLockdown and InCombatLockdown()) or false
  local reg = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix
  if reg then pcall(reg, VER_PREFIX) end
  Luna.Nav.Init() -- arrow back on if it was on last time
  Luna.Panel.Create()
  Luna.SafeCall("on-screen arrow", Luna.Arrow.Create)
  Luna.SafeCall("map route", Luna.MapRoute.Create)
  Luna.SafeCall("minimap button", Luna.Minimap.Create)
  Luna.Questie.CheckOnLogin()
  if Luna.Travel and Luna.Travel.Init then Luna.SafeCall("travel init", Luna.Travel.Init) end
  Luna.Print("v" .. Luna.VERSION .. " loaded. /luna shows the panel, /luna help lists commands.")
  Luna.RequestRefresh("login")
  C_Timer.After(5, function() Luna.SafeCall("version check", Luna.BroadcastVersion, "all") end)
  -- Light 1-second timer that only updates the distance text (not an OnUpdate loop).
  C_Timer.NewTicker(1, function()
    Luna.SafeCall("distance", Luna.Panel.UpdateDistance)
    Luna.SafeCall("arrow check", Luna.Nav.Tick) -- arrived? moved far? (cheap checks)
  end)
end

function Luna.OnEvent(event, arg1, arg2, arg3, arg4)
  if event == "ADDON_LOADED" then
    if arg1 == ADDON_NAME then Luna.InitDB() end
    return
  elseif event == "PLAYER_LOGIN" then
    Luna.OnLogin()
    return
  elseif event == "CHAT_MSG_ADDON" then
    onVersionMessage(arg1, arg2, arg3)
    return
  elseif event == "GROUP_ROSTER_UPDATE" then
    Luna.SafeCall("version check", Luna.BroadcastVersion, "group")
  elseif event == "PLAYER_REGEN_DISABLED" then
    Luna.inCombat = true
    if Luna.Panel then Luna.Panel.Update() end
    return
  elseif event == "PLAYER_REGEN_ENABLED" then
    Luna.inCombat = false
    Luna.RequestRefresh(event)
    return
  elseif event == "PLAYER_XP_UPDATE" or event == "UPDATE_EXHAUSTION" then
    Luna.SafeCall("Scan.Character", Luna.Scan.Character)
    if Luna.Panel then Luna.Panel.Update() end
    return
  elseif event == "ZONE_CHANGED" or event == "ZONE_CHANGED_INDOORS" or event == "ZONE_CHANGED_NEW_AREA" then
    if Luna.Locate and Luna.Locate.OnIndoorsChanged then
      Luna.SafeCall("indoors", Luna.Locate.OnIndoorsChanged)
    end
    if UnitOnTaxi and UnitOnTaxi("player") then return end -- PLAYER_CONTROL_GAINED refreshes on landing
  elseif event == "GET_ITEM_INFO_RECEIVED" then
    -- Fires for ANY item in the game; only care if gear scan or shopping list was waiting.
    local gearPending = Luna.state.gear and Luna.state.gear.pending
    local shopPending = Luna.Questie and Luna.Questie.HasPendingItems and Luna.Questie.HasPendingItems()
    if not (gearPending or shopPending) then return end
  elseif event == "GOSSIP_SHOW" or event == "QUEST_GREETING" then
    Luna.Questie.OnQuestNpc(event)
    if Luna.DataStore then Luna.SafeCall("DataStore npc", Luna.DataStore.OnNpcQuests, event) end
    Luna.SafeCall("auto quest", Luna.Auto.OnEvent, event)
    return
  elseif event == "NAME_PLATE_UNIT_ADDED" or event == "PLAYER_TARGET_CHANGED" or event == "UPDATE_MOUSEOVER_UNIT" then
    -- A mob came into view: remember its real level. Only re-plan when that
    -- changed Luna's picture by 2+ levels; new nameplates come in bursts, so
    -- we wait 5 seconds and re-plan once for the whole burst.
    local unit = (event == "NAME_PLATE_UNIT_ADDED" and arg1)
      or (event == "PLAYER_TARGET_CHANGED" and "target") or "mouseover"
    if Luna.Questie.ready and Luna.Questie.LearnUnit(unit) and not Luna._levelReplanQueued then
      Luna._levelReplanQueued = true
      C_Timer.After(5, function()
        Luna._levelReplanQueued = false
        Luna.RequestRefresh("real mob level")
      end)
    end
    return
  elseif event == "TAXIMAP_OPENED" then
    Luna.SafeCall("flight paths", Luna.Travel.OnTaxiMapOpened)
  elseif event == "UI_INFO_MESSAGE" then
    if Luna.Travel and Luna.Travel.OnInfoMessage then
      Luna.SafeCall("flight discovered", Luna.Travel.OnInfoMessage, type(arg2) == "string" and arg2 or arg1)
    end
    return
  elseif event == "TRAINER_SHOW" or event == "TRAINER_UPDATE" then
    Luna.SafeCall("trainer", Luna.Prep.OnTrainer)
    if event == "TRAINER_SHOW" then
      Luna.SafeCall("trainer npc", Luna.Questie.OnTrainerNpc)
    end
  elseif event == "AUCTION_HOUSE_SHOW" then
    Luna.SafeCall("shopping list", Luna.Prep.OnAuctionHouse)
  elseif event == "MERCHANT_SHOW" then
    Luna.SafeCall("auto junk", Luna.Auto.OnMerchant)
    return
  elseif event == "QUEST_DETAIL" or event == "QUEST_PROGRESS" or event == "QUEST_COMPLETE" then
    Luna.SafeCall("auto quest", Luna.Auto.OnEvent, event)
    return
  elseif event == "PLAYER_LEVEL_UP" then
    Luna.Questie.ResetNotOffered()
    Luna.Questie.RequestScan()
  elseif event == "QUEST_ACCEPTED" then
    local qid = (type(arg2) == "number" and arg2) or (type(arg1) == "number" and arg1) or nil
    if qid and Luna.DataStore then
      Luna.SafeCall("DataStore accept", Luna.DataStore.OnQuestAccepted, qid)
    end
    if qid and Luna.Tuning and Luna.Tuning.OnQuestEvent then
      Luna.SafeCall("Tuning accept", Luna.Tuning.OnQuestEvent, "accepted", qid)
    end
  elseif event == "QUEST_TURNED_IN" then
    if Luna.DataStore then
      Luna.SafeCall("DataStore turnin", Luna.DataStore.OnQuestTurnedIn, arg1)
    end
    if Luna.Tuning and Luna.Tuning.OnQuestEvent then
      Luna.SafeCall("Tuning turnin", Luna.Tuning.OnQuestEvent, "turnedIn", arg1)
    end
    if Luna.Steps and Luna.Steps.OnQuestTurnedIn then
      Luna.SafeCall("focus turnin", Luna.Steps.OnQuestTurnedIn, arg1)
    end
    -- Only unlock quests whose prerequisite/chain matches the quest just turned in.
    Luna.Questie.ResetNotOffered(arg1)
    if Luna.Questie and Luna.Questie.OnQuestTurnedIn then
      Luna.SafeCall("followup unlock", Luna.Questie.OnQuestTurnedIn, arg1)
    end
    Luna.Questie.RequestScan()
  elseif event == "QUEST_LOG_UPDATE" then
    if Luna.DataStore then
      Luna.SafeCall("DataStore progress", Luna.DataStore.OnQuestLogUpdate)
    end
  elseif event == "PLAYER_CONTROL_LOST" then
    if UnitOnTaxi and UnitOnTaxi("player") and Luna.Tuning and Luna.Tuning.OnFlightStart then
      Luna.SafeCall("Tuning flight", Luna.Tuning.OnFlightStart)
    end
  end
  Luna.RequestRefresh(event)
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
  Luna.SafeCall("event:" .. event, Luna.OnEvent, event, ...)
end)
