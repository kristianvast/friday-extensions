import bpy
import math
import os
from mathutils import Vector, Euler

OUT_DIR = "/Users/kristianvastveit/projects/friday-extensions/apps/friday-dance/assets"
PREVIEW_PATH = "/var/folders/x8/7wh9r8wx4_q47yf73zz25ht00000gn/T/tmp.mFI9ZtOYsj/dancer_preview_v2.png"
os.makedirs(OUT_DIR, exist_ok=True)

bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene


def make_mat(name, base_color, metallic=0.1, roughness=0.25, emission=None, emission_strength=0.0):
    mat = bpy.data.materials.new(name=name)
    mat.use_nodes = True
    bsdf = mat.node_tree.nodes.get("Principled BSDF")
    bsdf.inputs["Base Color"].default_value = (*base_color, 1.0)
    bsdf.inputs["Metallic"].default_value = metallic
    bsdf.inputs["Roughness"].default_value = roughness
    if emission is not None and emission_strength > 0:
        bsdf.inputs["Emission Color"].default_value = (*emission, 1.0)
        bsdf.inputs["Emission Strength"].default_value = emission_strength
    return mat


mat_white = make_mat("SkinWhite", (0.97, 0.98, 1.0), metallic=0.05, roughness=0.20, emission=(0.82, 0.90, 1.0), emission_strength=0.22)
mat_suit = make_mat("SuitPrimary", (0.11, 0.13, 0.22), metallic=0.25, roughness=0.28)
mat_neon = make_mat("NeonAccent", (0.0, 0.94, 1.0), metallic=0.10, roughness=0.12, emission=(0.0, 0.94, 1.0), emission_strength=3.8)
mat_glove = make_mat("GlowingGlove", (1.0, 0.15, 0.60), metallic=0.05, roughness=0.10, emission=(1.0, 0.15, 0.60), emission_strength=5.2)
mat_visor = make_mat("VisorDark", (0.03, 0.04, 0.08), metallic=0.92, roughness=0.06)


def make_empty(name, loc, parent=None):
    obj = bpy.data.objects.new(name, None)
    obj.empty_display_type = 'PLAIN_AXES'
    obj.empty_display_size = 0.05
    scene.collection.objects.link(obj)
    if parent is not None:
        obj.parent = parent
        bpy.context.view_layer.update()
        obj.location = parent.matrix_world.inverted() @ Vector(loc)
    else:
        obj.location = Vector(loc)
    bpy.context.view_layer.update()
    return obj


def smooth_obj(obj):
    for poly in obj.data.polygons:
        poly.use_smooth = True


def attach(obj, mat, parent):
    obj.data.materials.append(mat)
    smooth_obj(obj)
    obj.parent = parent
    obj.matrix_parent_inverse = parent.matrix_world.inverted()
    return obj


def add_limb(name, p0, p1, r0, r1, mat, parent, segs=28):
    v0 = Vector(p0)
    v1 = Vector(p1)
    diff = v1 - v0
    length = diff.length
    mid = (v0 + v1) * 0.5
    bpy.ops.mesh.primitive_cone_add(vertices=segs, radius1=r0, radius2=r1, depth=length, location=mid)
    body = bpy.context.active_object
    body.name = name
    if length > 1e-6:
        body.rotation_mode = 'QUATERNION'
        body.rotation_quaternion = Vector((0, 0, 1)).rotation_difference(diff.normalized())
    attach(body, mat, parent)
    add_sphere(name + "_Cap0", p0, r0 * 0.99, (1, 1, 1), mat, parent, segs=20, rings=12)
    add_sphere(name + "_Cap1", p1, r1 * 0.99, (1, 1, 1), mat, parent, segs=20, rings=12)
    return body


def add_sphere(name, center, radius, scale_xyz, mat, parent, segs=28, rings=18, rot_euler=(0, 0, 0)):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=segs, ring_count=rings, radius=radius, location=center)
    obj = bpy.context.active_object
    obj.name = name
    obj.scale = scale_xyz
    obj.rotation_euler = Euler(rot_euler, 'XYZ')
    return attach(obj, mat, parent)


