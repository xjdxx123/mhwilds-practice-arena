"""Plays recorded fights back through the move reader, outside the game.

The mod's fight recorder (reframework/autorun/practice_arena/trace.lua) writes
down everything the move reader reads from the game. This feeds such a
recording to the same moves.lua and prints the numbers of its cue check - so a
change to the timing logic can be measured against every recorded fight
without anybody fighting again.

    python tools/replay/replay.py                 every recording in the game's trace folder
    python tools/replay/replay.py --last          only the newest one
    python tools/replay/replay.py --id 20261223_101500
    python tools/replay/replay.py --base <dir>    also through the scripts in <dir>, side by side
                                                  (<dir> is an "autorun" folder, e.g. a backup)
    python tools/replay/replay.py --carry         what one recording taught goes into the next
    python tools/replay/replay.py --moves         the cue check move by move
    python tools/replay/replay.py --out <dir>     write each playback's full numbers there
    python tools/replay/replay.py --table         with the hit tables of the game's data folder
                                                  (hit_table_<monster>.json), whatever the recording
                                                  was made with
    python tools/replay/replay.py --blank         as if nothing had been learned about any monster

A playback through the scripts that made the recording must come to the very
numbers the game had ("same as in the game"). Needs the `lupa` package.
"""
import argparse
import json
import pathlib
import re
import sys

try:
    from lupa import lua54 as L
except Exception:  # older lupa builds ship a single runtime
    import lupa as L

HERE = pathlib.Path(__file__).resolve().parent
AUTORUN = HERE.parent.parent / "reframework" / "autorun"
GAME_TRACE = pathlib.Path(r"D:\SteamLibrary\steamapps\common\MonsterHunterWilds\reframework\data\PracticeArena\trace")
GAME_DATA = GAME_TRACE.parent
NAME = re.compile(r"^(?P<id>\d{8}_\d{6}[a-z]?|x\d+[a-z]?)_(?:c(?P<chunk>\d{4})\.json|(?P<end>end)\.json|b(?P<n>\d+)_(?P<book>.+))$")
# counts of the cue check, in the order they are printed
CUE = ["hits", "early", "late", "fast", "none", "faint", "warned", "jumped", "false_recording", "false_turn",
       "false_learned", "false_shell", "false_table", "unsure", "withdrawn"]
GEO = ["n", "ok", "early", "late", "miss"]


def to_lua(lua, obj):
    """A parsed JSON value as a Lua value."""
    if isinstance(obj, dict):
        t = lua.table()
        for k, v in obj.items():
            t[k] = to_lua(lua, v)
        return t
    if isinstance(obj, list):
        t = lua.table()
        for i, v in enumerate(obj, 1):
            t[i] = to_lua(lua, v)
        return t
    return obj


def from_lua(obj):
    """A Lua value as something json can write: a table with the keys 1..n is a list."""
    if L.lua_type(obj) != "table":
        return obj
    keys = list(obj.keys())
    n = len(keys)
    if n and all(isinstance(k, int) for k in keys) and min(keys) == 1 and max(keys) == n:
        return [from_lua(obj[i]) for i in range(1, n + 1)]
    return {(k if isinstance(k, str) else str(k)): from_lua(v) for k, v in obj.items()}


def group(names):
    """File names of a trace folder -> {id: {"chunks": {n: name}, "books": {file: {n: name}}, "end": name}}."""
    out = {}
    for name in names:
        m = NAME.match(name)
        if not m:
            continue
        rec = out.setdefault(m["id"], {"chunks": {}, "books": {}, "end": None})
        if m["chunk"] is not None:
            rec["chunks"][int(m["chunk"])] = name
        elif m["end"]:
            rec["end"] = name
        else:
            rec["books"].setdefault(m["book"], {})[int(m["n"])] = name
    return out


