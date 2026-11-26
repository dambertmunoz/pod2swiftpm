# Conversion gallery

Each folder is one recorded conversion. `pod/` holds a synthetic JSON podspec and its source
tree, `args.txt` (optional) holds extra CLI arguments, `consumers.json` and `map.json` are the
files those arguments name, and `expected/` holds what the real CLI printed and wrote:

- `expected/plan.json`: stdout of `pod2swiftpm plan`
- `expected/Package.swift`: the manifest `generate` writes (convertible cases only)
- `expected/staged-files.txt`: every file `generate` writes (convertible cases only)

`ConversionFixtureTests` replays every case through the CLI entry point and fails on any
difference; `Scripts/verify.sh` replays them with the built binary, evaluates each manifest with
`swift package dump-package`, and compiles the Objective-C cases. Folder names containing
`-blocked-` must stay blocked; every other case must convert.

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
| [03-multiplatform-frameworks-libraries](03-multiplatform-frameworks-libraries/) | iOS, macOS, tvOS (`"15"`), watchOS and visionOS; `frameworks`, `libraries` | Platforms in a fixed order with `"15"` written as `"15.0"`; links become `linkerSettings` |
| [04-brace-globs-and-excludes](04-brace-globs-and-excludes/) | `Sources/**/*.{h,m,swift}` with `exclude_files` | Brace alternatives with no files are fine; excluded directory, tests and debug files are not staged |
| [05-directory-source-paths](05-directory-source-paths/) | `source_files: ["Sources/Relay/", "Sources/Relay/Plugins/"]` | CocoaPods' rule: a directory selects only its own top-level source files |
| [06-hyphenated-pod-name](06-hyphenated-pod-name/) | Pod named `orbit-ui` | Package `orbit-ui`, module/product/target `orbit_ui` |
| [07-explicit-module-name](07-explicit-module-name/) | Pod `Prism.swift` with `module_name: Prism` | `module_name` wins for the product and target |
| [08-resources-images-fonts-privacy](08-resources-images-fonts-privacy/) | `@2x`/`@3x` images, fonts, a sound, a privacy manifest in `resource_bundles` | All copied into `Bundle.module`; the merged bundle is reported |
| [09-same-pod-version-pins](09-same-pod-version-pins/) | Diamond of subspecs pinned with `[]`, `"5.0.1"` and `"= 5.0.1"` | The `s.version.to_s` pin is accepted; the unused Labs subspec is not staged |
| [10-explicit-subspec-selection](10-explicit-subspec-selection/) | Root without files, `--subspec Storage` | Only Storage and its dependency Network |
| [11-default-subspecs-none](11-default-subspecs-none/) | `default_subspecs: none` | Root only |
| [12-test-and-app-specs-ignored](12-test-and-app-specs-ignored/) | `testspecs`, `appspecs`, `preserve_paths` | Library staged; each ignored attribute gets a warning |
| [13-consumers-equal-closure](13-consumers-equal-closure/) | Two consumers, default vs explicit Core | Root has no content, so both resolve to the same package |
| [14-external-dependency-map](14-external-dependency-map/) | Depends on `NetLayer ~> 5.0`, `Charts/Core ~> 2.1.3` and a local pod; `--dependency-map` | `.package(url:from: "5.0.0")`, `.upToNextMinor(from: "2.1.3")`, `.package(path:)` and product dependencies |
| [15-platform-blocks-and-conditions](15-platform-blocks-and-conditions/) | `ios`/`osx` blocks, a `[config=Debug]` flag, an unused `tvos` block, a subspec raising deployment targets | `.when(platforms:)` and `.when(configuration: .debug)` settings; raised platforms are reported |
| [16-merged-consumers](16-merged-consumers/) | Consumers asking for UI and Extras, `--merge-consumers` | One package with the union; each consumer lists the extra specs it receives |
| [17-nested-subspecs](17-nested-subspecs/) | `Core` with its own subspecs and `default_subspecs` | Requesting UI pulls Core and Core's default Storage, not Sync |
| [18-mixed-swift-objc-split](18-mixed-swift-objc-split/) | Swift and Objective-C in one pod | Targets `Fusion` (Swift) and `FusionObjC` (C-family, headers in `include/Fusion/`), re-exported so Swift keeps seeing the Objective-C API; compiled by `verify.sh` |
| [19-objc-only-pod](19-objc-only-pod/) | Objective-C only, public and private headers, `compiler_flags`, `GCC_PREPROCESSOR_DEFINITIONS` | One C-family target with `publicHeadersPath`, header search paths and `-D` definitions; compiled by `verify.sh` |
| [20-xcframework-binary-target](20-xcframework-binary-target/) | Swift sources and a vendored `.xcframework` with versioned macOS symlinks | `.binaryTarget` under `Binaries/`, its internal symlinks recreated as symlinks |
| [21-binary-only-pod-wrapper](21-binary-only-pod-wrapper/) | Only an xcframework, plus `frameworks` and a privacy manifest | A small wrapper target carries the links and resources and re-exports the binary |
| [22-swift-versions-and-xcconfig](22-swift-versions-and-xcconfig/) | `swift_versions`, `OTHER_SWIFT_FLAGS`, a Debug-only condition, `OTHER_LDFLAGS` | `swiftLanguageVersions: [.v5, .version("6")]`, Swift defines and links; irrelevant settings are reported |
| [23-localized-and-processed-resources](23-localized-and-processed-resources/) | `.lproj` folders, an asset catalog, xib, storyboard, Core Data model, a folder and loose strings | `.process` for compiled resources, `.copy` for folders and strings, `defaultLocalization: "en"` |
| [24-unselected-subspec-with-blockers](24-unselected-subspec-with-blockers/) | An unselected subspec with a static library, a script phase and an unmapped dependency | Converts: problems in unselected subspecs only produce a warning |
| [25-source-files-with-non-source-entries](25-source-files-with-non-source-entries/) | `Classes/**/*` matching a README, an image and a Metal shader | Like Xcode: the README and image are skipped with a warning, the shader becomes a processed resource |

