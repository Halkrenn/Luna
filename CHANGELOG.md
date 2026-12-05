# Changelog

## 0.9.14-beta
- Added a pre-planned 1-60 leveling route roadmap (`Data/Routes.lua`) for Alliance and Horde, incorporating WoW: Forever custom zones (*Zephras Isle*, *Riverglades*, *Mount Hyjal*) and dungeons while keeping Luna's dynamic intra-zone step solver.
- Added **Menu > Leveling route (Planned)...**, a **Leveling route** toggle in Settings, and `/luna guide [planned|dynamic|next|reset|list]` (`/luna roadmap`) to switch between Planned chapters and Dynamic zone picking, advance chapters, or jump to any chapter.
- Displayed the active route chapter level range and one-line route tip directly on the Luna panel.
- Removed the noisy low-level `"Losing XP each level you gain"` backlog warning and its extra detour boost.
- Updated the GitHub and CurseForge showcase gallery images to reflect the current UI, icon, clean player menu, and 1-60 route controls.

## 0.9.13-beta
- Fixed multi-objective custom quests staying pinned on an already-finished objective spot by checking live client quest map markers before the `LunaDB` recorder, tagging recorded `LunaDB` objective spots by objective index, and filtering finished `extraObjectives`.
- Fixed cross-zone quest turn-ins (such as Badlands quests turning in across the Loch Modan border) showing no location by checking `GetQuestUiMapID`, `C_QuestLog.GetNextWaypoint` map fallbacks, and current-continent zone maps.
- Kept ready cross-border turn-ins within 1,000 yards on the active route instead of shelving them into the backlog behind farther objectives.
- Updated the GitHub Release workflow to publish only the current release's changelog section instead of the entire `CHANGELOG.md`.

## 0.9.12-beta
- Fixed cave keyword false positives on words like *examine*, *mineral*, and *scavenger*, and prevented inns or town buildings from being learned as cave entrances.
- Cached cave entrance and objective progress lookups inside the 20 FPS on-screen arrow loop to eliminate per-frame allocations.
- Hardened peer-to-peer version checks against secret values and numeric pre-release ordering (e.g., `beta10` > `beta2`).
- Replaced unsafe `select(2, pcall(...))` and uncleaned client return checks in `Steps.lua`, `DataStore.lua`, `AutoQuest.lua`, and `Tuning.lua`.
- Fixed the `/luna arrow` message when an in-bag quest-starter item is the active step.

## 0.9.11-beta
- Cleaned up the main **Menu** for players (questing actions on top, `Help > Report a bug / feedback...` at the bottom) and tucked diagnostics, tuning, errors, and `LunaDB recorder` into a **`Developer tools...`** submenu behind `/luna dev`.
- Fixed popup menu text overflow by auto-fitting menu width to the widest item and clamping row labels inside the border.
- Added dynamic cave/mine entrance routing (`Data/Entrances.lua` + auto-learned `LunaDB.learnedEntrances`) and outdoors `(Inside cave/mine)` hints, keeping Panel, Arrow, and WaypointUI distances in sync.
- Made follow-up quest detection near-instant after turn-ins and NPC dialogs (pre-indexed chain follow-ups + `0.15 s` turn-in/accept refresh) and added `Follow-up here:` previews on turn-in steps.
- Added chain-safe skipping of tedious dead-end side quests (such as *Deep Sea Salvage*) in Speed/Balanced mode without ever skipping chains, Slow mode, or already-accepted quests.
- Improved Speed mode pickup filtering so a lone distant quest giver no longer pulls you away from your current area just because its objective overlaps nearby, and polished in-bag `use_item` quest starter display on the arrow/waypoint.
- Updated project license to GNU GPL v3.

## 0.9.10-beta
- Objective routing now scores multi-camp quests by mob spawn density and open-objective overlap (with per-objective spawn caps) so Luna sends you straight to the densest, highest-overlap camp first.
- Prevented newly looted in-bag quest starter prompts from logging false route flips in `/luna tuning`, and cleaned up a duplicate `QuestTitle` helper in `QuestieBridge.lua`.

