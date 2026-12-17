![ApiumLogo](/doc/resource/apium_logo.png?raw=true)

# ApiumSlicerExplorerPreview
ApiumSlicerExplorerPreview is a Windows shell extension for `.gcode`, `.a3d`, `.stl`, and `.obj` files with:
- Explorer thumbnails (with fallback image)
- Preview Handler support (Explorer Preview Pane + PowerToys Peek host)
- Apium-specific metadata properties exposed to Explorer for `.gcode` and `.a3d`


## Build and install with Task

Install Go Task with WinGet and open a new terminal.

```powershell
winget install --id Task.Task --exact --source winget
```

| Command | Action |
| --- | --- |
| `task setup` | Install CMake and add the AMD64 and ARM64 MSVC tools and Windows 11 SDK to Visual Studio 2022. Setup can prompt for administrator elevation. |
| `task build` | Build the MinSizeRel DLL for the native Windows architecture. |
| `task build:all` | Build the MinSizeRel DLL for both architectures. |
| `task build:amd64` | Build the AMD64 MinSizeRel DLL. |
| `task build:arm64` | Build the ARM64 MinSizeRel DLL. |
| `task clean` | Remove the `build-task` output tree. |
| `task install` | Build and register the native MinSizeRel DLL, then restart Explorer and its preview hosts in this Windows session. Open Explorer windows may close. |
| `task release` | Build and test the native DLL, then prompt for a version and push the release commit and tag. |

After setup installs CMake, open a new terminal so it is on PATH. The Task builds write to
`build-task/<amd64|arm64>/MinSizeRel/ApiumSlicerExplorerPreview.dll`. Run `task install`
from a regular terminal for per-user registration.

## Publish a release

Run `task release` from a clean Git branch with push access to `origin`.
After the native MinSizeRel build and tests pass, enter a newer stable version
such as `1.4.0` or `v1.4.0`. Press Enter with an empty prompt to cancel.

The task checks for existing tags locally and at every push destination of
`origin`. It commits only `version.inc`, creates an annotated `vX.Y.Z` tag
and pushes the current branch and tag atomically per destination. The tag
starts the GitHub Actions workflow that builds, tests and publishes the
AMD64 and ARM64 packages. If a push fails, inspect the local commit, tag
and remote refs before retrying the push.

## Manual build prerequisites
**Note: The Windows 10/11 SDK should be installed with Visual Studio.**
- [Visual Studio 2022](https://visualstudio.microsoft.com/downloads/)
- [CMake (>= 3.21 for Visual Studio 2022, >= 3.20 for Ninja)](https://cmake.org/download/)
- [Ninja](https://github.com/ninja-build/ninja/releases) (only required for Ninja builds)

Build toolchain requirement:
- MSVC (`cl.exe`) is required. GCC/MinGW builds are not supported by this project.

The build script defaults to `MinSizeRel`, which uses MSVC size optimization
and link-time code generation for the DLL. Use `-Config Release` or `-Config Debug`
to select another configuration when running the script.

## Build (Visual Studio Generator)
```powershell
cmake -S . -B build -G "Visual Studio 17 2022" -A x64
cmake --build build --config MinSizeRel
```

**Output:** `build/MinSizeRel/ApiumSlicerExplorerPreview.dll`


## Build (Ninja Generator)
```powershell
cmake -S . -B build-ninja -G Ninja
cmake --build build-ninja
```

**Output:** `build-ninja/ApiumSlicerExplorerPreview.dll`

Logging and preview diagnostics are disabled by default in every build configuration.
To enable them, configure CMake with `-DASXP_DEBUG=ON` or define `ASXP_DEBUG`
explicitly with the MSVC compiler flag `/DASXP_DEBUG`.

## Bundled Third-Party Code
See [NOTICES.md](NOTICES.md) for third-party attribution details.


### License
`ApiumSlicer-Explorer-Preview` is licensed under the [GNU Affero General Public License, version 3](LICENSE).
