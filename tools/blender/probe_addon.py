# Loads RE Mesh Editor for this Blender session only and reports what registered.
import bpy, addon_utils, sys, traceback
print("BLENDER", bpy.app.version_string, "background:", bpy.app.background)
name = "RE-Mesh-Editor-main"
try:
    mod = addon_utils.enable(name, default_set=False, persistent=False)
    print("enable ->", mod)
except Exception:
    traceback.print_exc()
print("in preferences.addons:", name in bpy.context.preferences.addons)
for op in ("re_mesh.exportfile", "re_mdf.exportfile", "re_mdf.create_mdf_collection", "re_mesh.create_mesh_collection"):
    a, b = op.split(".")
    print(op, hasattr(getattr(bpy.ops, a), b), end=" | ")
print()
print("scene has re_mdf_toolpanel:", hasattr(bpy.context.scene, "re_mdf_toolpanel"))
