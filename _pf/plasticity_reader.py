#!/usr/bin/env python3
"""Reference reader for .plasticity files (display mesh only, no CAD kernel).

Standard library only. See FORMAT.md next to this file for the layout.

    python3 plasticity_reader.py info  model.plasticity
    python3 plasticity_reader.py obj   model.plasticity out.obj
    python3 plasticity_reader.py thumb model.plasticity out.png
"""
import json
import struct
import sys

MAGIC = b"plasticity"
IDENTITY = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]


class FormatError(Exception):
    pass


def read_container(data):
    """Return (container_version, {chunk_type: bytes})."""
    if len(data) < 18 or data[:10] != MAGIC:
        raise FormatError("not a .plasticity file")
    version, total = struct.unpack_from("<II", data, 10)
    if version != 1:
        raise FormatError("unsupported container version %d" % version)
    if total != len(data):
        raise FormatError("file is truncated (header says %d bytes, got %d)" % (total, len(data)))
    chunks = {}
    offset = 18
    while offset + 8 <= len(data):
        length, kind = struct.unpack_from("<I4s", data, offset)
        offset += 8
        if offset + length > len(data):
            raise FormatError("chunk %r runs past the end of the file" % kind)
        chunks[kind] = memoryview(data)[offset:offset + length]
        offset += length
    if b"JSON" not in chunks:
        raise FormatError("no JSON chunk")
    return version, chunks


def mat_mul(a, b):
    """Column-major 4x4 product a*b."""
    return [sum(a[k * 4 + r] * b[c * 4 + k] for k in range(4)) for c in range(4) for r in range(4)]


def transform_point(m, p):
    x, y, z = p
    return (m[0] * x + m[4] * y + m[8] * z + m[12],
            m[1] * x + m[5] * y + m[9] * z + m[13],
            m[2] * x + m[6] * y + m[10] * z + m[14])


def transform_dir(m, p):
    x, y, z = p
    return (m[0] * x + m[4] * y + m[8] * z,
            m[1] * x + m[5] * y + m[9] * z,
            m[2] * x + m[6] * y + m[10] * z)


class Document:
    def __init__(self, data):
        self.version, self.chunks = read_container(data)
        self.json = json.loads(bytes(self.chunks[b"JSON"]))
        self.bin = self.chunks.get(b"BIN\0", memoryview(b""))

    def thumbnail_png(self):
        thumb = self.chunks.get(b"THMB")
        return bytes(thumb) if thumb is not None else None

    def view(self, index):
        v = self.json["bufferViews"][index]
        start, length = v["byteOffset"], v["byteLength"]
        if start + length > len(self.bin):
            raise FormatError("bufferView %d is out of range" % index)
        return self.bin[start:start + length]

    def triangles(self, mesh_index):
        """Yield (positions, normals, indices) for each triangle primitive of a mesh."""
        for prim in self.json["meshes"][mesh_index]["primitives"]:
            if prim.get("mode") != 4:
                continue
            pos = self.view(prim["attributes"]["POSITION"]).cast("f")
            nrm = self.view(prim["attributes"]["NORMAL"]).cast("f")
            raw = self.view(prim["indices"])
            vertex_count = len(pos) // 3
            # Every file seen so far has under 65536 vertices per primitive and
            # 16-bit indices. 32-bit for larger primitives is an assumption.
            idx = raw.cast("H") if vertex_count <= 0xFFFF else raw.cast("I")
            yield pos, nrm, idx

    def instances(self):
        """Walk the scene. Yield (node, mesh_index, world_matrix, material) for visible parts."""
        nodes = self.json["nodes"]
        groups = self.json["groups"]
        empties = self.json["empties"]
        items = self.json["items"]
        children = {c for g in groups for c in g["children"]}
        roots = [i for i, n in enumerate(nodes) if "group" in n and i not in children]

        def walk(index, matrix, inherited_material, via_instance, depth):
            if depth > 64:
                raise FormatError("scene nesting is too deep (cycle?)")
            node = nodes[index]
            # hidden/invisible switch the object off where it is defined; an
            # instance still shows its source (assumption, see FORMAT.md).
            if not via_instance and (node.get("hidden") or node.get("invisible")):
                return
            material = node.get("material", inherited_material)
            if "group" in node:
                for child in groups[node["group"]]["children"]:
                    yield from walk(child, matrix, inherited_material, False, depth + 1)
            elif "empty" in node:
                empty = empties[node["empty"]]
                if empty.get("type") == "Instance":
                    local = mat_mul(matrix, node.get("transform", IDENTITY))
                    yield from walk(empty["node"], local, material, True, depth + 1)
            elif "item" in node:
                lods = items[node["item"]].get("lods") or []
                if lods:  # curves and sketches have no mesh
                    yield node, lods[0]["mesh"], matrix, material

        for root in roots:
            yield from walk(root, IDENTITY, None, False, 0)

    def color(self, material_index):
        if material_index is None:
            return None
        m = self.json["materials"][material_index]
        return m.get("pbrMetallicRoughness", {}).get("baseColorFactor")


