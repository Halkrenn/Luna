--[[ Luna - Data/Zones.lua
  EASY-TO-EDIT DATA FILE. Every number here is marked VERIFY: these are the
  classic vanilla ranges and must be checked against WoW: Forever guides,
  because Forever may have changed them.

  HOW TO EDIT
    Zones["Exact Zone Name"] = { min = 10, max = 20, faction = "A", continent = "Eastern Kingdoms" },

    * The name must match the game's zone name EXACTLY (spelling, capitals,
      "The "). Stand in the zone and type  /dump GetRealZoneText()  to see it.
    * faction: "A" = Alliance questing zone, "H" = Horde, "C" = contested (both).
    * continent: "Eastern Kingdoms" or "Kalimdor" (or a new Forever continent:
      stand in it and check /luna status -> "continent").
    * Save the file, then type /reload in game.
]]
local _, Luna = ...
Luna.Data = Luna.Data or {}

local EK, KAL = "Eastern Kingdoms", "Kalimdor"

local Zones = {
  -- Starting zones (1-10)
  ["Elwynn Forest"]        = { min = 1,  max = 10, faction = "A", continent = EK  }, -- VERIFY
  ["Dun Morogh"]           = { min = 1,  max = 10, faction = "A", continent = EK  }, -- VERIFY
  ["Teldrassil"]           = { min = 1,  max = 10, faction = "A", continent = KAL }, -- VERIFY
  ["Durotar"]              = { min = 1,  max = 10, faction = "H", continent = KAL }, -- VERIFY
  ["Mulgore"]              = { min = 1,  max = 10, faction = "H", continent = KAL }, -- VERIFY
  ["Tirisfal Glades"]      = { min = 1,  max = 10, faction = "H", continent = EK  }, -- VERIFY

  -- 10-20
  ["Westfall"]             = { min = 10, max = 20, faction = "A", continent = EK  }, -- VERIFY
  ["Loch Modan"]           = { min = 10, max = 20, faction = "A", continent = EK  }, -- VERIFY
  ["Darkshore"]            = { min = 10, max = 20, faction = "A", continent = KAL }, -- VERIFY
  ["Silverpine Forest"]    = { min = 10, max = 20, faction = "H", continent = EK  }, -- VERIFY
  ["The Barrens"]          = { min = 10, max = 25, faction = "H", continent = KAL }, -- VERIFY

  -- 15-30
  ["Redridge Mountains"]   = { min = 15, max = 25, faction = "A", continent = EK  }, -- VERIFY
  ["Stonetalon Mountains"] = { min = 15, max = 27, faction = "C", continent = KAL }, -- VERIFY
  ["Ashenvale"]            = { min = 18, max = 30, faction = "C", continent = KAL }, -- VERIFY
  ["Duskwood"]             = { min = 18, max = 30, faction = "A", continent = EK  }, -- VERIFY
  ["Hillsbrad Foothills"]  = { min = 20, max = 30, faction = "C", continent = EK  }, -- VERIFY
  ["Wetlands"]             = { min = 24, max = 30, faction = "A", continent = EK  }, -- PLAYTESTED: 20 is brutal, quests mostly mid/high 20s

  -- 25-45
  ["Thousand Needles"]     = { min = 25, max = 35, faction = "C", continent = KAL }, -- VERIFY
  ["Alterac Mountains"]    = { min = 30, max = 40, faction = "C", continent = EK  }, -- VERIFY
  ["Arathi Highlands"]     = { min = 30, max = 40, faction = "C", continent = EK  }, -- VERIFY
  ["Desolace"]             = { min = 30, max = 40, faction = "C", continent = KAL }, -- VERIFY
  ["Stranglethorn Vale"]   = { min = 30, max = 45, faction = "C", continent = EK  }, -- VERIFY
  ["Dustwallow Marsh"]     = { min = 35, max = 45, faction = "C", continent = KAL }, -- VERIFY
  ["Badlands"]             = { min = 35, max = 45, faction = "C", continent = EK  }, -- VERIFY
  ["Swamp of Sorrows"]     = { min = 35, max = 45, faction = "C", continent = EK  }, -- VERIFY

  -- 40-55
  ["Feralas"]              = { min = 40, max = 50, faction = "C", continent = KAL }, -- VERIFY
  ["The Hinterlands"]      = { min = 40, max = 50, faction = "C", continent = EK  }, -- VERIFY
  ["Tanaris"]              = { min = 40, max = 50, faction = "C", continent = KAL }, -- VERIFY
  ["Searing Gorge"]        = { min = 43, max = 50, faction = "C", continent = EK  }, -- VERIFY
  ["Azshara"]              = { min = 45, max = 55, faction = "C", continent = KAL }, -- VERIFY
  ["Blasted Lands"]        = { min = 45, max = 55, faction = "C", continent = EK  }, -- VERIFY
  ["Un'Goro Crater"]       = { min = 48, max = 55, faction = "C", continent = KAL }, -- VERIFY
  ["Felwood"]              = { min = 48, max = 55, faction = "C", continent = KAL }, -- VERIFY

  -- 50-60
  ["Burning Steppes"]      = { min = 50, max = 58, faction = "C", continent = EK  }, -- VERIFY
  ["Western Plaguelands"]  = { min = 51, max = 58, faction = "C", continent = EK  }, -- VERIFY
  ["Eastern Plaguelands"]  = { min = 53, max = 60, faction = "C", continent = EK  }, -- VERIFY
  ["Winterspring"]         = { min = 55, max = 60, faction = "C", continent = KAL }, -- VERIFY
  ["Silithus"]             = { min = 55, max = 60, faction = "C", continent = KAL }, -- VERIFY

  ---------------------------------------------------------------------------
  -- WoW: Forever custom zones
  ---------------------------------------------------------------------------
  ["Zephras Isle"]         = { min = 1,  max = 20, faction = "C", continent = "Zephras Isle" },
  ["Riverglades"]          = { min = 38, max = 48, faction = "C", continent = EK  },
  ["Mount Hyjal"]          = { min = 55, max = 60, faction = "C", continent = KAL },
}

