# `.plasticity` file layout (display data only)

Reverse-engineered notes, not an official specification. Checked on 15 files
written by Plasticity 26.1.3, 26.2.4 and 26.2.10 (JSON `asset.version` 2.5 and
2.8). Everything a viewer needs is readable without a CAD kernel.
`plasticity_reader.py` next to this file is a working reference (Python
standard library only).

## Container

Little-endian, modelled on GLB.

| Offset | Size | Meaning |
|---|---|---|
| 0 | 10 | ASCII `plasticity` |
| 10 | 4 | container version, `1` |
| 14 | 4 | total file length in bytes |
| 18 | … | chunks until the end of the file |

Each chunk: `uint32 length`, 4-byte type, `length` bytes of data. No padding
between chunks was seen. Chunks found, always in this order:

| Type | Content |
|---|---|
| `JSON` | UTF-8 JSON: scene, materials, viewports, buffer views |
| `BIN\0` | binary buffer the buffer views point into |
| `THMB` | PNG image, 512 × 512 RGBA: the thumbnail Plasticity saved |

## JSON

Top-level keys: `asset`, `filename`, `meta`, `units`, `grid`, `snapping`,
`viewports`, `nodes`, `items`, `meshes`, `groups`, `empties`, `materials`,
`images`, `objects`, `measurements`, `constructionPlanes`, `bufferViews`;
2.8 adds `display`, `document`, `floor`.

- `asset`: `{version, generator}`, e.g. `2.8`, `"Plasticity 26.2.10"`.
- `bufferViews[i]`: `{buffer: 0, byteOffset, byteLength}` into the `BIN\0`
  chunk. There are no accessors: a mesh refers to buffer views directly and the
  element type follows from the role (below).
- `nodes[i]`: one of three kinds, told apart by the key present:
  - `item`: index into `items`, a part (solid, sheet or curve);
  - `group`: index into `groups`; `groups[g].children` lists node indices;
  - `empty`: index into `empties`; `{type: "Instance", node: n}` repeats node
    `n` (a part or a whole group) with this node's `transform`.

  Optional keys: `name`, `id`, `material` (index into `materials`),
  `transform` (seen only on instance nodes), `hidden`, `invisible`.
- The scene root is the group node that is no group's child (one per file).
- `transform`: 16 numbers, column-major, translation in elements 12–14, as in
  glTF.
- `items[i]`: `{bufferView, lods, stableId}`. `bufferView` is the Parasolid
  transmit data of the body (starts with `PS…TRANSMIT FILE`); a viewer skips it.
  `lods[0].mesh` is the display mesh. Curves and sketches have no `lods`.
- `meshes[i].primitives`: two per mesh.
  - `mode: 4`, triangles: `indices`, `attributes.POSITION`,
    `attributes.NORMAL`, plus `groups`, `faces`, `faceOrder`, `bboxes`
    (per-face data, not needed to draw), `min`, `max`.
  - `mode: 1`, edge lines: `attributes.POSITION`, plus `groups`, `edges`,
    `bboxes`, `min`, `max`.
- `materials[i]`: `{type: "physical", name, pbrMetallicRoughness:
  {baseColorFactor: [r,g,b,a], metallicFactor, roughnessFactor}, …}` with the
  usual glTF extension factors (clearcoat, sheen, transmission, …).
- `viewports[0]`: `camera {type: "perspective" | "orthographic", fov,
  translation, rotation (quaternion), zoom}`, `target`, shading settings.

## Mesh data

- `POSITION`, `NORMAL`: `float32 × 3` per vertex, same vertex count.
- `indices`: `uint16`, three per triangle. Every primitive seen (565) has fewer
  than 65 536 vertices; the highest index always equals vertex count − 1.
- Coordinates are in **metres**, Z up, whatever `units.length` says (that is the
  display unit). Multiply by 1000 for millimetres.

## Not verified

- Index width for a primitive with 65 536 or more vertices (the reader assumes
  `uint32`).
- `.plasticitypack`: same magic expected, no sample checked.
- Files from releases before 26.1.
- Whether `hidden` / `invisible` on a source object also hide its instances.
  The reader hides the object where it is defined and still draws instances of
  it; with that rule the render matches the saved thumbnail on the samples.
- Material of an instance: the reader uses the source part's own material and
  falls back to the instance node's.
- Layout of `groups`, `faces`, `faceOrder`, `edges`, `bboxes`, and of the edge
  line vertices (plain segments or strips).
- `baseColorFactor` looks linear rather than sRGB.