def write_obj(doc, path):
    """Write the visible scene as OBJ in millimetres, Y up."""
    scale = 1000.0  # positions are stored in metres
    base = 1
    parts = tris = 0
    with open(path, "w") as out:
        for node, mesh, matrix, _material in doc.instances():
            parts += 1
            out.write("o %s\n" % (node.get("name") or "part%d" % parts).replace(" ", "_"))
            for pos, nrm, idx in doc.triangles(mesh):
                count = len(pos) // 3
                for i in range(count):
                    x, y, z = transform_point(matrix, pos[i * 3:i * 3 + 3])
                    out.write("v %.5f %.5f %.5f\n" % (x * scale, z * scale, -y * scale))
                for i in range(count):
                    x, y, z = transform_dir(matrix, nrm[i * 3:i * 3 + 3])
                    out.write("vn %.5f %.5f %.5f\n" % (x, z, -y))
                for t in range(0, len(idx) - 2, 3):
                    a, b, c = idx[t] + base, idx[t + 1] + base, idx[t + 2] + base
                    out.write("f %d//%d %d//%d %d//%d\n" % (a, a, b, b, c, c))
                base += count
                tris += len(idx) // 3
    return parts, tris


def info(doc):
    lo, hi = [float("inf")] * 3, [float("-inf")] * 3
    parts = tris = 0
    for _node, mesh, matrix, _material in doc.instances():
        parts += 1
        for pos, _nrm, idx in doc.triangles(mesh):
            tris += len(idx) // 3
            for i in range(0, len(pos), 3):
                p = transform_point(matrix, pos[i:i + 3])
                for a in range(3):
                    lo[a] = min(lo[a], p[a])
                    hi[a] = max(hi[a], p[a])
    size = [(hi[a] - lo[a]) * 1000 for a in range(3)] if parts else [0, 0, 0]
    return {
        "generator": doc.json["asset"].get("generator"),
        "schema": doc.json["asset"].get("version"),
        "parts": parts,
        "triangles": tris,
        "size_mm": [round(s, 2) for s in size],
        "thumbnail_bytes": len(doc.thumbnail_png() or b""),
    }


def main(argv):
    if len(argv) < 3 or argv[1] not in ("info", "obj", "thumb"):
        print(__doc__)
        return 2
    with open(argv[2], "rb") as f:
        doc = Document(f.read())
    if argv[1] == "info":
        print(json.dumps(info(doc), ensure_ascii=False))
    elif argv[1] == "obj":
        print("%d parts, %d triangles" % write_obj(doc, argv[3]))
    else:
        png = doc.thumbnail_png()
        if png is None:
            raise FormatError("no thumbnail in this file")
        with open(argv[3], "wb") as f:
            f.write(png)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
