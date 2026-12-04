<p align="center"><img src="Media/LunaLogo.png" alt="Luna Logo" width="160" /></p>

# Luna

**Luna is a WoW Forever specific quest helper.**

## Screenshots

<p align="center">
  <img src="docs/screenshots/route.jpg" alt="Luna World Map Route" width="680" />
</p>
<p align="center">
  <img src="docs/screenshots/panel.jpg" alt="Luna Quest Panel" height="320" />
  <img src="docs/screenshots/menu.jpg" alt="Luna Options Menu" height="320" />
</p>

## What it does
- **Best zone for your level:** Scores zones by your level, active quests, and travel distance (or pin one with **Stay**).
- **Shortest quest route:** Orders turn-ins, objectives, and nearby pickups so you don't run back and forth.
- **Map route & arrow:** Shows numbered pins on the World Map (`Click` to focus, `Shift-click` to skip) and an on-screen arrow.
- **Travel help:** Suggests flight paths, boats, zeppelins, and hearthstone trips when heading to another zone.
- **Shopping list (`/luna buy`):** Lists tradeable quest items to grab on the AH or from vendors (with Auctionator prices if installed).
- **Works standalone:** Uses WoW's built-in quest map APIs and records your discoveries into `LunaDB`. If **QuestieDB** is installed, Luna uses it automatically too.

## Pacing Modes
Click the pacing button at the top of the panel (or type `/luna style speed|balanced|slow`):
- **Speed:** Tightly clustered yellow quests, local dungeon pickups, and dungeon XP callouts.
- **Balanced:** Yellow quests plus nearby green quests and dungeon quests.
- **Slow:** All quests (yellow, green, and grey) and prefers finishing each zone before moving on.

*(Class quests are always included in every mode.)*

## Install
1. Download the latest `Luna-*.zip` from [Releases](https://github.com/Halkrenn/Luna/releases).
2. Extract the **`Luna`** folder into `<WoW>\_forever_\Interface\AddOns\`.
3. Restart WoW or type `/reload`.

Optional companion addons: **QuestieDB**, **WaypointUI**, **Auctionator**, **RXPGuides** / **AzerothGPS**.

## Main Commands (`/luna` or `/fc`)
| Command | What it does |
|---|---|
| `/luna` | Show or hide the panel |
| `/luna style speed\|balanced\|slow` | Change quest pacing |
| `/luna stay [zone] [level]` | Stay in one zone (`/luna stay off` to clear) |
| `/luna focus [quest \| off]` | Follow one quest and its chain |
| `/luna buy [zone]` | Print quest AH / vendor shopping list |
| `/luna flights` | View or import known flight paths |
| `/luna route` | Toggle numbered pins on the World Map |
| `/luna skip` / `/luna back` | Skip current step or undo last skip |
| `/luna bug` | Copy a bug report for GitHub |

## Report a Bug
1. Type **`/luna bug`** in game (or click **Menu -> Report a bug / feedback...**).
2. Press **Ctrl+C** (character and realm names are removed automatically).
3. Paste it at <https://github.com/Halkrenn/Luna/issues/new>.
