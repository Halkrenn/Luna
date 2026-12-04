--[[ Luna - Data/Entrances.lua
  Verified cave, mine, and barrow entrance coordinates (0..1 map coords) for
  areas where a straight-line arrow to an underground target would otherwise
  point through a hillside or rock wall.
  Only add in-game verified coordinates here (unmapped caves auto-learn into
  LunaDB.learnedEntrances when you walk indoors near an active step).
  Format: [zoneLower] = { { name, ex, ey, ix, iy, ir, kind }, ... }
    ex, ey = outside mouth / entrance coordinates
    ix, iy = approximate center of the interior area
    ir     = radius (in map units) around (ix, iy) that lies inside
]]
local _, Luna = ...
Luna.Data = Luna.Data or {}

Luna.Data.Entrances = {
  ["arathi highlands"] = {
    { name = "Boulderfist Hall", ex = 0.522, ey = 0.766, ix = 0.545, iy = 0.785, ir = 0.045, kind = "cave" },
  },
}
