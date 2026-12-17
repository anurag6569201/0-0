#!/usr/bin/env python3
"""
Author ARKit-compatible facial blendshapes (Shape Keys) onto Mushroom (`assets/mushroom/character.dae`)
and export `.dae` / `.usdz` assets for SceneKit (`SCNMorpher`) and RealityKit.

Isolates Mushroom's actual disconnected anime facial mesh shells inside `Ch29Mesh`
(eyebrows, upper/outer eyelashes, eye sclera/iris shells, and painted mouth line) while
explicitly locking her glasses rims/lenses/bridge so they are NEVER distorted:
  - eyeBlinkLeft, eyeBlinkRight
  - jawOpen
  - mouthSmileLeft, mouthSmileRight
  - browInnerUp, browDownLeft, browDownRight
  - mouthFunnel

Usage inside Blender:
    blender --background --python training/assets/add_mushroom_blendshapes.py -- \\
        --input assets/mushroom/character.dae \\
        --output-dae assets/mushroom/character_facial.dae \\
        --output-usdz assets/mushroom/character_facial.usdz

Dry-run validation outside Blender (verifies exact connected-component deformations on `character.dae`):
    python3 training/assets/add_mushroom_blendshapes.py --dry-run --input assets/mushroom/character.dae
"""

from __future__ import annotations

import argparse
import math
import os
import sys
import xml.etree.ElementTree as ET
from collections import defaultdict
from dataclasses import dataclass
from typing import Dict, List, Optional, Sequence, Tuple

# Ordered ARKit-compatible blendshape names authored by this script.
ARKIT_BLENDSHAPE_NAMES: Tuple[str, ...] = (
    "eyeBlinkLeft",
    "eyeBlinkRight",
    "jawOpen",
    "mouthSmileLeft",
    "mouthSmileRight",
    "browInnerUp",
    "browDownLeft",
    "browDownRight",
    "mouthFunnel",
)

# Facial shell role names identified via topological connected-component analysis on `Ch29Mesh`.
SHELL_NONE = "none"
SHELL_HEAD_SKIN = "head_skin"
SHELL_GLASSES = "glasses"
SHELL_LEFT_BROW = "left_brow"
SHELL_RIGHT_BROW = "right_brow"
SHELL_LEFT_UPPER_LASH = "left_upper_lash"
SHELL_RIGHT_UPPER_LASH = "right_upper_lash"
SHELL_LEFT_OUTER_LASH = "left_outer_lash"
SHELL_RIGHT_OUTER_LASH = "right_outer_lash"
SHELL_LEFT_EYE = "left_eye"
SHELL_RIGHT_EYE = "right_eye"
SHELL_MOUTH_LINE = "mouth_line"


@dataclass(frozen=True)
class MushroomFaceLandmarksWorldCM:
    """Calibrated facial shell bounds in Collada bind-pose world space (centimeters).

    Measured directly from `assets/mushroom/character.dae` (`Ch29Mesh`, 18,705 unique verts):
      - World +Y = up (character height 159.80 cm; head top ~159.8 cm)
      - World +Z = forward (glasses z = 12.24..12.42 cm; mouth z = 11.80..12.23 cm; eyes z = 9.07..11.39 cm)
      - World +X = character's left, -X = character's right (100% X-symmetric in bind pose)
    """

    closed_eyelid_y: float = 143.30
    left_eye_center_x: float = 4.0
    right_eye_center_x: float = -4.0


def clamp01(val: float) -> float:
    return min(1.0, max(0.0, val))


def smooth_falloff(norm_dist: float) -> float:
    """C1-continuous cosine radial falloff: 1.0 at dist=0, 0.0 for dist>=1."""
    if norm_dist >= 1.0:
        return 0.0
    if norm_dist <= 0.0:
        return 1.0
    return 0.5 * (1.0 + math.cos(math.pi * norm_dist))