def add_torus(name, center, major_r, minor_r, axis, mat, parent):
    bpy.ops.mesh.primitive_torus_add(major_segments=32, minor_segments=14, major_radius=major_r, minor_radius=minor_r, location=center)
    obj = bpy.context.active_object
    obj.name = name
    if axis is not None:
        obj.rotation_mode = 'QUATERNION'
        obj.rotation_quaternion = Vector((0, 0, 1)).rotation_difference(Vector(axis).normalized())
    return attach(obj, mat, parent)


def add_box(name, center, scale_xyz, mat, parent, rot_euler=(0, 0, 0), bevel=0.015):
    bpy.ops.mesh.primitive_cube_add(size=1.0, location=center)
    obj = bpy.context.active_object
    obj.name = name
    obj.scale = scale_xyz
    obj.rotation_euler = Euler(rot_euler, 'XYZ')
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    mod = obj.modifiers.new("Bevel", 'BEVEL')
    mod.width = bevel
    mod.segments = 3
    bpy.ops.object.modifier_apply(modifier="Bevel")
    return attach(obj, mat, parent)


root = make_empty("DancerRoot", (0, 0, 0))
hips = make_empty("Hips", (0, 0, 0.95), root)
spine = make_empty("Spine", (0, 0, 1.06), hips)
chest = make_empty("Chest", (0, 0, 1.24), spine)
neck = make_empty("Neck", (0, 0, 1.44), chest)
head = make_empty("Head", (0, 0, 1.52), neck)

l_upper_arm = make_empty("LeftUpperArm", (0.20, 0, 1.38), chest)
l_lower_arm = make_empty("LeftLowerArm", (0.47, 0, 1.38), l_upper_arm)
l_hand = make_empty("LeftHand", (0.72, 0, 1.38), l_lower_arm)

r_upper_arm = make_empty("RightUpperArm", (-0.20, 0, 1.38), chest)
r_lower_arm = make_empty("RightLowerArm", (-0.47, 0, 1.38), r_upper_arm)
r_hand = make_empty("RightHand", (-0.72, 0, 1.38), r_lower_arm)

l_upper_leg = make_empty("LeftUpperLeg", (0.105, 0, 0.90), hips)
l_lower_leg = make_empty("LeftLowerLeg", (0.11, 0, 0.48), l_upper_leg)
l_foot = make_empty("LeftFoot", (0.11, 0, 0.08), l_lower_leg)

r_upper_leg = make_empty("RightUpperLeg", (-0.105, 0, 0.90), hips)
r_lower_leg = make_empty("RightLowerLeg", (-0.11, 0, 0.48), r_upper_leg)
r_foot = make_empty("RightFoot", (-0.11, 0, 0.08), r_lower_leg)

add_sphere("PelvisSculpt", (0, 0, 0.93), 0.132, (1.12, 0.78, 0.85), mat_suit, hips)
add_torus("BeltNeon", (0, 0, 0.99), 0.128, 0.015, (0, 0, 1), mat_neon, hips)

add_limb("TorsoLower", (0, 0, 0.99), (0, 0, 1.19), 0.108, 0.118, mat_suit, spine)
add_sphere("TorsoCore", (0, 0, 1.10), 0.114, (1.00, 0.74, 0.96), mat_suit, spine)

add_sphere("JacketChest", (0, 0.005, 1.31), 0.162, (1.16, 0.80, 0.94), mat_white, chest)
add_limb("JacketHem", (0, 0, 1.21), (0, 0, 1.34), 0.136, 0.158, mat_white, chest)
add_torus("JacketHemNeon", (0, 0, 1.205), 0.136, 0.012, (0, 0, 1), mat_neon, chest)
add_torus("JacketCollar", (0, 0.01, 1.435), 0.095, 0.022, (0, -0.25, 1), mat_suit, chest)
add_torus("CollarNeonTrim", (0, 0.005, 1.448), 0.092, 0.010, (0, -0.25, 1), mat_neon, chest)
add_limb("JacketZipper", (0, -0.146, 1.21), (0, -0.135, 1.41), 0.010, 0.010, mat_neon, chest)
add_limb("LapelL", (0.01, -0.146, 1.26), (0.11, -0.128, 1.39), 0.011, 0.011, mat_neon, chest)
add_limb("LapelR", (-0.01, -0.146, 1.26), (-0.11, -0.128, 1.39), 0.011, 0.011, mat_neon, chest)
add_sphere("ShoulderPadL", (0.19, 0, 1.38), 0.068, (1.08, 0.94, 0.94), mat_white, chest)
add_sphere("ShoulderPadR", (-0.19, 0, 1.38), 0.068, (1.08, 0.94, 0.94), mat_white, chest)

