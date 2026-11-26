# Changelog

## 0.1.0 (unreleased)

First public version.

### Converts

- Swift, Objective-C, C and C++ pods. Objective-C/C pods become a C-family target with public
  headers in `include/<header_dir or module>/` (`header_mappings_dir` keeps folders), private
  headers in place and header search paths. Mixed pods become `<Module>` and `<Module>ObjC`
  with a generated re-export, so Swift code compiles unchanged.
- `vendored_frameworks` (`.xcframework`) as binary targets; relative symlinks inside the
  bundle are recreated, never followed. Binary-only pods get a wrapper target only when they
  carry links, resources or dependencies.
- Dependencies on other pods through `--dependency-map`; CocoaPods requirements translate to
  `from`, `upToNextMinor`, `exact` and ranges.
- Nested subspecs (three levels), per-spec `default_subspecs`, and inherited dependencies
  and settings. `--merge-consumers` stages the union when consumers select different
  subspecs.
- All Apple platforms; platform blocks (`ios: {...}`) as `.when(platforms:)` conditions; a
  selected subspec's higher deployment target raises the package's.
- `pod_target_xcconfig`/`xcconfig` definitions, compilation conditions, links, language
  standards and `SWIFT_VERSION`, with `[config=Debug|Release]` and `[sdk=...]` conditions;
  `compiler_flags` `-D` definitions; `swift_versions` as `swiftLanguageVersions`.
- Resources: inert files and folders (`.copy`), asset catalogs, xibs, storyboards, Core Data
  models, Metal shaders and `.lproj` folders (`.process`, with `defaultLocalization`);
  `resource_bundles` merged into `Bundle.module`; `@2x`/`@3x` images, fonts, audio, video and
  `PrivacyInfo.xcprivacy`.
- CocoaPods file matching: brace patterns, `*` anywhere in a segment, case-insensitive names,
  `exclude_files`, and directories in `source_files` selecting their top-level source files.
- `module_name`, module names derived from `header_dir`, and pod names with `-`, `.` or `+`.

### Fixed during review

- A `**/` pattern followed by a literal folder no longer raises `E_PATH_MISSING` for every
  directory that lacks that folder.
- `@` in file names (`icon@2x.png`) is accepted.
- Same-pod pins written as `s.version.to_s` (`"1.0.0"`) are accepted.
- An unrelated symlinked file under `**` no longer blocks; symlinked directories still do.
- Two patterns naming one file in different letter case are refused by `plan` instead of
  `generate` failing mid-copy.
- Names read from the source tree outside the safe grammar print as `<unsafe-name>`.
- Problems inside an unselected subspec no longer block the conversion.
- Files in `source_files` without a source extension are skipped like Xcode skips them.
- Symlinks inside an `.xcframework` are resolved through the bundle's other links, so a chain
  of individually harmless links can no longer point outside it; nothing is staged below a
  link (case-insensitively), sources are opened with `O_NOFOLLOW`, and every write checks that
  its folder really resolves inside the output.
- `[sdk=iphoneos*]` or `[sdk=iphonesimulator*]` alone now blocks (SwiftPM cannot tell device
  from simulator); `[sdk=iphone*]` converts.
- `OTHER_LDFLAGS[config=Debug]` links stay Debug-only (`.when(configuration: .debug)`).
- A wrapper re-exporting a binary that exists only on some platforms uses `#if canImport`.
- Two packages with the same identity are refused, and package order no longer varies.
- A subspec named like its pod is no longer mistaken for the root.
- `--merge-consumers` reports root files a consumer receives through the union.
- Podspec keys, flags and requirements are sanitised before they appear in diagnostics.
- Versions such as `+1.2` or `1.2.0-` are refused instead of producing an unreadable manifest.

### Behaviour and limits

- Refused with a remediation: Objective-C importing the generated Swift header, per-platform
  files, `vendored_libraries` and plain `.framework`s, script phases, `prepare_command`, custom
  module maps and prefix headers, `requires_arc: false`, unmappable build settings,
  `user_target_xcconfig`, subspecs deeper than three levels, unmapped dependencies.
- Caps: 1000 source and resource files, 5 MB per file and 50 MB in total; 5000 xcframework
  files and 2 GB; a 20,000-entry traversal budget (`PlanOptions.maxVisited`).
- `pod2swiftpm --version`.
- `Fixtures/Conversions`: 34 recorded podspec -> `Package.swift` conversions, replayed by the
  tests and by `Scripts/verify.sh`, which also compiles the Objective-C cases.
