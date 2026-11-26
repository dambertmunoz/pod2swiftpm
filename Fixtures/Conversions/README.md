# Conversion gallery

Each folder is one recorded conversion. `pod/` holds a synthetic JSON podspec and its source
tree, `args.txt` (optional) holds extra CLI arguments, and `expected/` holds what the real CLI
printed and wrote:

- `expected/plan.json`: stdout of `pod2swiftpm plan`
- `expected/Package.swift`: the manifest `generate` writes (convertible cases only)
- `expected/staged-files.txt`: every file `generate` writes (convertible cases only)

`ConversionFixtureTests` replays every case through the CLI entry point and fails on any
difference; `Scripts/verify.sh` replays them with the built binary and evaluates each manifest
with `swift package dump-package`. Folder names containing `-blocked-` must stay blocked.

To reproduce one case by hand:

```sh
cd Fixtures/Conversions/04-brace-globs-and-excludes
swift run --package-path ../../.. pod2swiftpm plan --podspec pod/Quill.podspec.json --source-root pod
```

After an intended behavior change, re-record and review the diff before committing:

```sh
POD2SWIFTPM_RECORD=1 swift test --filter ConversionFixtureTests
git diff Fixtures/Conversions
```

## Convertible

| Case | Podspec shape | What the conversion shows |
| --- | --- | --- |
| [01-minimal-single-file](01-minimal-single-file/) | One literal source file | Smallest manifest; the file keeps its relative path under `Sources/Pebble/` |
| [02-default-subspecs-closure](02-default-subspecs-closure/) | Root sources, `default_subspecs: UI`, UI depends on Core, unused Extras, two consumers | Default closure Root + UI + Core; Core's JSON resource is `.copy`d; Extras is never staged |
| [03-multiplatform-frameworks-libraries](03-multiplatform-frameworks-libraries/) | iOS, macOS, tvOS (`"15"`), watchOS and visionOS; `frameworks`, `libraries`; no `default_subspecs` | Platforms in a fixed order with `"15"` normalised to `"15.0"`; links from root and selected subspecs become `linkerSettings` |
| [04-brace-globs-and-excludes](04-brace-globs-and-excludes/) | `Sources/**/*.{h,m,swift}` with `exclude_files` for a directory, `*Tests.swift` and a brace list | Brace alternatives with no files are fine; the excluded directory, tests and debug files are not staged |
| [05-directory-source-paths](05-directory-source-paths/) | `source_files: ["Sources/Relay/", "Sources/Relay/Plugins/"]` | CocoaPods' rule: a directory selects only its own top-level source files; `README.md` and deeper folders are left out, with a warning |
| [06-hyphenated-pod-name](06-hyphenated-pod-name/) | Pod named `orbit-ui` | Package `orbit-ui`, module/product/target `orbit_ui` (CocoaPods' derived module name) |
| [07-explicit-module-name](07-explicit-module-name/) | Pod `Prism.swift` with `module_name: Prism` | `module_name` wins for the product and target |
| [08-resources-images-fonts-privacy](08-resources-images-fonts-privacy/) | `@2x`/`@3x` images, fonts, a sound, and a privacy manifest in `resource_bundles` | All copied into `Bundle.module`; the merged resource bundle is reported |
| [09-same-pod-version-pins](09-same-pod-version-pins/) | Diamond of subspecs pinned with `[]`, `"5.0.1"` and `"= 5.0.1"` | The `s.version.to_s` pin spelling is accepted; the unused Labs subspec is not staged |
| [10-explicit-subspec-selection](10-explicit-subspec-selection/) | Root without files, `--subspec Storage` | Only Storage and its dependency Network |
| [11-default-subspecs-none](11-default-subspecs-none/) | `default_subspecs: none` | Root only |
| [12-test-and-app-specs-ignored](12-test-and-app-specs-ignored/) | `testspecs`, `appspecs`, `preserve_paths` | Library staged; each ignored attribute gets a warning |
| [13-consumers-equal-closure](13-consumers-equal-closure/) | Two consumers, one through the default and one asking for Core explicitly | Root has no content, so both resolve to the same package and both match |

## Refused on purpose

| Case | Podspec shape | Blockers |
| --- | --- | --- |
| [20-blocked-external-dependency](20-blocked-external-dependency/) | Depends on another pod | `E_EXTERNAL_DEPENDENCY` |
| [21-blocked-mixed-language](21-blocked-mixed-language/) | Objective-C header and implementation next to Swift | `E_MIXED_LANGUAGE`, `E_OBJC_HEADERS` |
| [22-blocked-binaries-scripts-xcconfig](22-blocked-binaries-scripts-xcconfig/) | `vendored_frameworks`, `prepare_command`, `script_phases`, `pod_target_xcconfig` | `E_VENDORED_BINARY`, `E_PREPARE_COMMAND`, `E_SCRIPT_PHASE`, `E_CUSTOM_XCCONFIG` |
| [23-blocked-consumer-mismatch](23-blocked-consumer-mismatch/) | Consumers ask for UI and Extras | `E_SUBSPEC_MISMATCH`; no files selected |
| [24-blocked-explicit-root-content](24-blocked-explicit-root-content/) | Root has sources, `--subspec Core` | `E_EXPLICIT_ROOT_CONTENT` |
| [25-blocked-platform-overrides](25-blocked-platform-overrides/) | `ios`/`osx` attribute blocks and a subspec `platforms` | `E_PLATFORM_OVERRIDE` |
| [26-blocked-nested-subspecs](26-blocked-nested-subspecs/) | A subspec with subspecs, and a dependency on `Nest/Core/Deep` | `E_NESTED_SUBSPECS` |
| [27-blocked-unsafe-paths](27-blocked-unsafe-paths/) | `..`, absolute, hidden and `?` patterns; a file name with a space | `E_PATH_UNSAFE`, `E_GLOB_UNSUPPORTED`; unsafe patterns appear only as `<unsupported-pattern>` |
| [28-blocked-resource-problems](28-blocked-resource-problems/) | Same basename in three places, `.xcassets`, `Info.plist`, storyboard | `E_RESOURCE_COLLISION`, `E_RESOURCE_DIRECTORY`, `E_RESOURCE_TYPE` |
