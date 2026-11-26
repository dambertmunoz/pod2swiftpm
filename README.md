# pod2swiftpm

A small, dependency-free Swift CLI and library for turning a reviewed **local JSON podspec**
into a candidate Swift package. It does not modify Xcode projects or run CocoaPods.

- **`plan`**: Write a deterministic JSON graph, dependency closure, relative file list,
  actionable diagnostics and per-consumer wiring notes. No writes.
- **`generate`**: Stage a new `Package.swift` and copy only the selected sources, headers,
  resources and xcframeworks. Refuse blockers, overwrites and an output inside the source tree.

Unlike a project migration tool such as [PkgLift](https://github.com/Alexsvensson99/PkgLift),
the focus here is generating and testing a local package that did not already have a valid
manifest. PkgLift also offers podspec analysis and local inspection; this prototype does
not replace its registry, project edits or verification.

## Install

Swift 5.9+ and macOS 12+. The tool has no dependencies.

```sh
swift build -c release
cp .build/release/pod2swiftpm /usr/local/bin/    # or run it in place
pod2swiftpm --version
```

## Try it

Xcode and XcodeGen are needed only to build the iOS demo.

```sh
swift run pod2swiftpm plan \
  --podspec Fixtures/AuroraKit/AuroraKit.podspec.json \
  --source-root Fixtures/AuroraKit \
  --consumers Fixtures/consumers.aurora.json

mkdir -p Fixtures/Consumer/Staged
swift run pod2swiftpm generate \
  --podspec Fixtures/AuroraKit/AuroraKit.podspec.json \
  --source-root Fixtures/AuroraKit \
  --consumers Fixtures/consumers.aurora.json \
  --out Fixtures/Consumer/Staged/AuroraKit
```

Exit codes: `0` okay (warnings allowed), `1` blocked with no output directory, `2` usage,
`3` input/output failure. Plans go to stdout. Each diagnostic includes severity, code,
subject, message and remediation. Consumer wiring is always manual.

Options for both commands:

| Option | Meaning |
| --- | --- |
| `--consumers <file>` | `{"consumers":[{"target":"AppA","subspecs":["UI"]}]}`: which subspecs each app target uses; the plan reports the wiring per target |
| `--merge-consumers` | With `--consumers`: stage the union when targets select different subspecs (each target is told what extra specs it receives) instead of refusing |
| `--subspec <Name>` | Explicit selection without a consumers file (repeatable; nested names like `Core/Storage` work) |
| `--dependency-map <file>` | Maps pods this pod depends on to Swift packages (below) |

```json
{"dependencies": {
  "NetLayer": {"url": "https://example.com/netlayer.git", "product": "NetLayer"},
  "Firebase/Analytics": {"url": "https://example.com/firebase.git", "product": "FirebaseAnalytics", "from": "10.0.0"},
  "LocalKit": {"path": "../LocalKit", "product": "LocalKit"}
}}
```

An entry may give `from`, `exact`, `upToNextMinor`, `range` (`["1.2.0", "2.0.0"]`), `branch` or
`revision`. Without one, the podspec requirement is translated: `~> 5.0` -> `from: "5.0.0"`,
`~> 2.1.3` -> `.upToNextMinor(from: "2.1.3")`, `= 1.2` -> `exact: "1.2.0"`,
`>= 1.2, < 2.0` -> `"1.2.0"..<"2.0.0"`. A subspec dependency (`Firebase/Analytics`) uses its own
entry or the root pod's. `package` overrides the identity derived from the url or path.

## Use it on your own pod

1. Check out the pod's source at the version you want, from a copy you trust:
   `git clone --depth 1 --branch 2.4.0 https://github.com/you/MyPod.git`.
2. Get a JSON podspec. If the repository ships `MyPod.podspec.json`, use it. For a Ruby
   `MyPod.podspec`, read it first, then export it with CocoaPods:
   `pod ipc spec MyPod/MyPod.podspec > MyPod.podspec.json`. That command runs the Ruby, so only
   use it on a podspec you trust.
3. Plan, then read the diagnostics:

   ```sh
   pod2swiftpm plan --podspec MyPod.podspec.json --source-root MyPod > plan.json
   jq '.diagnostics[] | select(.severity == "blocker")' plan.json
   ```

   Exit code `1` means something blocks, and each blocker carries a `remediation`. The usual
   fixes are choosing subspecs (`--subspec Core`), mapping the pods it depends on
   (`--dependency-map map.json`) or editing your copy of the podspec.
4. Stage the package into a new folder outside the checkout (its parent must exist):

   ```sh
   mkdir -p Packages
   pod2swiftpm generate --podspec MyPod.podspec.json --source-root MyPod --out Packages/MyPod
   ```

5. Review `Packages/MyPod/Package.swift` and the copied files, then check the manifest with
   `swift package --package-path Packages/MyPod dump-package` and build it (`swift build` for
   code that also compiles on macOS, or Xcode for iOS-only code).
6. In Xcode, add it with **File > Add Package Dependencies > Add Local**, link the product to
   the targets the plan lists, and remove `pod 'MyPod'` from the Podfile. The tool never edits
   the Podfile or the project, so this step is always yours.

## How podspec attributes map

| Podspec | Generated package |
| --- | --- |
| `name` | Package name (may contain `-`, `.` or `+`) |
| `module_name`, else CocoaPods' derived name from `header_dir` or `name` (`lottie-ios` -> `lottie_ios`) | Product and main target |
| `platforms` `ios`, `osx`/`macos`, `tvos`, `watchos`, `visionos` | `platforms: [.iOS("15.0"), .macOS("12.0"), ...]`, fixed order, `"15"` written as `"15.0"`; a selected subspec's higher target raises it |
| Swift `source_files` minus `exclude_files` | Swift target `<Module>`, files copied with their relative paths |
| Objective-C / C / C++ sources and headers | C-family target: public headers in `include/<header_dir or Module>/` (`header_mappings_dir` keeps folders), private headers in place, `headerSearchPath`s so `#import "X.h"` keeps working |
| Swift and Objective-C together | Targets `<Module>` and `<Module>ObjC`; a generated `_Pod2SwiftPMExports.swift` re-exports the Objective-C side so Swift code compiles unchanged |
| `vendored_frameworks` (`.xcframework`) | `.binaryTarget` under `Binaries/`; internal relative symlinks are recreated; a binary-only pod with links, resources or dependencies gets a small wrapper target |
| `resources`, `resource_bundles` | `.copy` for inert files and folders, `.process` for `.xcassets`, `.xib`, `.storyboard`, `.xcdatamodeld`, `.metal` and `.lproj`; `defaultLocalization` is set when localized; bundles merge into `Bundle.module` |
| `frameworks`, `weak_frameworks`, `libraries`, `OTHER_LDFLAGS` | `linkerSettings` (SwiftPM cannot weak-link: a warning says so) |
| `dependencies` on other pods | `.package(...)` and `.product(...)` through `--dependency-map` |
| `pod_target_xcconfig`/`xcconfig`: `OTHER_SWIFT_FLAGS`, `SWIFT_ACTIVE_COMPILATION_CONDITIONS`, `GCC_PREPROCESSOR_DEFINITIONS`, `OTHER_CFLAGS`, language standards, `SWIFT_VERSION`; `compiler_flags` `-D` | `.define(...)` in Swift or C settings, `cLanguageStandard`/`cxxLanguageStandard`; `[config=Debug]` and `[sdk=...]` become conditions |
| `swift_version(s)` | `swiftLanguageVersions: [.v5, .version("6")]` |
| `ios: {...}`, `osx: {...}` blocks | `.when(platforms:)` on links, defines, dependencies and binaries; applied directly when the pod has one platform |
| `subspecs` (three levels), `default_subspecs`, same-pod `dependencies` | Which specs are selected; ancestors' dependencies and settings are inherited, as in CocoaPods |
| `static_framework`, `testspecs`, `appspecs`, `preserve_paths`, build settings the consumer decides | Warning only; not carried over |
| Anything else | Blocker with a remediation (see below) |

See the [conversion gallery](Fixtures/Conversions/README.md) for 34 recorded podspec ->
`Package.swift` conversions, convertible and refused, each checked by the test suite.

## Supported subset and what still blocks

File patterns follow CocoaPods' matching: `*` inside a segment (`*.swift`, `*Tests.swift`),
`**/` for any depth, non-nested braces (`*.{h,m,swift}`), case-insensitive names, and a
trailing `**` that behaves like `*`. A plain directory in `source_files` (`Sources/Kit` or
`Sources/Kit/`) selects only its own top-level source files, as CocoaPods does; a warning says
so. Files in `source_files` without a source extension (a README, an image) are skipped like
Xcode skips them, and a `.metal` shader or `.xcdatamodeld` becomes a processed resource.
Problems inside a subspec only block when that subspec is selected.

**Equal dependency closures do not prove equal source files.** In a CocoaPods 1.16.2
fixture, root and explicit-child consumers each resolved to Core and UI, but only the root
consumer's pod target compiled the root source. This tool conservatively blocks a selection
that leaves out a spec whose own files would otherwise be compiled (`E_EXPLICIT_ROOT_CONTENT`),
and blocks different selections across consumers unless `--merge-consumers` is given.

Still refused, each with a remediation: Objective-C that imports the generated
`<Module>-Swift.h` (the module cannot be split), per-platform files (SwiftPM compiles one set
of files everywhere), `vendored_libraries` and plain `.framework` bundles (wrap them in an
`.xcframework`), `script_phases` and `prepare_command` (never executed), custom module maps
and prefix headers, `requires_arc: false`, build settings that reference variables or have no
SwiftPM equivalent (`HEADER_SEARCH_PATHS`, `-Xfrontend`, custom configurations),
`user_target_xcconfig`, subspecs nested more than three levels, unmapped dependencies on other
pods, `Info.plist` resources and resource name collisions. `.copy` keeps CocoaPods' flat
bundle layout for files; the tool does not rewrite legacy bundle lookups (the demo uses
`Bundle.module` on SwiftPM and `Bundle.main` on CocoaPods).

## Safety

Input is JSON, not Ruby. The CLI never builds, fetches packages, evaluates a podspec or runs
any code found in inputs. [CocoaPods' `pod ipc spec`](https://github.com/CocoaPods/CocoaPods/blob/master/lib/cocoapods/command/ipc/spec.rb)
is an optional export only for podspec Ruby you have independently reviewed and trust.

Use a static trusted checkout and review the generated manifest and Swift sources before
building. Podspec patterns are restricted to relative names made of `[A-Za-z0-9._+@-]` and
bounded `*`, `**/` and brace patterns; files inside copied folders (asset catalogs,
xcframeworks) may also contain spaces. Path traversal, unsafe names and symlinks are rejected;
the only symlinks kept are relative links inside an `.xcframework` that resolve inside it,
which are recreated, never followed. The tool limits selected files, xcframework files,
inspected paths and bytes; it copies files by streaming, refuses to overwrite, checks file
metadata around every copy, and rechecks the podspec before finalizing. A dependency map can
only name `https://`, `ssh://` or `git@` URLs and relative paths, and nothing is fetched. These checks are not a sandbox for attacker-
controlled or concurrently modified filesystems. No general Ruby or CocoaPods equivalence,
Xcode auto-apply, Flutter, Capacitor or XcodeProj integration is claimed.

## Reproduce the fixture checks

```sh
Scripts/verify.sh                     # unit tests, real CLI, manifest checks, resource smoke test,
                                      # a replay of every conversion in Fixtures/Conversions, and a
                                      # compile of the Objective-C conversions
Scripts/verify.sh --ios               # also builds AppA and AppB via local SwiftPM
Scripts/verify.sh --compare-cocoapods # also builds the separate legacy fixture
```

The optional CocoaPods comparison uses an empty `file://` specs repo and a trusted synthetic
Podfile only, and denies network access during `pod install`. The SwiftPM fixture has no
CocoaPods, scripts, remote packages or signing. These checks are for the included fixtures,
not arbitrary projects, devices or App Store builds.

## Contributing

Issues and pull requests are welcome, especially podspec shapes that convert wrongly or are
refused for no good reason. Please add a case to `Fixtures/Conversions/` (a `pod/` folder with
a synthetic podspec and files, plus `args.txt` if needed), record it with
`POD2SWIFTPM_RECORD=1 swift test --filter ConversionFixtureTests`, review the recorded
`expected/` files, and run `Scripts/verify.sh`. Keep fixtures synthetic: no code copied from
real pods. See [CHANGELOG.md](CHANGELOG.md) for what changed.

## Author

Created and maintained by **Dambert Muñoz**, on
[LinkedIn](https://www.linkedin.com/in/dambert-m-4b772397). Feedback and podspecs that
convert badly are very welcome.

MIT; see [LICENSE](LICENSE).