def classify_facial_shells(
    verts_cm: Sequence[Tuple[float, float, float]],
    polygons: Sequence[Sequence[int]],
) -> List[str]:
    """Classify every vertex into its exact topological facial shell role (glasses locked!)."""
    n = len(verts_cm)
    if n == 0:
        return []

    max_y = max(v[1] for v in verts_cm)
    head_min_y = max_y - 26.0

    # Use direct vertex indices (already weld-clean in Collada/Blender meshes) so touching shells
    # like upper eyelashes never merge into head skin!
    parent = list(range(n))

    def find(a: int) -> int:
        while parent[a] != a:
            parent[a] = parent[parent[a]]
            a = parent[a]
        return a

    def union(a: int, b: int) -> None:
        ra, rb = find(a), find(b)
        if ra != rb:
            parent[rb] = ra

    for poly in polygons:
        if len(poly) < 2:
            continue
        v0 = poly[0]
        for vi in poly[1:]:
            if v0 < n and vi < n:
                union(v0, vi)

    comps: Dict[int, List[int]] = defaultdict(list)
    for i, (x, y, z) in enumerate(verts_cm):
        if y >= head_min_y and z >= 4.0 and abs(x) <= 12.0:
            comps[find(i)].append(i)

    root_role: Dict[int, str] = {}
    for root, members in comps.items():
        cnt = len(members)
        xs = [verts_cm[u][0] for u in members]
        ys = [verts_cm[u][1] for u in members]
        zs = [verts_cm[u][2] for u in members]
        min_x, max_x = min(xs), max(xs)
        min_y, max_y_c = min(ys), max(ys)
        min_z, max_z = min(zs), max(zs)

        if cnt > 800:
            root_role[root] = SHELL_HEAD_SKIN
        elif min_z > 12.20 and max_y_c > 140.5:
            root_role[root] = SHELL_GLASSES
        elif 40 <= cnt <= 260 and min_y >= 138.0 and max_y_c <= 139.6 and min_x >= -3.0 and max_x <= 3.0 and min_z >= 11.0:
            root_role[root] = SHELL_MOUTH_LINE
        elif 100 <= cnt <= 500 and min_y >= 145.2 and max_y_c <= 147.2 and min_z >= 8.5 and max_z <= 12.1:
            if min_x > 1.0 and max_x <= 6.5:
                root_role[root] = SHELL_LEFT_BROW
            elif max_x < -1.0 and min_x >= -6.5:
                root_role[root] = SHELL_RIGHT_BROW
        elif 200 <= cnt <= 500 and min_y >= 143.9 and max_y_c <= 145.0 and (max_y_c - min_y) < 0.7 and min_z >= 8.0 and max_z <= 12.0:
            if min_x > 1.0 and max_x <= 6.5:
                root_role[root] = SHELL_LEFT_UPPER_LASH
            elif max_x < -1.0 and min_x >= -6.5:
                root_role[root] = SHELL_RIGHT_UPPER_LASH
        elif 140 <= cnt <= 360 and min_y >= 143.0 and max_y_c <= 144.8 and min_z >= 8.0 and max_z <= 11.2:
            if min_x > 4.0 and max_x <= 6.5:
                root_role[root] = SHELL_LEFT_OUTER_LASH
            elif max_x < -4.0 and min_x >= -6.5:
                root_role[root] = SHELL_RIGHT_OUTER_LASH
        elif 60 <= cnt <= 240 and min_y >= 142.2 and max_y_c <= 145.4 and (max_y_c - min_y) >= 1.2 and min_z >= 8.0 and max_z <= 12.0:
            if min_x > 1.0 and max_x <= 6.5:
                root_role[root] = SHELL_LEFT_EYE
            elif max_x < -1.0 and min_x >= -6.5:
                root_role[root] = SHELL_RIGHT_EYE

    roles: List[str] = [SHELL_NONE] * n
    for i, (x, y, z) in enumerate(verts_cm):
        if y >= head_min_y and z >= 4.0 and abs(x) <= 12.0:
            roles[i] = root_role.get(find(i), SHELL_NONE)
    return roles


