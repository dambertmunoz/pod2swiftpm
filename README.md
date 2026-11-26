# pod2swiftpm

A small, dependency-free Swift CLI and library for turning a reviewed **local JSON podspec**
into a candidate Swift package. It does not modify Xcode projects or run CocoaPods.

- **`plan`**: Write a deterministic JSON graph, dependency closure, relative file list,
  actionable diagnostics and per-consumer wiring notes. No writes.
- **`generate`**: Stage a new `Package.swift` and copy only selected Swift and resource
  files. Refuse blockers, overwrites and an output inside the source tree.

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

## How podspec attributes map

| Podspec | Generated package |
| --- | --- |
| `name` | Package name (may contain `-`, `.` or `+`) |
| `module_name`, or CocoaPods' derived name (`lottie-ios` -> `lottie_ios`) | Product, target and `Sources/<Module>/` |
| `platforms` `ios`, `osx`/`macos`, `tvos`, `watchos`, `visionos` | `platforms: [.iOS("15.0"), .macOS("12.0"), ...]`, fixed order, `"15"` written as `"15.0"` |
| `source_files` minus `exclude_files` | The selected `.swift` files, copied with their relative paths |
| `resources`, `resource_bundles` | `.copy` resources in the target's single bundle (`Bundle.module`); merged bundles get a warning |
| `frameworks`, `libraries` (root and selected subspecs) | `linkerSettings: [.linkedFramework(...), .linkedLibrary(...)]` |
| `subspecs`, `default_subspecs`, same-pod `dependencies` | Which specs are selected; the selection compiles as one module |
| `swift_version(s)`, `static_framework`, `testspecs`, `appspecs`, `preserve_paths` | Warning only; not carried over |
| Anything else | Blocker with a remediation (see below) |

See the [conversion gallery](Fixtures/Conversions/README.md) for 22 recorded podspec ->
`Package.swift` conversions, convertible and refused, each checked by the test suite.

## Supported subset

A Swift-only pod for any mix of Apple platforms, with one level of subspecs, root/default
selection, optional explicit selection where there are no root file/resource/dependency
declarations, and same-pod subspec dependencies that are unpinned or pinned to the root version
(`"1.0.0"` or `"= 1.0.0"`, as `s.version.to_s` exports it). With no default, root selection
includes all top-level subspecs. Selected sources form one Swift module.

File patterns follow CocoaPods' matching: `*` inside a segment (`*.swift`, `*Tests.swift`),
`**/` for any depth, non-nested braces (`*.{h,m,swift}`), case-insensitive names, and a
trailing `**` that behaves like `*`. A plain directory in `source_files` (`Sources/Kit` or
`Sources/Kit/`) selects only its own top-level source files, as CocoaPods does; a warning says
so. Alternatives that match nothing are fine as long as the whole pattern matches something.

**Equal dependency closures do not prove equal source files.** In a CocoaPods 1.16.2
fixture, root and explicit-child consumers each resolved to Core and UI, but only the root
consumer's pod target compiled the root source. This prototype conservatively blocks an
explicit-only selection with root content (`E_EXPLICIT_ROOT_CONTENT`), and blocks different
effective subspec sets across consumers. The positive demo has two root/default consumers,
three Swift files, one text resource, and an unselected Extras subspec.

Unsupported declarations are blockers, including mixed languages, vendored binaries,
custom xcconfig, compiler flags, weak frameworks, script phases, prepare commands, nested
subspecs, unknown attributes, external dependencies, per-subspec platforms and platform-scoped
blocks (`ios`, `osx`, ...). Asset catalogs, resource directories, storyboards, xibs and
localisations are out of scope. Supported resources are inert files (text and data, images
including `@2x`/`@3x`, fonts, audio, video, certificates and `PrivacyInfo.xcprivacy`) without
colliding basenames. `.copy` stages them in SwiftPM's resource bundle; the tool does not
rewrite legacy bundle lookups. The demo uses `Bundle.module` on SwiftPM and `Bundle.main` on
CocoaPods.

## Safety

Input is JSON, not Ruby. The CLI never builds, fetches packages, evaluates a podspec or runs
any code found in inputs. [CocoaPods' `pod ipc spec`](https://github.com/CocoaPods/CocoaPods/blob/master/lib/cocoapods/command/ipc/spec.rb)
is an optional export only for podspec Ruby you have independently reviewed and trust.

Use a static trusted checkout and review the generated manifest and Swift sources before
building. Paths are restricted to relative names made of `[A-Za-z0-9._+@-]` and bounded
`*`, `**/` and brace patterns. Symlinks in selected paths, path traversal and unsafe names are rejected. The
tool limits selected files, inspected paths and bytes; it checks file metadata around reads
and rechecks the podspec before finalizing. These checks are not a sandbox for attacker-
controlled or concurrently modified filesystems. No general Ruby or CocoaPods equivalence,
Xcode auto-apply, Flutter, Capacitor or XcodeProj integration is claimed.

## Reproduce the fixture checks

```sh
Scripts/verify.sh                     # unit tests, real CLI, manifest checks, resource smoke test,
                                      # and a replay of every conversion in Fixtures/Conversions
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

MIT; see [LICENSE](LICENSE).
