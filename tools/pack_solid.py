"""Turns a GLB into the two-part format HoloFold loads: <name>.solid (geometry) and <name>-*.jpg (textures).

usage: python3 pack_solid.py model.glb output-folder name [turn-degrees]

The geometry is centred on x and z, stands on y = 0 and fits a cube with side 1.
File: "SOLD", uint32 vertex count, uint32 index count, float3 size, then the vertices
(float3 position, float3 normal, float4 tangent, float2 uv) and the uint32 indices.
"""
import io, json, struct, sys
from pathlib import Path

import numpy as np
from PIL import Image

KIND = {5121: np.uint8, 5123: np.uint16, 5125: np.uint32, 5126: np.float32}
WIDTH = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16}


def read(path):
    data = Path(path).read_bytes()
    assert data[:4] == b"glTF", "not a GLB file"
    at, doc, blob = 12, None, b""
    while at < len(data):
        size, kind = struct.unpack_from("<II", data, at)
        chunk = data[at + 8:at + 8 + size]
        if kind == 0x4E4F534A: doc = json.loads(chunk)
        elif kind == 0x004E4942: blob = chunk
        at += 8 + size
    return doc, blob


def in_order(tri, pos):
    """Puts triangles along a space-filling curve and vertices in order of first use.
    Neighbours on the figure become neighbours in memory, which nearly halves the drawing time."""
    centre = pos[tri].mean(1)
    cell = ((centre - centre.min(0)) / (np.ptp(centre, 0).max() + 1e-9) * 1023).astype(np.uint64)
    code = np.zeros(len(cell), np.uint64)
    for bit in range(10):
        for axis in range(3):
            code |= ((cell[:, axis] >> np.uint64(bit)) & np.uint64(1)) << np.uint64(3 * bit + axis)
    tri = tri[np.argsort(code, kind="stable")]
    used, first = np.unique(tri, return_index=True)
    keep = used[np.argsort(first)]
    new = np.zeros(len(pos), np.uint32)
    new[keep] = np.arange(len(keep))
    return new[tri], keep