-- Dungeons (used from Phase 3 for dungeon suggestions). Same rules, all VERIFY.
-- "zone" = the zone the entrance is in.
local Dungeons = {
  ["Ragefire Chasm"]        = { min = 13, max = 18, faction = "H", zone = "Orgrimmar",           x = 0.526, y = 0.490 }, -- VERIFY
  ["Wailing Caverns"]       = { min = 17, max = 24, faction = "C", zone = "The Barrens",         x = 0.460, y = 0.364 }, -- VERIFY
  ["The Deadmines"]         = { min = 17, max = 26, faction = "A", zone = "Westfall",            x = 0.425, y = 0.717 }, -- VERIFY
  ["Shadowfang Keep"]       = { min = 22, max = 30, faction = "C", zone = "Silverpine Forest",   x = 0.448, y = 0.678 }, -- VERIFY
  ["Blackfathom Deeps"]     = { min = 24, max = 32, faction = "C", zone = "Ashenvale",           x = 0.145, y = 0.138 }, -- VERIFY
  ["The Stockade"]          = { min = 24, max = 32, faction = "A", zone = "Stormwind City",      x = 0.490, y = 0.670 }, -- VERIFY
  ["Gnomeregan"]            = { min = 29, max = 38, faction = "C", zone = "Dun Morogh",          x = 0.244, y = 0.398 }, -- VERIFY
  ["Razorfen Kraul"]        = { min = 29, max = 38, faction = "C", zone = "The Barrens",         x = 0.409, y = 0.896 }, -- VERIFY
  ["Scarlet Monastery"]     = { min = 34, max = 45, faction = "C", zone = "Tirisfal Glades",     x = 0.848, y = 0.328 }, -- VERIFY
  ["Razorfen Downs"]        = { min = 37, max = 46, faction = "C", zone = "The Barrens",         x = 0.493, y = 0.935 }, -- VERIFY
  ["Uldaman"]               = { min = 41, max = 51, faction = "C", zone = "Badlands",            x = 0.425, y = 0.123 }, -- VERIFY
  ["Zul'Farrak"]            = { min = 44, max = 54, faction = "C", zone = "Tanaris",             x = 0.387, y = 0.200 }, -- VERIFY
  ["Maraudon"]              = { min = 46, max = 55, faction = "C", zone = "Desolace",            x = 0.292, y = 0.625 }, -- VERIFY
  ["Sunken Temple"]         = { min = 50, max = 56, faction = "C", zone = "Swamp of Sorrows",    x = 0.697, y = 0.533 }, -- VERIFY
  ["Blackrock Depths"]      = { min = 52, max = 60, faction = "C", zone = "Searing Gorge",       x = 0.348, y = 0.854 }, -- VERIFY
  ["Lower Blackrock Spire"] = { min = 55, max = 60, faction = "C", zone = "Burning Steppes",     x = 0.294, y = 0.383 }, -- VERIFY
  ["Dire Maul"]             = { min = 55, max = 60, faction = "C", zone = "Feralas",             x = 0.590, y = 0.452 }, -- VERIFY
  ["Scholomance"]           = { min = 58, max = 60, faction = "C", zone = "Western Plaguelands", x = 0.692, y = 0.728 }, -- VERIFY
  ["Stratholme"]            = { min = 58, max = 60, faction = "C", zone = "Eastern Plaguelands", x = 0.308, y = 0.140 }, -- VERIFY
  ["Upper Blackrock Spire"] = { min = 58, max = 60, faction = "C", zone = "Burning Steppes",     x = 0.294, y = 0.383 }, -- VERIFY

  -- WoW: Forever custom dungeons
  ["Hall of Thanes"]            = { min = 13, max = 20, faction = "A", zone = "Ironforge",          x = 0.276, y = 0.478 },
  ["Ruins of Lordaeron"]        = { min = 15, max = 22, faction = "C", zone = "Undercity",          x = 0.724, y = 0.114 },
  ["Excavation Site: Wetlands"] = { min = 26, max = 33, faction = "C", zone = "Wetlands",           x = 0.478, y = 0.562 },
  ["City of Dalaran"]           = { min = 28, max = 35, faction = "C", zone = "Alterac Mountains",  x = 0.085, y = 0.593 },
  ["The Drowned City"]          = { min = 35, max = 42, faction = "C", zone = "Stranglethorn Vale", x = 0.214, y = 0.279 },
  ["Krol'dok Stronghold"]       = { min = 40, max = 47, faction = "C", zone = "Riverglades",        x = 0.375, y = 0.373 },
  ["Alcaz Prison"]              = { min = 48, max = 55, faction = "C", zone = "Dustwallow Marsh",   x = 0.753, y = 0.141 },
  ["Blackmaw Hold"]             = { min = 55, max = 60, faction = "C", zone = "Azshara",            x = 0.386, y = 0.332 },
  ["Shaper's Terrace"]          = { min = 58, max = 60, faction = "C", zone = "Un'Goro Crater",     x = 0.481, y = 0.061 },
}

Luna.Data.Zones = Zones
Luna.Data.Dungeons = Dungeons
