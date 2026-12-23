"""Runs the mod's Lua scripts against a fake REFramework environment.

Catches syntax errors and mistakes in our own logic before a game launch.
It does NOT prove that any game type or method name is right.

The harness also records fights with the mod's fight recorder; each of them is
then played back through tools/replay and must come to the very numbers the
"game" (the harness) had.

Needs the `lupa` package (pip install lupa). Usage:
    python tools/smoke/run_smoke.py
"""
import json
import pathlib
import random
import struct
import sys

try:
    from lupa import lua54 as L
except Exception:  # older lupa builds ship a single runtime
    import lupa as L

here = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(here.parent / "replay"))
import replay  # noqa: E402

autorun = (here.parent.parent / "reframework" / "autorun").as_posix()
lua = L.LuaRuntime(unpack_returned_tuples=True)
run = lua.eval(
    "function(src, a) local f, err = load(src, 'harness'); "
    "if not f then error(err) end; return f(a) end"
)
res = run((here / "harness.lua").read_text(encoding="utf-8"), autorun)
logs = list(res["logs"].values())
saved = sorted(set(res["saved"].values()))
errors = [l for l in logs if "ERROR" in l or "FAILED" in l]
for line in logs:
    if "recorded a fight" in line:
        print(line)

# Numbers must come back from the recorder's text exactly: the game's 32-bit floats (nine digits)
# and anything else (17 digits), negative zero included.
text = lua.eval('require("practice_arena.trace")._text')
lua2, r2 = replay.runtime(autorun, lambda name: None)
f32 = lambda v: struct.unpack("<f", struct.pack("<f", v))[0]
bits = lambda v: struct.pack("<d", float(v))
rng = random.Random(7)
vectors = [[0.0, -0.0, 1.0], [-0.0, -0.0, -0.0], [1e-30, -1e30, 16777217.0], [0.1, 0.2, 0.3],
           [f32(0.1), f32(-123.456), f32(3.0e-12)], [f32(1234567.9), -0.0, f32(-0.007)], [1, 2, 3]]
for _ in range(400):
    exact = rng.random() < 0.6
    v = [rng.uniform(-500, 500) * 10 ** rng.randint(-6, 3) for _ in range(7)]
    vectors.append([f32(x) for x in v] if exact else v)
n_exact = n_long = 0
for v in vectors:
    for size, fn in ((1, text.g1), (3, text.g3), (4, text.g4), (5, text.g5), (7, text.g7)):
        if size > len(v):
            continue
        got = fn(*v[:size])
        out = lua2.table()
        n = r2._text.numbers(got, out)
        back = [out[i + 1] for i in range(n)]
        if n != size or any(bits(a) != bits(b) for a, b in zip(v[:size], back)):
            errors.append(f"numbers did not come back exactly: {v[:size]} -> {got} -> {back}")
        if got.startswith("d"):
            n_long += 1
        else:
            n_exact += 1
            if any(len(tok.lstrip("-").split("e")[0].replace(".", "").lstrip("0")) > 9 for tok in got.split(",")):
                errors.append(f"a 32-bit float written with more than nine digits: {got}")
if not (n_exact > 300 and n_long > 300):
    errors.append(f"both ways of writing numbers must be tried: {n_exact} short, {n_long} long")
for t, want in ((1234.567, "1234.567"), (0.1 + 0.2, None), (500.0 + 1 / 60, None), (98765.001, "98765.001")):
    got = text.clock(t)
    if (want and got != want) or float(got) != t:
        errors.append(f"a clock reading did not come back exactly: {t!r} -> {got}")
for v in (0, 2, 4294967295, 0.4, 2.0, -1.5, 1e-7, None):
    got = text.value(v)
    back = r2._text.value(got)
    if back != v or type(back) is not type(v):
        errors.append(f"a noted value did not come back exactly: {v!r} -> {got} -> {back!r}")

# The recordings, as the files they would be: through JSON text and back.
# (The game's json writes an empty table as null - seen in its files, 2026-12-22 - so that is done here too.)
def as_the_game_writes(v):
    if isinstance(v, dict):
        return {k: as_the_game_writes(x) for k, x in v.items()} or None
    if isinstance(v, list):
        return [as_the_game_writes(x) for x in v] or None
    return v


files = {name: as_the_game_writes(json.loads(json.dumps(replay.from_lua(t)))) for name, t in res["trace"].items()}
if len(sys.argv) > 2 and sys.argv[1] == "--dump":  # keep them, for trying tools/replay/replay.py by hand
    out_dir = pathlib.Path(sys.argv[2])
    out_dir.mkdir(parents=True, exist_ok=True)
    for name, value in files.items():
        (out_dir / name).write_text(json.dumps(value), encoding="utf-8")
recordings = replay.group(files)
played = 0
for rec_id in sorted(recordings):
    rec = replay.Recording(rec_id, recordings[rec_id], files.__getitem__)
    result = replay.play(rec, autorun)
    played += 1
    text = replay.describe(result)
    print("playback " + text[0])
    for line in text[1:]:
        print("  " + line)
    if result["same"] is not True:
        errors.append(f"playback of {rec_id} did not come to the numbers of the recorded run")
    if not rec.complete or rec.end() is None or result["reader_recorded"] != result["reader"]:
        errors.append(f"recording {rec_id} is not whole (files missing, no end file or no reader version)")
    if result["desync"].get("roster") or result["missing_reads"] or result["log_errors"]:
        errors.append(f"playback of {rec_id} asked for something the recording does not have")
if played < 2:
    errors.append(f"expected the scripted fight and the idle frames to be recorded, got {played} recording(s)")
fight = [replay.play(replay.Recording(i, recordings[i], files.__getitem__), autorun) for i in recordings
         if recordings[i]["end"] and files[recordings[i]["end"]]["why"] == "harness"]
if len(fight) != 1 or fight[0]["counters"]["cue"]["hits"] < 40:
    errors.append("the scripted fight was not recorded, or its playback has no hits in it")
else:
    # The recorder, run on the playback of the fight, must write the very recording that is played.
    again, orig = replay.rerecord(replay.Recording(fight[0]["id"], recordings[fight[0]["id"]], files.__getitem__), autorun)
    again = [as_the_game_writes(e) for e in again]
    if len(orig) < 12000 or again != orig:
        where = next((i for i, (a, b) in enumerate(zip(again, orig)) if a != b), min(len(again), len(orig)))
        errors.append(f"recorded again while it was played, the fight is not the same recording: {len(again)} entries "
                      f"against {len(orig)}, first difference at entry {where}")
    print(f"recorded again while played: {len(again)} entries, {sum(a == b for a, b in zip(again, orig))} the same")

print(f"{lua.eval('_VERSION')}: {len(saved)} distinct files saved, {len(logs)} log lines, "
      f"{played} recordings played back, {len(errors)} errors")
for line in errors:
    print("  !!", line)
sys.exit(1 if errors else 0)
