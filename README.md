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

## Try it

Swift 5.9+ and macOS 12+. Xcode and XcodeGen are needed only to build the iOS demo.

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

## Supported subset

A single iOS Swift-only pod, with one level of subspecs, root/default selection, optional explicit
selection where there are no root file/resource/dependency declarations, unpinned or exact
same-pod subspec dependencies, and simple copied resources. Swift language and static
linkage declarations get warnings; they are not carried over. With no default, root selection
includes all top-level subspecs. Selected sources form one Swift module.

**Equal dependency closures do not prove equal source files.** In a CocoaPods 1.16.2
fixture, root and explicit-child consumers each resolved to Core and UI, but only the root
consumer's pod target compiled the root source. This prototype conservatively blocks an
explicit-only selection with root content (`E_EXPLICIT_ROOT_CONTENT`), and blocks different
effective subspec sets across consumers. The positive demo has two root/default consumers,
three Swift files, one text resource, and an unselected Extras subspec.

Unsupported declarations are blockers, including mixed languages, vendored binaries,
custom xcconfig, script phases, prepare commands, nested subspecs, unknown attributes,
external dependencies and platform overrides. Assets, directories, localisations and
resource bundles are out of scope. Supported resource files are simple text/data and common
image or document types without colliding basenames. `.copy` stages them in SwiftPM's
resource bundle; the tool does not rewrite legacy bundle lookups. The demo uses
`Bundle.module` on SwiftPM and `Bundle.main` on CocoaPods.

## Safety

Input is JSON, not Ruby. The CLI never builds, fetches packages, evaluates a podspec or runs
any code found in inputs. [CocoaPods' `pod ipc spec`](https://github.com/CocoaPods/CocoaPods/blob/master/lib/cocoapods/command/ipc/spec.rb)
is an optional export only for podspec Ruby you have independently reviewed and trust.

Use a static trusted checkout and review the generated manifest and Swift sources before
building. Paths are restricted to relative literals and bounded `*`, `*.ext`, and `**`
patterns. Symlinks in selected paths, path traversal and unsafe names are rejected. The
tool limits selected files, inspected paths and bytes; it checks file metadata around reads
and rechecks the podspec before finalizing. These checks are not a sandbox for attacker-
controlled or concurrently modified filesystems. No general Ruby or CocoaPods equivalence,
Xcode auto-apply, Flutter, Capacitor or XcodeProj integration is claimed.

## Reproduce the fixture checks

```sh
Scripts/verify.sh                     # unit tests, real CLI, manifest checks, resource smoke test
Scripts/verify.sh --ios               # also builds AppA and AppB via local SwiftPM
Scripts/verify.sh --compare-cocoapods # also builds the separate legacy fixture
```

The optional CocoaPods comparison uses an empty `file://` specs repo and a trusted synthetic
Podfile only, and denies network access during `pod install`. The SwiftPM fixture has no
CocoaPods, scripts, remote packages or signing. These checks are for the included fixtures,
not arbitrary projects, devices or App Store builds.

MIT; see [LICENSE](LICENSE).
