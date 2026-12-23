"""Turns a grid scan of an arena (grid_<stage>_<time>.json, written by the
mod's "Grid scan") into the outline of the arena's real floor.

The outline is where the map's own floor ends. The monsters' navigation data
only covers that floor, so outside of it their AI stops working properly.
The mod draws this outline on the flat practice floor and keeps new monsters
inside it.

Usage:
    python tools/make_bounds.py <grid json> [more grid json ...]
Writes reframework/autorun/practice_arena/bounds_data.lua (one entry per stage).
"""
import collections
import json
import math
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "reframework" / "autorun" / "practice_arena" / "bounds_data.lua"

STEP_LIMIT = 1.6   # two neighbouring cells (2 m apart) belong to the same floor if they differ less than
                   # this (m): about 39 degrees, so ramps and slopes count as floor, walls do not
# The map's own "enemy zone" box (x0, x1, z0, z1), read from the zone report of a flatten run with
# "Measure the ground" on. Slopes that leave the arena are cut off there.
CLIP = {"ST401": (-351.0, -125.0, 95.0, 228.0)}
ERODE = 1          # the outline is drawn this many cells inside the measured edge
TOLERANCE = 1.2    # corners of the cell outline closer than this to a straight line are dropped (m)

DIRS = ((1, 0), (0, 1), (-1, 0), (0, -1))


def fill(start, ok):
    seen = {start}
    queue = collections.deque([start])
    while queue:
        i, j = queue.popleft()
        for di, dj in DIRS:
            c = (i + di, j + dj)
            if c not in seen and ok((i, j), c):
                seen.add(c)
                queue.append(c)
    return seen


def trace(cells):
    """Outer boundary of a set of cells as a loop of cell corners (inside on the left)."""
    edges = collections.defaultdict(list)
    for i, j in cells:
        if (i, j - 1) not in cells:
            edges[(i, j)].append((i + 1, j))
        if (i + 1, j) not in cells:
            edges[(i + 1, j)].append((i + 1, j + 1))
        if (i, j + 1) not in cells:
            edges[(i + 1, j + 1)].append((i, j + 1))
        if (i - 1, j) not in cells:
            edges[(i, j + 1)].append((i, j))
    loops = []
    while edges:
        start = next(iter(edges))
        loop, cur, prev_dir = [start], start, None
        while True:
            outs = edges[cur]
            if prev_dir is None or len(outs) == 1:
                nxt = outs[0]
            else:  # two regions touch at a corner: turn left to stay on this one
                def turn(c):
                    d = (c[0] - cur[0], c[1] - cur[1])
                    return prev_dir[0] * d[1] - prev_dir[1] * d[0]
                nxt = max(outs, key=turn)
            outs.remove(nxt)
            if not outs:
                del edges[cur]
            prev_dir = (nxt[0] - cur[0], nxt[1] - cur[1])
            cur = nxt
            if cur == start:
                break
            loop.append(cur)
        loops.append(loop)
    return max(loops, key=len)


def simplify(points, tol):
    """Douglas-Peucker on a closed loop."""
    def dist(p, a, b):
        ax, az, bx, bz = a[0], a[1], b[0], b[1]
        dx, dz = bx - ax, bz - az
        length = math.hypot(dx, dz)
        if length < 1e-9:
            return math.hypot(p[0] - ax, p[1] - az)
        return abs(dx * (p[1] - az) - dz * (p[0] - ax)) / length

    def rec(seg):
        if len(seg) < 3:
            return seg[:1]
        worst, at = 0.0, 0
        for k in range(1, len(seg) - 1):
            d = dist(seg[k], seg[0], seg[-1])
            if d > worst:
                worst, at = d, k
        if worst <= tol:
            return seg[:1]
        return rec(seg[:at + 1]) + rec(seg[at:])

    far = max(range(len(points)), key=lambda k: math.hypot(points[k][0] - points[0][0], points[k][1] - points[0][1]))
    return rec(points[:far + 1]) + rec(points[far:] + points[:1])