class Recording:
    """One recorded fight. `read(name)` gives the parsed JSON of one of its files."""

    def __init__(self, rec_id, files, read):
        self.id, self.files, self.read = rec_id, files, read
        self.numbers = sorted(files["chunks"])
        self.complete = self.numbers == list(range(len(self.numbers)))

    def chunks(self):
        for n in self.numbers:
            if n >= len(self.numbers) or n != self.numbers[n]:
                break  # a file is missing: what comes after it cannot be played
            yield self.read(self.files["chunks"][n])

    def end(self):
        return self.read(self.files["end"]) if self.files["end"] else None

    def book(self, name, n):
        f = self.files["books"].get(name, {}).get(n)
        return self.read(f) if f else None


def folder(path):
    """The recordings of a trace folder, oldest first."""
    path = pathlib.Path(path)
    if not path.is_dir():
        return []
    files = group(p.name for p in path.iterdir() if p.is_file())

    def read(name):
        with open(path / name, encoding="utf-8") as f:
            return json.load(f)

    return [Recording(i, files[i], read) for i in sorted(files) if files[i]["chunks"]]


def nothing(v):
    """The game writes an empty table as null: null, [] and {} are the same thing here."""
    return v is None or (isinstance(v, (list, dict)) and not v)


def differences(a, b, path="", out=None, limit=12):
    """Where two JSON values differ (numbers by value; null, [] and {} are one and the same)."""
    out = [] if out is None else out
    if len(out) >= limit or (nothing(a) and nothing(b)):
        return out
    if isinstance(a, dict) and isinstance(b, dict):
        for k in sorted(set(a) | set(b)):
            differences(a.get(k), b.get(k), f"{path}.{k}", out, limit)
    elif isinstance(a, list) and isinstance(b, list):
        if len(a) != len(b):
            out.append(f"{path}: {len(a)} entries in the game, {len(b)} in the playback")
        for i, (x, y) in enumerate(zip(a, b)):
            differences(x, y, f"{path}[{i + 1}]", out, limit)
    elif isinstance(a, (list, dict)) or isinstance(b, (list, dict)):
        out.append(f"{path}: {short(a)} in the game, {short(b)} in the playback")
    elif isinstance(a, bool) or isinstance(b, bool) or not (isinstance(a, (int, float)) and isinstance(b, (int, float))):
        if a != b or type(a) is not type(b):
            out.append(f"{path}: {short(a)} in the game, {short(b)} in the playback")
    elif a != b:
        out.append(f"{path}: {short(a)} in the game, {short(b)} in the playback")
    return out


def short(v):
    text = "nothing" if nothing(v) else repr(v)
    return text if len(text) <= 60 else text[:57] + "..."


def runtime(autorun, load_json):
    """A fresh Lua with the mod's move reader in it, set up for a playback (see replay.lua)."""
    lua = L.LuaRuntime(unpack_returned_tuples=True)
    host = lua.table()
    host["load_json"] = load_json
    make = lua.eval("function(src, a, h) local f, err = load(src, '@replay.lua'); if not f then error(err) end; return f(a, h) end")
    r = make((HERE / "replay.lua").read_text(encoding="utf-8"), pathlib.Path(autorun).as_posix(), host)
    r.lua = lua
    return lua, r


