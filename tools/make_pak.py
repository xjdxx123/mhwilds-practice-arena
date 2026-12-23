"""Packs the floor assets into a patch pak for <game>/pak_mods/.

REFramework (nightly 2026-02-24 or later) loads any *.pak found under
<game>/pak_mods/ at start-up, so the Loose File Loader - which has open
breakage reports on Monster Hunter Wilds - is not needed.

The layout written here is the one NSACloud's RE Asset Library writes for
patch paks (modules/pak/re_pak_utils.py, createPakPatch): KPKA v4.0, no
encryption, no compression, 48-byte entries, plus a manifest entry.

Usage:  python tools/make_pak.py
"""
import importlib.util
import pathlib
import struct
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
ASSETS = ROOT / "tools" / "blender" / "out"
OUT = ASSETS / "practice_arena_floor.pak"
GAME_DIR = "natives/STM/Art/PracticeArena"          # where the game will see the files
PATTERNS = ("pa_floor.mesh.*", "pa_floor.mdf2.*", "pa_bar.mesh.*", "pa_bar.mdf2.*")

ENTRY = struct.Struct("<IIQQQQQ")   # hashLower, hashUpper, offset, size, size, attributes, checksum
HEADER = struct.Struct("<IBBHII")   # magic, major, minor, feature, entry count, fingerprint
MAGIC = 0x414B504B                  # "KPKA"


def load_hash():
    """RE Engine path hash: murmur3 (32 bit, seed 0xFFFFFFFF) of the UTF-16LE path."""
    path = ROOT / "vendor" / "re-mesh-editor" / "src" / "modules" / "hashing" / "mmh3" / "pymmh3.py"
    spec = importlib.util.spec_from_file_location("pymmh3", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    # known value: the engine's hash of the empty string with this seed
    assert mod.hashUTF16("") == 0x81F16F39, hex(mod.hashUTF16(""))
    return mod.hashUTF16


def main():
    hash16 = load_hash()
    files = []
    for pattern in PATTERNS:
        files.extend(sorted(ASSETS.glob(pattern)))
    if len(files) != len(PATTERNS):
        sys.exit("expected one file per pattern in %s, found %s" % (ASSETS, [f.name for f in files]))

    payload = [(GAME_DIR + "/" + f.name, f.read_bytes()) for f in files]
    manifest = "".join(path + "\n" for path, _ in payload) + "__MANIFEST/MANIFEST.TXT\n"
    payload.append(("__MANIFEST/MANIFEST.TXT", manifest.encode("utf-8")))

    offset = HEADER.size + ENTRY.size * len(payload)
    toc, blobs = [], []
    for path, data in payload:
        toc.append(ENTRY.pack(hash16(path.lower()), hash16(path.upper()), offset, len(data), len(data), 0, 0))
        blobs.append(data)
        offset += len(data)

    with open(OUT, "wb") as f:
        f.write(HEADER.pack(MAGIC, 4, 0, 0, len(payload), 0))
        f.write(b"".join(toc))
        f.write(b"".join(blobs))

    # read it back the way a loader would
    raw = OUT.read_bytes()
    magic, major, minor, feature, count, _ = HEADER.unpack_from(raw, 0)
    assert (magic, major, minor, feature, count) == (MAGIC, 4, 0, 0, len(payload))
    for i, (path, data) in enumerate(payload):
        lo, hi, off, csize, dsize, attr, _ = ENTRY.unpack_from(raw, HEADER.size + ENTRY.size * i)
        assert raw[off:off + csize] == data and csize == dsize and attr == 0
        print("  %08X %08X  %8d bytes  %s" % (lo, hi, csize, path))
    print("wrote %s (%d bytes)" % (OUT, len(raw)))


if __name__ == "__main__":
    main()
