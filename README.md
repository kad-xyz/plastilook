# StepLook

Quick Look for STEP files on macOS. Select a `.step` or `.stp` file in Finder and press Space to see the
3D model and rotate it. Finder icons show a thumbnail of the model.

StepLook is a small app with two extensions inside: a preview and a thumbnail provider. The app itself only
shows how to turn them on. It uses no network and leaves nothing running in the background, and it only ever
reads your files.

## Requirements

- macOS 27 on Apple Silicon
- Xcode
- XcodeGen: `brew install xcodegen`
- An "Apple Development" signing identity in your keychain. Xcode creates one when you add your Apple account
  in its settings. No provisioning profile is needed.

## Install

```sh
cp Local.xcconfig.example Local.xcconfig   # then put your team ID in it
make install
```

`Local.xcconfig` is ignored by git. The first build downloads the OpenCascade package and takes a few minutes.

`make install` builds a Release version, replaces `/Applications/StepLook.app` and registers the extensions.
The app is not opened: the extensions work without it. The last lines it prints should name both extensions:

- `local.steplook.app.preview`
- `local.steplook.app.thumbnail`

## Turn the extensions on

Open **System Settings → General → Login Items & Extensions → Quick Look** and enable both StepLook
extensions. The button in the StepLook window opens these settings.

## The app window

macOS starts the extensions by itself, so StepLook does not have to be running. Its window has no Dock icon and
no menu bar; turn on **Show in Dock and menu bar** in the window to get both. Closing the window quits the app.

After the switch is turned off, the Dock may keep the icon among recent apps for a while, without the dot that
marks a running app.

## Check that it works

Preview:

```sh
qlmanage -p file.step
```

Thumbnail (writes the picture to a PNG and exits with 0 if one was produced):

```sh
swift scripts/thumb-check.swift file.step thumbnail.png
```

If Finder still shows old icons, run `qlmanage -r && qlmanage -r cache`.

### Known quirks of macOS 27.2

- `pluginkit -m -p com.apple.quicklook.thumbnail` prints nothing, for any app. Ask by identifier instead:
  `pluginkit -m -i local.steplook.app.thumbnail`.
- `qlmanage -t` hangs on `.step` files, and on `.stl` too. Use `scripts/thumb-check.swift`.
- After the app is replaced, a plain `lsregister -f` can lose the extensions. `make install` runs it with
  `-R -trusted`, which brings them back.

## Uninstall

```sh
make uninstall
```

## Development

| Command | What it does |
|---|---|
| `make project` | generates `StepLook.xcodeproj` from `project.yml` |
| `make build` | builds the Release version |
| `make test` | runs the `StepCore` package tests, then the Xcode tests |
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

Opening a large file takes time, and nearly all of it goes into reading the STEP data. In an early test a
47 MB file took 7.7 s to open, 6.7 s of that for reading, with a memory peak of 422 MB. A coarser mesh
would barely help.

Files above a size limit are not opened: the preview shows a message, and Finder keeps the ordinary icon.
Dense models are drawn with a coarser mesh to stay within a triangle limit. Both limits are set in
`MeshOptions` in `StepCore/Sources/StepCore/Model.swift`.

### Tuned values

_To be filled in after testing on real files._

## OpenCascade

STEP files are read by [OpenCascade](https://dev.opencascade.org) 8.0.2 through the Swift package
[OCCTSwift](https://github.com/SecondMouseAU/OCCTSwift) 4.1.0. It is linked statically. Both are licensed under
LGPL 2.1, OpenCascade with an additional exception. If you distribute a built copy of StepLook, you must meet
the terms of that license.
