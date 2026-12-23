# Builds the practice-arena floor and exports it for Monster Hunter Wilds.
#
# Run through tools/blender/build_floor.ps1 (it points Blender at a private
# scripts/config folder, so the user's own Blender setup is never touched):
#   blender --background --factory-startup --python make_floor.py -- <out_dir>
#
# The floor is one flat square, top face at height 0, centred on the origin.
# The grid is GEOMETRY, not a texture: the square is cut into "tile" faces
# and "line" faces that share the same plane and get two materials. Both
# materials come from RE Mesh Editor's "Stage Simple" preset for Wilds, which
# only uses textures that ship with the game (NullWhite etc.), so no texture
# has to be converted. Colours are plain material parameters.
import os
import sys
import json
import traceback

import bpy
import bmesh
import addon_utils

ADDON = "RE-Mesh-Editor-main"
MESH_VERSION = "241111606"   # Monster Hunter Wilds .mesh
MDF_VERSION = "45"           # Monster Hunter Wilds .mdf2

HALF = 150.0        # the floor is 2*HALF metres wide
STEP = 5.0          # one grid line every STEP metres
LINE_W = 0.10       # width of a normal line
MAJOR_EVERY = 5     # every 5th line (25 m) is a thick one
MAJOR_W = 0.30

MAT_BASE = "PA_FloorBase"
MAT_LINE = "PA_FloorLine"
COLOR_BASE = (0.42, 0.44, 0.47, 1.0)
COLOR_LINE = (0.13, 0.14, 0.16, 1.0)
ROUGHNESS = 0.85

NAME = "pa_floor"

# Second asset: a flat 1 m x 1 m square in a signal colour. The mod stretches
# copies of it into the line that marks the edge of the arena's real floor.
BAR_NAME = "pa_bar"
MAT_BAR = "PA_Bar"
COLOR_BAR = (1.0, 0.38, 0.02, 1.0)


def out_dir():
    argv = sys.argv
    if "--" in argv:
        rest = argv[argv.index("--") + 1:]
        if rest:
            return os.path.abspath(rest[0])
    return os.path.abspath(os.path.join(os.path.dirname(__file__), "out"))


def breakpoints():
    """Returns sorted cut positions along one axis and, per interval, whether it is a line."""
    n = int(round(2 * HALF / STEP))
    cuts = {-HALF, HALF}
    line_spans = []
    for k in range(n + 1):
        c = -HALF + k * STEP
        w = MAJOR_W if k % MAJOR_EVERY == 0 else LINE_W
        a, b = max(-HALF, c - w / 2), min(HALF, c + w / 2)
        cuts.add(a)
        cuts.add(b)
        line_spans.append((a, b))
    cuts = sorted(cuts)
    is_line = []
    for i in range(len(cuts) - 1):
        mid = (cuts[i] + cuts[i + 1]) / 2
        is_line.append(any(a <= mid <= b for a, b in line_spans))
    return cuts, is_line


def build_object(name, quads, material):
    """quads: list of (x0, x1, y0, y1). Makes a triangulated mesh object with planar UVs."""
    bm = bmesh.new()
    uv = bm.loops.layers.uv.new("UVMap")
    verts = {}

    def vert(x, y):
        key = (round(x, 5), round(y, 5))
        v = verts.get(key)
        if v is None:
            v = bm.verts.new((x, y, 0.0))
            verts[key] = v
        return v

    for x0, x1, y0, y1 in quads:
        # counter-clockwise seen from above (+Z) so the normal points up
        face = bm.faces.new((vert(x0, y0), vert(x1, y0), vert(x1, y1), vert(x0, y1)))
        for loop in face.loops:
            loop[uv].uv = (loop.vert.co.x / STEP, loop.vert.co.y / STEP)
    bmesh.ops.triangulate(bm, faces=bm.faces[:])
    bm.normal_update()
    mesh = bpy.data.meshes.new(name)
    bm.to_mesh(mesh)
    bm.free()
    mesh.materials.append(material)
    obj = bpy.data.objects.new(name, mesh)
    return obj