## 0.9.9-beta
- Scans your bags for dropped quest-starter items (`This Item Begins a Quest`) and surfaces **`Start quest: <Item>`** (`Right-click in your bags to accept`) right at the top of your route.
- Annotates active objective steps with **`Bonus drop:`** hints when mobs or objects at your current quest camp drop a quest-starter item.

## 0.9.8-beta
- Included **Wanted Board** (`WANTED: ...`) quests as automatic town pickups in all pacing modes (including orange Wanted quests, which are picked up at the board without forcing high-level fights onto your route yet).
- Changed object-starter hints from `Talk to: Wanted Board` to `Check: Wanted Board`.

## 0.9.7-beta
- Updated the **Too hard** zone menu with **For 1 level**, **For 2 levels**, and a **Custom number of levels...** input box so you can set a zone aside for any number of levels and automatically return later.
- Added a **Prioritize class quests** toggle in **Menu -> Options**, **Settings**, and `/luna class [on|off]` so players focusing purely on XP leveling can turn off aggressive class-quest priority.

## 0.9.6-beta
- Added automatic quest prep, bait, and usable-item guidance using QuestieDB `requiredSourceItems`, `extraObjectives`, `sourceItemId` tooltips, and clean-room `Data/QuestHints.lua` (including *Terror of the Desert Skies* bait hints).

## 0.9.5-beta
- Item objectives sold by friendly vendors (such as *Healing Potion* for *Liquid Stone*) now route to the nearest friendly vendor instead of random world-drop chests or mobs.
- World-drop item objectives now strictly prefer spawns in the quest's own zone first, and objective cache keys include the player's current map so routes stay fresh when traveling.

## 0.9.4-beta
- Replaced the placeholder minimap and panel title icons with custom `Media/LunaIcon.tga`.
- Added the new **Luna Compass** (`Media/ArrowLuna.tga`) on-screen directional arrow style.
- Added hero banner and clean showcase gallery images for CurseForge and GitHub.

## 0.9.3-beta
- Added three distinct quest pacing modes (**Speed**, **Balanced**, **Slow**) accessible from the header dropdown and `/luna style speed|balanced|slow`:
  - **Speed:** Focuses on tightly clustered yellow quests, local open-world dungeon pickups, faster zone transitions, and a level-range dungeon XP callout.
  - **Balanced:** Includes yellow quests, nearby green quests, local dungeon pickups, and class quests.
  - **Slow:** Includes yellow, green, and grey quests and encourages finishing each zone before moving on.
- Kept class quests enabled across **all** pacing modes (including when green or grey).
- Updated GitHub repository links to `https://github.com/Halkrenn/Luna`, added CurseForge logo (`Media/LunaLogo.png`), packaging metadata, and polished `/luna bug` multi-line formatting.

## 0.9.2-beta
- Filtered phantom QuestieDB pickups whose required item has no drops or vendors and only comes from uncompleted quest rewards (e.g., *An Apple Treat*).
- Logged skipped missing QuestieDB quest-giver NPCs (`Luna.db.missingNpcs`).
- Added privacy-safe `/luna bug` (and **Menu -> Report a bug / feedback...**) copy window, GitHub issue template, and `tools/merge_submissions.py`.

## 0.9.1-beta
- Upgraded World Map route overlay to render above Blizzard quest pins with dual-layer outlined route lines, dark-rimmed circles, pulsing target halo, and two-ring town fan-out.

## 0.9.0-beta
- Added clean-room `LunaDB` recorder + native `C_QuestLine` standalone fallback when `QuestieDB` is not installed.
- Added WoW: Forever zones (*Zephras Isle*, *Riverglades*, *Mount Hyjal*), dungeons, and transport routes.
- Added Quest & Zone AH / vendor shopping lists (`/luna buy`).