def play(recording, autorun=AUTORUN, carry=None, tables=None, blank=False):
    """Plays one recording through the scripts in `autorun`.

    carry: a dict {file name: contents}; when given, the reader's files come from it where it has
    them (what an earlier playback saved) and what this playback saves goes into it.
    tables: a folder; when given, the reader is told to use hit tables and is handed the
    hit_table_<monster>.json files of that folder (none where there is none).
    blank: nothing has been learned about any monster (what the hunter's own moves do is kept).
    Returns a dict: counters, stats, same (None when there is nothing to compare with), notes ...
    """
    loads, missing = {}, []

    def load_json(name):
        n = loads[name] = loads.get(name, 0) + 1
        lua = r.lua
        if tables is not None and (name.startswith("hit_table_") or name.startswith("tracks_table_")):
            path = pathlib.Path(tables) / name
            if name.startswith("hit_table_") and path.exists():
                return to_lua(lua, json.loads(path.read_text(encoding="utf-8")))
            return None
        if carry is not None and name in carry:
            return to_lua(lua, carry[name])
        if blank and (name.startswith("moves_") or name.startswith("hitboxes_")):
            return None
        got = recording.book(name, n)
        if got is None and n not in none.get(name, ()):  # the recording has no such read: logic that reads more often
            last = max(recording.files["books"].get(name, {0: None}))
            got = recording.book(name, last) if last else None
            missing.append(f"{name} (read {n})")
        return to_lua(lua, got) if got is not None else None

    lua, r = runtime(autorun, load_json)
    if tables is not None:
        r.force = to_lua(lua, {"use_table": True})

    out = {"id": recording.id, "frames": 0, "files": 0, "monsters": {}, "checks": [], "reader_recorded": None,
           "complete": recording.complete, "seconds": 0.0, "why": None,
           "carried": carry is not None or tables is not None or blank}
    none = {}  # file name -> the reads that found no file
    first_clock = None
    for chunk in recording.chunks():
        frames = chunk.get("frames") or []
        if isinstance(frames, dict):  # (an empty list may have been written as an empty object)
            frames = []
        for entry in frames:
            if isinstance(entry, dict):
                if entry.get("k") == "book" and entry.get("none"):
                    none.setdefault(entry["name"], set()).add(entry["n"])
                elif entry.get("k") == "mon":
                    out["monsters"][entry.get("enum")] = entry.get("label") or entry.get("enum")
        if chunk.get("start"):
            out["reader_recorded"] = chunk["start"].get("reader")
            first_clock = chunk["start"].get("clock")
            r.begin(to_lua(lua, chunk["start"]))
        out["frames"] += r.chunk(to_lua(lua, frames))
        out["files"] += 1
        if first_clock is not None and chunk.get("clock") is not None:
            out["seconds"] = chunk["clock"] - first_clock
        if chunk.get("last"):
            out["why"] = chunk.get("why")
        if chunk.get("check") is not None:
            diff = differences(chunk["check"], from_lua(r.counters()), "check")
            out["checks"].append({"file": chunk.get("n"), "diff": diff})
    out["reader"] = r.moves.VERSION
    out["counters"] = from_lua(r.counters())
    described = from_lua(r.describe())
    out["stats"] = described.get("stats", {})
    out["events"], out["reentries"] = described.get("events", []), described.get("reentries", {})
    out["errors"] = list(from_lua(r.errors) or [])
    out["desync"] = from_lua(r.desync)
    out["missing_reads"] = missing
    out["log_errors"] = [line for line in (from_lua(r.logs) or []) if "ERROR" in line or "FAILED" in line]
    out["books"] = from_lua(r.snapshot()) or {}
    if carry is not None:
        for name, value in out["books"].items():
            carry[name] = json.loads(json.dumps(value))

    # against the game: the counts at the end of every file, and everything at the end
    wrong = [c for c in out["checks"] if c["diff"]]
    end = recording.end()
    end_diff = None
    if end and isinstance(end.get("log"), dict):
        theirs, ours = dict(end["log"].get("stats") or {}), dict(out["stats"])
        theirs.pop("cost", None)
        ours.pop("cost", None)
        end_diff = differences(theirs, ours, "stats")
        differences(end["log"].get("events") or [], out["events"], "events", end_diff)
        differences(end["log"].get("reentries") or {}, out["reentries"], "reentries", end_diff)
        if end.get("books") is not None:  # everything the reader had learned by then
            differences(end["books"], out["books"], "learned", end_diff)
    out["first_wrong"] = wrong[0] if wrong else None
    out["end_diff"] = end_diff
    if not out["checks"] and end_diff is None:
        out["same"] = None
    else:
        out["same"] = not wrong and not end_diff and not out["errors"]
    return out


