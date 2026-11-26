# Migration gallery

Each folder is one recorded `pod2swiftpm migrate` run over a synthetic CocoaPods project, as it
looks after `pod install`:

- `project/`: `Podfile.lock`, and `Pods/` with `Manifest.lock`, the pods' files, `Local Podspecs/`
  and a trimmed `Pods.xcodeproj` (only its deployment targets are read)
- `repos/`: spec repos, laid out like `~/.cocoapods/repos` (trunk is sharded by md5)
- `args.txt` (optional): extra arguments, one per line
- `expected/report.json` and `expected/summary.txt`: the dry run, with `--json` and without
- `expected/written.txt` and `expected/packages/`: every file `--out` writes and each generated
  `Package.swift` (not for blocked cases)

`MigrationFixtureTests` replays every case and fails on any difference; `Scripts/verify.sh`
replays them with the built binary, evaluates every generated manifest, and compiles case 01.

To reproduce one case by hand:

```sh
cd Fixtures/Migrations/01-app-with-every-pod-source
swift run --package-path ../../.. pod2swiftpm migrate --project project --spec-repos repos
```

After an intended behavior change, re-record and review the diff:

```sh
POD2SWIFTPM_RECORD=1 swift test --filter MigrationFixtureTests
git diff Fixtures/Migrations
```

| Case | Project | What the migration shows |
| --- | --- | --- |
| [01-app-with-every-pod-source](01-app-with-every-pod-source/) | A trunk Swift pod, a trunk pod with subspecs and a resource bundle, an Objective-C pod from `:git` (`*.[hm]`, an `@"..."` define, a `$(PODS_TARGET_SRCROOT)` header search path) and a `:path` development pod that needs all three | Four packages wired to each other with `.package(path:)`, deployment targets raised to the app's, the umbrella package; `verify.sh` compiles it all |
| [02-known-and-mapped-packages](02-known-and-mapped-packages/) | Alamofire and Firebase (official Swift packages), a pod mapped with `--map`, a company pod from a private, unsharded spec repo | Known and mapped pods become `.package(url:)` at the version in Podfile.lock; their own dependencies are skipped; only the company pod is converted |
| [03-partial-with-blockers](03-partial-with-blockers/) | A static library pod, a pod that needs it, a pod with only a Ruby podspec, a pod with no podspec, a podspec that differs from SPEC CHECKSUMS, and one clean pod; `--allow-partial` | Each blocker with its fix, the export command for the Ruby podspec, the waiting pod, a checksum warning, and the clean pod staged on its own |
