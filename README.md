# pod2swiftpm

Move an iOS or macOS app from **CocoaPods to Swift Package Manager**. A small,
dependency-free Swift CLI that reads what `pod install` already produced (`Podfile.lock` and
`Pods/`) and writes Swift packages, without running Ruby, fetching anything or touching your
Xcode project.

- **`migrate`**: The whole project at once. Every pod becomes a local Swift package, or a
  reference to its official Swift package when its authors publish one (Firebase, Alamofire,
  Kingfisher...). One umbrella package ties them together, so you add a single package in
  Xcode. A checklist (`MIGRATION.md`) and a machine-readable report (`migration.json`) say
  exactly what is left to do.
- **`plan`** / **`generate`**: One podspec at a time, for a pod you maintain.

It is built to be driven by people and by AI agents alike: deterministic output, `--json`
everywhere, every problem with a code and a fix, and an [agent guide](AGENTS.md).

## Install

Swift 5.9+ and macOS 12+. The tool has no dependencies.

```sh
git clone https://github.com/dambertmunoz/pod2swiftpm.git && cd pod2swiftpm
swift build -c release
cp .build/release/pod2swiftpm /usr/local/bin/    # or run it in place
pod2swiftpm --version
```

## Migrate a whole project

Run it in the folder with your `Podfile` (after `pod install`):

```sh
cd ios
pod2swiftpm migrate                          # dry run: what happens to each pod, nothing written
pod2swiftpm migrate --out SwiftPackages      # write the packages
```

The dry run prints one line per pod and numbered next steps:

```text
  CONVERT  Courier 0.9.0   Pods/Courier -> Courier/
  CONVERT  LocalKit 0.3.0  LocalPods/LocalKit -> LocalKit/
  MAP      Alamofire 5.9.1 official package https://github.com/Alamofire/Alamofire.git (Alamofire)
  SKIP     GoogleUtilities 8.1.0  only needed by Firebase, which maps to a Swift package
  BLOCKED  LegacyAds 3.2.1 E_VENDORED_BINARY LegacyAds.vendored_libraries: attribute 'vendored_libraries' is not supported

Result: partial. 2 convert, 1 map, 1 skip, 1 blocked.
```

`--out SwiftPackages` then creates:

```text
SwiftPackages/
  AppDependencies/     the one package you add in Xcode; depends on everything below
  Courier/             one package per converted pod, wired to each other with .package(path:)
  LocalKit/
  MIGRATION.md         your checklist: what to link, what to remove from the Podfile, what to review
  migration.json       the same report for scripts and agents
```

Then, as `MIGRATION.md` lists: in Xcode use **File > Add Package Dependencies > Add Local**
and pick `SwiftPackages/AppDependencies`. Link the `AppDependencies` product to the targets
that used CocoaPods, and remove the migrated pods from the Podfile, or run `pod deintegrate`
when none are left. Then build. Existing `import` lines keep working.

What happens to each pod:

| Action | When | Result |
| --- | --- | --- |
| `convert` | The pod's files are on disk (trunk, private spec repo, `:git` or `:path`) and every attribute maps | A local package with the same module name, copied from `Pods/` or the `:path` folder |
| `map` | The pod is in the built-in list of official packages, or in your `--map` file | `.package(url:)` at the version in Podfile.lock; its own dependencies come with it |
| `skip` | Only a mapped pod needs it (or `--pod` left it out) | Nothing; the mapped package brings it |
| `blocked` | Something SwiftPM cannot express, or a pod it needs is blocked | It stays on CocoaPods; the report gives the code and the fix |

`migrate` options:

| Option | Meaning |
| --- | --- |
| `--project <dir>` | Folder with `Podfile.lock` (default: the current folder) |
| `--out <new-dir>` | Write the packages there; without it nothing is written |
| `--map <file>` | Pods that already ship a Swift package (same format as `--dependency-map` below) |
| `--pod <Name>` | Migrate only this pod and what it needs (repeatable), for step-by-step migrations |
| `--allow-partial` | Write the pods that convert even when others are blocked |
| `--podspec-dir <dir>` | Folder with `<Pod>.podspec.json` files to use first, e.g. exported Ruby podspecs |
| `--spec-repos <dir>` | Spec repo folders to search (default `~/.cocoapods/repos`) |
| `--no-known-packages` | Convert popular pods too instead of using their official packages |
| `--umbrella <Name>` | Name of the umbrella package (default `AppDependencies`) |
| `--max-files <n>` | Cap on files per pod (default 1000) |
| `--json` | Print the machine-readable report instead of the summary |