def compute_blendshape_delta_world_cm(
    shape_name: str,
    shell_role: str,
    pos_cm: Tuple[float, float, float],
    lm: MushroomFaceLandmarksWorldCM = MushroomFaceLandmarksWorldCM(),
) -> Tuple[float, float, float]:
    """Compute a smooth ARKit blendshape delta (dx, dy, dz) in bind-pose world cm.

    Glasses vertices (`SHELL_GLASSES`) ALWAYS return (0, 0, 0) so lenses/rims never warp!
    Matches `FaceExpressionController.swift`'s runtime `MushroomMorphSynthesizer` 1:1.
    """
    if shell_role in (SHELL_NONE, SHELL_GLASSES):
        return (0.0, 0.0, 0.0)

    x, y, z = pos_cm

    if shape_name in ("eyeBlinkLeft", "eyeBlinkRight"):
        is_left = shape_name == "eyeBlinkLeft"
        upper_lash = SHELL_LEFT_UPPER_LASH if is_left else SHELL_RIGHT_UPPER_LASH
        outer_lash = SHELL_LEFT_OUTER_LASH if is_left else SHELL_RIGHT_OUTER_LASH
        eye_role = SHELL_LEFT_EYE if is_left else SHELL_RIGHT_EYE
        eye_cx = lm.left_eye_center_x if is_left else lm.right_eye_center_x

        if shell_role == upper_lash:
            norm_x = min(1.0, abs(x - eye_cx) / 2.05)
            arch_dip = 0.24 * (1.0 - norm_x * norm_x)
            target_y = lm.closed_eyelid_y - arch_dip
            return (0.0, target_y - y, 0.22 * (1.0 - 0.35 * norm_x))
        if shell_role == outer_lash:
            return (0.0, -0.72, 0.08)
        if shell_role == eye_role:
            target_y = lm.closed_eyelid_y + (y - lm.closed_eyelid_y) * 0.03
            return (0.0, target_y - y, -0.68)
        return (0.0, 0.0, 0.0)

    if shape_name == "browInnerUp":
        if shell_role not in (SHELL_LEFT_BROW, SHELL_RIGHT_BROW):
            return (0.0, 0.0, 0.0)
        inner_t = clamp01(1.0 - (abs(x) - 1.75) / 4.25)
        return (0.0, 0.25 + 0.72 * inner_t, 0.14 + 0.24 * inner_t)

    if shape_name == "browDownLeft":
        if shell_role != SHELL_LEFT_BROW:
            return (0.0, 0.0, 0.0)
        inner_t = clamp01(1.0 - (x - 1.75) / 4.25)
        return (-0.22 * inner_t, -(0.28 + 0.78 * inner_t), 0.22 * inner_t)

    if shape_name == "browDownRight":
        if shell_role != SHELL_RIGHT_BROW:
            return (0.0, 0.0, 0.0)
        inner_t = clamp01(1.0 - (-x - 1.75) / 4.25)
        return (0.22 * inner_t, -(0.28 + 0.78 * inner_t), 0.22 * inner_t)

    if shape_name == "mouthSmileLeft":
        if shell_role != SHELL_MOUTH_LINE:
            return (0.0, 0.0, 0.0)
        t = clamp01((x + 0.15) / 2.08)
        curve = t * t
        return (0.42 * t, 0.78 * curve, -0.18 * curve)

    if shape_name == "mouthSmileRight":
        if shell_role != SHELL_MOUTH_LINE:
            return (0.0, 0.0, 0.0)
        t = clamp01((-x + 0.15) / 2.08)
        curve = t * t
        return (-0.42 * t, 0.78 * curve, -0.18 * curve)

    if shape_name == "mouthFunnel":
        if shell_role != SHELL_MOUTH_LINE:
            return (0.0, 0.0, 0.0)
        center_w = clamp01(1.0 - (abs(x) / 2.0))
        return (-0.46 * x, 0.16 * center_w, 0.07 * center_w)

    if shape_name == "jawOpen":
        if shell_role == SHELL_MOUTH_LINE:
            center_w = clamp01(1.0 - (abs(x) / 2.1))
            return (-0.10 * x, 0.14 * center_w, 0.04 * center_w)
        if shell_role == SHELL_HEAD_SKIN:
            if 135.0 <= y <= 138.3 and abs(x) < 3.5 and z > 8.8:
                y_w = smooth_falloff(abs(y - 136.6) / 1.7)
                x_w = smooth_falloff(abs(x) / 3.5)
                z_w = smooth_falloff(max(0.0, (11.6 - z) / 2.8))
                w = y_w * x_w * z_w
                if w > 0.0:
                    return (0.0, -0.48 * w, -0.08 * w)
        return (0.0, 0.0, 0.0)

    raise ValueError(f"Unknown ARKit blendshape name: {shape_name}")


# ---------------------------------------------------------------------------
# Pure-Python Collada dry-run validator (runs without Blender installed)
# ---------------------------------------------------------------------------


