"""Draws the outline of an arena from where monsters have stood in recorded fights.

The orange line of practice mode is to mark where a monster's AI works. Where the
map's own floor ends does not say that: on the flat practice floor monsters fight
well beyond the old walls in some places, and never go to other parts the terrain
scan called floor (tools/make_bounds.py). Where monsters HAVE fought, their AI
works. The mod's fight recorder writes where every monster stands, update by
update; this tool takes all recorded fights and draws the line around the ground
they covered:

  * only a monster that stands level with the hunter counts (both on the flat
    practice floor: where a monster waits on the map's own ground before the
    fight, or walks in from, is not the arena);
  * the ground is cut into cells of 2 m; a cell counts when monsters stood in it
    in at least MIN_FIGHTS recordings and for MIN_SAMPLES updates in all (a charge
    across it, or the way a monster once walked, does not count);
  * what is left is rid of everything narrower than three cells, grown by GROW
    cells, its holes are closed, and the piece around the middle of all the
    fighting is kept;
  * its edge, with corners closer than TOLERANCE to a straight line dropped, is
    the outline; the middle of the fighting is its centre.

Usage:
    python tools/make_bounds_from_fights.py [--dir <trace folder>] [--stage ST401] [--picture out.png]
Writes reframework/autorun/practice_arena/bounds_data.lua.
"""
import argparse
import collections
import json
import pathlib
import re
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import make_bounds as mb  # noqa: E402  (trace, simplify, fill: the same outline as from a terrain scan)

GAME_TRACE = pathlib.Path(r"D:\SteamLibrary\steamapps\common\MonsterHunterWilds\reframework\data\PracticeArena\trace")
# Where a stage's arena can be at most (x0, x1, z0, z1): recordings do not say which map they
# are of, and a recorded fight elsewhere must not count.
REGION = {"ST401": (-420.0, -120.0, 40.0, 260.0)}
CELL = 2.0
MIN_FIGHTS = 2
MIN_SAMPLES = 80
GROW = 2
LEVEL = 2.5        # a monster this close (m) to the hunter's height stands on the same floor
NAME = re.compile(r"^(\d{8}_\d{6})_c(\d+)\.json$")
PLACE = re.compile(r";p(d?-?[\d.]+),(-?[\d.]+),(-?[\d.]+),")
HUNTER = re.compile(r"\|Pd?-?[\d.]+,(-?[\d.]+),")