add_limb("NeckMesh", (0, 0, 1.43), (0, 0, 1.53), 0.044, 0.042, mat_white, neck)
add_sphere("HeadSculpt", (0, 0, 1.625), 0.108, (0.90, 0.96, 1.12), mat_white, head)
add_sphere("VisorWrap", (0, -0.052, 1.638), 0.088, (1.04, 0.68, 0.36), mat_visor, head)
add_sphere("VisorGlowBar", (0, -0.106, 1.638), 0.056, (1.28, 0.18, 0.16), mat_neon, head)
add_sphere("HairBase", (0, 0.022, 1.695), 0.104, (0.96, 1.14, 0.78), mat_suit, head)
add_sphere("HairSweepTop", (0, 0.04, 1.745), 0.075, (0.76, 1.38, 0.56), mat_suit, head, rot_euler=(0.22, 0, 0))
add_limb("HairNeonStreak", (0, -0.03, 1.755), (0, 0.13, 1.725), 0.018, 0.008, mat_neon, head)

acc_crown = make_empty("AccessoryCrown", (0, 0, 1.80), head)
add_torus("CrownRing", (0, 0, 1.84), 0.115, 0.014, (0, 0, 1), mat_glove, acc_crown)
add_sphere("CrownGemF", (0, -0.115, 1.86), 0.024, (1, 1, 1.4), mat_neon, acc_crown)

acc_headphones = make_empty("AccessoryHeadphones", (0, 0, 1.63), head)
add_sphere("HeadphoneCupL", (0.105, 0, 1.63), 0.046, (0.55, 1.0, 1.05), mat_neon, acc_headphones)
add_sphere("HeadphoneCupR", (-0.105, 0, 1.63), 0.046, (0.55, 1.0, 1.05), mat_neon, acc_headphones)
add_torus("HeadphoneBand", (0, 0, 1.64), 0.115, 0.013, (0, 1, 0), mat_suit, acc_headphones)

add_limb("LUpperArmMesh", (0.20, 0, 1.38), (0.47, 0, 1.38), 0.050, 0.041, mat_white, l_upper_arm)
add_torus("LElbowBand", (0.47, 0, 1.38), 0.044, 0.009, (1, 0, 0), mat_neon, l_lower_arm)
add_limb("LLowerArmMesh", (0.47, 0, 1.38), (0.72, 0, 1.38), 0.041, 0.033, mat_white, l_lower_arm)
add_torus("LWristBand", (0.70, 0, 1.38), 0.036, 0.010, (1, 0, 0), mat_neon, l_lower_arm)
add_sphere("LHandPalm", (0.78, 0, 1.38), 0.044, (1.35, 0.85, 0.52), mat_white, l_hand)
add_limb("LHandThumb", (0.75, -0.02, 1.38), (0.79, -0.055, 1.41), 0.014, 0.011, mat_white, l_hand)

add_limb("RUpperArmMesh", (-0.20, 0, 1.38), (-0.47, 0, 1.38), 0.050, 0.041, mat_white, r_upper_arm)
add_torus("RElbowBand", (-0.47, 0, 1.38), 0.044, 0.009, (-1, 0, 0), mat_neon, r_lower_arm)
add_limb("RLowerArmMesh", (-0.47, 0, 1.38), (-0.72, 0, 1.38), 0.041, 0.036, mat_white, r_lower_arm)
add_torus("RGloveCuff", (-0.695, 0, 1.38), 0.044, 0.015, (-1, 0, 0), mat_glove, r_hand)
add_sphere("RGlovePalm", (-0.795, 0, 1.38), 0.054, (1.42, 0.90, 0.58), mat_glove, r_hand)
add_limb("RGloveThumb", (-0.75, -0.02, 1.385), (-0.795, -0.065, 1.42), 0.017, 0.013, mat_glove, r_hand)