How it reads the project, with no Ruby and no network:

- **Pods:** Podfile.lock gives every pod, its version, the subspecs CocoaPods activated,
  dependencies and sources. A pod is planned with exactly the subspecs CocoaPods installed.
- **Podspecs:** found as JSON in `Pods/Local Podspecs/` (`:path`, `:git`) or in the spec
  repos. Trunk is sharded the way CocoaPods does it, and a private repo's checksum is matched
  against SPEC CHECKSUMS. A repo that has only a Ruby `.podspec` is reported with the exact
  `pod ipc spec` command to export it once.
- **Platforms:** packages target the app's platforms and deployment targets (read from
  `Pods/Pods.xcodeproj`). A pod that also supports macOS or tvOS is narrowed to what the app
  builds, so other platforms' files and settings stop mattering. A package is never older
  than the packages it depends on.
- **Versions:** mapped packages are pinned with `from:` the version CocoaPods resolved, the
  same everywhere, so two pods that spell the requirement differently never conflict.

**Known packages.** These pods are mapped to their authors' official Swift packages (product
names checked against each repository's `Package.swift`) when they come from a spec repo:
Firebase (`Firebase/<Subspec>` and the `Firebase*` pods), GoogleUtilities, GoogleSignIn,
GTMSessionFetcher, GTMAppAuth, AppAuth, PromisesObjC, GoogleDataTransport, AppCheckCore,
RecaptchaInterop, GoogleAppMeasurement, GoogleMaps, GooglePlaces, Google-Mobile-Ads-SDK,
Alamofire, Kingfisher, SnapKit, SDWebImage, lottie-ios, Moya, RxSwift/RxCocoa/RxRelay,
Swinject, SwiftyJSON, KeychainAccess, CryptoSwift, Nuke, IQKeyboardManagerSwift, DGCharts,
RevenueCat, Sentry, Mixpanel-swift, Realm/RealmSwift, SwiftProtobuf, Stripe, MBProgressHUD,
ReachabilitySwift and SwiftMessages. A `--map` entry always wins.

Flutter and React Native apps are detected and named. Their frameworks manage their own pods
(Flutter has its own Swift Package Manager support), so use `--pod` there to migrate only your
own native pods. See the [migration gallery](Fixtures/Migrations/README.md) for recorded runs.

## Use it from an AI agent

The tool is non-interactive and deterministic, so an agent can run it in a loop:

1. `pod2swiftpm migrate --json` and read `status`, `pods[].action`, `pods[].diagnostics` and
   `nextSteps`.
2. Fix what it can: add `--map` entries for pods with an official package
   (`pods[].swiftPMCandidate` names the repository to check), export Ruby podspecs,
   or narrow with `--pod`. Re-run until `status` is `ok` (or `partial` is acceptable).
3. `pod2swiftpm migrate --out SwiftPackages`, then follow `nextSteps` (the Xcode steps
   need a human or an Xcode-capable agent).

Exit codes: `0` ok, `1` blocked (nothing written), `2` usage, `3` input or output error. The
report's `schema` is `pod2swiftpm.migration/1`. [AGENTS.md](AGENTS.md) is the full guide.
[skills/migrate-cocoapods](skills/migrate-cocoapods/SKILL.md) is a ready-made skill for Claude
Code and other agents that read `SKILL.md` files.

## One pod at a time: `plan` and `generate`

For a pod you maintain, or to look closely at one pod. Xcode and XcodeGen are needed only to
build the iOS demo.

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
| `HEADER_SEARCH_PATHS = "$(PODS_TARGET_SRCROOT)/..."` | `.headerSearchPath(...)` relative to the copied files |
| `GCC_PREPROCESSOR_DEFINITIONS = NAME=\@\"1.0\"` | `.define("NAME", to: "@\"1.0\"")`, an Objective-C string |
| A pod made only of dependencies | A small Swift target that re-exports them |
| `static_framework`, `testspecs`, `appspecs`, `preserve_paths`, build settings the consumer decides (`LD_RUNPATH_SEARCH_PATHS`, `EXCLUDED_ARCHS[sdk=...]`, `CLANG_CXX_LIBRARY = libc++`, ...) | Warning only; not carried over |
| Anything else | Blocker with a remediation (see below) |

See the [conversion gallery](Fixtures/Conversions/README.md) for 34 recorded podspec ->
`Package.swift` conversions, convertible and refused, each checked by the test suite.

## Supported subset and what still blocks

