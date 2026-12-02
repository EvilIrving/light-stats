#!/usr/bin/env python3
"""
Deterministic Blender Cycles optical asset generator for Light Stats dynamic themes.

Run with:
    /Applications/Blender.app/Contents/MacOS/Blender --background --python script/generate_theme_optics.py

Generates 10 sRGB PNG assets under `Light Stats/Resources/Themes/`:
  - ThemeSunGoldBase.png, ThemeSunGoldCausticA.png, ThemeSunGoldCausticB.png
  - ThemeBarBase.png, ThemeBarCausticA.png, ThemeBarCausticB.png
  - ThemeInkNightBase.png, ThemeInkNightCausticA.png, ThemeInkNightCausticB.png
  - ThemeFilmGrainPlate.png
"""

import math
import os
import struct
import tempfile
import time
import zlib

import bmesh
import bpy
import numpy as np
from mathutils import Vector

BASE_W, BASE_H = 420, 910
CAUSTIC_W, CAUSTIC_H = 384, 576
GRAIN_DIM = 512


def write_srgb_png(path: str, rgba_u8: np.ndarray) -> int:
    height, width, channels = rgba_u8.shape
    assert channels == 4

    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    raw = b"".join(b"\x00" + rgba_u8[row].tobytes() for row in range(height))
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    srgb = chunk(b"sRGB", b"\x00")
    payload = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + srgb
        + chunk(b"IDAT", zlib.compress(raw, 9))
        + chunk(b"IEND", b"")
    )
    with open(path, "wb") as handle:
        handle.write(payload)
    return len(payload)


def linear_to_srgb(linear: np.ndarray) -> np.ndarray:
    clamped = np.clip(linear, 0.0, None)
    return np.where(
        clamped <= 0.0031308,
        clamped * 12.92,
        1.055 * np.power(clamped, 1.0 / 2.4) - 0.055,
    )


def tpdf_quantize_u8(unit_float: np.ndarray, rng: np.random.Generator) -> np.ndarray:
    dither = (
        rng.random(unit_float.shape, dtype=np.float32)
        - rng.random(unit_float.shape, dtype=np.float32)
    ) * 0.5
    scaled = np.clip(unit_float, 0.0, 1.0) * 255.0 + dither + 0.5
    return np.clip(scaled, 0.0, 255.0).astype(np.uint8)


def configure_cycles_metal(width: int, height: int, samples: int) -> bpy.types.Scene:
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"

    cprefs = bpy.context.preferences.addons["cycles"].preferences
    cprefs.compute_device_type = "METAL"
    cprefs.get_devices()
    has_metal = any(dev.type == "METAL" for dev in cprefs.devices)
    for dev in cprefs.devices:
        dev.use = (dev.type == "METAL") if has_metal else True

    scene.cycles.device = "GPU" if has_metal else "CPU"
    scene.cycles.samples = samples
    scene.cycles.use_denoising = True
    scene.cycles.denoiser = "OPENIMAGEDENOISE"

    scene.render.resolution_x = width
    scene.render.resolution_y = height
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = "OPEN_EXR"
    scene.render.image_settings.color_mode = "RGB"
    scene.render.image_settings.color_depth = "16"
    scene.view_settings.view_transform = "Raw"

    world = bpy.data.worlds.new("OpticalWorld")
    scene.world = world
    bg = world.node_tree.nodes.get("Background")
    bg.inputs["Color"].default_value = (0.0, 0.0, 0.0, 1.0)
    bg.inputs["Strength"].default_value = 0.0
    return scene


def render_exr_to_numpy(
    scene: bpy.types.Scene, width: int, height: int, tmp_dir: str, tag: str
) -> np.ndarray:
    exr_path = os.path.join(tmp_dir, f"{tag}.exr")
    scene.render.filepath = exr_path
    bpy.ops.render.render(write_still=True)
    image = bpy.data.images.load(exr_path)
    arr = np.array(image.pixels[:], dtype=np.float32).reshape((height, width, 4))[:, :, :3]
    bpy.data.images.remove(image)
    return np.flipud(arr)


