import bpy
import os
import mathutils

SRC_DIR = "/tmp/mixamo-chars"
OUT_DIR = "/Users/kristianvastveit/projects/friday-extensions/apps/friday-dance/assets/avatars"
os.makedirs(OUT_DIR, exist_ok=True)

AVATARS = [
    ("michelle", "michelle.glb", 1.70),
    ("amy", "amy.glb", 1.66),
    ("mousey", "mousey.glb", 1.56),
    ("doozy", "doozy.glb", 1.62),
]

for name, filename, target_h in AVATARS:
    src = os.path.join(SRC_DIR, filename)
    out = os.path.join(OUT_DIR, f"{name}.usdz")
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.ops.import_scene.gltf(filepath=src)

    for act in list(bpy.data.actions):
        bpy.data.actions.remove(act)
    arm = next((o for o in bpy.data.objects if o.type == 'ARMATURE'), None)
    for obj in list(bpy.data.objects):
        if obj.animation_data:
            obj.animation_data_clear()
        # Remove stray unskinned helper meshes (e.g. Icosphere in aj.glb)
        if obj.type == 'MESH' and obj.parent is None and not any(m.type == 'ARMATURE' for m in obj.modifiers):
            bpy.data.objects.remove(obj, do_unlink=True)
    if arm:
        for pb in arm.pose.bones:
            pb.location = (0, 0, 0)
            pb.rotation_quaternion = (1, 0, 0, 0)
            pb.rotation_euler = (0, 0, 0)
            pb.scale = (1, 1, 1)

    # Join multi-part skinned meshes onto one unified skinner so USDZ exports one clean skin
    skinned_meshes = [o for o in bpy.data.objects if o.type == 'MESH' and (o.parent == arm or any(m.type == 'ARMATURE' for m in o.modifiers))]
    if len(skinned_meshes) > 1:
        bpy.ops.object.select_all(action='DESELECT')
        for m in skinned_meshes:
            m.select_set(True)
        bpy.context.view_layer.objects.active = skinned_meshes[0]
        bpy.ops.object.join()

    bpy.context.view_layer.update()

    meshes = [o for o in bpy.data.objects if o.type == 'MESH']
    min_x = min_y = min_z = 999.0
    max_x = max_y = max_z = -999.0
    for m in meshes:
        for v in m.bound_box:
            w = m.matrix_world @ mathutils.Vector(v)
            min_x = min(min_x, w.x); max_x = max(max_x, w.x)
            min_y = min(min_y, w.y); max_y = max(max_y, w.y)
            min_z = min(min_z, w.z); max_z = max(max_z, w.z)

    cur_h = max(0.1, max_z - min_z)
    cx = (min_x + max_x) * 0.5
    cy = (min_y + max_y) * 0.5
    s = target_h / cur_h

    roots = [o for o in bpy.data.objects if o.parent is None]
    for r in roots:
        r.scale = (r.scale.x * s, r.scale.y * s, r.scale.z * s)
        r.location = ((r.location.x - cx) * s, (r.location.y - cy) * s, (r.location.z - min_z) * s)

    for mat in bpy.data.materials:
        if mat.use_nodes:
            bsdf = mat.node_tree.nodes.get("Principled BSDF")
            if bsdf:
                r_inp = bsdf.inputs.get("Roughness")
                if r_inp and not r_inp.is_linked:
                    r_inp.default_value = max(0.45, r_inp.default_value)

    bpy.context.view_layer.update()
    bpy.ops.wm.usd_export(
        filepath=out,
        export_materials=True,
        export_textures_mode='NEW',
        export_armatures=True,
        export_shapekeys=False,
        generate_preview_surface=True,
        convert_orientation=True,
        export_global_forward_selection='NEGATIVE_Z',
        export_global_up_selection='Y',
    )
    print(f"EXPORTED {name}: {os.path.getsize(out) // 1024} KB (h={target_h:.2f}m)")
