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
  element type follows from the role (below). Two roles also name it: `indices`
  views have `type: "uint16"`, triangle `NORMAL` views have `type: "float32"`
  and `normalized`.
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
    (per-face data, not needed to draw, see below), `min`, `max`.
  - `mode: 1`, edge lines: `attributes.POSITION`, plus `groups`, `edges`,
    `bboxes`, `min`, `max`.
- `materials[i]`: `{type: "physical", name, pbrMetallicRoughness:
  {baseColorFactor: [r,g,b,a], metallicFactor, roughnessFactor}, …}` with the
  usual glTF extension factors (clearcoat, sheen, transmission, …).
- `viewports[0]`: `camera {type: "perspective" | "orthographic", fov,
  translation, rotation (quaternion x, y, z, w), zoom}`, `target`,
  `focalOffset`, shading settings. The camera looks along its -Z axis, +Y is up.
  It does not look exactly at `target` when `focalOffset` is not zero.

## Mesh data

- `POSITION`, `NORMAL`: `float32 × 3` per vertex, same vertex count.
- `indices`: `uint16`, three per triangle. Every primitive seen (565) has fewer
  than 65 536 vertices; the highest index always equals vertex count − 1.
- Edge line `POSITION`: `float32 × 3`, separate segments, two vertices each.
- `groups`: `uint32` pairs (start, count), one pair per face or edge. For
  triangles they count indices, for edge lines they count floats (6 per segment).
- `faces`, `edges`: one `uint32` per group. `bboxes`: 6 floats per group.
- Coordinates are in **metres**, Z up, whatever `units.length` says (that is the
  display unit). Multiply by 1000 for millimetres.

## Verified on real files

Checked on the same 15 files (several are saves of one model), 565 triangle and
565 edge line primitives. "Render" means: the reader's output drawn with the
camera from the file and compared with the `THMB` image.

- **Edge lines are segment pairs**, not strips. Every one of 111 979 groups has
  an even number of vertices, and the groups cover the vertices without gaps.
  Read as pairs, the segments of 99 % of the groups with several segments join
  into one open chain or closed loop. They are not always stored in order or in
  one direction. Drawn as pairs they lie on the lines of the thumbnail; drawn as a
  strip they add lines across faces that the thumbnail does not have.
- **`groups` of triangles** cover all indices in order. A few meshes have one
  empty (0, 0) group at the end.
- **Index width**: all 565 `indices` views have `type: "uint16"`, and no buffer
  looks like 32-bit data. The name is the reliable way to tell the width.
- **`baseColorFactor` is linear.** All 42 distinct channel values strictly
  between 0 and 1 of user-made materials become whole 8-bit numbers when encoded
  as sRGB (0.0497066 is 63, 0.3515326 is 160); none is a whole number as value
  × 255. The exception is a preset metal with round decimal values. The
  thumbnails do not confirm this independently: nearly all were saved with a
  shading that ignores materials, the others are lit and tone mapped.
- **Camera**: with the order x, y, z, w the silhouettes overlap the thumbnail by
  96 to 100 % (intersection over union) in every file, orthographic and
  perspective. The order w, x, y, z fits worse in every
  file and mostly does not overlap at all. The thumbnail is the square view
  around the camera axis: for an orthographic camera half its height
  is 3 / `zoom` metres, for a perspective one the vertical angle is `fov`
  (always 35) and `zoom` has no effect.
- **Mirrored instances** (negative determinant) exist: 34 of 123 and 12 of 35
  in two models. Without them the overlap falls from 97 to 81 % and from 98 to
  84 %.
- **Colors** cannot be compared with most thumbnails: they were saved with a shading
  that ignores materials. Drawn with the materials, the models look plausible, no more
  can be said.
- **Curves** without `lods` leave no visible gap: one file has such an item, and
  the parts drawn are those of the thumbnail.
- **Hidden parts** are absent from the thumbnail. Drawing them breaks the match.
- **Material of an instance**: whenever an instance node has a material, its
  source part has the same one. Groups and instances of groups never have one.
  So the files agree with the reader's rule but do not test its order. Parts
  without any material exist.
- The triangle winding is counter-clockwise seen from the side of the normals
  (99 % of triangles).
- Shared buffer views were not seen. Decoded as the reader stores them, the
  meshes take at most 0.51 times the size of the `BIN\0` chunk.
- The stored mesh can be much coarser than what the app draws: in one file the
  thumbnail shows round edges where the mesh has a ten-sided polygon.

`plasticity_reader.py` ignores `type` and picks the index width from the vertex
count. That gives the same result on all these files.

## Not verified

- `type: "uint32"` for indices, and what a primitive with 65 536 or more vertices
  looks like. No file has either. Without `type` the reader assumes `uint32`
  from 65 536 vertices on.
- `.plasticitypack`: same magic expected, no sample checked.
- Files from releases before 26.1.
- Whether `hidden` / `invisible` on a source object also hide its instances.
  The reader hides the object where it is defined and still draws instances of
  it. In the files, the instances of invisible parts are themselves invisible,
  so nothing tests this.
- Whether an invisible part inside an instanced group is drawn by the instance.
  The reader does not draw it. One model has this case, but its
  thumbnail is too small to tell.
- Material of an instance when it differs from the source's: the reader uses the
  source part's own material and falls back to the instance node's.
- `transform` or `material` on a group node, `transform` on a part node, and an
  instance of an instance node.
- The meaning of `faceOrder` and of the numbers in `faces` and `edges`.
