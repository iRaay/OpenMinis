# Minis iOS Build Engine

A build engine that lives **inside this repository** and knows only this
repository. It is not a generic iOS builder: every path, scheme, and dependency
order below is a property of Minis and its vendored native libraries.

```
engine/
├── config.sh       # fixed identity: project, scheme, paths, toolchain rules
├── verify.sh       # pre-flight checks (scheme, xcconfig, dependency state)
├── native-deps.sh  # builds the native libraries in the required order
├── build.sh        # archives the Minis scheme
└── export.sh       # packs and validates Minis.ipa
```

## What makes it repository-specific

| Decision | Value | Why it is fixed |
|---|---|---|
| Project | `src/ios/Minis.xcodeproj` | The only Xcode project in this repo |
| Scheme | `Minis` | The app target; tests and extensions are excluded |
| Dependencies | `deps/build_*.sh` in a fixed order | FFmpeg links LAME; iSH must precede rootfs |
| Submodule | `deps/ish` only | `deps/proot` backs the Android sandbox |
| Go | version read from `deps/rclone-mobile/go.mod` | Newer Go breaks the pinned JSON dependency |
| Signing | disabled | The IPA targets sideloading tools |

Nothing is discovered at runtime: there is no candidate search, no package
manager detection, and no fallbacks for other repositories.

## Dependency build order

1. `deps/build_lame.sh` — LAME static library
2. `deps/build_ffmpeg.sh` — FFmpeg XCFrameworks (links LAME)
3. `deps/build_ish.sh` — `libish`, `libish_emu`, `libfakefs`, VDSO, `RootfsPatch.bundle`
4. `deps/prepare_alpine_rootfs.sh` — `alpine-rootfs.zip`
5. `deps/build_rclone_ios.sh` — `Rclone.xcframework` (requires Go)

`engine/native-deps.sh` verifies the artifacts Xcode links after building.

## Running locally

```sh
./engine/native-deps.sh          # first run only (long)
./engine/verify.sh
CONFIGURATION=Release ./engine/build.sh
./engine/export.sh               # → build/export/Minis.ipa
```

Environment variables recognised by the engine:

| Variable | Default | Meaning |
|---|---|---|
| `CONFIGURATION` | `Release` | `Release` or `Debug` |
| `CLEAN_BUILD` | `false` | Remove DerivedData, archive, and exports first |
| `ALLOW_PACKAGE_PLUGINS` | `false` | Pass `-skipPackagePluginValidation` |
| `FAST_BUILD` | `false` | Disable index store and dSYM generation |
| `SKIP_NATIVE_DEPS` | `false` | Skip the native build when artifacts exist |

Rebuild a single dependency without redoing the whole chain:

```sh
./engine/native-deps.sh --only ffmpeg
./engine/native-deps.sh --clean --only rootfs
```

Valid names: `lame`, `ffmpeg`, `ish`, `rootfs`, `rclone`.

## Speed

A cold run builds every native dependency and compiles the whole app. Repeat
runs are cheap because:

- `engine/native-deps.sh` exits immediately when `deps/libs`, `deps/include`,
  `deps/frameworks`, and `deps/resources` are already populated — pass
  `--clean` to force a rebuild.
- CI caches those artifacts, so the multi-minute FFmpeg/iSH/rclone build is
  skipped on an unchanged dependency set.
- CI caches the Go module store, so rclone does not re-download its graph.
- `FAST_BUILD=true` (the workflow default) drops the index store and dSYM
  generation, which is pure overhead for a sideloaded IPA.

### Why there is no DerivedData cache

It was added, measured, and removed. With `Cache hit for: minis-dd-…` in the
log, all six targets (`Minis`, `MinisShare`, `MinisFileProvider`,
`AgentWidgetExtension`, `SwiftAnthropic`, `SwiftMath`) still recompiled in
full, because the app builds with **whole-module optimization**: each target
is one compilation unit, so there is no partial compile for a restored cache
to save. Pinning input timestamps did not change that either. ~500 MB of
cache that never pays off is worse than no cache.

The workflow sets a 45-minute ceiling so a stuck job cannot run indefinitely.

## GitHub Actions

`.github/workflows/minis-ios-build.yml` runs the same scripts. Native
dependency artifacts are cached, so a run whose dependency inputs are unchanged
skips the long build.