def add_ortho_camera(scene: bpy.types.Scene, ortho_scale: float, z: float = 3.2) -> None:
    cam_data = bpy.data.cameras.new("OrthoCam")
    cam_data.type = "ORTHO"
    cam_data.sensor_fit = "VERTICAL"
    cam_data.ortho_scale = ortho_scale
    cam_obj = bpy.data.objects.new("OrthoCam", cam_data)
    cam_obj.location = (0.0, 0.0, z)
    bpy.context.collection.objects.link(cam_obj)
    scene.camera = cam_obj


def add_spot_light(
    name: str,
    location: tuple[float, float, float],
    target: tuple[float, float, float],
    spot_deg: float,
    spot_blend: float,
    radius: float,
    color: tuple[float, float, float],
    energy: float,
) -> None:
    light_data = bpy.data.lights.new(name, type="SPOT")
    light_data.spot_size = math.radians(spot_deg)
    light_data.spot_blend = spot_blend
    light_data.shadow_soft_size = radius
    light_data.color = color
    light_data.energy = energy

    light_obj = bpy.data.objects.new(name, light_data)
    light_obj.location = location
    direction = Vector(target) - Vector(location)
    if direction.length > 1e-6:
        light_obj.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()
    bpy.context.collection.objects.link(light_obj)


def build_base_surface(
    scene: bpy.types.Scene,
    base_color: tuple[float, float, float],
    metallic: float,
    roughness: float,
    wave_seed: float,
) -> None:
    aspect = BASE_W / BASE_H
    plane_h = 2.0
    plane_w = plane_h * aspect

    mesh = bpy.data.meshes.new("BaseSlabMesh")
    slab = bpy.data.objects.new("BaseSlab", mesh)
    bpy.context.collection.objects.link(slab)

    bm = bmesh.new()
    bmesh.ops.create_grid(bm, x_segments=140, y_segments=280, size=1.0)
    for vert in bm.verts:
        nx = vert.co.x * 2.0  # -1 .. +1
        ny = vert.co.y * 2.0  # -1 .. +1
        vert.co.x = nx * (plane_w * 0.54)
        vert.co.y = ny * (plane_h * 0.54)
        # Subtle sculpted architectural relief so grazing spotlights cast velvety falloff
        relief = (
            0.018 * math.sin(1.6 * nx + 0.9 * ny + wave_seed)
            + 0.010 * math.cos(2.7 * ny - 1.3 * nx + wave_seed * 0.7)
        )
        vert.co.z = relief
    bm.to_mesh(mesh)
    bm.free()
    for poly in mesh.polygons:
        poly.use_smooth = True

    mat = bpy.data.materials.new("AnodizedBase")
    nt = mat.node_tree
    bsdf = nt.nodes.get("Principled BSDF")
    bsdf.inputs["Base Color"].default_value = (*base_color, 1.0)
    bsdf.inputs["Metallic"].default_value = metallic
    bsdf.inputs["Roughness"].default_value = roughness

    texcoord = nt.nodes.new("ShaderNodeTexCoord")
    mapping = nt.nodes.new("ShaderNodeMapping")
    mapping.inputs["Scale"].default_value = (1.2, 2.8, 1.0)
    noise = nt.nodes.new("ShaderNodeTexNoise")
    noise.inputs["Scale"].default_value = 260.0
    noise.inputs["Detail"].default_value = 5.0
    noise.inputs["Roughness"].default_value = 0.62
    bump = nt.nodes.new("ShaderNodeBump")
    bump.inputs["Strength"].default_value = 0.14
    bump.inputs["Distance"].default_value = 0.001

    nt.links.new(texcoord.outputs["Object"], mapping.inputs["Vector"])
    nt.links.new(mapping.outputs["Vector"], noise.inputs["Vector"])
    nt.links.new(noise.outputs["Fac"], bump.inputs["Height"])
    nt.links.new(bump.outputs["Normal"], bsdf.inputs["Normal"])
    slab.data.materials.append(mat)