def dry_run_validate_dae(dae_path: str) -> Tuple[Dict[str, int], Dict[str, Tuple[int, float, int]]]:
    """Validate shell classification + all 9 ARKit blendshape deformations on `character.dae`."""
    tree = ET.parse(dae_path)
    root = tree.getroot()
    ns = {"c": "http://www.collada.org/2005/11/COLLADASchema"}

    geom = root.find(".//c:geometry", ns)
    if geom is None:
        raise RuntimeError(f"No <geometry> found in {dae_path}")
    pos_el = geom.find(".//c:mesh/c:source/c:float_array", ns)
    if pos_el is None or not pos_el.text:
        raise RuntimeError(f"No mesh positions found in {dae_path}")

    floats = [float(v) for v in pos_el.text.split()]
    verts_cm = [(floats[i], floats[i + 1], floats[i + 2]) for i in range(0, len(floats), 3)]

    prim = geom.find(".//c:triangles", ns) or geom.find(".//c:polylist", ns)
    if prim is None:
        raise RuntimeError(f"No <triangles> or <polylist> found in {dae_path}")

    inputs = prim.findall("c:input", ns)
    stride = max(int(i.attrib["offset"]) for i in inputs) + 1
    v_off = next(int(i.attrib["offset"]) for i in inputs if i.attrib["semantic"] == "VERTEX")
    p_vals = [int(x) for x in (prim.findtext("c:p", namespaces=ns) or "").split()]
    vc_text = prim.findtext("c:vcount", namespaces=ns)
    vcounts = [int(x) for x in vc_text.split()] if vc_text else [3] * (len(p_vals) // (stride * 3))

    polygons: List[List[int]] = []
    idx = 0
    for vc in vcounts:
        polygons.append([p_vals[idx + k * stride + v_off] for k in range(vc)])
        idx += vc * stride

    roles = classify_facial_shells(verts_cm, polygons)
    role_counts: Dict[str, int] = defaultdict(int)
    for r in roles:
        if r != SHELL_NONE:
            role_counts[r] += 1

    summary: Dict[str, Tuple[int, float, int]] = {}
    for name in ARKIT_BLENDSHAPE_NAMES:
        affected = 0
        max_disp = 0.0
        glasses_touched = 0
        for v, role in zip(verts_cm, roles):
            dx, dy, dz = compute_blendshape_delta_world_cm(name, role, v)
            mag = math.sqrt(dx * dx + dy * dy + dz * dz)
            if mag > 1e-4:
                affected += 1
                if mag > max_disp:
                    max_disp = mag
                if role == SHELL_GLASSES:
                    glasses_touched += 1
        summary[name] = (affected, max_disp, glasses_touched)

    return dict(role_counts), summary


# ---------------------------------------------------------------------------
# Blender (`bpy`) pipeline
# ---------------------------------------------------------------------------


def _run_blender_pipeline(
    input_dae: str,
    output_dae: Optional[str],
    output_usdz: Optional[str],
    mesh_name_hint: str,
) -> None:
    import bpy  # type: ignore
    from mathutils import Vector  # type: ignore

    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.ops.wm.collada_import(filepath=os.path.abspath(input_dae))

    mesh_obj = None
    for obj in bpy.context.scene.objects:
        if obj.type == "MESH":
            if mesh_name_hint.lower() in obj.name.lower() or mesh_obj is None:
                mesh_obj = obj

    if mesh_obj is None:
        raise RuntimeError(f"No MESH object found after importing {input_dae}")

    # Convert Blender world Z-up coords back to Collada Y-up cm space for exact shell matching.
    mesh_to_world = mesh_obj.matrix_world
    world_to_mesh = mesh_obj.matrix_world.inverted()
    world_verts = [mesh_to_world @ v.co for v in mesh_obj.data.vertices]
    span_z = max(v.z for v in world_verts) - min(v.z for v in world_verts)
    span_y = max(v.y for v in world_verts) - min(v.y for v in world_verts)
    is_blender_z_up = span_z > span_y
    scale_to_cm = 100.0 if max(span_z, span_y) < 10.0 else 1.0
    cm_to_bl = 1.0 / scale_to_cm

    def bl_world_to_collada_cm(v: "Vector") -> Tuple[float, float, float]:
        if is_blender_z_up:
            # Blender Z-up (-Y forward) -> Collada Y-up (+Z forward)
            return (v.x * scale_to_cm, v.z * scale_to_cm, -v.y * scale_to_cm)
        return (v.x * scale_to_cm, v.y * scale_to_cm, v.z * scale_to_cm)

    def collada_delta_cm_to_bl_world(d: Tuple[float, float, float]) -> "Vector":
        if is_blender_z_up:
            return Vector((d[0] * cm_to_bl, -d[2] * cm_to_bl, d[1] * cm_to_bl))
        return Vector((d[0] * cm_to_bl, d[1] * cm_to_bl, d[2] * cm_to_bl))

    verts_cm = [bl_world_to_collada_cm(v) for v in world_verts]
    polygons = [list(poly.vertices) for poly in mesh_obj.data.polygons]
    roles = classify_facial_shells(verts_cm, polygons)

    mesh_obj.shape_key_clear()
    basis_key = mesh_obj.shape_key_add(name="Basis", from_mix=False)
    basis_coords = [v.co.copy() for v in basis_key.data]

    print(f"[add_mushroom_blendshapes] Authoring {len(ARKIT_BLENDSHAPE_NAMES)} ARKit shape keys on '{mesh_obj.name}'...")
    for shape_name in ARKIT_BLENDSHAPE_NAMES:
        key = mesh_obj.shape_key_add(name=shape_name, from_mix=False)
        key.value = 0.0
        key.slider_min = 0.0
        key.slider_max = 1.0

        affected = 0
        max_disp_cm = 0.0
        for idx, base_co in enumerate(basis_coords):
            d_cm = compute_blendshape_delta_world_cm(shape_name, roles[idx], verts_cm[idx])
            mag = math.sqrt(d_cm[0] ** 2 + d_cm[1] ** 2 + d_cm[2] ** 2)
            if mag > 1e-4:
                affected += 1
                max_disp_cm = max(max_disp_cm, mag)
                displaced_world = world_verts[idx] + collada_delta_cm_to_bl_world(d_cm)
                key.data[idx].co = world_to_mesh @ displaced_world
            else:
                key.data[idx].co = base_co

        print(f"  - {shape_name:18s}: {affected:4d} verts deformed, max delta = {max_disp_cm:.2f} cm")

    if output_dae:
        out_dae_abs = os.path.abspath(output_dae)
        os.makedirs(os.path.dirname(out_dae_abs), exist_ok=True)
        bpy.ops.wm.collada_export(
            filepath=out_dae_abs,
            apply_modifiers=False,
            include_armatures=True,
            include_shapekeys=True,
            deform_bones_only=False,
            triangulate=False,
        )
        print(f"[add_mushroom_blendshapes] Exported DAE -> {out_dae_abs}")

    if output_usdz:
        out_usdz_abs = os.path.abspath(output_usdz)
        os.makedirs(os.path.dirname(out_usdz_abs), exist_ok=True)
        bpy.ops.wm.usd_export(
            filepath=out_usdz_abs,
            export_armatures=True,
            export_shapekeys=True,
            export_materials=True,
            export_textures=True,
        )
        print(f"[add_mushroom_blendshapes] Exported USDZ -> {out_usdz_abs}")


# ---------------------------------------------------------------------------
# CLI Entrypoint
# ---------------------------------------------------------------------------


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    if "--" in argv:
        argv = argv[argv.index("--") + 1 :]
    parser = argparse.ArgumentParser(
        description="Author ARKit-compatible facial blendshapes onto Mushroom (`character.dae`)."
    )
    parser.add_argument(
        "--input",
        default="assets/mushroom/character.dae",
        help="Path to source Mushroom Collada file (default: assets/mushroom/character.dae)",
    )
    parser.add_argument(
        "--output-dae",
        default="assets/mushroom/character_facial.dae",
        help="Output Collada path with ARKit morph targets (pass empty string to skip)",
    )
    parser.add_argument(
        "--output-usdz",
        default="assets/mushroom/character_facial.usdz",
        help="Output USDZ path with ARKit blendshapes (pass empty string to skip)",
    )
    parser.add_argument(
        "--mesh-name",
        default="Ch29",
        help="Mesh name hint to target (default: Ch29)",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Run pure-Python shell classification & deformation validation without Blender.",
    )
    return parser.parse_args(list(argv))


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)

    if args.dry_run:
        role_counts, summary = dry_run_validate_dae(args.input)
        print(f"[DRY-RUN OK] Classified Mushroom facial shells in {args.input}:")
        for role, cnt in sorted(role_counts.items()):
            print(f"  * {role:18s}: {cnt:5d} verts")
        print(f"Validated {len(summary)} ARKit blendshapes (glasses 100% locked):")
        for name, (count, max_cm, glasses_touched) in summary.items():
            print(f"  - {name:18s}: {count:4d} verts affected, max delta = {max_cm:.2f} cm, glasses_touched = {glasses_touched}")
            if count == 0 or glasses_touched > 0:
                print(f"[DRY-RUN FAILED] Blendshape '{name}' invalid!", file=sys.stderr)
                return 1
        return 0

    try:
        import bpy  # noqa: F401
    except ImportError:
        print(
            "[add_mushroom_blendshapes] Blender (`bpy`) is not available in this Python interpreter.\n"
            "Run via Blender:\n"
            f"  blender --background --python {__file__} -- --input {args.input} "
            f"--output-dae {args.output_dae} --output-usdz {args.output_usdz}\n"
            "Or run `--dry-run` with standard Python to verify facial shell isolation & deltas.",
            file=sys.stderr,
        )
        return 2

    _run_blender_pipeline(
        input_dae=args.input,
        output_dae=args.output_dae or None,
        output_usdz=args.output_usdz or None,
        mesh_name_hint=args.mesh_name,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