def outline(grid):
    n, step, origin, radius = grid["size"], grid["step"], grid["origin"], grid["radius"]
    ground, no_hit = grid["ground"], grid["no_hit"]

    def height(c):
        return ground[c[1] * n + c[0]]

    def on_grid(c):
        return 0 <= c[0] < n and 0 <= c[1] < n

    clip = CLIP.get(grid["context"]["stage_name"])

    def in_zone(c):
        if not clip:
            return True
        x = origin["x"] - radius + c[0] * step
        z = origin["z"] - radius + c[1] * step
        return clip[0] <= x <= clip[1] and clip[2] <= z <= clip[3]

    start = (n // 2, n // 2)  # the hunter stood in the middle of the scan
    floor = fill(start, lambda a, b: on_grid(b) and in_zone(b) and height(b) != no_hit
                 and abs(height(b) - height(a)) <= STEP_LIMIT)
    # rocks and pillars standing on the floor are holes in it: close them
    outside = fill((-1, -1), lambda a, b: -1 <= b[0] <= n and -1 <= b[1] <= n and b not in floor)
    solid = {(i, j) for i in range(n) for j in range(n) if (i, j) not in outside}
    holes = len(solid) - len(floor)
    for _ in range(ERODE):
        solid = {c for c in solid if all((c[0] + di, c[1] + dj) in solid for di, dj in DIRS)}
    mean = (sum(c[0] for c in solid) / len(solid), sum(c[1] for c in solid) / len(solid))
    middle = min(solid, key=lambda c: (c[0] - mean[0]) ** 2 + (c[1] - mean[1]) ** 2)
    solid = fill(middle, lambda a, b: b in solid)  # drop pieces the shrinking cut off

    def world(ci, cj):  # a cell corner
        return origin["x"] - radius + (ci - 0.5) * step, origin["z"] - radius + (cj - 0.5) * step

    loop = [world(ci, cj) for ci, cj in trace(solid)]
    points = simplify(loop, TOLERANCE)
    area = 0.0
    for k in range(len(points)):
        x1, z1 = points[k]
        x2, z2 = points[(k + 1) % len(points)]
        area += x1 * z2 - x2 * z1
    cx, cz = world(middle[0] + 0.5, middle[1] + 0.5)
    return {
        "stage": grid["context"]["stage_name"], "center": (cx, cz), "points": points,
        "floor_area": len(floor) * step * step, "holes_closed": holes, "corners": len(loop),
        "outline_area": abs(area) / 2, "source": grid.get("tag"),
        "x": (min(p[0] for p in points), max(p[0] for p in points)),
        "z": (min(p[1] for p in points), max(p[1] for p in points)),
    }


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    entries = []
    for arg in sys.argv[1:]:
        grid = json.loads(pathlib.Path(arg).read_text(encoding="utf-8"))
        o = outline(grid)
        entries.append(o)
        print("%s: floor %.0f m2 (+%d hole cells closed), outline %.0f m2 with %d points (from %d corners), "
              "x %.0f..%.0f, z %.0f..%.0f, centre (%.1f, %.1f)" % (
                  o["stage"], o["floor_area"], o["holes_closed"], o["outline_area"], len(o["points"]), o["corners"],
                  o["x"][0], o["x"][1], o["z"][0], o["z"][1], o["center"][0], o["center"][1]))
    lines = [
        "-- Outline of each arena's real floor (world x, z), generated by tools/make_bounds.py",
        "-- from a grid scan. Do not edit by hand.",
        "return {",
    ]
    for o in entries:
        lines.append("    %s = {" % o["stage"])
        lines.append("        source = %s," % json.dumps(o["source"]))
        lines.append("        center = { x = %.2f, z = %.2f }," % o["center"])
        lines.append("        points = {")
        for x, z in o["points"]:
            lines.append("            { x = %.2f, z = %.2f }," % (x, z))
        lines.append("        },")
        lines.append("    },")
    lines.append("}")
    OUT.write_text("\n".join(lines) + "\n", encoding="ascii")
    print("wrote", OUT)


if __name__ == "__main__":
    main()