def render_base_png(
    out_path: str,
    tmp_dir: str,
    tag: str,
    base_color: tuple[float, float, float],
    metallic: float,
    roughness: float,
    spots: list[tuple[tuple[float, float, float], tuple[float, float, float], float, float, float, tuple[float, float, float], float]],
    floor_lin: tuple[float, float, float],
    peak_lin_scale: float,
    seed: int,
) -> dict:
    scene = configure_cycles_metal(BASE_W, BASE_H, samples=96)
    add_ortho_camera(scene, ortho_scale=2.0, z=3.0)
    build_base_surface(scene, base_color, metallic, roughness, wave_seed=float(seed))

    for idx, (loc, tgt, deg, blend, rad, col, nrg) in enumerate(spots):
        add_spot_light(f"Spot_{idx}", loc, tgt, deg, blend, rad, col, nrg)

    lin = render_exr_to_numpy(scene, BASE_W, BASE_H, tmp_dir, tag)
    p99 = max(float(np.percentile(lin.max(axis=2), 99.2)), 1e-5)
    scaled_lin = (lin / p99) * peak_lin_scale

    yy, xx = np.mgrid[0:BASE_H, 0:BASE_W]
    nx = (xx / (BASE_W - 1.0)) * 2.0 - 1.0
    ny = (yy / (BASE_H - 1.0)) * 2.0 - 1.0
    # Gentle calm pocket along central reading spine + natural bottom falloff
    spine = 1.0 - 0.24 * np.exp(-(nx * nx / 0.55 + (ny - 0.05) ** 2 / 0.90))[:, :, None]
    bottom_falloff = (1.0 - 0.30 * np.clip((ny - 0.25) / 0.75, 0.0, 1.0))[:, :, None]

    composed_lin = scaled_lin * spine * bottom_falloff + np.array(floor_lin, dtype=np.float32)[None, None, :]
    composed_lin = composed_lin / (1.0 + composed_lin * 0.75)
    srgb = np.clip(linear_to_srgb(composed_lin), 0.0, 1.0)

    rng = np.random.default_rng(seed)
    rgba = np.zeros((BASE_H, BASE_W, 4), dtype=np.uint8)
    rgba[:, :, :3] = tpdf_quantize_u8(srgb, rng)
    rgba[:, :, 3] = 255
    nbytes = write_srgb_png(out_path, rgba)
    return {
        "bytes": nbytes,
        "srgb_min": [round(float(x), 4) for x in np.percentile(srgb, 5, axis=(0, 1))],
        "srgb_mean": [round(float(x), 4) for x in srgb.mean(axis=(0, 1))],
        "srgb_p95": [round(float(x), 4) for x in np.percentile(srgb, 95, axis=(0, 1))],
    }


