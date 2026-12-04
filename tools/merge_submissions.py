#!/usr/bin/env python3
"""
Merge & summarize user-submitted WoW SavedVariables/Luna.lua files.

Usage:
  python tools/merge_submissions.py path/to/Luna1.lua [Luna2.lua ...]
  python tools/merge_submissions.py path/to/submissions/*.lua --out merged_lunadb.lua --min-count 1

Extracts:
  1. Deduplicated error stack traces across all submissions (ranked by frequency).
  2. Aggregated route-tuning telemetry (adherence, flips, skips, out-of-order overrides).
  3. Missing QuestieDB quest-giver NPCs flagged by users standing at the spot.
  4. Optional clean-room LunaDB questData consensus merge (with --out).
"""

from __future__ import annotations

import argparse
import glob
import math
import re
import statistics
import sys
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any


class LuaParseError(ValueError):
    pass


class _LuaParser:
    """Minimal pure-stdlib parser for WoW SavedVariables Lua tables."""

    def __init__(self, text: str) -> None:
        self.text = text
        self.n = len(text)
        self.pos = 0

    def skip_ws_and_comments(self) -> None:
        while self.pos < self.n:
            ch = self.text[self.pos]
            if ch in " \t\r\n":
                self.pos += 1
            elif self.text.startswith("--[=[", self.pos) or self.text.startswith("--[[", self.pos):
                if self.text.startswith("--[[", self.pos):
                    end = self.text.find("]]", self.pos + 4)
                    self.pos = self.n if end == -1 else end + 2
                else:
                    self.pos += 2
            elif self.text.startswith("--", self.pos):
                end = self.text.find("\n", self.pos)
                self.pos = self.n if end == -1 else end + 1
            else:
                break

    def peek(self) -> str:
        self.skip_ws_and_comments()
        return self.text[self.pos : self.pos + 1]

    def consume(self, expected: str) -> None:
        self.skip_ws_and_comments()
        if not self.text.startswith(expected, self.pos):
            snippet = self.text[self.pos : self.pos + 30]
            raise LuaParseError(f"Expected {expected!r} at {self.pos}, got {snippet!r}")
        self.pos += len(expected)

    def parse_string(self) -> str:
        self.skip_ws_and_comments()
        quote = self.text[self.pos]
        if quote not in ('"', "'"):
            raise LuaParseError(f"Expected string at {self.pos}")
        self.pos += 1
        out: list[str] = []
        escapes = {
            "a": "\a",
            "b": "\b",
            "f": "\f",
            "n": "\n",
            "r": "\r",
            "t": "\t",
            "v": "\v",
            "\\": "\\",
            '"': '"',
            "'": "'",
            "\n": "\n",
        }
        while self.pos < self.n:
            ch = self.text[self.pos]
            if ch == quote:
                self.pos += 1
                return "".join(out)
            if ch == "\\":
                self.pos += 1
                if self.pos >= self.n:
                    break
                esc = self.text[self.pos]
                if esc in escapes:
                    out.append(escapes[esc])
                    self.pos += 1
                elif esc.isdigit():
                    digits = self.text[self.pos : self.pos + 3]
                    m = re.match(r"\d{1,3}", digits)
                    assert m is not None
                    out.append(chr(int(m.group(0)) & 0xFF))
                    self.pos += len(m.group(0))
                else:
                    out.append(esc)
                    self.pos += 1
            else:
                out.append(ch)
                self.pos += 1
        raise LuaParseError("Unterminated Lua string")

    def parse_number(self) -> int | float:
        self.skip_ws_and_comments()
        m = re.match(r"-?(?:0[xX][0-9a-fA-F]+|\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)", self.text[self.pos :])
        if not m:
            raise LuaParseError(f"Invalid number at {self.pos}: {self.text[self.pos:self.pos+20]!r}")
        raw = m.group(0)
        self.pos += len(raw)
        if raw.startswith(("0x", "0X", "-0x", "-0X")):
            return int(raw, 16)
        if "." in raw or "e" in raw or "E" in raw:
            val = float(raw)
            return int(val) if val.is_integer() else val
        return int(raw)

    def parse_ident(self) -> str:
        self.skip_ws_and_comments()
        m = re.match(r"[A-Za-z_][A-Za-z0-9_]*", self.text[self.pos :])
        if not m:
            raise LuaParseError(f"Expected identifier at {self.pos}")
        self.pos += len(m.group(0))
        return m.group(0)

    def parse_value(self) -> Any:
        ch = self.peek()
        if ch == "{":
            return self.parse_table()
        if ch in ('"', "'"):
            return self.parse_string()
        if ch == "-" or ch.isdigit():
            return self.parse_number()
        ident = self.parse_ident()
        if ident == "true":
            return True
        if ident == "false":
            return False
        if ident == "nil":
            return None
        raise LuaParseError(f"Unexpected identifier {ident!r} as value")

    def parse_table(self) -> dict[Any, Any] | list[Any]:
        self.consume("{")
        mapping: dict[Any, Any] = {}
        seq_index = 1
        while True:
            ch = self.peek()
            if ch == "}":
                self.pos += 1
                break
            if ch == "[":
                self.pos += 1
                key = self.parse_value()
                self.consume("]")
                self.consume("=")
                val = self.parse_value()
                mapping[key] = val
            else:
                saved = self.pos
                m = re.match(r"\s*([A-Za-z_][A-Za-z0-9_]*)\s*=", self.text[self.pos :])
                if m and m.group(1) not in ("true", "false", "nil"):
                    key = m.group(1)
                    self.pos += m.end()
                    mapping[key] = self.parse_value()
                else:
                    self.pos = saved
                    mapping[seq_index] = self.parse_value()
                    seq_index += 1
            nxt = self.peek()
            if nxt in (",", ";"):
                self.pos += 1
        # Convert pure 1..k integer-keyed tables into Python lists
        if mapping and all(isinstance(k, int) and k >= 1 for k in mapping):
            keys = sorted(mapping.keys())
            if keys == list(range(1, len(keys) + 1)):
                return [mapping[k] for k in keys]
        return mapping


