# PlasticityFormat

**Unofficial and reverse-engineered. Not affiliated with, or endorsed by, Plasticity.**

A small Swift package that reads `.plasticity` files, the save format of the
Plasticity CAD app, into triangle meshes and placed instances. It needs no CAD
kernel and has no dependencies beyond Foundation and simd. macOS 13 or later.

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

`read` throws `PlasticityError` when neither the scene nor the thumbnail can be
offered: wrong signature, unknown container version, truncated or unusable JSON,
no scene root, a limit exceeded, or cancellation. If the file cannot be opened it
throws the Foundation error. Everything else that is broken is listed in
`skipped`, and the rest of the file is still returned. `PlasticityLimits` bounds
the work and memory one file may cause; the memory for meshes is also bounded
relative to the size of the binary buffer in the file.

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

## Not verified

- Index width for a primitive with 65 536 or more vertices. `uint32` is assumed.
- `.plasticitypack`: the same signature is expected, no sample was checked.
- Files from releases before 26.1.
- Whether `hidden` / `invisible` on a source object also hide its instances. Here
  the object is hidden where it is defined and its instances are still drawn;
  with that rule the render matches the saved thumbnail on the samples.
- Material of an instance. The source part's own material is used first, then the
  instance node's, then that of the nearest enclosing group.
- Layout of `groups`, `faces`, `faceOrder`, `edges`, `bboxes`, and of the edge
  line vertices (plain segments or strips). `edgeVertices` keeps the stored order.
- `baseColorFactor` looks linear rather than sRGB. It is returned as stored.
- Component order of the camera rotation. x, y, z, w is assumed, as in glTF.

## Tests

```sh
swift test
```

The tests build their files in memory. To compare the package with the Python
reference on real files, point it to a folder of `.plasticity` files (needs
`python3`):

```sh
PLASTICITY_SAMPLES=/path/to/folder swift test --filter RealFilesTests
```

## License

MIT, see [LICENSE](LICENSE).