def render_caustic_png(
    out_path: str,
    tmp_dir: str,
    tag: str,
    focus_center: tuple[float, float],
    focus_radii: tuple[float, float],
    shaft_angle: float,
    glass_angle: float,
    flute_freq: float,
    flute_amp: float,
    swell_amp: float,
    roughness_base: float,
    core_color_lin: tuple[float, float, float],
    tail_color_lin: tuple[float, float, float],
    peak_srgb_alpha: float,
    shafts: list[tuple[float, float, float, float]],
    seed: int,
) -> dict:
    """
    Renders true 3D refractive glass folds in Cycles (like test_caustic_v3):
    - Full-frustum sculpted 3D crown-glass slab covering [-1.45, 1.45] x [-2.15, 2.15]
    - Crisp low roughness (0.032-0.048) so curved glass ridges focus light into genuine silk caustics
    - Off-center asymmetric window beam so light sweeps naturally from a side/corner, NEVER a centered egg
    """
    scene = configure_cycles_metal(CAUSTIC_W, CAUSTIC_H, samples=96)
    # Camera sees [-0.8, +0.8] in X and [-1.2, +1.2] in Y
    add_ortho_camera(scene, ortho_scale=2.4, z=3.0)

    tex_h, tex_w = 512, 512
    yy, xx = np.mgrid[0:tex_h, 0:tex_w]
    nx = (xx / (tex_w - 1.0)) * 2.0 - 1.0
    ny = (yy / (tex_h - 1.0)) * 2.0 - 1.0

    # Broad off-center elliptical beam envelope
    cx, cy = focus_center
    rx_env, ry_env = focus_radii
    beam_env = np.exp(-(((nx - cx) / rx_env) ** 2 + ((ny - cy) / ry_env) ** 2))

    rx = (nx - cx) * math.cos(shaft_angle) - (ny - cy) * math.sin(shaft_angle)
    ry = (nx - cx) * math.sin(shaft_angle) + (ny - cy) * math.cos(shaft_angle)

    field = np.zeros_like(nx, dtype=np.float32)
    for offset_y, width_y, offset_x, weight in shafts:
        arc = 0.11 * np.sin(2.4 * rx + weight * 1.7 + seed * 0.2)
        band = np.exp(-(((ry - offset_y - arc) / width_y) ** 2)) * np.exp(
            -1.4 * (((rx - offset_x) / 0.58) ** 2)
        )
        field += weight * band.astype(np.float32)

    field *= beam_env.astype(np.float32)
    field /= max(float(field.max()), 1e-5)

    core = np.array(core_color_lin, dtype=np.float32)
    tail = np.array(tail_color_lin, dtype=np.float32)
    emit_rgba = np.ones((tex_h, tex_w, 4), dtype=np.float32)
    for c_idx in range(3):
        emit_rgba[:, :, c_idx] = (field**1.9) * core[c_idx] * 2.6 + (field**1.05) * tail[c_idx] * 1.15

    emit_img = bpy.data.images.new(
        "CausticSource", width=tex_w, height=tex_h, alpha=False, float_buffer=True
    )
    emit_img.pixels = emit_rgba.ravel().tolist()

    # Emitter at z = -1.25 spans [-2.1, +2.1] x [-3.1, +3.1]
    bpy.ops.mesh.primitive_plane_add(size=4.2, location=(0.0, 0.0, -1.25))
    emitter = bpy.context.active_object
    emitter.scale = (1.0, 1.5, 1.0)
    emat = bpy.data.materials.new("CausticEmitter")
    ent = emat.node_tree
    ent.nodes.clear()
    eout = ent.nodes.new("ShaderNodeOutputMaterial")
    emis = ent.nodes.new("ShaderNodeEmission")
    itex = ent.nodes.new("ShaderNodeTexImage")
    itex.image = emit_img
    itex.extension = "CLIP"
    emis.inputs["Strength"].default_value = 1.0
    ent.links.new(itex.outputs["Color"], emis.inputs["Color"])
    ent.links.new(emis.outputs[0], eout.inputs["Surface"])
    emitter.data.materials.append(emat)

    # Full-frustum sculpted 3D optical glass slab at z = 0.45: spans [-1.5, +1.5] x [-2.25, +2.25]
    mesh = bpy.data.meshes.new("SculptedCrownGlass")
    glass_obj = bpy.data.objects.new("SculptedCrownGlass", mesh)
    glass_obj.location = (0.0, 0.0, 0.45)
    bpy.context.collection.objects.link(glass_obj)

    bm = bmesh.new()
    bmesh.ops.create_grid(bm, x_segments=220, y_segments=300, size=1.0)
    for vert in bm.verts:
        # bmesh create_grid(size=1.0) puts coords in [-0.5, +0.5]; scale to [-1.5, +1.5] x [-2.25, +2.25]
        x = vert.co.x * 3.0
        y = vert.co.y * 4.5
        vert.co.x = x
        vert.co.y = y
        u = x * math.cos(glass_angle) - y * math.sin(glass_angle)
        w = x * math.sin(glass_angle) + y * math.cos(glass_angle)
        warp = 0.26 * math.sin(2.0 * w + 1.25 * math.cos(1.7 * u + seed * 0.1))
        # Asymmetric fluted + hand-blown wave profile -> sharp silk caustic crest + soft tail!
        flute = flute_amp * math.sin(flute_freq * (u + warp)) + (flute_amp * 0.34) * math.sin(
            2.0 * flute_freq * (u + warp) + 0.68
        )
        swell = swell_amp * math.cos(2.7 * w - 1.6 * u + seed * 0.25)
        vert.co.z = flute + swell
    bm.to_mesh(mesh)
    bm.free()
    for poly in mesh.polygons:
        poly.use_smooth = True

    mat = bpy.data.materials.new("DispersionGlass")
    nt = mat.node_tree
    nt.nodes.clear()
    out = nt.nodes.new("ShaderNodeOutputMaterial")
    add1 = nt.nodes.new("ShaderNodeAddShader")
    add2 = nt.nodes.new("ShaderNodeAddShader")
    channels = [
        (1.505, (1.0, 0.0, 0.0), roughness_base),
        (1.518, (0.0, 1.0, 0.0), roughness_base + 0.004),
        (1.534, (0.0, 0.0, 1.0), roughness_base + 0.010),
    ]
    rnodes = []
    for ior, col, rough in channels:
        rnode = nt.nodes.new("ShaderNodeBsdfRefraction")
        rnode.inputs["Color"].default_value = (*col, 1.0)
        rnode.inputs["Roughness"].default_value = rough
        rnode.inputs["IOR"].default_value = ior
        rnodes.append(rnode)
    nt.links.new(rnodes[0].outputs[0], add1.inputs[0])
    nt.links.new(rnodes[1].outputs[0], add1.inputs[1])
    nt.links.new(add1.outputs[0], add2.inputs[0])
    nt.links.new(rnodes[2].outputs[0], add2.inputs[1])
    nt.links.new(add2.outputs[0], out.inputs["Surface"])
    glass_obj.data.materials.append(mat)

    lin = render_exr_to_numpy(scene, CAUSTIC_W, CAUSTIC_H, tmp_dir, tag)

    # Rectangular soft edge guard (only outer 12% margin fades cleanly to 0; NO circular egg shape!)
    gy, gx = np.mgrid[0:CAUSTIC_H, 0:CAUSTIC_W]
    ux = np.abs((gx / (CAUSTIC_W - 1.0)) * 2.0 - 1.0)
    uy = np.abs((gy / (CAUSTIC_H - 1.0)) * 2.0 - 1.0)
    fx = np.clip((0.97 - ux) / 0.22, 0.0, 1.0)
    fy = np.clip((0.97 - uy) / 0.22, 0.0, 1.0)
    fx = fx * fx * (3.0 - 2.0 * fx)
    fy = fy * fy * (3.0 - 2.0 * fy)
    border_fade = fx * fy

    lin = np.clip(lin, 0.0, None) * border_fade[:, :, None]
    p996 = max(float(np.percentile(lin.max(axis=2), 99.6)), 1e-5)
    norm_lin = lin / p996
    norm_lin = norm_lin / (1.0 + norm_lin * 0.45)

    srgb_light = np.clip(linear_to_srgb(norm_lin), 0.0, 1.0) * peak_srgb_alpha
    max_chan = np.max(srgb_light, axis=2)
    alpha_f = np.clip(max_chan, 0.0, 1.0)
    safe_div = np.maximum(alpha_f[:, :, None], 1e-5)
    rgb_unpremul = np.where(
        alpha_f[:, :, None] > 1.5e-3, np.clip(srgb_light / safe_div, 0.0, 1.0), 0.0
    )

    rng = np.random.default_rng(seed + 100)
    rgba = np.zeros((CAUSTIC_H, CAUSTIC_W, 4), dtype=np.uint8)
    alpha_u8 = tpdf_quantize_u8(alpha_f, rng)
    alpha_u8[(ux >= 0.97) | (uy >= 0.97)] = 0
    rgb_u8 = tpdf_quantize_u8(rgb_unpremul, rng)
    # Zero RGB wherever alpha == 0 so PNG compresses tightly
    rgb_u8[alpha_u8 == 0] = 0
    rgba[:, :, :3] = rgb_u8
    rgba[:, :, 3] = alpha_u8

    nbytes = write_srgb_png(out_path, rgba)
    return {
        "bytes": nbytes,
        "alpha_max": round(float(alpha_u8.max() / 255.0), 4),
        "alpha_p95": round(float(np.percentile(alpha_u8, 95) / 255.0), 4),
        "border_max_alpha": int(
            max(
                rgba[0, :, 3].max(),
                rgba[-1, :, 3].max(),
                rgba[:, 0, 3].max(),
                rgba[:, -1, 3].max(),
            )
        ),
    }