def cells_of(folder, region):
    """cell -> { recording id: updates a monster stood in it }, and how many recordings were read."""
    seen = collections.defaultdict(collections.Counter)
    ids = set()
    for path in sorted(folder.iterdir()):
        m = NAME.match(path.name)
        if not m:
            continue
        try:
            frames = json.loads(path.read_text(encoding="utf-8")).get("frames") or []
        except (OSError, ValueError):
            continue
        height = None  # the hunter's
        for line in frames:
            if not isinstance(line, str):
                continue
            h = HUNTER.search(line)
            if h:
                height = float(h.group(1))
            for x, y, z in PLACE.findall(line):
                x, y, z = float(x.lstrip("d")), float(y), float(z)
                if height is not None and abs(y - height) <= LEVEL and region[0] <= x <= region[1] and region[2] <= z <= region[3]:
                    seen[(int((x - region[0]) // CELL), int((z - region[2]) // CELL))][m.group(1)] += 1
                    ids.add(m.group(1))
    return seen, len(ids)


def outline(seen, region):
    ground = {c for c, by in seen.items() if len(by) >= MIN_FIGHTS and sum(by.values()) >= MIN_SAMPLES}
    # rid of what is narrow: a cell stays when it has its neighbours on all four sides, and then
    # those neighbours come back
    core = {c for c in ground if all((c[0] + di, c[1] + dj) in ground for di, dj in mb.DIRS)}
    ground = core | {(i + di, j + dj) for i, j in core for di, dj in mb.DIRS}
    if not ground:
        return None
    # the middle of all the fighting
    total = sum(sum(seen[c].values()) for c in ground)
    mean = (sum(c[0] * sum(seen[c].values()) for c in ground) / total, sum(c[1] * sum(seen[c].values()) for c in ground) / total)
    for _ in range(GROW):
        ground = ground | {(i + di, j + dj) for i, j in ground for di in (-1, 0, 1) for dj in (-1, 0, 1)}
    middle = min(ground, key=lambda c: (c[0] - mean[0]) ** 2 + (c[1] - mean[1]) ** 2)
    piece = mb.fill(middle, lambda a, b: b in ground)
    lo_i, hi_i = min(c[0] for c in piece) - 1, max(c[0] for c in piece) + 1
    lo_j, hi_j = min(c[1] for c in piece) - 1, max(c[1] for c in piece) + 1
    outside = mb.fill((lo_i, lo_j), lambda a, b: lo_i <= b[0] <= hi_i and lo_j <= b[1] <= hi_j and b not in piece)
    solid = {(i, j) for i in range(lo_i, hi_i + 1) for j in range(lo_j, hi_j + 1) if (i, j) not in outside}

    def world(ci, cj):  # a cell corner
        return region[0] + ci * CELL, region[2] + cj * CELL

    loop = [world(ci, cj) for ci, cj in mb.trace(solid)]
    points = mb.simplify(loop, mb.TOLERANCE)
    area = 0.0
    for k in range(len(points)):
        x1, z1 = points[k]
        x2, z2 = points[(k + 1) % len(points)]
        area += x1 * z2 - x2 * z1
    cx, cz = world(middle[0] + 0.5, middle[1] + 0.5)
    inside = sum(sum(by.values()) for c, by in seen.items() if c in solid)
    everything = sum(sum(by.values()) for by in seen.values())
    return {"center": (cx, cz), "points": points, "area": abs(area) / 2, "cells": solid,
            "inside": inside / everything, "samples": everything,
            "x": (min(p[0] for p in points), max(p[0] for p in points)),
            "z": (min(p[1] for p in points), max(p[1] for p in points))}


def picture(path, seen, o, region, old):
    from PIL import Image, ImageDraw
    s = 4
    img = Image.new("RGB", (int((region[1] - region[0]) * s), int((region[3] - region[2]) * s)), (18, 20, 24))
    dr = ImageDraw.Draw(img, "RGBA")

    def px(x, z):
        return (x - region[0]) * s, (region[3] - z) * s

    for (i, j), by in seen.items():
        x, z = region[0] + i * CELL, region[2] + j * CELL
        a, b = px(x, z + CELL), px(x + CELL, z)
        dr.rectangle([a[0], a[1], b[0] - 1, b[1] - 1], fill=(235, 90, 215, min(255, 40 + 12 * sum(by.values()) // 10)))
    if old:
        pts = [px(x, z) for x, z in old]
        dr.line(pts + [pts[0]], fill=(150, 150, 150, 255), width=2)
    pts = [px(x, z) for x, z in o["points"]]
    dr.line(pts + [pts[0]], fill=(255, 150, 30, 255), width=3)
    c = px(*o["center"])
    dr.ellipse([c[0] - 6, c[1] - 6, c[0] + 6, c[1] + 6], outline=(255, 255, 255, 255), width=2)
    img.save(path)


def old_points(stage):
    try:
        text = mb.OUT.read_text(encoding="ascii")
    except OSError:
        return None
    body = text.split(stage + " = {", 1)
    if len(body) < 2:
        return None
    pts = [(float(a), float(b)) for a, b in re.findall(r"\{ x = (-?[\d.]+), z = (-?[\d.]+) \}", body[1])]
    return pts[1:] if len(pts) > 3 else None  # (the first is the centre)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--dir", default=str(GAME_TRACE), help="the trace folder (default: the game's)")
    ap.add_argument("--stage", default="ST401")
    ap.add_argument("--picture", help="a picture of it: where monsters stood, the old line (grey), the new one (orange)")
    args = ap.parse_args()
    region = REGION[args.stage]
    seen, fights = cells_of(pathlib.Path(args.dir), region)
    o = outline(seen, region)
    if not o:
        sys.exit("no monster stood anywhere in %s in the recordings of %s" % (args.stage, args.dir))
    print("%s: %d recorded fights, %d updates of a monster standing there; outline %.0f m2 with %d points, "
          "x %.0f..%.0f, z %.0f..%.0f, centre (%.1f, %.1f); %.1f%% of where monsters stood is inside" % (
              args.stage, fights, o["samples"], o["area"], len(o["points"]), o["x"][0], o["x"][1], o["z"][0], o["z"][1],
              o["center"][0], o["center"][1], 100 * o["inside"]))
    if args.picture:
        picture(args.picture, seen, o, region, old_points(args.stage))
    lines = [
        "-- Outline of each arena (world x, z): the ground monsters have fought on in recorded fights,",
        "-- generated by tools/make_bounds_from_fights.py. Do not edit by hand.",
        "return {",
        "    %s = {" % args.stage,
        "        source = %s," % json.dumps("%d recorded fights" % fights),
        "        center = { x = %.2f, z = %.2f }," % o["center"],
        "        points = {",
    ]
    for x, z in o["points"]:
        lines.append("            { x = %.2f, z = %.2f }," % (x, z))
    lines += ["        },", "    },", "}"]
    mb.OUT.write_text("\n".join(lines) + "\n", encoding="ascii")
    print("wrote", mb.OUT)


if __name__ == "__main__":
    main()