def parse_saved_vars(path: Path) -> dict[str, Any]:
    text = path.read_text(encoding="utf-8-sig", errors="replace")
    m = re.search(r"(?:^|\n)\s*LunaDB\s*=\s*", text)
    if not m:
        raise LuaParseError(f"No top-level LunaDB table found in {path}")
    parser = _LuaParser(text)
    parser.pos = m.end()
    val = parser.parse_value()
    return val if isinstance(val, dict) else {}


def _as_list(val: Any) -> list[Any]:
    if isinstance(val, list):
        return val
    if isinstance(val, dict):
        items = [(k, v) for k, v in val.items() if isinstance(k, int)]
        items.sort(key=lambda kv: kv[0])
        return [v for _, v in items]
    return []


def _norm_error(raw: str) -> str:
    return re.sub(r"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} ", "", raw.strip())


def _lua_str(s: str) -> str:
    escaped = s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\r", "")
    return f'"{escaped}"'


def _merge_points(points: list[dict[str, Any]]) -> dict[str, Any] | None:
    if not points:
        return None
    map_counts = Counter(p["mapID"] for p in points if isinstance(p.get("mapID"), int))
    if not map_counts:
        return None
    best_map = map_counts.most_common(1)[0][0]
    same_map = [p for p in points if p.get("mapID") == best_map and p.get("x") is not None and p.get("y") is not None]
    if not same_map:
        return None
    npcs = [p["npc"] for p in same_map if isinstance(p.get("npc"), str) and p["npc"]]
    out: dict[str, Any] = {
        "mapID": best_map,
        "x": round(statistics.median(float(p["x"]) for p in same_map), 4),
        "y": round(statistics.median(float(p["y"]) for p in same_map), 4),
    }
    if npcs:
        out["npc"] = Counter(npcs).most_common(1)[0][0]
    return out


def _merge_objs(spots: list[dict[str, Any]], max_spots: int = 8) -> list[dict[str, Any]]:
    kept: list[dict[str, Any]] = []
    for sp in spots:
        m, x, y = sp.get("mapID"), sp.get("x"), sp.get("y")
        if not isinstance(m, int) or x is None or y is None:
            continue
        x_f, y_f = round(float(x), 4), round(float(y), 4)
        if any(k["mapID"] == m and math.hypot(k["x"] - x_f, k["y"] - y_f) < 0.02 for k in kept):
            continue
        kept.append({"mapID": m, "x": x_f, "y": y_f})
        if len(kept) >= max_spots:
            break
    return kept