add_limb("LThighMesh", (0.105, 0, 0.90), (0.11, 0, 0.48), 0.068, 0.052, mat_suit, l_upper_leg)
add_limb("LThighNeon", (0.172, 0, 0.86), (0.160, 0, 0.52), 0.009, 0.008, mat_neon, l_upper_leg)
add_torus("LKneeRing", (0.11, 0, 0.48), 0.053, 0.009, (0, 0, 1), mat_neon, l_lower_leg)
add_limb("LCalfMesh", (0.11, 0, 0.48), (0.11, 0, 0.08), 0.052, 0.038, mat_white, l_lower_leg)
add_box("LShoeBody", (0.11, -0.045, 0.052), (0.095, 0.21, 0.068), mat_suit, l_foot, bevel=0.024)
add_box("LShoeSole", (0.11, -0.048, 0.016), (0.104, 0.225, 0.024), mat_neon, l_foot, bevel=0.009)

add_limb("RThighMesh", (-0.105, 0, 0.90), (-0.11, 0, 0.48), 0.068, 0.052, mat_suit, r_upper_leg)
add_limb("RThighNeon", (-0.172, 0, 0.86), (-0.160, 0, 0.52), 0.009, 0.008, mat_neon, r_upper_leg)
add_torus("RKneeRing", (-0.11, 0, 0.48), 0.053, 0.009, (0, 0, 1), mat_neon, r_lower_leg)
add_limb("RCalfMesh", (-0.11, 0, 0.48), (-0.11, 0, 0.08), 0.052, 0.038, mat_white, r_lower_leg)
add_box("RShoeBody", (-0.11, -0.045, 0.052), (0.095, 0.21, 0.068), mat_suit, r_foot, bevel=0.024)
add_box("RShoeSole", (-0.11, -0.048, 0.016), (0.104, 0.225, 0.024), mat_neon, r_foot, bevel=0.009)

bpy.context.view_layer.update()

usdz_path = os.path.join(OUT_DIR, "JustDanceDancer.usdz")
bpy.ops.wm.usd_export(
    filepath=usdz_path,
    export_materials=True,
    export_normals=True,
    export_uvmaps=True,
    generate_preview_surface=True,
    convert_orientation=True,
    export_global_forward_selection='NEGATIVE_Z',
    export_global_up_selection='Y',
    root_prim_path="/Dancer",
)
print("EXPORTED_USDZ:", usdz_path, os.path.getsize(usdz_path))

world = bpy.data.worlds.new("PreviewWorld")
world.use_nodes = True
bg = world.node_tree.nodes.get("Background")
bg.inputs["Color"].default_value = (0.04, 0.02, 0.12, 1.0)
bg.inputs["Strength"].default_value = 0.7
scene.world = world

cam_data = bpy.data.cameras.new("Cam")
cam = bpy.data.objects.new("Cam", cam_data)
scene.collection.objects.link(cam)
cam.location = (0.55, -2.95, 1.15)
cam.rotation_euler = (Vector((0, 0, 0.96)) - cam.location).to_track_quat('-Z', 'Y').to_euler()
scene.camera = cam

light_data = bpy.data.lights.new("Key", type='AREA')
light_data.energy = 190
light_data.size = 2.2
light = bpy.data.objects.new("Key", light_data)
scene.collection.objects.link(light)
light.location = (1.6, -2.2, 2.4)
light.rotation_euler = (Vector((0, 0, 1.0)) - light.location).to_track_quat('-Z', 'Y').to_euler()

rim_data = bpy.data.lights.new("Rim", type='AREA')
rim_data.energy = 260
rim_data.color = (0.2, 0.75, 1.0)
rim = bpy.data.objects.new("Rim", rim_data)
scene.collection.objects.link(rim)
rim.location = (-1.6, 1.8, 2.0)
rim.rotation_euler = (Vector((0, 0, 1.0)) - rim.location).to_track_quat('-Z', 'Y').to_euler()

scene.render.engine = 'BLENDER_EEVEE'
scene.render.resolution_x = 720
scene.render.resolution_y = 720
scene.render.filepath = PREVIEW_PATH
bpy.ops.render.render(write_still=True)
print("RENDERED_PREVIEW:", PREVIEW_PATH)
