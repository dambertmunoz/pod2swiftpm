# Changelog

## 0.1.0 (unreleased)

First public version.

### Fixed

- A `**/` pattern followed by a literal folder (`Sources/**/Internal/*.swift`) no longer
  raises `E_PATH_MISSING` for every directory that lacks that folder.
- File names with `@` (`icon@2x.png`) are accepted.
- Same-pod dependencies pinned the way `s.version.to_s` exports them (`"1.0.0"`, without `=`)
  are accepted.
- A resource glob that matches a folder (`Assets/*`) is now refused instead of silently
  skipping the folder that CocoaPods would copy.
- An unrelated symlinked file under `**` (a linked `README.md` next to Swift files) no longer
  blocks; a symlinked directory, or a link the pattern selects, still does.
- Two patterns naming one file in different letter case are refused by `plan`
  (`E_PATH_CASE_COLLISION`) instead of `generate` failing mid-copy.
- Names read from the source tree that fall outside the safe grammar are printed as
  `<unsafe-name>` in diagnostics.

### Added

- Brace patterns (`*.{h,m,swift}`), `*` anywhere in a segment (`*Tests.swift`), a trailing
  `**`, and case-insensitive matching, following CocoaPods.
- Directories in `source_files` (`Sources/Kit/`) select their own top-level source files, as
  in CocoaPods, with a warning.
- `exclude_files`.
- macOS, tvOS, watchOS and visionOS deployment targets next to iOS.
- `frameworks` and `libraries` as `linkerSettings`.
- `module_name`, and pod names with `-`, `.` or `+` (module derived like CocoaPods).
- `resource_bundles` merged into the module bundle, with a warning.
- More inert resource types: fonts, audio, video, `webp`/`heic`, certificates and
  `PrivacyInfo.xcprivacy`.
- Warnings instead of blockers for `testspecs`, `appspecs`, `preserve_paths` and
  `prefix_header_file: false`.
- `pod2swiftpm --version`.
- `Fixtures/Conversions`: 22 recorded podspec -> `Package.swift` conversions replayed by the
  tests and by `Scripts/verify.sh`.

### Changed

- Plan JSON: `pod.platforms` replaces `pod.iosDeployment`; `swiftPackage` gains
  `linkedFrameworks` and `linkedLibraries`; graph nodes list `excludePatterns`,
  `resourceBundlePatterns`, `frameworks` and `libraries`.
- `E_SOURCE_DIRECTORY` is gone (directories are expanded instead); an invalid root `name` is
  `E_SPEC_INVALID`, and `E_MODULE_NAME` is about `module_name`.