def export_merged_lunadb(quests_by_id: dict[int, list[dict[str, Any]]], min_count: int, out_path: Path) -> int:
    merged: dict[int, dict[str, Any]] = {}
    for qid, recs in sorted(quests_by_id.items()):
        if len(recs) < min_count:
            continue
        titles = Counter(r["title"] for r in recs if isinstance(r.get("title"), str) and r["title"])
        levels = Counter(r["level"] for r in recs if isinstance(r.get("level"), int) and r["level"] > 0)
        zones = Counter(r["zone"] for r in recs if isinstance(r.get("zone"), str) and r["zone"])
        nexts = Counter(r["next"] for r in recs if isinstance(r.get("next"), int) and r["next"] > 0)
        factions = {r["faction"] for r in recs if r.get("faction") in ("A", "H", "C")}
        if "C" in factions or ("A" in factions and "H" in factions):
            faction = "C"
        elif factions:
            faction = next(iter(factions))
        else:
            faction = None

        starts = [r["start"] for r in recs if isinstance(r.get("start"), dict)]
        finishes = [r["finish"] for r in recs if isinstance(r.get("finish"), dict)]
        all_objs = [sp for r in recs for sp in _as_list(r.get("obj")) if isinstance(sp, dict)]

        entry: dict[str, Any] = {}
        if titles:
            entry["title"] = titles.most_common(1)[0][0]
        if levels:
            entry["level"] = levels.most_common(1)[0][0]
        if zones:
            entry["zone"] = zones.most_common(1)[0][0]
        if faction:
            entry["faction"] = faction
        if nexts:
            entry["next"] = nexts.most_common(1)[0][0]
        st = _merge_points(starts)
        if st:
            entry["start"] = st
        fn = _merge_points(finishes)
        if fn:
            entry["finish"] = fn
        obs = _merge_objs(all_objs)
        if obs:
            entry["obj"] = obs
        if entry:
            merged[qid] = entry

    lines = [
        "-- Generated by tools/merge_submissions.py from clean-room LunaDB submissions",
        "LunaBundledDB = {",
        "  v = 1,",
        "  quests = {",
    ]
    for qid, e in merged.items():
        parts: list[str] = []
        if "title" in e:
            parts.append(f"title = {_lua_str(e['title'])}")
        if "level" in e:
            parts.append(f"level = {e['level']}")
        if "zone" in e:
            parts.append(f"zone = {_lua_str(e['zone'])}")
        if "faction" in e:
            parts.append(f"faction = {_lua_str(e['faction'])}")
        if "next" in e:
            parts.append(f"next = {e['next']}")
        for key in ("start", "finish"):
            if key in e:
                pt = e[key]
                npc_part = f", npc = {_lua_str(pt['npc'])}" if "npc" in pt else ""
                parts.append(f"{key} = {{ mapID = {pt['mapID']}, x = {pt['x']}, y = {pt['y']}{npc_part} }}")
        if "obj" in e:
            spots = ", ".join(f"{{ mapID = {s['mapID']}, x = {s['x']}, y = {s['y']} }}" for s in e["obj"])
            parts.append(f"obj = {{ {spots} }}")
        lines.append(f"    [{qid}] = {{ {', '.join(parts)} }},")
    lines.extend(["  },", "}", ""])
    out_path.write_text("\n".join(lines), encoding="utf-8")
    return len(merged)


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description="Aggregate Luna SavedVariables bug/telemetry/LunaDB submissions.")
    ap.add_argument("files", nargs="+", help="SavedVariables/Luna.lua files (globs allowed)")
    ap.add_argument("--out", type=Path, help="Optional path to write merged clean-room LunaDB Lua table")
    ap.add_argument("--min-count", type=int, default=1, help="Minimum submissions per quest ID when using --out (default: 1)")
    args = ap.parse_args(argv)

    paths: list[Path] = []
    for pat in args.files:
        matched = sorted(glob.glob(pat))
        if matched:
            paths.extend(Path(p) for p in matched)
        else:
            paths.append(Path(pat))

    err_counts: Counter[str] = Counter()
    err_files: defaultdict[str, set[str]] = defaultdict(set)
    tuning_totals: Counter[str] = Counter()
    missing_npcs: dict[int, dict[str, Any]] = {}
    quests_by_id: defaultdict[int, list[dict[str, Any]]] = defaultdict(list)

    loaded = 0
    for path in paths:
        if not path.is_file():
            print(f"[warn] Not found: {path}", file=sys.stderr)
            continue
        try:
            db = parse_saved_vars(path)
        except LuaParseError as exc:
            print(f"[warn] Could not parse {path}: {exc}", file=sys.stderr)
            continue
        loaded += 1

        for raw_err in _as_list(db.get("errors")):
            if isinstance(raw_err, str) and raw_err.strip():
                norm = _norm_error(raw_err)
                err_counts[norm] += 1
                err_files[norm].add(path.name)

        tuning = db.get("tuning")
        if isinstance(tuning, dict):
            stats = tuning.get("stats") if isinstance(tuning.get("stats"), dict) else {}
            for k in ("followed", "outOfOrder", "offRoute", "flips", "skips", "flightsTaken", "travelSnoozed", "travelShown"):
                val = stats.get(k)
                if isinstance(val, int):
                    tuning_totals[k] += val

        npcs = db.get("missingNpcs")
        if isinstance(npcs, dict):
            for k, rec in npcs.items():
                if not isinstance(rec, dict):
                    continue
                npc_id = int(rec.get("npcID") or k)
                cur = missing_npcs.setdefault(
                    npc_id,
                    {
                        "name": rec.get("name") or "?",
                        "questID": rec.get("questID"),
                        "questTitle": rec.get("questTitle") or "?",
                        "zone": rec.get("zone") or "?",
                        "x": rec.get("x"),
                        "y": rec.get("y"),
                        "count": 0,
                    },
                )
                cur["count"] += int(rec.get("count") or 1)

        qd = db.get("questData")
        if isinstance(qd, dict) and isinstance(qd.get("quests"), dict):
            for qid, rec in qd["quests"].items():
                if isinstance(qid, int) and isinstance(rec, dict):
                    quests_by_id[qid].append(rec)

    print(f"=== Luna Submissions Summary ({loaded} file(s)) ===")
    tot_act = tuning_totals["followed"] + tuning_totals["outOfOrder"] + tuning_totals["offRoute"]
    adh = round(100.0 * tuning_totals["followed"] / tot_act, 1) if tot_act else 0.0
    print(
        f"Tuning: {adh}% adherence ({tuning_totals['followed']} #1, "
        f"{tuning_totals['outOfOrder']} out-of-order, {tuning_totals['offRoute']} off-route) | "
        f"flips={tuning_totals['flips']} skips={tuning_totals['skips']} flights={tuning_totals['flightsTaken']}"
    )

    print(f"\nErrors: {sum(err_counts.values())} total, {len(err_counts)} unique")
    for err, count in err_counts.most_common(15):
        first_line = err.splitlines()[0]
        print(f"  [x{count} across {len(err_files[err])} file(s)] {first_line}")

    print(f"\nMissing QuestieDB NPCs flagged via Skip: {len(missing_npcs)}")
    for npc_id, rec in sorted(missing_npcs.items(), key=lambda kv: (-kv[1]["count"], kv[0])):
        pos = f" @ {rec['x']},{rec['y']}" if rec["x"] is not None and rec["y"] is not None else ""
        print(
            f"  NPC {npc_id} ({rec['name']}) | Quest #{rec['questID']} {rec['questTitle']} "
            f"| {rec['zone']}{pos} | x{rec['count']}"
        )

    print(f"\nLunaDB quests observed: {len(quests_by_id)} unique IDs")
    if args.out:
        written = export_merged_lunadb(quests_by_id, args.min_count, args.out)
        print(f"Wrote {written} quest(s) (min-count={args.min_count}) -> {args.out}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
