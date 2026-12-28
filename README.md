# PlastiLook

Quick Look for Plasticity documents (`.plasticity`), STEP files (`.step`, `.stp`), 3MF files (`.3mf`), and DXF and DWG
drawings (`.dxf`, `.dwg`) on macOS. Select a file in Finder and press Space to see the 3D model and rotate it, or to
see the drawing and move around it. Finder icons of STEP, 3MF, DXF and DWG files show a thumbnail.

PlastiLook is an unofficial tool. It is not affiliated with or endorsed by the makers of Plasticity.

PlastiLook is a small app with two extensions inside: a preview and a thumbnail provider. The app itself
shows how to turn them on and has the settings: which formats to handle, the language and the Dock icon. It uses no
network, leaves nothing running in the background and only ever reads your files.

## Formats

| Format | Preview | Finder thumbnails |
|---|---|---|
| Plasticity: `.plasticity` | yes | no, they come from the Plasticity app |
| STEP: `.step`, `.stp` | yes | yes |
| 3MF: `.3mf` | yes | yes |
| DXF: `.dxf` | yes | yes |
| DWG: `.dwg` | yes | yes |

Every format has a switch in the PlastiLook window; all are on at first, see [Turn a format off](#turn-a-format-off).
STL and OBJ are not handled: macOS previews them itself, and it does not hand STL to another app's extension even
if there is one.

In the preview, drag to turn the model. Scrolling moves it, scrolling with Option held zooms. A flat drawing is seen
from above and does not turn: dragging moves it.

## Requirements

- An Apple Silicon Mac. Tested on macOS 27; the deployment target is macOS 15
- Xcode (the Command Line Tools alone are not enough)
- An "Apple Development" signing identity in your keychain. Xcode creates one when you add your Apple account
  in its settings. No provisioning profile is needed.
- XcodeGen and Rust, installed with [mise](https://mise.jdx.dev/) or by hand as described below

```sh
git clone https://github.com/kad-xyz/plastilook.git
cd plastilook
```

## Install

```sh
cp Local.xcconfig.example Local.xcconfig   # then put your team ID in it
```

If you use mise, review `mise.toml`, then run:

```sh
mise trust
mise install       # install XcodeGen and Rust
mise run install   # build and install PlastiLook
```

Without mise, install XcodeGen (`brew install xcodegen`) and Rust with [rustup](https://rustup.rs), then run:

```sh
make install
```

The DWG reader needs Rust 1.101.0, as specified in `Bridge/dwgbridge/rust-toolchain.toml`. rustup fetches it
automatically. If you use a separate installation of Cargo, it must match that version.

`Local.xcconfig` is ignored by git. The first build downloads the OpenCascade package and
the Rust libraries and takes a few minutes.

Both methods run `make install`, which builds a Release version, replaces `/Applications/PlastiLook.app`
and registers the extensions.
The app is not opened: the extensions work without it. The last lines it prints should name both extensions:

- `local.plastilook.app.preview`
- `local.plastilook.app.thumbnail`

## Turn the extensions on

Open **System Settings → General → Login Items & Extensions → Quick Look** and enable both PlastiLook
extensions. The button in the PlastiLook window opens these settings.

macOS picks the extension by the type of the file, and on another Mac a third-party app may give `.step` a type of
its own. If PlastiLook is not used there, run `mdls -name kMDItemContentType <file>` and add the type it prints to
`QLSupportedContentTypes` in `Preview/Info.plist` and `Thumbnail/Info.plist`, then install again.

The type of `.plasticity` files, `com.plasticity.document`, is defined by the Plasticity app. PlastiLook declares it
as an imported type, so that the preview should also work on a Mac without Plasticity; this was not tested. Finder
then shows the ordinary icon, as PlastiLook makes no thumbnails for this format.

## The app window

Open PlastiLook from the Applications folder to see its window. The extensions do not need it: macOS starts them by
itself. By default the app appears neither in the Dock nor in the menu bar; turn on **Show in Dock and menu bar**
in the window to change that. Closing the window quits the app.

After the switch is turned off, the Dock may keep the icon among recent apps for a while, without the dot that
marks a running app.

## Language

PlastiLook speaks English and Russian. It starts in English whatever the system language is; the
**English / Русский** switch in the app window changes the window at once and the preview from the next file on.

The language and the format switches are stored in an app group shared by the app and both extensions. The group is
named after your team ID, which the build takes from `Local.xcconfig`.

## Check that it works

Preview:

```sh
qlmanage -p file.step
```

Thumbnail (writes the picture to a PNG and exits with 0 if one was produced):

```sh
swift scripts/thumb-check.swift file.step thumbnail.png
```

Finder keeps an icon it has already drawn until the file changes, so check with a new file or a fresh copy.

### Known quirks of macOS 27.2

- `pluginkit -m -p com.apple.quicklook.thumbnail` prints nothing, for any app. Ask by identifier instead:
  `pluginkit -m -i local.plastilook.app.thumbnail`.
- `qlmanage -t` hangs on `.step` files, and on `.stl` too. Use `scripts/thumb-check.swift`.
- After the app is replaced, a plain `lsregister -f` can lose the extensions. `make install` runs it with
  `-R -trusted`, which brings them back.

## Plasticity files

The preview draws the meshes saved in the file, in the colors of the materials, and starts from the direction of
the saved camera. The badge also names the version of Plasticity that wrote the file, and the dimensions are in the
units of the document if those are mm, cm, m or inches, otherwise in mm.

- If some parts cannot be read, the rest is shown and the badge says how many were not read.
- If nothing can be drawn, the preview shows the picture saved in the file and says why: the geometry cannot be read,
  there is none, or there is too much of it. Without a picture there is only a message; a file that was not
  downloaded to the end usually has none, because the picture comes last. The limits are listed under
  [Limits](#limits).
- Only the base color of a material is used: no transparency, no textures.
- The saved meshes can be coarser than what Plasticity draws, so round parts may look faceted.

## 3MF files

The preview draws all objects of the build in their places, with the components they are made of, in the colors that
the model gives to objects and triangles. Dimensions are in mm whatever the unit of the file is. The badge also names
the program that wrote the file, if the file does.

A project of Bambu Studio, or of a slicer that writes the same kind of file, is shown as one scene with the objects of
all plates in it. The colors of filaments are in the settings of the project, not in the model, and are not read, so
such a model is usually gray.

Not shown: plates, supports, print settings and G-code, textures and mixed colors, slices, beam lattices. Encrypted
parts cannot be read. Files in the ZIP64 format, which lib3mf always writes, are read like the others.

- 3MF has neither normals nor edge lines, so they are worked out: faces that meet at less than about 30° look like one
  smooth surface, sharper edges get a line. This needs triangles that share their vertices, as in all real files tried.
  If every triangle has vertices of its own, the model looks faceted, with a line around each triangle.
- If the model is damaged, empty or too heavy, the picture saved in the file is shown, if there is one, in the preview
  and in the thumbnail. The preview also says why. The limits are listed under [Limits](#limits).
- If only some objects cannot be read, the rest is shown and the badge says how many were not read.

macOS has no type of its own for `.3mf`, so PlastiLook declares one and also accepts those of Bambu Studio and Shapr3D.
This was tested on a Mac with Bambu Studio installed; without it the preview should work too, but that was not tried.

## DXF drawings

The preview draws the model space of the file, text and binary DXF alike: lines, arcs, circles, ellipses, splines and
polylines with their width, hatches, texts, dimensions, leaders, tables, blocks with their attributes, and the 3D
entities `3DFACE`, `MESH`, polyface meshes and thickness. Hidden and frozen layers are left out. A file with 3D
entities opens like a STEP model, any other from above.

The badge gives the size, the number of objects and layers, and the version of AutoCAD that the format belongs to. If
something visible could not be drawn, the badge says how many objects were not read.

Not drawn:

- Sheets, that is layouts with their frames and viewports. A file with nothing but sheets counts as empty.
- ACIS bodies (`3DSOLID`, `REGION`, `BODY`, surfaces) and proxy objects of other programs. They count as not read, and
  so do dimensions without a ready picture in the file and external references.
- Line width: every line is one pixel wide. The width of a polyline is drawn.
- Pictures, only their frame is; `WIPEOUT` masks and the background of texts, so what they would cover is seen; the
  drawing order of the file. Hatches are at the bottom, then other fills, lines, and texts on top.
- Points on the layer `Defpoints`, which dimensions leave behind. They are not counted either.

What may look different from the program that made the drawing:

- Fonts. A TrueType font is used if it is installed. Arial stands in for all others and for `.shx` fonts, and Arial
  Narrow for the narrow drafting fonts, ISOCPEUR, ISOCTEUR and GOST, whose labels would run into each other in Arial.
- Colors. The background follows the system theme. Black and white swap with it, and colors that would be lost
  against it get darker or lighter. Gradients are filled with one color.
- Dashes. If they would be smaller than a pixel with the whole drawing in view, the line is solid, and it stays so when
  you zoom in. This is usual for dashes of a few millimeters in a drawing many meters wide.
- Very small texts become lines if the drawing has too many letters. Thumbnails leave out what is smaller than a pixel.
- Attributes of several lines show only the first one. Of a multileader with a block only the lines are drawn.
- Meshes of more than 100,000 faces have no lines along their edges.

If the drawing is damaged, empty or too heavy, the picture saved in the file is shown, if there is one.

macOS has no type of its own for `.dxf`, so PlastiLook declares one, `local.plastilook.dxf`, and also accepts those of
LibreOffice (`org.libreoffice.dxf-document`) and Shapr3D (`com.shapr3d.dxf`). For any other see
[Turn the extensions on](#turn-the-extensions-on).

## DWG drawings

A DWG file is turned into the text of a DXF file in memory and then drawn like one, so all of
[DXF drawings](#dxf-drawings) is true for it too. The reading is done by the library
[acadrust](https://github.com/hakanaktt/acadrust). The three real drawings tried give the same thumbnails as DXF copies
made of them by another program, to the pixel, and nothing in them is left unread.

| Version of the format | Tried on |
|---|---|
| AutoCAD 2013 (AC1027) | three real drawings, generated files |
| R12 (AC1009) | one generated file, with a mesh only |
| R13, R14, 2000, 2004, 2007, 2010, 2018 (AC1012, 1014, 1015, 1018, 1021, 1024, 1032) | generated files; of 2010 also one written by LibreDWG |
| R11 | nothing, but the library says that it reads it: it has the same code as R12 |

The generated files are small and mostly written by the same library that reads them, so real files of these versions
may still have surprises. A real file protected with a password and one of a format newer than 2018 were never tried.

If the drawing is damaged, what can be read is drawn, and the badge says how much was not read. If nothing can be read,
or the drawing is too heavy, the picture saved in the file is shown, if there is one, in the preview and in the
thumbnail. The limits are listed under [Limits](#limits).

What is different from DXF:

- A file protected with a password, or of a version that is not supported, is called damaged.
- The number of objects not read includes lost records of the file that are not objects, layers for example. It also
  includes parametric constraints, which cannot be passed on to the DXF reader: an intact drawing that has them shows
  that number, though nothing that is visible is missing.
- A mesh above the limit makes the whole drawing too large. In a DXF file only the mesh is left out.
- A drawing that does not say its units is taken for a metric one. A damaged file of version 2007 that has lost its
  units may be taken for one in inches.
- Reading cannot be interrupted. If you go on to another file, the reading of the last one still runs to its end, or to
  its time limit of 10 s, and the next DWG file waits for it. Other formats do not wait.
- **After a badly damaged file, or one made to do harm, other DWG files may be refused until the extension's process
  ends.** Reading that breaks the memory or the time limit may have to be stopped where it is, and its memory stays
  taken as long as the process runs. The DWG files that follow have that much less, so ordinary drawings may show only
  their saved picture, or a message that they are too large. Other formats work on.

  The extension therefore ends its process 0.05 s after nothing needs it any more, and macOS starts a new one for the
  next file, which takes about 0.2 s. If the system pauses the process before that, the end waits until after the next
  request. The process of the thumbnails ends when all files asked for are done; those asked for
  together with the bad one may still suffer. The one of the preview ends when no preview is open in the program that
  shows it: while you go from file to file in one Quick Look window, it stays. Close the window and open it again. This
  was tried with a small program that shows Quick Look, not in Finder, which may keep previews that are closed. If DWG
  files are still refused, end the process yourself:

  ```sh
  pkill -f PlastiLookPreview
  ```

  A thumbnail that is asked for in the very moment the process ends, within about 0.02 s, may be lost, whatever the
  format, and the program that asked waits a minute for it. This was measured with a test program; what Finder does then
  was not checked. If a file has kept a wrong icon, a copy of it gets a new one. A preview opened in that moment shows
  the ordinary panel with the icon; open it again.

  How often: with `dwgprobe`, the command-line program of the bridge, 40 copies of the largest real drawing with 100
  bytes changed at random were read. 2 of them (5 %) had to be stopped with the limits of the preview and 6 (15 %)
  with those of thumbnails. None of 329 other damaged copies had to: of the two smaller drawings, cut off, with a part
  zeroed, or with 5 bytes changed. No undamaged drawing with ordinary contents has caused it here, but one that is not
  read within the time limit, on a slow Mac for example, has the same effect.

macOS has no type of its own for `.dwg`, so PlastiLook declares one, `local.plastilook.dwg`, and also accepts those of
AutoCAD (`com.autodesk.autocad.dwg`), Open CAD Studio (`com.autodesk.dwg`) and CADCraft (`ai.storyteller.cadcraft.dwg`).
They are taken from what other projects say about these programs; none was installed here. If a `.dwg` file gets no
preview, `mdls -name kMDItemContentType file.dwg` prints its type; for any other type see
[Turn the extensions on](#turn-the-extensions-on).

## Turn a format off

The PlastiLook window has a switch for every format. PlastiLook declines the files of a format that is
off: it makes neither previews nor thumbnails of them, and Quick Look shows its ordinary panel with the icon, name,
size and date. The thumbnails of `.plasticity` files are not affected, they come from Plasticity, and the panel shows
them as the icon. A switch works from the next request on, nothing has to be reinstalled. A preview that is already
open or loading in Quick Look is not affected.

- Finder keeps the icons it has already drawn, in both directions, until the file changes. Neither `qlmanage -r cache`
  nor restarting Finder helps; new files get the right icon at once.
- If another app also previews the type, Quick Look does not pass the file on to it when PlastiLook declines. Turn the
  PlastiLook preview off in System Settings for that.

## Uninstall

```sh
make uninstall
```

The saved language and format choices stay behind, in the app group container in `~/Library/Group Containers`.

## Development

The Swift package in `Core/` has eleven modules. `ModelCore` holds everything that does not depend on a file
format: the model, the scene, the thumbnail renderer, the interface strings and the format registry. `StepFormat`
reads STEP files and is the only module that uses OpenCascade. `PlasticityFormat` reads `.plasticity`
files and depends on nothing else here, so it can be copied into another project as it is; the format is described in
[docs/plasticity-format](docs/plasticity-format/README.md). `PlasticityAdapter` turns what it reads into the common
model. `ThreeMFFormat` reads 3MF files and has no dependencies outside the
system. Drawings take four modules: `DrawingModel` is a drawing in memory, without traces of a file format; `DxfFormat`
reads DXF into it; `DrawingRender` turns it into the common model; `DxfAdapter` joins them. The first two depend on
nothing else here. DWG adds two: `DwgFormat` calls the bridge to Rust, and `DwgAdapter` hands the text it gets to
`DxfAdapter`. The formats the app and both extensions know are listed in `Shared/AppFormats.swift`; each one is a
`ModelFormat` with its file types and a reader.

The bridge is a small Rust library in `Bridge/dwgbridge`. `make bridge` builds it into
`Core/Vendor/DwgBridge.xcframework`, which is not in git. **Run it first in a fresh clone:** without the framework
neither `swift test --package-path Core` nor the project in Xcode works, for any format. `make build`, `make test` and
`make install` run it by themselves, and it does nothing if the sources have not changed. Set `CARGO_TARGET_DIR` to keep
the build of the Rust libraries in another folder.

The mise tasks `mise run build`, `mise run test` and `mise run install` call the corresponding `make` targets.
You can also run any target with `mise exec`, for example `mise exec -- make bridge`.

| Command | What it does |
|---|---|
| `make bridge` | builds the DWG reader in Rust |
| `make bridge-test` | runs the tests of the bridge |
| `make project` | generates `PlastiLook.xcodeproj` from `project.yml` |
| `make build` | builds the Release version |
| `make test` | runs the tests of the bridge, of the package in `Core/`, then the Xcode tests |
| `make fixtures` | regenerates the sample STEP files used by the tests |
| `make clean` | removes `build/` and the generated project |

`make fixtures` needs [uv](https://docs.astral.sh/uv/) and a uv project with CadQuery installed. Pass its folder:

```sh
make fixtures FIXTURES_ENV=/path/to/cadquery-project
```

The app icon is drawn by a script:

```sh
swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset
```

## Limits

Opening a large file takes time, and nearly all of it goes into reading the STEP data; a coarser mesh would
barely help. Files are read one at a time. If a much smaller file is asked for while a large one is being read,
the large one gives way and is read again from the start, at most twice.

The limits differ between the formats. `maxTriangles` is 1,500,000 in the preview and 200,000 in a thumbnail:

| | STEP | Plasticity | 3MF | DXF | DWG |
|---|---|---|---|---|---|
| File size, preview | 200 MB | 200 MB | 200 MB | 200 MB | 12 MB |
| File size, thumbnail | 6 MB | no thumbnails | 20 MB | 40 MB | 4 MB |
| Triangles | 3 × `maxTriangles` | 3 × `maxTriangles` | 2 × `maxTriangles` | 1,000,000, in a thumbnail 600,000 | as DXF |
| Time for a thumbnail | 30 s | no thumbnails | 5 s | 5 s | 5 s |

Above a limit the preview shows a message and Finder keeps the ordinary icon; a preview still works for a file that is
only too large for a thumbnail. Of a 3MF, DXF or DWG file above a limit the saved picture is shown, if there is one.

Dense STEP models are drawn with a coarser mesh. That does not always help, flat faces cannot get coarser: a model that
still has more triangles than the limit is refused like a file that is too large. The common limits are set in
`MeshOptions` in `Core/Sources/ModelCore/Model.swift`, those of 3MF thumbnails in `ThreeMFReader.swift`, those of DXF
thumbnails in `DxfReader.swift`, those of DWG in `DwgReader.swift`.

The meshes of `.plasticity` files are ready-made and are never made coarser. A model may
have at most three times `maxTriangles` triangles, as many vertices, and 10,000 parts, every copy of a part counted;
above that the picture saved in the file is shown, if there is one. If all edge lines together have more than
`maxTriangles` vertices, the model is drawn without them.

The reader of `.plasticity` files has limits of its own: 20 million triangles in the meshes, a million nodes or parts,
16 MB of JSON. A file above those, or above 200 MB, gets a message without the saved picture.

A `.3mf` model may have at most twice `maxTriangles` triangles, 3 million in the preview and 400,000 in a thumbnail, as
many vertices, and 10,000 parts. The meshes are not made coarser; above that the saved picture is shown, if there is
one. If all edge lines together have more than `maxTriangles` points, the model is drawn without them. Files made to
be slow are stopped too: a tag may have 1,000 attributes, a model part 1,000 declarations of namespaces, and a file ten
elements, comments or pieces of text for every triangle of the limit, at most 20 million. Only XML in UTF-8 and
UTF-16 is read, the encodings 3MF allows.

Of a `.dxf` file at most 750,000 entities and 100,000 blocks are kept. An entity may have 500,000 vertices, 7.5 million
values and 4 MB of text, a mesh a million triangles. All entities together, those of unused blocks too, may take about
200 MB of memory, in a thumbnail 100 MB: that is 4 million vertices of polylines, or 2 million triangles of meshes. With
its blocks expanded a drawing may have 3 million entities. What is above these limits is counted as not read, and the
rest is shown; only layers, line types and text styles above them are left out without being counted.

A name in the header or of a kind of entity may have 256 bytes, the saved picture 16 MB; longer ones are ignored.
In a file above 16 MB the picture is looked for in its last 16 MB only.

Lines may have 4 million vertices in the preview and 2 million in a thumbnail; if there are more, the preview tries
coarser curves, solid lines and hatches without their pattern, and then the drawing is too large. Letters may have
20,000 different shapes, and as many characters are looked for in other fonts than that of the text; a text with more
becomes a line or shows boxes. Lines and triangles also have a limit together: a drawing with all of
one kind may have only 40 % of the other. Text gives way first and becomes lines. Filling the hatches may take 3 s, the
rest get only their outline. These limits are in `DxfLimits` in `Core/Sources/DxfFormat/DxfParser.swift` and
`DrawingRenderLimits` in `Core/Sources/DrawingRender/DrawingRenderer.swift`.

A `.dwg` file is compressed and takes far more memory than its size: of the real drawings tried, a megabyte becomes 2.8
to 4.7 MB of data, 8 to 13 MB of DXF text and 28 to 41 MB in memory. Hence the lower file sizes, and limits of its own
for turning it into DXF:

| | Preview | Thumbnail |
|---|---|---|
| Memory of the reader | 500 MB | 215 MB |
| Data of the file, decompressed | 64 MB | 28 MB |
| DXF text | 200 MB | 56 MB |
| Time | 10 s | 5 s |
| Faces of one mesh | 1,000,000 | 1,000,000 |
| Corners of all faces of one mesh | 4,000,000 | 4,000,000 |

An ordinary drawing is refused at four fifths of the memory. By that a drawing as dense as the heaviest real one would
be refused from about 10 MB on in the preview and would just fit at 4 MB in a thumbnail. This is a calculation from its
2.6 MB; larger real drawings were not available. The limits of DXF apply after that, those on the size of the file
excepted. A damaged drawing is read twice, and both times share the 10 or 5 s. These limits are in `DwgLimits` in
`Core/Sources/DwgFormat/DwgLimits.swift`.

Of STEP files only the colors of parts and bodies are read, not those of single faces.

### Tuned values

| | Preview | Thumbnail |
|---|---|---|
| `relativeDeflection` | 0.001, for DXF and DWG 0.0001 | 0.005, for DXF and DWG 0.0005 |
| `maxTriangles` | 1,500,000 | 200,000 |
| `maxFileBytes` | 200 MB, for DWG 12 MB | 6 MB, for 3MF 20 MB, for DXF 40 MB, for DWG 4 MB |
| `thumbnailTimeLimit` | | none, for 3MF, DXF and DWG 5 s |

Measured on real files with the installed extensions, on a laptop running on battery. Preview time is from the
start of `qlmanage -p` to the model on screen, about 0.45 s of which is the window opening. Thumbnail times above
6 MB were taken before the limit was lowered from 50 MB. Memory is the peak of the preview process.

| File | Preview | Memory | Thumbnail |
|---|---|---|---|
| 0.2 MB | 0.5 s | 107 MB | 0.3 s |
| 2.0 MB | | | 0.4 s |
| 3.9 MB | | | 0.7 s |
| 4.7 MB | 0.8 s | 111 MB | 0.8 s |
| 16.0 MB | 2.9 s | 120 MB | 5.1 s |
| 17.5 MB | | | 2.2 s |
| 27.7 MB | 2.7 s | 186 MB | 4.6 s |
| 46.8 MB | 8.4 s | 318 MB | 16 s |

`.plasticity` files, on battery, three runs each; the model was there in the first picture taken of the window:

| File | Parts | Triangles | Preview | Memory |
|---|---|---|---|---|
| 0.2 MB | 1 | 318 | 0.5 s | 107 MB |
| 1.3 MB | 3 | 14,064 | 0.5 s | 108 MB |
| 6.1 MB | 35 | 50,948 | 0.5 s | 118 MB |
| 11.5 MB | 61 | 38,289 | 0.5 s | 115 MB |
| 18.5 MB | 123 | 148,598 | 0.5 s | 142 MB |

The limits of `.plasticity` models were measured on generated files, one run each. 10,000 parts with 4.5 million
triangles, 4.5 million vertices and 1.5 million edge vertices, the most that is drawn, take 2.6 s and 1.3 GB. With
three vertices for every triangle the same model used up to 1.7 GB, so vertices are limited too; it is now refused
within a second and a half, at less than 20 MB.

`.3mf` files. The first four are real, on mains power, three runs each for the preview; the time is that of the first
picture of the window with the model in it. The others were generated:

| File | Triangles | Preview | Memory | Thumbnail |
|---|---|---|---|---|
| 0.05 MB | 4,868 | 0.5 s | 107 MB | 0.1 s |
| 0.2 MB | 27,676 | 0.5 s | 109 MB | 0.1 s |
| 0.4 MB | 20,840 | 0.5 s | 107 MB | 0.2 s |
| 1.5 MB | 120,284 | 0.7 s | 107 MB | 0.9 s |
| 2.0 MB | 175,000 | | | 0.9 s |
| 4.7 MB | 398,000 | | | 2.0 s |
| 36 MB | 3,000,000 | 7.8 s | 462 MB | none, the file is too large |

The time of a 3MF thumbnail depends on the number of triangles, not on the size of the file: for ordinary files reading
stops at the limit after about two seconds. Whatever else is in a file, the time limit ends it.

`.dxf` files, on battery. The first three are real drawings, samples A, B and C: 25 runs each for the preview,
ten of them with a fresh copy of the file after `qlmanage -r`, which made no difference. Nothing in them was left
unread, and all their texts are drawn with letters. The time is that of the first picture of the window with the drawing
in it, the memory is the highest of all runs.

| File | Objects | Preview | Memory | Thumbnail |
|---|---|---|---|---|
| A, 8 MB | 16,132 | 0.4–1.1 s | 127 MB | 0.2 s |
| B, 9 MB | 16,238 | 0.5–1.0 s | 128 MB | 0.3 s |
| C, 34 MB | 69,925 | 0.5–1.2 s | 128 MB | 0.6 s |

The slower runs are those where the window opened late; the first one after an installation took 1.4 s. Pictures that
seemed to come only after 1 to 5 s were a mistake of the measurement: the window changed its size later, with the
drawing in it all the time.

The others were generated to come close to the limits or to go beyond them, one to eight runs each. The aim for the
memory is the 318 MB of the largest STEP file above; a small file takes about 107 MB.

| Generated file | Preview | Memory | Result |
|---|---|---|---|
| 1,978,000 lines, copies of a block | 0.8–1.2 s | 306 MB | drawn |
| 120,000 circles, copies of a block | 0.6 s | 314 MB, once 363 MB | drawn |
| 180,000 and 230,000 circles | 0.6 s | 299 and 305 MB | drawn with coarser curves |
| 495,000 filled squares, copies of a block | 0.8 s | 279 MB | drawn |
| 99,000 texts, copies of a block | 0.6 s | 198 MB | drawn |
| 1,400,000 texts, copies of a block | 0.9 s | 295 MB | drawn, most as lines |
| 3,900 texts, 3.9 MB in all | 3.3–4.4 s | 184 MB | drawn |
| 499,000 endless lines | 1.2–2.3 s | 376–389 MB, once 216 MB and once 598 MB | drawn |
| 99,000 blocks | 1.5 s | 166 MB | drawn |
| a polyline of 499,900 vertices, 57 MB | 0.9 s | 307 MB | drawn |
| 1.9 million lines, 76 MB | 1.6–2.4 s | 227 MB | 750,000 drawn, the rest not read |
| a mesh of 895,000 triangles, 39 MB | 1.0 s | 373 MB | drawn |
| a mesh of 994,000 triangles, 67 MB | 1.3 s | 402 MB | drawn |
| 1,978,000 lines and 495,000 squares | 0.7 s | 186 MB | refused, too much of both |
| 120,000 circles and 495,000 squares | 0.7 s | 127 MB | refused, too much of both |
| 1,978,000 lines and 200,000 squares | 0.9–2.1 s | 334 MB | drawn |
| 800,000 lines and 495,000 squares | 0.8–1.2 s | 334 MB | drawn |
| 80 polylines of 499,900 vertices with only X, 200 MB | 2.5–4.8 s | 377–499 MB | 8 drawn, 72 not read |
| 40 polylines of 499,900 vertices, 200 MB | 2.8–3.7 s | 276–530 MB | 8 drawn, 32 not read |
| the 80 polylines in a block that is not used, and a line | 2.7 s | 226 MB | the line drawn |
| 10 meshes of 990,000 triangles, 198 MB | 0.7–1.2 s | 305 MB | refused, 2 meshes are read and are too much |
| the 10 meshes in a block that is not used, and a line | 2.6 s | 304 MB | the line drawn |
| 750,000 polylines of 2 vertices, 33 MB | 1.3 s | 246 MB | 595,000 drawn, the rest not read |
| an old-style polyline of 499,900 vertices with 15 values each, 39 MB | 0.9 s | 303 MB | drawn |
| the same after 7 polylines of 499,900 vertices, 57 MB | 1.4–2.5 s | 464 MB | drawn |
| sample C ten times side by side, 162 MB | 2.7–4.3 s | 311 MB | drawn, nothing left unread |
| a mesh of 2 million triangles, 88 MB | 0.6 s | 11 MB | refused, the mesh is not read |
| a polyline of 3 million vertices and a line, 71 MB | 1.0 s | 106 MB | the line drawn, the polyline not read |
| a line with 7.4 million values, 37 MB | 0.7 s | 179 MB | drawn |
| a line with 39 million values, 195 MB | 0.6 s | 10 MB | refused, the line is not read |
| a line with 5 million pieces of binary data, 185 MB | 1.8 s | 99 MB | drawn |
| a line and a text of 185 MB | 0.6 s | 107 MB | the line drawn, the text not read |
| a line, and a version of 200 MB in the header | 0.5–1.3 s | 99–107 MB | the line drawn |
| a line, and an entity whose kind has a name of 200 MB | 0.9–1.5 s | 105–113 MB | the line drawn, the other not read |
| a picture of 2.5 MB in front of 2.5 million lines, 83 MB | 1.7–2.6 s | 228 MB | 750,000 drawn, the rest not read |
| a line, and a saved picture of 97 MB | 1.8–2.7 s | 100–113 MB | the line drawn |
| texts with 99,000 different Chinese and Korean characters | 2.4–7.4 s | 191–201 MB | drawn, part as lines or boxes |
| the same characters in 5 long texts | 2.1–3.4 s | 188 MB | drawn as lines |

These are above the aim:

- the large meshes, by 55 and 84 MB;
- lines and squares together, as many as may be drawn, by 16 MB;
- polylines with 4 million vertices, by up to 181 and 212 MB: the entities and the scene made of them are there at once;
- 7 polylines and an old-style one, by 146 MB: while an entity is read, its values take memory besides what is kept.
  A single one at its limit takes about 300 MB at the peak, though only 24 MB of it are kept;
- endless lines, by up to 71 MB, once by 280 MB. It is not in the memory of the program's own data, so probably
  the graphics system takes it; it differs from run to run with the same drawing;
- one run with circles, by 45 MB.

That is accepted: with lower limits a drawing ten times as heavy as the heaviest of the real ones, which has 384,000
line vertices or 104,000 triangles, would no longer fit. Its entities count as 177 of the 200 MB. The count is an
estimate: after reading a file of polylines or meshes that fills it, a test program used 235 to 272 MB.

In a thumbnail 16 of the polylines, 40 MB, take 1.0 s and 202 MB, with 4 of them drawn. Two of the meshes have too many
triangles, so there is no thumbnail. In a block that is not used both cost 0.9 s, and the thumbnail shows the rest. The
old-style polyline takes 1.0 s; the thumbnail process, which had made the others before it, reached 358 MB.

For DWG, on the three real drawings and DXF copies of them. Times are from opening the preview to the first picture, 10
runs for DWG, memory is the highest peak:

| Drawing | Format | First picture | Memory | Thumbnail |
|---|---|---|---|---|
| 1, 0.9 MB | DWG | 0.6–0.8 s | 122 MB | 0.6 s |
| | DXF | 0.6–0.7 s | up to 123 MB | 0.5 s |
| 2, 0.9 MB | DWG | 0.6–0.7 s | 116 MB | 0.5 s |
| | DXF | 0.6–0.7 s | up to 123 MB | 0.4 s |
| 3, 2.6 MB | DWG | 1.0–1.1 s | 137 MB | 1.4 s |
| | DXF | 0.7–0.8 s | up to 123 MB | 0.8 s |

The goal was a picture within 1 s. The third drawing misses it by up to 0.1 s: all ten runs took 1.01 to 1.09 s.

Generated files at and above the limits. The goal was a preview process under 1 GB and a thumbnail process under 400 MB:

| Preview | Time | Memory | Result |
|---|---|---|---|
| ordinary entities, exactly 12 MiB | 1.7–1.9 s | 275 MB | drawn |
| ordinary entities, 12.4 MB | 2.4 s | 333 MB | drawn |
| 450,000 points, 4.6 MB | 1.7 s | 428 MB | drawn |
| 750,000 points, 7.7 MB | 0.7 s | 421 MB | refused, memory |
| 300,000 points in R12, 11.3 MB | 1.8 s | 382 MB | drawn |
| a mesh of 900,000 triangles | 2.2–3.4 s | 301–308 MB, once 619 MB | drawn |
| 33,000 polylines and 190,000 points that fill all limits at once, 11.8 MB | 2.3–2.4 s | 470 MB | drawn, part not read |
| a mesh of 1.5 million triangles | 0.7 s, once 0.9 s | 75 MB | refused, the mesh is too large |
| 230,000 blocks, 11.8 MB | 0.9 s | 362 MB | refused, memory |
| 35 KB that unpack to 4 million vertices | 1.1 s | 365 MB | refused, too much text |
| 47 KB that unpack to 7.5 million pattern segments | 1.3 s | 570 MB | refused as damaged |
| 26 KB that unpack to 200,000 table cells | 0.7 s | 546 MB, stays taken | refused, memory |
| 1 million records with a wrong number, 2.6 MB | 10 s | 193 MB | refused as damaged |
| one byte above 12 MiB | 0.6 s | 9 MB | refused, or the saved picture |

| Thumbnail | Time | Memory | Result |
|---|---|---|---|
| ordinary entities, exactly 4 MiB | 1.2 s | 126 MB | drawn |
| 100,000 points | 1.0 s | 114 MB | drawn |
| 300,000 points | 0.3 s | 180 MB | none |
| a mesh of 190,000 triangles | 0.6 s | 148 MB | drawn |
| meshes, polylines and 148,000 points that nearly fill all limits at once, 2.2 MB | 2.2 s | 324 MB | drawn |
| a mesh of 900,000 triangles | 1.0 s | 193 MB | none |
| the 7.5 million pattern segments | 0.2 s | 226 MB | none |
| the 200,000 table cells | 0.2 s | 234 MB, stays taken | none |
| one byte above 4 MiB | 0.1 s | 8 MB | none, or the saved picture |

"All limits at once" means the memory of the reader, the DXF text and the memory of the drawing read from it. The
memory of the reader counts up to four fifths of its limit, 400 and 172 MB, where the reading stops. Of that, of the
text and of the drawing the preview file takes 100, 96 and 100 %, the thumbnail file 96, 93 and 81 %. By calculation, if
no memory that is freed were used again, the processes could reach 1190 and 500 MB, above the goals of 1 GB and 400 MB.
The most ever seen was 619 MB in the preview, and 335 MB for thumbnails, after several files in one process. The 619 MB
were seen with the large mesh in one of about 12 runs and are not explained.

Of the real drawings 36 damaged copies were opened: cut off, with a part zeroed, or with single bytes changed. Nothing
crashed or hung; the slowest preview took 1.4 s, the highest peak was 244 MB.

STEP thumbnails are made at 3 to 8 MB per second, depending on the program that wrote the file. At the slowest rate
6 MB takes about 2 s, hence the limit.

The preview limits are not measured for STEP. No STEP file above 47 MB was available, so how long one between that
and 200 MB takes, and how much memory, is unknown. For STEP the cut-off at three times `maxTriangles` was only tested
with small models and lowered limits.

## OpenCascade

STEP files are read by [OpenCascade](https://dev.opencascade.org) 8.0.2 through the Swift package
[OCCTSwift](https://github.com/SecondMouseAU/OCCTSwift) 4.1.0. It is linked statically. Both are licensed under
LGPL 2.1, OpenCascade with an additional exception. If you distribute a built copy of PlastiLook, you must meet
the terms of that license.

## acadrust and other Rust libraries

DWG files are read by [acadrust](https://github.com/hakanaktt/acadrust) 0.6.9, at commit
[`d43ddeb272ca0288d3b9e12fae8da65a1c47722e`](https://github.com/hakanaktt/acadrust/tree/d43ddeb272ca0288d3b9e12fae8da65a1c47722e),
without changes. It is linked statically and licensed under the Mozilla Public License 2.0; its source is at that
address. Its DWG code comes from [ACadSharp](https://github.com/DomCR/ACadSharp), under the MIT license. The text of
that license, and the other Rust libraries in the app with their licenses, are in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

PlastiLook's own code is under the MIT license, see `LICENSE`. The libraries named above keep their own licenses.