def rerecord(recording, autorun=AUTORUN):
    """Plays a recording with the mod's fight recorder running on the playback.

    Returns (what that recorder wrote, what the recording holds): the two lists of entries must be
    the same - the recorder writes all the playback is given, and the playback gives all that was
    written.
    """
    loads = {}

    def load_json(name):
        n = loads[name] = loads.get(name, 0) + 1
        got = recording.book(name, n)
        return to_lua(r.lua, got) if got is not None else None

    lua, r = runtime(autorun, load_json)
    chunks = list(recording.chunks())
    r.begin(to_lua(lua, chunks[0]["start"]))
    trace = lua.eval('(require("practice_arena.trace"))')
    trace.CHUNK_FRAMES, trace.CHUNK_BYTES = 10 ** 9, 10 ** 12  # (keep it all in memory)
    trace.start()
    for chunk in chunks:
        r.chunk(to_lua(lua, chunk.get("frames") or []))
    if not trace.active:
        raise RuntimeError("the recorder gave up during the playback: " + str(trace.state))
    again = list(from_lua(trace.active.lines) or [])
    again += list(from_lua(trace.active.pend) or [])
    return again, [e for c in chunks for e in (c.get("frames") or [])]


def cue_line(c):
    cue, geo = c.get("cue", {}), c.get("geo", {})
    return {k: cue.get(k, 0) for k in CUE}, {k: geo.get(k, 0) for k in GEO}


def describe(res, base=None, moves=False):
    """Text lines about one playback (and, side by side, the same recording through other scripts)."""
    names = ", ".join(sorted(str(v) for v in res["monsters"].values())) or "no monster"
    mins, secs = divmod(int(res["seconds"]), 60)
    lines = [f"{res['id']}  {names}  {mins}:{secs:02d}  {res['frames']} updates"
             + ("" if res["complete"] else "  (FILES MISSING: played as far as they go)")]
    cue, geo = cue_line(res["counters"])
    why = res["stats"].get("cue", {}).get("jump_why") or {}

    def row(label, r, cue, geo, why):
        hits = cue["hits"]
        lead = r["counters"].get("cue", {}).get("lead_sum", 0) / hits if hits else 0
        parts = [f"hits {hits}: early {cue['early']}, late {cue['late']}, fast {cue['fast']}, none {cue['none']}"
                 f" (mean lead {lead:.2f} s)",
                 f"jumped {cue['jumped']}" + (" (" + ", ".join(f"{k} {v}" for k, v in sorted(why.items())) + ")" if why else ""),
                 f"false alarms: recording {cue['false_recording']}, learned {cue['false_learned']}, shell {cue['false_shell']}"
                 + (f", table {cue['false_table']}" if cue["false_table"] else ""),
                 f"withdrawn {cue['withdrawn']}",
                 f"recordings right {geo['ok']}/{geo['n']}"]
        return f"  {label:<6}" + "   ".join(parts)

    if base is not None:
        bcue, bgeo = cue_line(base["counters"])
        bwhy = base["stats"].get("cue", {}).get("jump_why") or {}
        lines.append(row("base", base, bcue, bgeo, bwhy))
        lines.append(row("now", res, cue, geo, why))
        changed = [f"{k} {bcue[k]} -> {cue[k]}" for k in CUE if bcue[k] != cue[k]]
        changed += [f"recordings {k} {bgeo[k]} -> {geo[k]}" for k in GEO if bgeo[k] != geo[k]]
        lines.append("  changed: " + (", ".join(changed) if changed else "nothing"))
    else:
        lines.append(row("", res, cue, geo, why))
    for label, r in (("base", base), ("now" if base is not None else "", res)):
        if r is None:
            continue
        tag = f"  {label + ': ' if label else ''}"
        if r["carried"]:
            lines.append(f"{tag}(what the reader knew came from the playbacks before: not compared with the game)")
        elif r["reader_recorded"] != r["reader"]:
            lines.append(f"{tag}recorded by reader v{r['reader_recorded']}, played by v{r['reader']}: its numbers are not"
                         " expected to be those of the game")
        elif r["same"] is None:
            lines.append(f"{tag}nothing of the game's own numbers to compare with")
        elif r["same"]:
            lines.append(f"{tag}same as in the game: yes ({len(r['checks'])} files"
                         + (", and every number at the end)" if r["end_diff"] is not None else "; it has no end file)"))
        else:
            lines.append(f"{tag}same as in the game: NO")
            if r["first_wrong"]:
                lines.append(f"    first file that differs: {r['first_wrong']['file']}")
                lines += [f"      {d}" for d in r["first_wrong"]["diff"][:6]]
            for d in (r["end_diff"] or [])[:8]:
                lines.append(f"    at the end: {d}")
        for e in r["errors"][:5]:
            lines.append(f"{tag}ERROR in the playback: {e}")
        for e in r["log_errors"][:5]:
            lines.append(f"{tag}the reader logged: {e}")
        if r["desync"].get("roster"):
            lines.append(f"{tag}the reader listed the monsters in {r['desync']['roster']} updates the recording has no list for")
        if r["missing_reads"]:
            lines.append(f"{tag}the reader read files the recording has no copy of: {', '.join(r['missing_reads'][:4])}")
    if moves:
        per = res["stats"].get("cue", {}).get("moves") or {}
        rows = sorted(per.items(), key=lambda kv: -(kv[1].get("late", 0) + kv[1].get("none", 0) + kv[1].get("fast", 0)
                                                    + kv[1].get("false_alarm", 0)))
        if rows:
            lines.append("    move                                   hits early  late  fast  none false")
        for name, m in rows:
            lines.append(f"    {name[:38]:<38} {m.get('n', 0):>4} {m.get('early', 0):>5} {m.get('late', 0):>5}"
                         f" {m.get('fast', 0):>5} {m.get('none', 0):>5} {m.get('false_alarm', 0):>5}")
    return lines


