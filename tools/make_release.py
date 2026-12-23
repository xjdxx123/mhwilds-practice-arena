"""Builds the release zip: everything a player extracts into the game folder.

    python tools/make_release.py            -> dist/PracticeArena-<VERSION>.zip
    python tools/make_release.py --no-data  -> the same without the learned move data

In the zip (paths as they are to sit in the game folder):
    reframework/autorun/practice_arena.lua, reframework/autorun/practice_arena/*.lua   the scripts
    pak_mods/practice_arena_floor.pak                                                  the grid floor
    reframework/data/PracticeArena/*.json     what was learned so far (data/PracticeArena of this repo)
    PracticeArena-README.md, PracticeArena-LICENSE.txt
"""
import argparse
import pathlib
import sys
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
PAK = ROOT / "tools" / "blender" / "out" / "practice_arena_floor.pak"
STAMP = (2026, 1, 1, 0, 0, 0)  # the same zip for the same files, whenever it is built


def members(with_data):
    """(path in the zip, file) for everything that goes in, in a fixed order."""
    out = []
    autorun = ROOT / "reframework" / "autorun"
    for f in sorted(autorun.rglob("*.lua")):
        out.append(("reframework/autorun/" + f.relative_to(autorun).as_posix(), f))
    out.append(("pak_mods/practice_arena_floor.pak", PAK))
    if with_data:
        for f in sorted((ROOT / "data" / "PracticeArena").glob("*.json")):
            out.append(("reframework/data/PracticeArena/" + f.name, f))
    out.append(("PracticeArena-README.md", ROOT / "README.md"))
    out.append(("PracticeArena-LICENSE.txt", ROOT / "LICENSE"))
    return out


def main(argv=None):
    ap = argparse.ArgumentParser(description="Builds the release zip.")
    ap.add_argument("--version", default=(ROOT / "VERSION").read_text(encoding="ascii").strip())
    ap.add_argument("--no-data", action="store_true", help="leave the learned move data out")
    args = ap.parse_args(argv)
    files = members(not args.no_data)
    missing = [str(f) for _, f in files if not f.is_file()]
    if missing:
        sys.exit("missing: " + ", ".join(missing))
    scripts = [name for name, _ in files if name.endswith(".lua")]
    if "reframework/autorun/practice_arena.lua" not in scripts or len(scripts) < 10:
        sys.exit("the scripts are not all there")
    out_dir = ROOT / "dist"
    out_dir.mkdir(exist_ok=True)
    out = out_dir / f"PracticeArena-{args.version}{'-nodata' if args.no_data else ''}.zip"
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for name, f in files:
            info = zipfile.ZipInfo(name, STAMP)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            z.writestr(info, f.read_bytes())
    with zipfile.ZipFile(out) as z:
        bad = z.testzip()
        if bad:
            sys.exit("the zip is broken at " + bad)
        total = sum(i.file_size for i in z.infolist())
    data = sum(1 for name, _ in files if "/data/" in name)
    print(f"{out.relative_to(ROOT).as_posix()}: {len(files)} files ({len(scripts)} scripts, {data} data files), "
          f"{total / 1e6:.1f} MB unpacked, {out.stat().st_size / 1e6:.1f} MB zipped")
    return 0


if __name__ == "__main__":
    sys.exit(main())
