<p align="center"><img src="Media/LunaLogo.png" alt="Luna Logo" width="180" /></p>

# Luna

**Luna is a WoW Forever specific quest helper.** It scores the best zone for your level, plans a clean route across your quests (and nearby pickups) without back-and-forth zig-zags, renders numbered pins on the World Map, points an on-screen directional arrow at your next stop, and helps you prepare in town with flight routing and Auction House shopping lists.

---

## Screenshots

<p align="center">
  <img src="docs/screenshots/route.jpg" alt="Luna World Map Route" width="680" />
</p>
<p align="center">
  <img src="docs/screenshots/panel.jpg" alt="Luna Quest Panel" height="320" />
  <img src="docs/screenshots/menu.jpg" alt="Luna Options Menu" height="320" />
</p>

---

## Features

- **Smart Zone Ranking:** Recommends the best zone for your level, class quests, dungeon chains, and travel distance — or lets you pin any zone (`Stay`).
- **Route Optimization:** Orders objectives, pickups, and turn-ins using shortest-path routing with flip-flop protection and `Stay on a quest` focus mode (including automatic chain follow).
- **World Map Overlay:** Displays zoom-scaled circular numbered badges (`1`, `2`, `3`...) and connecting route lines directly on the World Map (`Click` a badge to focus a quest, `Shift-click` to skip).
- **On-Screen Directional Arrow:** Built-in customizable arrow (`4` styles, adjustable arrow & text size) plus optional **WaypointUI** pin integration.
- **Smart Travel & Flight Import:** Learns flight masters automatically, imports known flight paths from `RXPGuides` / `AzerothGPS`, evaluates multi-pair & cross-continent boat/zeppelin/hearthstone routes (including WoW: Forever's *Zephras Isle*, *Riverglades*, and *Stormwind Harbor* connections), and lets you toggle flight nodes in `Menu -> Flight paths`.
- **AH & Vendor Shopping Lists (`/luna buy`):** Shows tradeable quest items needed for your log, zone pickups, and follow-up `[chain]` quests (with quantities and optional `Auctionator` price estimates) plus Shift-clickable item links.
- **Standalone Mode + Clean-Room `LunaDB` Recorder:** Works out of the box using WoW's native quest map APIs (`C_QuestLine.GetAvailableQuestLines`, `C_QuestLog.GetQuestsOnMap`) and records quest starters, turn-ins, objectives, and chains you discover into your SavedVariables (`/luna db export`) with zero third-party data bundled.
- **Zero Taint Design:** Plain non-secure frames only — never mutates Blizzard's `WorldMapFrame.dataProviders`.

---

## Installation

1. Copy the `Luna` folder into:
   `<WoW_Directory>\_forever_\Interface\AddOns\Luna`
2. Restart the game or type `/reload`.

### Optional Companion Addons
None are required, and Luna automatically integrates with them when present:
- **QuestieDB** — expands turn-in, objective, mob-level, and pickup coverage across Classic & WoW: Forever quests.
- **WaypointUI** — places a 3D waypoint marker in addition to Luna's arrow.
- **Auctionator** — displays AH price estimates in `/luna buy` shopping lists.
- **RXPGuides / AzerothGPS** — one-click / automatic import of already-known flight paths.

---

## Slash Commands (`/luna` or `/fc`)

| Command | Description |
|---|---|
| `/luna` | Show or hide the Luna panel |
| `/luna rank` | Print top scored zones and reasons |
| `/luna next` | Print your next 12 routed steps |
| `/luna stay [zone] [level]` | Stay in a zone (`/luna stay off` to unpin) |
| `/luna focus [quest \| off]` | Stay on one quest (and its chain) until finished |
| `/luna buy [zone]` | Print quest & zone AH / vendor shopping list (`/luna ah`, `/luna shop`) |
| `/luna flights [import\|clear]` | View, import, or clear known flight paths (`/luna fp`) |
| `/luna route` | Toggle numbered route pins on the World Map |
| `/luna map` | Open the World Map centered on your current step |
| `/luna arrow` | Toggle waypoint tracking |
| `/luna pointer [style\|size\|text]` | Customize Luna's on-screen arrow |
| `/luna style speed\|balanced\|slow` | Switch quest pacing (`Speed`, `Balanced`, or `Slow`; keeps class quests in all modes) |
| `/luna difficulty relaxed\|normal\|push` | Adjust planned quest difficulty |
| `/luna skip` / `/luna back` | Skip current step or undo last skip |
| `/luna auto turnin\|accept\|junk\|off` | Toggle optional quest automation (`Shift` pauses) |
| `/luna dungeons` | Show level-appropriate dungeons & quests |
| `/luna db [export]` | View or export clean-room `LunaDB` quest data |
| `/luna setup` | Open the settings window |
| `/luna bug` | Copy a privacy-safe bug report for GitHub (`/luna feedback`) |
| `/luna debug` | Open full diagnostics report |

---

## Bug Reports & Contributing

Found a wrong quest spot, missing NPC, or routing bug?

1. Run **`/luna bug`** in game (or click **Menu -> Report a bug / feedback...**).
2. Press **Ctrl+C** (Luna automatically strips character and realm names).
3. Open an issue at <https://github.com/Halkrenn/Luna/issues/new> and paste your report.
4. *(Optional)* Attach `WTF/Account/<YOU>/SavedVariables/Luna.lua` to contribute clean-room `LunaDB` discoveries and route tuning metrics (processed with [`tools/merge_submissions.py`](tools/merge_submissions.py)).