def generate_film_grain_plate(out_path: str, seed: int = 20261202) -> dict:
    rng = np.random.default_rng(seed)
    white1 = rng.standard_normal((GRAIN_DIM, GRAIN_DIM)).astype(np.float32)
    white2 = rng.standard_normal((GRAIN_DIM, GRAIN_DIM)).astype(np.float32)

    fy = np.fft.fftfreq(GRAIN_DIM)[:, None]
    fx = np.fft.fftfreq(GRAIN_DIM)[None, :]
    freq = np.sqrt(fx * fx + fy * fy)

    fine_band = np.exp(-(((freq - 0.34) / 0.13) ** 2))
    clump_band = np.exp(-(((freq - 0.15) / 0.075) ** 2))

    fine = np.fft.ifft2(np.fft.fft2(white1) * fine_band).real.astype(np.float32)
    clump = np.fft.ifft2(np.fft.fft2(white2) * clump_band).real.astype(np.float32)
    fine /= max(float(fine.std()), 1e-6)
    clump /= max(float(clump.std()), 1e-6)

    grain = (fine * (0.82 + 0.24 * np.tanh(clump * 0.8)) + 0.30 * clump).astype(np.float32)
    grain /= max(float(grain.std()), 1e-6)

    pos = np.clip(grain, 0.0, 3.2) / 3.2
    neg = np.clip(-grain, 0.0, 3.2) / 3.2

    alpha_pos = (pos**1.18) * 0.058
    alpha_neg = (neg**1.05) * 0.145
    alpha_f = np.where(grain >= 0.0, alpha_pos, alpha_neg)

    silver_rgb = np.array([0.60, 0.58, 0.55], dtype=np.float32)
    rgb_f = np.where((grain >= 0.0)[:, :, None], silver_rgb[None, None, :], 0.0)

    rgba = np.zeros((GRAIN_DIM, GRAIN_DIM, 4), dtype=np.uint8)
    alpha_u8 = tpdf_quantize_u8(alpha_f, rng)
    rgb_u8 = tpdf_quantize_u8(rgb_f, rng)
    rgb_u8[alpha_u8 == 0] = 0
    rgba[:, :, :3] = rgb_u8
    rgba[:, :, 3] = alpha_u8

    a_test = rgba[:, :, 3].astype(np.float32) / 255.0
    c_test = rgba[:, :, 0].astype(np.float32) / 255.0
    dark_out = a_test * c_test + (1.0 - a_test) * 0.04
    mean_shift = float(dark_out.mean() - 0.04)

    nbytes = write_srgb_png(out_path, rgba)
    return {
        "bytes": nbytes,
        "dark_004_mean_shift": round(mean_shift, 5),
        "dark_004_std": round(float(dark_out.std()), 5),
    }


