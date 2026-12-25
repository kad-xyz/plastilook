# PlasticityFormat

**Unofficial and reverse-engineered. Not affiliated with, or endorsed by, Plasticity.**

A small Swift module that reads `.plasticity` files, the save format of the
Plasticity CAD app, into triangle meshes and placed instances. It needs no CAD
kernel and has no dependencies beyond Foundation and simd. Tested only on macOS 27 on Apple Silicon.

The code is in [`Core/Sources/PlasticityFormat`](../../Core/Sources/PlasticityFormat), a target of the PlastiLook
package in `Core/`. It uses nothing else from PlastiLook: to read `.plasticity` files in your own project, copy
that folder.

The layout is described in [FORMAT.md](FORMAT.md). `plasticity_reader.py` is a
reference reader in Python.

## Usage

```swift
import PlasticityFormat

let document = try PlasticityFile.read(url)
for instance in document.instances {
    let mesh = document.meshes[instance.meshIndex]
    print(instance.name, mesh.positions.count, "vertices,", mesh.indices.count / 3, "triangles")
    // Draw mesh.positions, mesh.normals and mesh.indices with instance.transform.
}
for problem in document.skipped {
    print("skipped", problem.name ?? "-", problem.reason)
}
```

Coordinates are in metres, Z up. `lengthUnit` is only the unit the app displays.

`read` throws when the scene cannot be used at all, even if the file holds an
intact thumbnail:

- wrong signature or unknown container version;
- the file ends inside the header or the JSON, or has no JSON;
- the file has more than 1024 chunks;
- the JSON cannot be parsed or is not an object;
- there is no scene root;
- a limit in `PlasticityLimits` is exceeded (except `maxDepth`, which only skips
  the deeper nodes); this is `limitExceeded`, the file itself may be fine;
- cancellation.

These are `PlasticityError` values. If the file cannot be opened, `read` throws
the Foundation error. Everything else that is broken is listed in `skipped`, and
the rest of the file is still returned. `missingParts` of an entry says how many
visible occurrences are not drawn because of it: 0 for an unreadable material,
camera or edge lines, 1 for a group or an instance dropped as a whole.
`PlasticityLimits` bounds the work and
memory one file may cause; the size of the JSON is bounded before it is parsed,
and the memory for meshes also relative to the size of the binary buffer.

Files are memory mapped when that is safe. Do not truncate a file while it is
being read.

## What is read

- display meshes: positions, normals, triangle indices, edge line vertices;
- the scene: groups, instances of parts and of groups, transforms, visibility;
- the base color of materials;
- the camera of the first viewport, the saved thumbnail, the app version.

Not read: the exact geometry (Parasolid data), curves and sketches, other
material properties, textures, measurements, construction planes. Writing is not
supported.

Good to know when drawing:

- `baseColor` is linear, not sRGB encoded. It is nil for parts without a material.
- `edgeVertices` holds separate segments, two vertices each.
- Mirrored instances have a transform with a negative determinant, which reverses
  the winding of the triangles.
- A normal that is not finite in the file is returned as zero.

## Verified

On 15 real files written by Plasticity 26.1.3, 26.2.4 and 26.2.10 (several are saves
of one model) the package and the Python reference give the same parts, triangles and
dimensions, and nothing is skipped. Six of them, 0.2 to 18.5 MB, were also drawn from
the output of the package in an interactive viewer and compared by eye with the picture
Plasticity saved: the same parts from the same direction, mirrored instances included.
Details are in [FORMAT.md](FORMAT.md).

## Not verified

Not checked or not conclusive:

- 32-bit indices, and primitives with 65 536 or more vertices. The declared type
  of the indices is used; without one, `uint32` is assumed from 65 536 vertices on.
- `.plasticitypack`: the same signature is expected.
- Files from releases before 26.1.
- Whether `hidden` / `invisible` on a source object also hide its instances. Here
  the object is hidden where it is defined and its instances are still drawn.
  What is hidden inside an instanced group stays hidden.
- Material of an instance when it differs from the source's. The source part's own
  material is used first, then that of the nearest instance node, then that of the
  nearest enclosing group.
- Transforms on group and part nodes, and instances of instances. Transforms are
  multiplied along the path from the root.

## Tests

```sh
swift test --package-path Core --filter PlasticityFormatTests
```

The tests build their files in memory. To compare the package with the Python
reference on real files, point it to a folder of `.plasticity` files (needs
`python3`):

```sh
PLASTICITY_SAMPLES=/path/to/folder swift test --package-path Core --filter RealFilesTests
```

## License

MIT, see [LICENSE](../../LICENSE).
