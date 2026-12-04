# Luna Addon Guidelines

## Release Batching & Testing
- Keep non-critical fixes, UI polish, and feature additions **local only** while the user is playtesting: do NOT bump versions, edit `CHANGELOG.md`, commit, tag, or push unless explicitly asked.
- Only treat crashes or blocking gameplay bugs as immediate hotfix pushes (still confirm before tagging/pushing if unsure).
- Remind the user to run `/reload` in-game after local edits.

## Release Notes Format
- Whenever giving release notes to paste into CurseForge, output a **plain bulleted list** under the bare version header (e.g., `0.9.12-beta`) with `- ` bullets and **no** markdown bolding, backticks, or brackets.

## Player UI vs. Developer Tools
- Keep the main Menu and panel alerts clean for normal players; keep diagnostics, tuning, error logs, chat dumps, and `LunaDB recorder` inside the `/luna dev` (`Luna.db.devMode`) submenu.
- When renaming or moving Menu items, audit `Panel.lua` alert strings (`Menu > ...`) so user-facing prompts never point to hidden items.

## Data, Licensing & WoW Lua Safety
- Never invent or guess in-game coordinates (e.g., cave entrances in `Data/Entrances.lua`); only add coordinates verified in-game or learned via `LunaDB`.
- Luna is licensed under **GNU GPL v3** (`LICENSE` ships in releases) and uses `QuestieDB` strictly via its runtime API (`QuestieBridge.lua`) with clean-room `Data/*.lua` overlays.
- Target WoW: Forever 1.60.1 (Lua 5.1): define `local function` helpers at proper scope above all call sites, guard `C_*` APIs with `pcall` + `API.Clean`, and never use `ReloadUI()` or `table.unpack`.
