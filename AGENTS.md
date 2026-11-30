# Repository Guidelines

## Project Structure

- Edit source in `源码/`. `App.swift` contains the macOS single-cube editor, `DesignWorkspace.swift` contains the workspace and board editor, and `AssemblyEditor.swift` and `AssemblyViewport.swift` implement assembly editing. `windows_app.py` is the Windows Tkinter editor. Both apps use `exporter.py` for Open CASCADE exports.
- `源码/families.json` defines AprilTag patterns and face orientations. `aruco.json` contains OpenCV marker patterns. Their license notices live in `源码/`.
- `examples/` contains a printable reference model. Rebuild the app after editing source. Application bundles and ZIP archives are generated for releases.

## Build and Run

Run these commands from the repository root.

- **macOS 14 or later.** With Swift command-line tools and `uv` available, run `bash "源码/安装与构建.command"`, then `open "AprilTag方块.app"`. Pass `--portable` to build an app with an embedded Python runtime in `dist/macos/`.
- **Windows x64.** Run `py -3.13 -m pip install -r 源码/windows-requirements.txt`, then `py -3.13 源码/windows_app.py` to launch from source. Run `py -3.13 源码/build_windows.py` to package the portable app in `dist/AprilTagCube/`.

## Coding Style

Use four-space indentation. Use `snake_case` for Python functions and variables, `lowerCamelCase` for Swift functions and properties, and `UpperCamelCase` for types in both languages. Match the existing Chinese wording for user-facing messages. Keep the two apps’ validation and preview behavior aligned with the shared tag catalog and export settings. The project has no configured formatter or linter.

## Testing

There is no automated test suite or coverage target. On each affected platform, launch the app, change a face ID, disable a face, and check that invalid dimensions prevent export. Export both STEP and 3MF using valid settings. Open the STEP in a CAD viewer and the 3MF in a slicer to check face orientation and the separate base and tag inserts.

## Commits and Pull Requests

Use short, imperative subjects such as `Fix 3MF face orientation`. In pull requests, describe the change, list verified platforms and formats, link related issues when available, and include screenshots for visible UI changes.
