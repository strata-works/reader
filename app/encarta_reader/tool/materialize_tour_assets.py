#!/usr/bin/env python3
"""Materialize the Acropolis 3-D tour into the app's BUNDLED Flutter assets
dir: assets/3dtours/acropolis/.

flutter_scene (see lib/src/screens/tours/spike/, Task-1 spike) only loads
models from bundled Flutter assets (rootBundle) — not arbitrary dart:io file
paths — so the quarry-derived tour data has to live under the app's own
`assets/` tree and be declared in pubspec.yaml's `flutter: assets:` list
(already done for `assets/3dtours/acropolis/`).

This is a thin, path-parameterized adaptation of the Task-1 spike's
lib/src/screens/tours/spike/pack_assets.py — same GLB-packing and
points-decimation logic, pointed at the canonical output dir instead of
assets/spike/. Run once per tour (currently only "acr"/Acropolis), or
re-run any time the quarry output regenerates:

    python3 tool/materialize_tour_assets.py

Output (assets/3dtours/acropolis/):
  acr.glb          - packed acr.gltf + acr.bin, single-file GLB for the
                      flutter_scene offline importer. ~14 MB; GITIGNORED
                      (regenerate with this script — see the sibling
                      .gitignore in the output dir).
  acr_points.bin   - decimated statue POINTS (POSITION + COLOR_0), for
                      billboard-quad rendering. COMMITTED (small). Format:
                        u32   count
                        f32[count*3]  positions, PLANAR (all x,y,z triples
                                      back-to-back — NOT interleaved with
                                      color)
                        f32[count*3]  colors (r,g,b in [0,1]), PLANAR, same
                                      order as positions
                      i.e. total bytes = 4 + count*3*4 + count*3*4.
                      Read position i at offset 4 + i*12 (3 floats), color i
                      at offset 4 + count*12 + i*12 (3 floats).
  acr.scene.json     - copied verbatim from quarry output. COMMITTED.
  acr.hotspots.json  - copied verbatim from quarry output. COMMITTED.
"""
import io
import json
import os
import shutil
import struct

from PIL import Image

SRC = "/Users/nexus/projects/experiments/strata/quarry/output/3dvt/acr"
OUT_ASSETS = os.path.normpath(
    os.path.join(
        os.path.dirname(os.path.abspath(__file__)),
        "..",
        "assets",
        "3dtours",
        "acropolis",
    )
)
os.makedirs(OUT_ASSETS, exist_ok=True)

gltf = json.load(open(os.path.join(SRC, "acr.gltf")))
binblob = open(os.path.join(SRC, "acr.bin"), "rb").read()

# ---- 0. Chroma-key: magenta -> alpha ----
# Encarta's texture set uses the era-standard color key: pure magenta
# (255, 0, 255) marks "transparent" for cut-out billboards — trees, fences,
# window openings, statue sprites. glTF has no color-key concept, so keyed
# texels must become a real alpha channel or they render as solid magenta
# blocks (which is exactly what they did before this stage existed).
#
# Two distinct kinds of texture use the key, and they need opposite handling:
#
#   * CUT-OUTS (trees, fences, windows, the 00STA* statue sprites): magenta
#     surrounds real artwork. Keyed to alpha 0; the geometry still draws.
#   * MARKERS (Athen70, Chari69, Roof_*): magenta plus *pure black lettering
#     only* — the original artist's stand-in quads naming what the engine drew
#     there instead (Athen70 -> brzath.3cl "bronze Athena", Chari69 ->
#     chariot.3cl). Keying these would leave black text floating in the scene,
#     so the geometry is dropped from the scene graph outright.
#
# The discriminator is what survives the key: a marker's remaining texels are
# ~entirely pure black, a cut-out's are actual artwork.
CHROMA = (255, 0, 255)
MARKER_BLACK_RATIO = 0.95