def make_mesh_collection():
    cuts, is_line = breakpoints()
    tiles, lines = [], []
    for i in range(len(cuts) - 1):
        for j in range(len(cuts) - 1):
            quad = (cuts[i], cuts[i + 1], cuts[j], cuts[j + 1])
            (lines if (is_line[i] or is_line[j]) else tiles).append(quad)

    col = bpy.data.collections.new(NAME + ".mesh")
    col["~TYPE"] = "RE_MESH_COLLECTION"
    bpy.context.scene.collection.children.link(col)

    mat_base = bpy.data.materials.new(MAT_BASE)
    mat_line = bpy.data.materials.new(MAT_LINE)
    base = build_object("Group_0_Sub_0__" + MAT_BASE, tiles, mat_base)
    line = build_object("Group_0_Sub_1__" + MAT_LINE, lines, mat_line)
    col.objects.link(base)
    col.objects.link(line)
    return col, {"tiles": len(tiles), "lines": len(lines),
                 "base_verts": len(base.data.vertices), "line_verts": len(line.data.vertices)}


def set_prop(material_obj, name, value):
    for prop in material_obj.re_mdf_material.propertyList_items:
        if prop.prop_name == name:
            if prop.data_type == "COLOR":
                prop.color_value = value
            elif prop.data_type == "VEC4":
                prop.float_vector_value = value
            elif prop.data_type == "BOOL":
                prop.bool_value = bool(value)
            else:
                prop.float_value = value
            return True
    return False


def make_bar_collection():
    col = bpy.data.collections.new(BAR_NAME + ".mesh")
    col["~TYPE"] = "RE_MESH_COLLECTION"
    bpy.context.scene.collection.children.link(col)
    mat = bpy.data.materials.new(MAT_BAR)
    bar = build_object("Group_0_Sub_0__" + MAT_BAR, [(-0.5, 0.5, -0.5, 0.5)], mat)
    col.objects.link(bar)
    return col, {"verts": len(bar.data.vertices)}


def make_mdf_collection(addon, name=NAME, materials=None):
    from importlib import import_module
    presets = import_module(ADDON + ".modules.mdf.re_mdf_presets")
    blender_mdf = import_module(ADDON + ".modules.mdf.blender_re_mdf")

    bpy.context.scene.re_mdf_toolpanel.activeGame = "MHWILDS"
    col = blender_mdf.createMDFCollection(name + ".mdf2")
    preset = os.path.join(presets.PRESET_DIR, "MHWILDS", "Stage Simple.json")
    report = {"preset": preset, "materials": []}
    for mat_name, color in (materials or ((MAT_BASE, COLOR_BASE), (MAT_LINE, COLOR_LINE))):
        before = set(o.name for o in col.all_objects)
        presets.readPresetJSON(preset, col)
        new = [o for o in col.all_objects if o.name not in before and o.get("~TYPE") == "RE_MDF_MATERIAL"]
        if len(new) != 1:
            raise RuntimeError("preset did not create exactly one material object (%d)" % len(new))
        obj = new[0]
        obj.re_mdf_material.materialName = mat_name
        ok_c = set_prop(obj, "ColorParam", color)
        ok_rt = set_prop(obj, "RayTrace_BaseColor", color)
        ok_r = set_prop(obj, "RoughnessParam", ROUGHNESS)
        ok_m = set_prop(obj, "MetalParam", 0.0)
        report["materials"].append({
            "name": mat_name, "object": obj.name, "mmtr": obj.re_mdf_material.mmtrPath,
            "set": {"ColorParam": ok_c, "RayTrace_BaseColor": ok_rt, "RoughnessParam": ok_r, "MetalParam": ok_m},
            "textures": [(b.textureType, b.path) for b in obj.re_mdf_material.textureBindingList_items],
        })
    return col, report


