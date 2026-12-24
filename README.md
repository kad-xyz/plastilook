# PlastiLook

Quick Look for Plasticity documents (`.plasticity`), STEP files (`.step`, `.stp`) and 3MF files (`.3mf`) on macOS.
Select a file in Finder and press Space to see the 3D model and rotate it. Finder icons of STEP and 3MF files show a
thumbnail of the model.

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

Every format has a switch in the PlastiLook window; all are on at first, see [Turn a format off](#turn-a-format-off).
STL and OBJ are not handled: macOS previews them itself, and it does not hand STL to another app's extension even
if there is one.

In the preview, drag to turn the model. Scrolling moves it, scrolling with Option held zooms.

## Requirements

- An Apple Silicon Mac. Tested on macOS 27; the deployment target is macOS 15
- Xcode
- XcodeGen: `brew install xcodegen`
- An "Apple Development" signing identity in your keychain. Xcode creates one when you add your Apple account
  in its settings. No provisioning profile is needed.

The package that reads `.plasticity` files lives in a repository of its own, `plasticity-format`. PlastiLook does not
build without it. Put it next to this one:

```
tools/
  plasticity-format/
  plastilook/
```

```sh
git clone https://github.com/kad-xyz/plasticity-format.git
git clone https://github.com/kad-xyz/plastilook.git
cd plastilook
```

## Install

```sh
cp Local.xcconfig.example Local.xcconfig   # then put your team ID in it
make install
```

`Local.xcconfig` is ignored by git. The first build downloads the OpenCascade package and takes a few minutes.

`make install` builds a Release version, replaces `/Applications/PlastiLook.app` and registers the extensions.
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

The Swift package in `Core/` has four modules. `ModelCore` holds everything that does not depend on a file
format: the model, the scene, the thumbnail renderer, the interface strings and the format registry. `StepFormat`
reads STEP files and is the only module that uses OpenCascade. `PlasticityAdapter` turns what the package
`plasticity-format` reads into the common model. `ThreeMFFormat` reads 3MF files and has no dependencies outside the
system. The formats the app and both extensions know are listed in `Shared/AppFormats.swift`; each one is a
`ModelFormat` with its file types and a reader.

| Command | What it does |
|---|---|
| `make project` | generates `PlastiLook.xcodeproj` from `project.yml` |
| `make build` | builds the Release version |
| `make test` | runs the tests of the package in `Core/`, then the Xcode tests |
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

| | STEP | Plasticity | 3MF |
|---|---|---|---|
| File size, preview | 200 MB | 200 MB | 200 MB |
| File size, thumbnail | 6 MB | no thumbnails | 20 MB |
| Triangles | 3 × `maxTriangles` | 3 × `maxTriangles` | 2 × `maxTriangles` |
| Time for a thumbnail | 30 s | no thumbnails | 5 s |

Above a limit the preview shows a message and Finder keeps the ordinary icon; a preview still works for a file that is
only too large for a thumbnail. Of a 3MF file above a limit the saved picture is shown, if there is one.

Dense STEP models are drawn with a coarser mesh. That does not always help, flat faces cannot get coarser: a model that
still has more triangles than the limit is refused like a file that is too large. The common limits are set in
`MeshOptions` in `Core/Sources/ModelCore/Model.swift`, those of 3MF thumbnails in `ThreeMFReader.swift`.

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
elements, comments or pieces of text for every triangle of the limit, at most 20 million. Only XML in UTF-8 and UTF-16 is read, the encodings 3MF allows.

Of STEP files only the colors of parts and bodies are read, not those of single faces.

### Tuned values

| | Preview | Thumbnail |
|---|---|---|
| `relativeDeflection` | 0.001 | 0.005 |
| `maxTriangles` | 1,500,000 | 200,000 |
| `maxFileBytes` | 200 MB | 6 MB, for 3MF 20 MB |
| `thumbnailTimeLimit` | | none, for 3MF 5 s |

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

## License

PlastiLook's own code is under the MIT license, see `LICENSE`. The libraries named above keep their own licenses.