## Refused on purpose

| Case | Podspec shape | Blockers |
| --- | --- | --- |
| [50-blocked-external-dependency](50-blocked-external-dependency/) | Depends on another pod, no `--dependency-map` | `E_EXTERNAL_DEPENDENCY` |
| [51-blocked-objc-imports-swift-header](51-blocked-objc-imports-swift-header/) | Objective-C imports `Knot-Swift.h` | `E_MIXED_LANGUAGE`: the module cannot be split |
| [52-blocked-scripts-static-library-xcconfig](52-blocked-scripts-static-library-xcconfig/) | `vendored_libraries`, `prepare_command`, `script_phases`, `HEADER_SEARCH_PATHS` | `E_VENDORED_BINARY`, `E_PREPARE_COMMAND`, `E_SCRIPT_PHASE`, `E_CUSTOM_XCCONFIG` |
| [53-blocked-consumer-mismatch](53-blocked-consumer-mismatch/) | Consumers ask for UI and Extras, without `--merge-consumers` | `E_SUBSPEC_MISMATCH`; no files selected |
| [54-blocked-explicit-root-content](54-blocked-explicit-root-content/) | Root has sources, `--subspec Core` | `E_EXPLICIT_ROOT_CONTENT` |
| [55-blocked-per-platform-files](55-blocked-per-platform-files/) | `ios: {source_files}` and `osx: {resources}` in a two-platform pod | `E_PLATFORM_OVERRIDE`: SwiftPM has no per-platform files |
| [56-blocked-subspecs-too-deep](56-blocked-subspecs-too-deep/) | Four levels of subspecs | `E_NESTED_SUBSPECS` |
| [57-blocked-unsafe-paths](57-blocked-unsafe-paths/) | `..`, absolute, hidden and `?` patterns; a file name with a space | `E_PATH_UNSAFE`, `E_GLOB_UNSUPPORTED`; unsafe patterns appear only as `<unsupported-pattern>` |
| [58-blocked-resource-problems](58-blocked-resource-problems/) | Same basename in three places, `Info.plist` | `E_RESOURCE_COLLISION`, `E_RESOURCE_TYPE` |