def main(argv=None):
    ap = argparse.ArgumentParser(description="Plays recorded fights back through the move reader.")
    ap.add_argument("--dir", default=str(GAME_TRACE), help="the trace folder (default: the game's)")
    ap.add_argument("--id", action="append", help="only this recording (can be given more than once)")
    ap.add_argument("--last", action="store_true", help="only the newest recording")
    ap.add_argument("--scripts", default=str(AUTORUN), help="the autorun folder whose scripts are played")
    ap.add_argument("--base", help="another autorun folder: the same recordings through it, side by side")
    ap.add_argument("--carry", action="store_true", help="what a playback learned goes into the next one")
    ap.add_argument("--moves", action="store_true", help="the cue check move by move")
    ap.add_argument("--out", help="a folder for each playback's full numbers (json)")
    ap.add_argument("--table", action="store_true",
                    help="with hit tables (side by side with the same playback without them, unless --base is given)")
    ap.add_argument("--table-dir", default=str(GAME_DATA), help="where the hit_table_<monster>.json files are")
    ap.add_argument("--blank", action="store_true", help="as if nothing had been learned about any monster")
    args = ap.parse_args(argv)
    try:
        sys.stdout.reconfigure(errors="replace")
    except Exception:
        pass
    recs = folder(args.dir)
    if args.id:
        recs = [r for r in recs if r.id in args.id]
    if args.last:
        recs = recs[-1:]
    if not recs:
        print(f"no recordings in {args.dir}")
        return 1
    carry, base_carry = ({}, {}) if args.carry else (None, None)
    total, base_total, bad = {}, {}, 0
    tables = args.table_dir if args.table else None
    side = args.base or (args.scripts if args.table else None)  # what is played side by side, without tables
    if side and carry is not None:
        base_carry = {}
    for rec in recs:
        res = play(rec, args.scripts, carry, tables, args.blank)
        base = play(rec, side, base_carry, None, args.blank) if side else None
        print("\n".join(describe(res, base, args.moves)))
        for k, v in cue_line(res["counters"])[0].items():
            total[k] = total.get(k, 0) + v
        if base:
            for k, v in cue_line(base["counters"])[0].items():
                base_total[k] = base_total.get(k, 0) + v
        if res["errors"] or (res["same"] is False and not res["carried"] and res["reader_recorded"] == res["reader"]):
            bad += 1
        if args.out:
            out = pathlib.Path(args.out)
            out.mkdir(parents=True, exist_ok=True)
            keep = {k: v for k, v in res.items() if k != "books"}
            (out / f"{rec.id}.json").write_text(json.dumps(keep, indent=1, ensure_ascii=False), encoding="utf-8")
    if len(recs) > 1:
        print("all recordings together:")
        if side:
            print("  base  " + ", ".join(f"{k} {base_total[k]}" for k in CUE))
        print("  " + ("now   " if side else "") + ", ".join(f"{k} {total[k]}" for k in CUE))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