def main() -> None:
    t_start = time.time()
    repo_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out_dir = os.path.join(repo_root, "Light Stats", "Resources", "Themes")
    os.makedirs(out_dir, exist_ok=True)

    stats = {}
    with tempfile.TemporaryDirectory(prefix="light_stats_optics_") as tmp_dir:
        # 1. Golden Hour (SunGold) — matte oxidized brass, roasted umber, iron rust (no neon)
        stats["ThemeSunGoldBase.png"] = render_base_png(
            out_path=os.path.join(out_dir, "ThemeSunGoldBase.png"),
            tmp_dir=tmp_dir,
            tag="sun_gold_base",
            base_color=(0.35, 0.085, 0.015),
            metallic=0.35,
            roughness=0.52,
            spots=[
                ((-0.65, 0.95, 0.55), (-0.10, 0.35, 0.0), 68, 0.92, 0.25, (1.0, 0.44, 0.08), 35.0),
                ((0.68, -0.55, 0.52), (0.12, -0.20, 0.0), 62, 0.92, 0.25, (0.95, 0.30, 0.04), 22.0),
            ],
            floor_lin=(0.014, 0.0020, 0.0004),
            peak_lin_scale=0.052,
            seed=101,
        )
        stats["ThemeSunGoldCausticA.png"] = render_caustic_png(
            out_path=os.path.join(out_dir, "ThemeSunGoldCausticA.png"),
            tmp_dir=tmp_dir,
            tag="sun_gold_caustic_a",
            focus_center=(-0.18, -0.22),
            focus_radii=(0.62, 0.58),
            shaft_angle=-0.52,
            glass_angle=0.64,
            flute_freq=8.2,
            flute_amp=0.042,
            swell_amp=0.062,
            roughness_base=0.036,
            core_color_lin=(1.0, 0.44, 0.08),
            tail_color_lin=(0.62, 0.14, 0.015),
            peak_srgb_alpha=0.38,
            shafts=[(0.06, 0.14, 0.0, 1.0), (-0.18, 0.10, 0.08, 0.72), (0.25, 0.11, -0.08, 0.48)],
            seed=102,
        )
        stats["ThemeSunGoldCausticB.png"] = render_caustic_png(
            out_path=os.path.join(out_dir, "ThemeSunGoldCausticB.png"),
            tmp_dir=tmp_dir,
            tag="sun_gold_caustic_b",
            focus_center=(0.22, 0.18),
            focus_radii=(0.58, 0.56),
            shaft_angle=-0.38,
            glass_angle=-0.55,
            flute_freq=6.8,
            flute_amp=0.038,
            swell_amp=0.068,
            roughness_base=0.042,
            core_color_lin=(0.96, 0.36, 0.05),
            tail_color_lin=(0.52, 0.10, 0.01),
            peak_srgb_alpha=0.28,
            shafts=[(-0.04, 0.15, 0.0, 1.0), (0.19, 0.11, -0.06, 0.62)],
            seed=103,
        )

        # 2. Amber (Bar) — espresso-black bar top, upper-left warm cognac crystal + right cool bottle-teal
        stats["ThemeBarBase.png"] = render_base_png(
            out_path=os.path.join(out_dir, "ThemeBarBase.png"),
            tmp_dir=tmp_dir,
            tag="bar_base",
            base_color=(0.18, 0.14, 0.14),
            metallic=0.42,
            roughness=0.50,
            spots=[
                ((-0.72, 0.92, 0.48), (-0.22, 0.38, 0.0), 60, 0.94, 0.24, (1.0, 0.42, 0.08), 28.0),
                ((0.76, -0.10, 0.48), (0.26, -0.05, 0.0), 58, 0.94, 0.24, (0.04, 0.72, 0.66), 18.0),
            ],
            floor_lin=(0.0015, 0.0011, 0.0012),
            peak_lin_scale=0.018,
            seed=201,
        )
        stats["ThemeBarCausticA.png"] = render_caustic_png(
            out_path=os.path.join(out_dir, "ThemeBarCausticA.png"),
            tmp_dir=tmp_dir,
            tag="bar_caustic_a",
            focus_center=(-0.28, -0.26),
            focus_radii=(0.54, 0.52),
            shaft_angle=-0.56,
            glass_angle=0.68,
            flute_freq=7.6,
            flute_amp=0.044,
            swell_amp=0.065,
            roughness_base=0.034,
            core_color_lin=(1.0, 0.44, 0.08),
            tail_color_lin=(0.58, 0.14, 0.015),
            peak_srgb_alpha=0.35,
            shafts=[(0.04, 0.13, 0.0, 1.0), (-0.17, 0.10, 0.06, 0.65)],
            seed=202,
        )
        stats["ThemeBarCausticB.png"] = render_caustic_png(
            out_path=os.path.join(out_dir, "ThemeBarCausticB.png"),
            tmp_dir=tmp_dir,
            tag="bar_caustic_b",
            focus_center=(0.30, 0.12),
            focus_radii=(0.52, 0.56),
            shaft_angle=0.48,
            glass_angle=-0.52,
            flute_freq=7.0,
            flute_amp=0.040,
            swell_amp=0.062,
            roughness_base=0.038,
            core_color_lin=(0.06, 0.82, 0.75),
            tail_color_lin=(0.015, 0.26, 0.28),
            peak_srgb_alpha=0.29,
            shafts=[(-0.04, 0.14, 0.0, 1.0), (0.18, 0.10, -0.05, 0.58)],
            seed=203,
        )

        # 3. Ink Night (Noir) — deep carbon-ink obsidian, upper-right cool silver-slate moonlight caustics
        stats["ThemeInkNightBase.png"] = render_base_png(
            out_path=os.path.join(out_dir, "ThemeInkNightBase.png"),
            tmp_dir=tmp_dir,
            tag="ink_night_base",
            base_color=(0.14, 0.16, 0.24),
            metallic=0.40,
            roughness=0.52,
            spots=[
                ((0.70, 0.94, 0.50), (0.18, 0.36, 0.0), 64, 0.94, 0.25, (0.52, 0.64, 1.0), 22.0),
                ((-0.68, -0.62, 0.48), (-0.18, -0.24, 0.0), 58, 0.94, 0.24, (0.28, 0.32, 0.68), 10.0),
            ],
            floor_lin=(0.0017, 0.0019, 0.0028),
            peak_lin_scale=0.013,
            seed=301,
        )
        stats["ThemeInkNightCausticA.png"] = render_caustic_png(
            out_path=os.path.join(out_dir, "ThemeInkNightCausticA.png"),
            tmp_dir=tmp_dir,
            tag="ink_night_caustic_a",
            focus_center=(0.22, -0.26),
            focus_radii=(0.58, 0.54),
            shaft_angle=0.50,
            glass_angle=-0.62,
            flute_freq=7.8,
            flute_amp=0.042,
            swell_amp=0.062,
            roughness_base=0.036,
            core_color_lin=(0.56, 0.68, 1.0),
            tail_color_lin=(0.16, 0.20, 0.44),
            peak_srgb_alpha=0.24,
            shafts=[(0.05, 0.14, 0.0, 1.0), (-0.17, 0.10, -0.06, 0.62)],
            seed=302,
        )
        stats["ThemeInkNightCausticB.png"] = render_caustic_png(
            out_path=os.path.join(out_dir, "ThemeInkNightCausticB.png"),
            tmp_dir=tmp_dir,
            tag="ink_night_caustic_b",
            focus_center=(-0.20, 0.20),
            focus_radii=(0.56, 0.54),
            shaft_angle=-0.42,
            glass_angle=0.54,
            flute_freq=6.6,
            flute_amp=0.038,
            swell_amp=0.066,
            roughness_base=0.042,
            core_color_lin=(0.42, 0.48, 0.92),
            tail_color_lin=(0.12, 0.14, 0.34),
            peak_srgb_alpha=0.18,
            shafts=[(-0.05, 0.15, 0.0, 1.0), (0.18, 0.11, 0.06, 0.52)],
            seed=303,
        )

    # 4. Shared 35mm Silver-Halide Film Grain Plate (512x512 @2x Retina seamless tile)
    stats["ThemeFilmGrainPlate.png"] = generate_film_grain_plate(
        out_path=os.path.join(out_dir, "ThemeFilmGrainPlate.png"),
        seed=20261202,
    )

    total_kb = sum(item["bytes"] for item in stats.values()) / 1024.0
    print(
        f"\n=== Generated {len(stats)} optical theme assets in {time.time() - t_start:.1f}s (Total: {total_kb:.1f} KB) ==="
    )
    for name, info in stats.items():
        print(f"  {name}: {info}")


if __name__ == "__main__":
    main()