def main(source, folder, name, turn=0.0):
    doc, blob = read(source)

    def view(i):
        v = doc["bufferViews"][i]
        return blob[v.get("byteOffset", 0):v.get("byteOffset", 0) + v["byteLength"]], v.get("byteStride")

    def accessor(i):
        a = doc["accessors"][i]
        raw, stride = view(a["bufferView"])
        kind, width = np.dtype(KIND[a["componentType"]]), WIDTH[a["type"]]
        row = kind.itemsize * width
        raw = raw[a.get("byteOffset", 0):]
        if stride and stride != row:
            raw = b"".join(raw[k * stride:k * stride + row] for k in range(a["count"]))
        return np.frombuffer(raw, kind, a["count"] * width).reshape(-1, width)

    def matrix(node):
        if "matrix" in node: return np.array(node["matrix"], float).reshape(4, 4).T
        m = np.eye(4)
        x, y, z, w = node.get("rotation", [0, 0, 0, 1])
        r = np.array([[1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
                      [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
                      [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)]])
        m[:3, :3] = r * np.array(node.get("scale", [1, 1, 1]))
        m[:3, 3] = node.get("translation", [0, 0, 0])
        return m

    parts, materials = [], set()

    def walk(i, parent):
        node = doc["nodes"][i]
        m = parent @ matrix(node)
        if "mesh" in node:
            for p in doc["meshes"][node["mesh"]]["primitives"]:
                a = p["attributes"]
                pos = accessor(a["POSITION"]) @ m[:3, :3].T + m[:3, 3]
                nor = accessor(a["NORMAL"]) @ np.linalg.inv(m[:3, :3])
                parts.append((pos, nor, accessor(a["TEXCOORD_0"]).astype(float), accessor(p["indices"]).ravel().astype(np.int64)))
                materials.add(p.get("material", 0))
        for child in node.get("children", []): walk(child, m)

    for root in doc["scenes"][doc.get("scene", 0)]["nodes"]: walk(root, np.eye(4))
    assert parts and len(materials) == 1, f"expected one material, found {len(materials)}"

    base, pos, nor, uv, idx = 0, [], [], [], []
    for p, n, t, i in parts:
        pos.append(p); nor.append(n); uv.append(t); idx.append(i + base); base += len(p)
    pos, nor, uv, idx = map(np.concatenate, (pos, nor, uv, idx))

    a = np.radians(float(turn))
    spin = np.array([[np.cos(a), 0, np.sin(a)], [0, 1, 0], [-np.sin(a), 0, np.cos(a)]])
    pos, nor = pos @ spin.T, nor @ spin.T
    nor /= np.maximum(np.linalg.norm(nor, axis=1, keepdims=True), 1e-9)
    low, high = pos.min(0), pos.max(0)
    pos = (pos - [(low[0] + high[0]) / 2, low[1], (low[2] + high[2]) / 2]) / (high - low).max()

    tri = idx.reshape(-1, 3)
    e1, e2 = pos[tri[:, 1]] - pos[tri[:, 0]], pos[tri[:, 2]] - pos[tri[:, 0]]
    d1, d2 = uv[tri[:, 1]] - uv[tri[:, 0]], uv[tri[:, 2]] - uv[tri[:, 0]]
    det = d1[:, 0] * d2[:, 1] - d2[:, 0] * d1[:, 1]
    f = np.where(np.abs(det) > 1e-14, 1 / np.where(det == 0, 1, det), 0)[:, None]
    along, across = (e1 * d2[:, 1:] - e2 * d1[:, 1:]) * f, (e2 * d1[:, :1] - e1 * d2[:, :1]) * f
    tan, bit = np.zeros_like(pos), np.zeros_like(pos)
    for k in range(3):
        np.add.at(tan, tri[:, k], along); np.add.at(bit, tri[:, k], across)
    tan -= nor * (nor * tan).sum(1, keepdims=True)
    length = np.linalg.norm(tan, axis=1, keepdims=True)
    tan = np.where(length > 1e-9, tan / np.maximum(length, 1e-9), [1, 0, 0])
    side = np.where((np.cross(nor, tan) * bit).sum(1) < 0, -1.0, 1.0)[:, None]

    out = Path(folder); out.mkdir(parents=True, exist_ok=True)
    vertices = np.hstack([pos, nor, tan, side, uv]).astype("<f4")
    tri, keep = in_order(tri, pos)
    vertices, idx = vertices[keep], tri.reshape(-1)
    with open(out / f"{name}.solid", "wb") as file:
        file.write(b"SOLD" + struct.pack("<II3f", len(vertices), len(idx), *(pos.max(0) - pos.min(0))))
        file.write(vertices.tobytes()); file.write(idx.astype("<u4").tobytes())

    material = doc["materials"][materials.pop()]
    pbr = material.get("pbrMetallicRoughness", {})
    maps = {"color": (pbr.get("baseColorTexture"), 2048, 90), "material": (pbr.get("metallicRoughnessTexture"), 1024, 85),
            "normal": (material.get("normalTexture"), 2048, 88), "glow": (material.get("emissiveTexture"), 1024, 85)}
    for kind, (ref, size, quality) in maps.items():
        if not ref: continue
        raw, _ = view(doc["images"][doc["textures"][ref["index"]]["source"]]["bufferView"])
        image = Image.open(io.BytesIO(raw)).convert("RGB")
        if max(image.size) > size: image = image.resize((size, size), Image.LANCZOS)
        if kind == "glow" and np.asarray(image).max() < 12: continue
        image.save(out / f"{name}-{kind}.jpg", quality=quality, subsampling=0 if kind == "normal" else 2)
    total = sum(f.stat().st_size for f in out.glob(f"{name}[.-]*")) / 1e6
    print(f"{name}: {len(vertices)} vertices, {len(tri)} triangles, size {np.round(pos.max(0) - pos.min(0), 2)}, {total:.1f} MB, {[k for k, v in maps.items() if v[0]]}")


if __name__ == "__main__":
    main(*sys.argv[1:])