def _key_image(img):
    """RGB image -> (rgba_or_None, is_marker). None means no key present."""
    rgb = img.convert("RGB")
    px = list(rgb.getdata())
    keyed = [i for i, p in enumerate(px) if p == CHROMA]
    if not keyed:
        return None, False
    opaque = [p for p in px if p != CHROMA]
    if not opaque:
        return None, True
    black = sum(1 for p in opaque if p == (0, 0, 0))
    if black / len(opaque) >= MARKER_BLACK_RATIO:
        return None, True

    # Real cut-out. Alpha 0 on keyed texels, and bleed neighbouring opaque
    # colour outward into them so bilinear filtering never samples magenta
    # along the cut edge (classic keyed-sprite fringing).
    w, h = rgb.size
    out = [list(p) + [255] for p in px]
    keyset = set(keyed)
    for i in keyed:
        out[i][3] = 0
    for _ in range(2):
        updates = {}
        for i in list(keyset):
            x, y = i % w, i // w
            acc, n = [0, 0, 0], 0
            for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                nx, ny = x + dx, y + dy
                if 0 <= nx < w and 0 <= ny < h:
                    j = ny * w + nx
                    if j not in keyset:
                        acc[0] += out[j][0]
                        acc[1] += out[j][1]
                        acc[2] += out[j][2]
                        n += 1
            if n:
                updates[i] = [acc[0] // n, acc[1] // n, acc[2] // n, 0]
        if not updates:
            break
        for i, v in updates.items():
            out[i] = v
            keyset.discard(i)

    rgba = Image.new("RGBA", (w, h))
    rgba.putdata([tuple(p) for p in out])
    return rgba, False


new_views = []  # (bytes,) appended to the buffer after the original blob
keyed_images = {}  # image index -> new bufferView index
marker_images = set()
for ii, im in enumerate(gltf["images"]):
    bv = gltf["bufferViews"][im["bufferView"]]
    off = bv.get("byteOffset", 0)
    data = binblob[off : off + bv["byteLength"]]
    try:
        src_img = Image.open(io.BytesIO(data))
    except Exception as e:  # noqa: BLE001 - diagnostic only
        print(f"  ! undecodable image {im.get('name')}: {e}")
        continue
    rgba, is_marker = _key_image(src_img)
    if is_marker:
        marker_images.add(ii)
        continue
    if rgba is None:
        continue
    png = io.BytesIO()
    rgba.save(png, format="PNG")
    keyed_images[ii] = len(new_views)
    new_views.append(png.getvalue())
    im["mimeType"] = "image/png"

# Append the re-encoded PNGs to the buffer and repoint their images.
if new_views:
    extra = bytearray()
    view_base = len(gltf["bufferViews"])
    for blob in new_views:
        pad = (4 - len(extra) % 4) % 4
        extra += b"\x00" * pad
        gltf["bufferViews"].append(
            {
                "buffer": 0,
                "byteOffset": len(binblob) + len(extra),
                "byteLength": len(blob),
            }
        )
        extra += blob
    for ii, k in keyed_images.items():
        gltf["images"][ii]["bufferView"] = view_base + k
    binblob = binblob + bytes(extra)

# texture index -> image index, then material -> texture, then node -> material.
tex_image = {ti: t["source"] for ti, t in enumerate(gltf["textures"])}


def _material_image(mi):
    pbr = gltf["materials"][mi].get("pbrMetallicRoughness", {})
    tex = pbr.get("baseColorTexture")
    return tex_image.get(tex["index"]) if tex else None


cutout_materials = set()
marker_materials = set()
for mi in range(len(gltf["materials"])):
    img = _material_image(mi)
    if img is None:
        continue
    if img in marker_images:
        marker_materials.add(mi)
    elif img in keyed_images:
        cutout_materials.add(mi)
        # Semantically correct for any other glTF consumer. flutter_scene's
        # UnlitMaterial ignores alphaMode (it is a PhysicallyBasedMaterial
        # field), so the reader additionally uses the cutout sidecar below to
        # move these draws into the depth-sorted translucent pass.
        gltf["materials"][mi]["alphaMode"] = "MASK"
        gltf["materials"][mi]["alphaCutoff"] = 0.5

cutout_nodes, marker_nodes = [], []
for node in gltf["nodes"]:
    if "mesh" not in node:
        continue
    mats = {
        p.get("material")
        for p in gltf["meshes"][node["mesh"]]["primitives"]
        if p.get("material") is not None
    }
    if mats & marker_materials:
        marker_nodes.append(node["name"])
    elif mats & cutout_materials:
        cutout_nodes.append(node["name"])

# Drop marker geometry from the scene graph so it never loads.
marker_set = set(marker_nodes)
scene_nodes = gltf["scenes"][gltf.get("scene", 0)]["nodes"]
gltf["scenes"][gltf.get("scene", 0)]["nodes"] = [
    ni for ni in scene_nodes if gltf["nodes"][ni].get("name") not in marker_set
]

print(
    f"chroma-key: {len(keyed_images)} cut-out textures keyed, "
    f"{len(marker_images)} marker textures dropped "
    f"({len(cutout_nodes)} cut-out nodes, {len(marker_nodes)} marker nodes)"
)

cutouts_path = os.path.join(OUT_ASSETS, "acr.cutouts.json")
with open(cutouts_path, "w") as f:
    json.dump({"cutoutNodes": sorted(cutout_nodes)}, f, indent=1)
print(f"wrote {cutouts_path}  ({len(cutout_nodes)} nodes)  [committed]")

# ---- 1. Build a GLB (embed the single .bin buffer) ----
# Our glTF has exactly one buffer with uri acr.bin. Rewrite it to a GLB.
assert len(gltf["buffers"]) == 1, gltf["buffers"]
g = json.loads(json.dumps(gltf))  # deep copy
# GLB binary chunk must be 4-byte aligned
bin_padded = binblob + b"\x00" * ((4 - len(binblob) % 4) % 4)
g["buffers"][0].pop("uri", None)
g["buffers"][0]["byteLength"] = len(binblob)
json_bytes = json.dumps(g, separators=(",", ":")).encode("utf-8")
json_padded = json_bytes + b" " * ((4 - len(json_bytes) % 4) % 4)


def chunk(data, typ):
    return struct.pack("<II", len(data), typ) + data


glb = b"glTF" + struct.pack("<II", 2, 12 + 8 + len(json_padded) + 8 + len(bin_padded))
glb += chunk(json_padded, 0x4E4F534A)  # JSON
glb += chunk(bin_padded, 0x004E4942)  # BIN
glb_path = os.path.join(OUT_ASSETS, "acr.glb")
open(glb_path, "wb").write(glb)
print(f"wrote {glb_path}  ({len(glb)} bytes)  [gitignored, regenerable]")

# ---- 2. Extract decimated POINTS (positions + colors) ----
acc = gltf["accessors"]
bvs = gltf["bufferViews"]
COMP = {5126: ("f", 4)}  # float32
TYPEN = {"VEC3": 3, "VEC4": 4, "SCALAR": 1}


def read_accessor(ai):
    a = acc[ai]
    bv = bvs[a["bufferView"]]
    n = TYPEN[a["type"]]
    fmt, size = COMP[a["componentType"]]
    stride = bv.get("byteStride", n * size)
    base = bv.get("byteOffset", 0) + a.get("byteOffset", 0)
    out = []
    for i in range(a["count"]):
        off = base + i * stride
        vals = struct.unpack_from("<" + fmt * n, binblob, off)
        out.append(vals)
    return out


# Find POINTS prims (mode 0)
point_meshes = []
for mi, m in enumerate(gltf["meshes"]):
    for p in m["primitives"]:
        if p.get("mode", 4) == 0:
            point_meshes.append((mi, m.get("name", ""), p))

TARGET = 50000
total_pts = sum(acc[p["attributes"]["POSITION"]]["count"] for _, _, p in point_meshes)
# global decimation stride to land <= TARGET across all meshes
stride_g = max(1, (total_pts + TARGET - 1) // TARGET)
print(f"total points {total_pts}, decimation stride {stride_g}")

# emit: little-endian; header u32 count; then all positions (planar xyz),
# then all colors (planar rgb) — see module docstring for the exact layout.
positions = []
colors = []
kept = 0
for mi, name, p in point_meshes:
    pos = read_accessor(p["attributes"]["POSITION"])
    col = read_accessor(p["attributes"]["COLOR_0"])
    for i in range(0, len(pos), stride_g):
        positions.extend(pos[i])
        c = col[i]
        colors.extend((c[0], c[1], c[2]))
        kept += 1
print(f"kept {kept} points after decimation")

buf = struct.pack("<I", kept)
buf += struct.pack("<" + "f" * len(positions), *positions)
buf += struct.pack("<" + "f" * len(colors), *colors)
pts_path = os.path.join(OUT_ASSETS, "acr_points.bin")
open(pts_path, "wb").write(buf)
print(f"wrote {pts_path}  ({len(buf)} bytes, {kept} pts)  [committed]")

# ---- 3. Copy the small scene/hotspots JSON verbatim ----
for name in ("acr.scene.json", "acr.hotspots.json"):
    src = os.path.join(SRC, name)
    dst = os.path.join(OUT_ASSETS, name)
    shutil.copyfile(src, dst)
    print(f"copied {src} -> {dst}  [committed]")

# ---- 4. Walkmap sidecar (COMMITTED): the .3wm mesh's triangles, flattened ----
# The .3wm is the original engine's walkmap (walkable ground). The reader's
# Walkmap ground solver (packages/encarta_3dtours) consumes this flat soup:
#   u32 triCount ; triCount * 9 f32 (three xyz vertices per triangle), LE.
wm_tris = []
for m in gltf["meshes"]:
    if not m["name"].lower().endswith(".3wm"):
        continue
    for prim in m["primitives"]:
        if prim.get("mode", 4) != 4 or "indices" not in prim:
            continue
        pos_acc = gltf["accessors"][prim["attributes"]["POSITION"]]
        pos_off = gltf["bufferViews"][pos_acc["bufferView"]]["byteOffset"]
        verts = struct.unpack_from(f"<{pos_acc['count'] * 3}f", binblob, pos_off)
        idx_acc = gltf["accessors"][prim["indices"]]
        idx_off = gltf["bufferViews"][idx_acc["bufferView"]]["byteOffset"]
        fmt = {5125: "I", 5123: "H"}[idx_acc["componentType"]]
        idx = struct.unpack_from(f"<{idx_acc['count']}{fmt}", binblob, idx_off)
        for i in idx:
            wm_tris.extend(verts[i * 3 : i * 3 + 3])

# ---- 5. Occluder sidecar (COMMITTED): solid geometry, for hotspot visibility --
# The hotspot overlay projects 3-D anchors to screen space, which on its own
# happily places a marker for something on the far side of the Parthenon —
# ~45 markers pile up in the middle of the frame. The reader raycasts
# camera->anchor against this triangle soup to hide occluded markers.
#
# Same format as the walkmap. The sky dome, cloud cards, point clouds and
# chroma-keyed cut-outs are excluded (they are not solid). Triangles below
# MIN_OCCLUDER_AREA are dropped too: occlusion only needs the substantial
# surfaces — walls, floors, roofs, architraves — and skipping column-fluting
# detail takes this from ~40.7k triangles (1.4 MB) to ~6.6k (240 KB) with no
# practical difference to what the raycast reports.
MIN_OCCLUDER_AREA = 0.02
SKY_NODES = {"sky6_8", "Sky04", "Sky03"}


def _tri_area(v0, v1, v2):
    e1 = [v1[i] - v0[i] for i in range(3)]
    e2 = [v2[i] - v0[i] for i in range(3)]
    cx = e1[1] * e2[2] - e1[2] * e2[1]
    cy = e1[2] * e2[0] - e1[0] * e2[2]
    cz = e1[0] * e2[1] - e1[1] * e2[0]
    return 0.5 * (cx * cx + cy * cy + cz * cz) ** 0.5


cutout_set = set(cutout_nodes)
occ_tris = []
for node in gltf["nodes"]:
    name = node.get("name", "")
    if "mesh" not in node:
        continue
    if (
        name in SKY_NODES
        or name in cutout_set
        or name in marker_set
        or name.startswith("cloud")
        or name.lower().endswith(".3cl")
    ):
        continue
    for prim in gltf["meshes"][node["mesh"]]["primitives"]:
        if prim.get("mode", 4) != 4 or "indices" not in prim:
            continue
        pos_acc = gltf["accessors"][prim["attributes"]["POSITION"]]
        pos_bv = gltf["bufferViews"][pos_acc["bufferView"]]
        verts = struct.unpack_from(
            f"<{pos_acc['count'] * 3}f",
            binblob,
            pos_bv.get("byteOffset", 0) + pos_acc.get("byteOffset", 0),
        )
        idx_acc = gltf["accessors"][prim["indices"]]
        idx_bv = gltf["bufferViews"][idx_acc["bufferView"]]
        fmt = {5125: "I", 5123: "H", 5121: "B"}[idx_acc["componentType"]]
        idx = struct.unpack_from(
            f"<{idx_acc['count']}{fmt}",
            binblob,
            idx_bv.get("byteOffset", 0) + idx_acc.get("byteOffset", 0),
        )
        for k in range(0, len(idx) - 2, 3):
            tri = [verts[idx[k + j] * 3 : idx[k + j] * 3 + 3] for j in range(3)]
            if _tri_area(*tri) < MIN_OCCLUDER_AREA:
                continue
            for v in tri:
                occ_tris.extend(v)

occ_path = os.path.join(OUT_ASSETS, "acr_occluders.bin")
with open(occ_path, "wb") as f:
    f.write(struct.pack("<I", len(occ_tris) // 9))
    f.write(struct.pack(f"<{len(occ_tris)}f", *occ_tris))
print(f"wrote {occ_path}  ({len(occ_tris) // 9} tris)  [committed]")

walk_path = os.path.join(OUT_ASSETS, "acr_walkmap.bin")
with open(walk_path, "wb") as f:
    f.write(struct.pack("<I", len(wm_tris) // 9))
    f.write(struct.pack(f"<{len(wm_tris)}f", *wm_tris))
print(f"wrote {walk_path}  ({len(wm_tris) // 9} tris)  [committed]")

# Also compute mesh bbox center + radius for camera framing (diagnostic only)
mn = [1e30] * 3
mx = [-1e30] * 3
for a in acc:
    if a.get("type") == "VEC3" and "min" in a and a.get("componentType") == 5126:
        for k in range(3):
            mn[k] = min(mn[k], a["min"][k])
            mx[k] = max(mx[k], a["max"][k])
center = [(mn[k] + mx[k]) / 2 for k in range(3)]
size = [mx[k] - mn[k] for k in range(3)]
print("BBOX center", center, "size", size)