def main():
    out = out_dir()
    os.makedirs(out, exist_ok=True)
    report = {"blender": bpy.app.version_string, "out": out, "ok": False}
    try:
        addon = addon_utils.enable(ADDON, default_set=True, persistent=False)
        if addon is None:
            raise RuntimeError("could not enable " + ADDON)
        report["addon_version"] = list(addon.bl_info.get("version", ()))

        from importlib import import_module
        blender_mesh = import_module(ADDON + ".modules.mesh.blender_re_mesh")
        blender_mdf = import_module(ADDON + ".modules.mdf.blender_re_mdf")

        mesh_col, stats = make_mesh_collection()
        report["geometry"] = stats

        mesh_path = os.path.join(out, NAME + ".mesh." + MESH_VERSION)
        options = {
            "targetCollection": mesh_col.name, "selectedOnly": False, "exportAllLODs": True,
            "exportBlendShapes": False, "rotate90": True, "useBlenderMaterialName": False,
            "preserveBoneMatrices": False, "exportBoundingBoxes": False,
            "autoSolveRepeatedUVs": False, "preserveSharpEdges": False,
        }
        report["mesh_export"] = bool(blender_mesh.exportREMeshFile(mesh_path, options))
        report["mesh_path"] = mesh_path
        report["mesh_bytes"] = os.path.getsize(mesh_path) if os.path.exists(mesh_path) else 0

        mdf_col, mdf_report = make_mdf_collection(addon)
        report["mdf"] = mdf_report
        mdf_path = os.path.join(out, NAME + ".mdf2." + MDF_VERSION)
        report["mdf_export"] = bool(blender_mdf.exportMDFFile(mdf_path, mdf_col.name))
        report["mdf_path"] = mdf_path
        report["mdf_bytes"] = os.path.getsize(mdf_path) if os.path.exists(mdf_path) else 0

        # the edge-line bar, same way
        bar_col, bar_stats = make_bar_collection()
        bar = {"geometry": bar_stats}
        bar_mesh_path = os.path.join(out, BAR_NAME + ".mesh." + MESH_VERSION)
        bar_options = dict(options)
        bar_options["targetCollection"] = bar_col.name
        bar["mesh_export"] = bool(blender_mesh.exportREMeshFile(bar_mesh_path, bar_options))
        bar["mesh_bytes"] = os.path.getsize(bar_mesh_path) if os.path.exists(bar_mesh_path) else 0
        bar_mdf_col, bar_mdf_report = make_mdf_collection(addon, BAR_NAME, ((MAT_BAR, COLOR_BAR),))
        bar["mdf"] = bar_mdf_report
        bar_mdf_path = os.path.join(out, BAR_NAME + ".mdf2." + MDF_VERSION)
        bar["mdf_export"] = bool(blender_mdf.exportMDFFile(bar_mdf_path, bar_mdf_col.name))
        bar["mdf_bytes"] = os.path.getsize(bar_mdf_path) if os.path.exists(bar_mdf_path) else 0
        report["bar"] = bar

        report["ok"] = bool(report["mesh_export"] and report["mdf_export"]
                            and report["mesh_bytes"] > 0 and report["mdf_bytes"] > 0
                            and bar["mesh_export"] and bar["mdf_export"]
                            and bar["mesh_bytes"] > 0 and bar["mdf_bytes"] > 0)
    except Exception:
        report["error"] = traceback.format_exc()
        traceback.print_exc()
    with open(os.path.join(out, "build_report.json"), "w", encoding="utf-8") as f:
        json.dump(report, f, indent=1)
    print("BUILD_REPORT " + json.dumps({k: report.get(k) for k in ("ok", "mesh_bytes", "mdf_bytes", "geometry")}))
    bar = report.get("bar") or {}
    print("BUILD_REPORT_BAR " + json.dumps({k: bar.get(k) for k in ("mesh_export", "mdf_export", "mesh_bytes", "mdf_bytes")}))
    if not report["ok"]:
        sys.exit(1)


main()
