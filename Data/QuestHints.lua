--[[ Luna - Data/QuestHints.lua
  Clean-room one-line gameplay hints for WoW: Forever custom / riddle quests
  where QuestieDB and the quest log do not specify where to prepare bait,
  use a provided quest item, or summon a hidden target.
]]
local _, Luna = ...
Luna.Data = Luna.Data or {}

Luna.Data.QuestHints = {
  [78830] = "Use the cage on a critter (rabbit/squirrel) outside Badlands (e.g. Loch Modan), then use it at Gharrik's nest NE of Camp Cagg.",
}

-- Tedious dead-end side quests skipped as pickups in Speed/Balanced mode ONLY
-- when verified to unlock no follow-up chain, class quest, or dungeon chain.
-- Always included in Slow ("Every Quest") mode, or if manually accepted into your log.
Luna.Data.TediousQuests = {
  [662]  = "underwater sunken ship salvage",
  [6142] = "underwater shellfish farming",
  [6143] = "underwater naga/shellfish grind",
}

Luna.Data.TediousQuestTitles = {
  ["deep sea salvage"]  = "underwater sunken ship salvage",
  ["clam bait"]         = "underwater shellfish farming",
  ["other fish to fry"] = "underwater naga/shellfish grind",
}
