# AGENTS.md

Guidance for AI coding agents (Claude Code, Codex, Cursor, Copilot and others). Part 1 is for
agents migrating an app with pod2swiftpm; part 2 is for agents changing this repository.

## 1. Migrating an app from CocoaPods to Swift Package Manager

pod2swiftpm reads `Podfile.lock` and `Pods/` (after `pod install`) and writes Swift packages.
It never runs Ruby, never fetches anything and never edits the Xcode project, the Podfile or
`Pods/`. Every run is deterministic, so you can loop on it.

### The loop

1. **Install.** `pod install` must have run: `Pods/Manifest.lock` must equal `Podfile.lock`.
   If `E_PODS_NOT_INSTALLED` or `E_PODS_OUT_OF_SYNC` appears, run `pod install` (or ask the
   user to) and start again.
2. **Dry run.** In the folder with `Podfile.lock`:
   `pod2swiftpm migrate --json > /tmp/migration.json`. Exit `0` means every pod converts or maps,
   and `1` means something is blocked (nothing is ever written without `--out`).
3. **Read the report** (`schema: pod2swiftpm.migration/1`):
   - `status`: `ok`, `partial` (some pods blocked) or `blocked`.
   - `pods[]`: `name`, `version`, `action` (`convert`, `map`, `skip`, `blocked`), `reason`,
     `blockedBy` (blocked pods it needs), `swiftPMCandidate` (the pod's public repository) and
     `diagnostics[]` (`severity`, `code`, `subject`, `message`, `remediation`).
   - `nextSteps[]`: what to do next, in order. Prefer these over guessing.
4. **Fix and re-run**, cheapest first:
   - A blocked or converted pod whose repository already ships a `Package.swift`: add it to a
     map file and pass `--map map.json`:
     `{"dependencies": {"PodName": {"url": "https://github.com/org/repo.git", "product": "ProductName"}}}`.
     Check the product name in that repository's `Package.swift`; don't guess it.
   - `E_PODSPEC_RUBY`: the spec repo only has a Ruby podspec. Run the `pod ipc spec ...` command
     from `nextSteps` (it runs that podspec's Ruby, so only for a podspec the user trusts),
     then pass `--podspec-dir podspecs`.
   - `E_DEPENDENCY_BLOCKED`: fix the pod named in `blockedBy` first.
   - Anything else: follow the diagnostic's `remediation`. If the fix needs the pod's source
     changed (a custom module map, Objective-C that imports `<Module>-Swift.h`), say so and
     keep that pod on CocoaPods.
   - Big app? Migrate in steps with `--pod Name` (that pod and what it needs).
5. **Write**: `pod2swiftpm migrate --out SwiftPackages` (add `--allow-partial` to stage what
   converts while blocked pods stay on CocoaPods). The folder must not exist yet. It gets one
   package per converted pod, the umbrella package (`AppDependencies/`), `MIGRATION.md` and
   `migration.json`.
6. **Check**: `swift package --package-path SwiftPackages/<Pod> dump-package` for each
   package evaluates the manifests without building.
7. **Hand over the Xcode steps** from `nextSteps`/`MIGRATION.md`: add the local package
   `SwiftPackages/AppDependencies`, link its product to the listed targets, remove the
   migrated pods from the Podfile (or `pod deintegrate` when none remain), and build. An agent
   without Xcode access should list these for the user instead of editing `project.pbxproj`.

### Rules of thumb

- Never edit files under `Pods/`; they are CocoaPods' and get overwritten.
- Don't pass `--no-known-packages` unless the user wants converted copies of Firebase,
  Alamofire and the other known pods; their official packages are better.
- Warnings never block. Still mention `W_RESOURCE_BUNDLE_MERGED` (code that opens a named
  `.bundle` must use `Bundle.module`), `W_APP_TARGET_SETTINGS` (build settings to add to the
  app target) and `W_SHARED_WITH_MAPPED` (possible duplicate library).
- Flutter (`W_FLUTTER_PROJECT`) and React Native (`W_REACT_NATIVE_PROJECT`) manage their own
  pods; migrate only the app's own native pods there, with `--pod`.

## 2. Working on this repository

- Swift 5.9, no dependencies. Library in `Sources/Pod2SwiftPMKit`, CLI entry in
  `Sources/pod2swiftpm-cli`.
  - `Podspec.swift` parses podspecs;
  - `Collector.swift` matches files;
  - `Planner.swift` decides targets;
  - `Generator.swift` renders and stages a package;
  - `Lockfile.swift` and `Migration.swift` (with `KnownPackages.swift` and `MigrationText.swift`) are `migrate`.
- Test: `swift test`. Full check before a pull request: `Scripts/verify.sh`. It replays every
  fixture with the built binary, evaluates every manifest and compiles some.
- Golden fixtures: `Fixtures/Conversions/` (one podspec each) and `Fixtures/Migrations/` (a
  whole project each). After an intended behavior change, re-record with
  `POD2SWIFTPM_RECORD=1 swift test` and review `git diff Fixtures` line by line.
- Every diagnostic code needs a remediation in `Diagnostics.swift`; the fixture tests fail on
  the default text. Blockers are `E_*`, warnings `W_*`.
- Fixtures are synthetic: never copy code from real pods. Use `example.invalid` URLs.
- Never echo raw podspec text in messages: go through `PathRules.printableToken` or
  `PathRules.printable`. Every value that reaches a manifest is re-validated in `Generator`.
- Write all code, comments and messages in English, and keep output deterministic (sort
  everything that comes from a dictionary or a directory listing).
- Before adding a pod to `KnownPackages.swift`, check its product names in its repository's
  `Package.swift`, and check that the package is tagged with the same versions as the pod.