File patterns follow CocoaPods' matching: `*` inside a segment (`*.swift`, `*Tests.swift`),
`**/` for any depth, non-nested braces (`*.{h,m,swift}`), simple character classes (`*.[hm]`),
case-insensitive names, and a trailing `**` that behaves like `*`. A plain directory in
`source_files` (`Sources/Kit` or `Sources/Kit/`) selects only its own top-level source files,
as CocoaPods does; a warning says so. Files in `source_files` without a source extension (a
README, an image) are skipped like Xcode skips them, and a `.metal` shader or `.xcdatamodeld`
becomes a processed resource. Problems inside a subspec only block when that subspec is
selected.

Shapes found in real pods are handled too: `header_dir: "./"` puts headers at the include root;
a Swift pod's umbrella header is dropped (SwiftPM exposes the Swift module to Objective-C);
`requires_arc: false` only blocks when the pod compiles Objective-C (nanopb and leveldb are
C); identical files shipped by two resource bundles (one `PrivacyInfo.xcprivacy` per subspec)
are staged once, and a bundle holding only the privacy manifest needs no code change.

**Equal dependency closures do not prove equal source files.** In a CocoaPods 1.16.2
fixture, root and explicit-child consumers each resolved to Core and UI, but only the root
consumer's pod target compiled the root source. This tool conservatively blocks a selection
that leaves out a spec whose own files would otherwise be compiled (`E_EXPLICIT_ROOT_CONTENT`),
and blocks different selections across consumers unless `--merge-consumers` is given.

Still refused, each with a remediation: Objective-C that imports the generated
`<Module>-Swift.h` (the module cannot be split), per-platform files (SwiftPM compiles one set
of files everywhere), `vendored_libraries` and plain `.framework` bundles (wrap them in an
`.xcframework`), `script_phases` and `prepare_command` (never executed), custom module maps
and prefix headers, Objective-C compiled without ARC, build settings that reference variables
or have no SwiftPM equivalent (header search paths outside the pod, `-Xfrontend`, custom
configurations), `user_target_xcconfig` (with `migrate` it becomes a note listing the settings
to add to the app target), subspecs nested more than three levels, unmapped dependencies on
other pods, `Info.plist` resources and resource name collisions. `.copy` keeps CocoaPods' flat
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
only name `https://`, `ssh://` or `git@` URLs and relative paths, and nothing is fetched.
`migrate` only reads `Podfile.lock`, `Pods/` and the spec repos. It writes into one new folder
that must not sit inside any pod's files, and removes that folder again if anything fails.
These checks are not a sandbox for attacker-controlled or concurrently modified filesystems.
No general Ruby or CocoaPods equivalence, Xcode auto-apply, Flutter, Capacitor or XcodeProj
integration is claimed.

## Reproduce the fixture checks

```sh
Scripts/verify.sh                     # unit tests, real CLI, manifest checks, resource smoke test,
                                      # a replay of every conversion in Fixtures/Conversions and
                                      # every migration in Fixtures/Migrations, and a compile of the
                                      # Objective-C conversions and of migration 01
Scripts/verify.sh --ios               # also builds AppA and AppB via local SwiftPM
Scripts/verify.sh --compare-cocoapods # also builds the separate legacy fixture
```

The optional CocoaPods comparison uses an empty `file://` specs repo and a trusted synthetic
Podfile only, and denies network access during `pod install`. The SwiftPM fixture has no
CocoaPods, scripts, remote packages or signing. These checks are for the included fixtures,
not arbitrary projects, devices or App Store builds.

## Contributing

Issues and pull requests are welcome, especially podspec shapes that convert wrongly or are
refused for no good reason, and popular pods that ship an official Swift package and belong in
the known list (`Sources/Pod2SwiftPMKit/KnownPackages.swift`; check the product names against
the package's `Package.swift`). Please add a case to `Fixtures/Conversions/` (a `pod/` folder
with a synthetic podspec and files, plus `args.txt` if needed) or `Fixtures/Migrations/` (a
whole project), record it with `POD2SWIFTPM_RECORD=1 swift test`, review the recorded
`expected/` files, and run `Scripts/verify.sh`. Keep fixtures synthetic: no code copied from
real pods. [AGENTS.md](AGENTS.md) has the conventions; [CHANGELOG.md](CHANGELOG.md) what
changed.

## Author

Created and maintained by **Dambert Muñoz**, on
[LinkedIn](https://www.linkedin.com/in/dambert-m-4b772397). Feedback and podspecs that
convert badly are very welcome.

MIT; see [LICENSE](LICENSE).
