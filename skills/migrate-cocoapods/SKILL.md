---
name: migrate-cocoapods
description: Migrate an iOS or macOS app from CocoaPods to Swift Package Manager with pod2swiftpm. Use when the user wants to remove CocoaPods, convert pods or a Podfile to Swift packages, or asks what is blocking a SwiftPM migration.
---

# Migrate CocoaPods to Swift Package Manager

pod2swiftpm (https://github.com/dambertmunoz/pod2swiftpm) reads `Podfile.lock` and `Pods/`
and writes Swift packages. It never runs Ruby, fetches anything or edits the Xcode project.

## Steps

1. Find the folder with `Podfile.lock` (often `ios/`). Check that `pod2swiftpm` is installed
   (`pod2swiftpm --version`); if not, build it: `git clone https://github.com/dambertmunoz/pod2swiftpm.git`,
   then `swift build -c release` and use `.build/release/pod2swiftpm`.
2. Dry run: `pod2swiftpm migrate --project <dir> --json`. Read `status`, `pods[].action`,
   `pods[].diagnostics` and `nextSteps`.
3. If `E_PODS_NOT_INSTALLED` or `E_PODS_OUT_OF_SYNC`: ask the user to run `pod install`, then
   repeat.
4. Fix blockers, re-running the dry run after each change:
   - For a pod whose repository (`swiftPMCandidate`) ships a `Package.swift`, add a map entry
     after reading that `Package.swift` for the exact product name:
     `{"dependencies": {"Pod": {"url": "https://github.com/org/repo.git", "product": "Name"}}}`,
     then pass `--map <file>`.
   - `E_PODSPEC_RUBY`: show the user the `pod ipc spec` command from `nextSteps` and run it
     only with their approval (it executes the podspec's Ruby); then pass `--podspec-dir`.
   - Otherwise follow each diagnostic's `remediation`, or leave the pod on CocoaPods and
     say why.
5. Write: `pod2swiftpm migrate --project <dir> --out <dir>/SwiftPackages` (add
   `--allow-partial` if some pods must stay on CocoaPods for now).
6. Verify each package: `swift package --package-path <out>/<Pod> dump-package`.
7. Report to the user: the summary counts, the Xcode steps from `nextSteps` (add the local
   package `<out>/AppDependencies`, link its product, remove migrated pods from the Podfile),
   and the warnings worth a look (`W_RESOURCE_BUNDLE_MERGED`, `W_APP_TARGET_SETTINGS`,
   `W_SHARED_WITH_MAPPED`).

Don't edit `Pods/` or `project.pbxproj`. Don't build the whole app unless the user asks;
`dump-package` and the dry run are the cheap checks.
