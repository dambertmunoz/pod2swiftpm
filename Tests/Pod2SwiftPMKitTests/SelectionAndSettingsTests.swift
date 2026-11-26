import XCTest
@testable import Pod2SwiftPMKit

/// Nested subspecs, merged consumers, selection-scoped diagnostics, platform blocks and
/// build settings (xcconfig, compiler_flags, swift_versions).
final class SelectionAndSettingsTests: XCTestCase {

    private func spec(_ extra: [String: Any]) -> [String: Any] {
        var s: [String: Any] = ["name": "Kit", "version": "2.0.0", "platforms": ["ios": "15.0"]]
        for (k, v) in extra { s[k] = v }
        return s
    }

    // MARK: Selection

    func testNestedSubspecDefaultsAndAncestors() throws {
        let s = try Scratch()
        for n in ["Core", "Storage", "Sync", "UI"] { try s.write("\(n)/\(n).swift") }
        let base = spec(["subspecs": [
            ["name": "Core", "source_files": "Core/*.swift", "default_subspecs": "Storage",
             "subspecs": [["name": "Storage", "source_files": "Storage/*.swift"], ["name": "Sync", "source_files": "Sync/*.swift"]]],
            ["name": "UI", "source_files": "UI/*.swift"],
        ]])
        let core = try s.plan(spec: base, subspecs: ["Core"])
        XCTAssertEqual(core.selectedSubspecs, ["Kit", "Kit/Core", "Kit/Core/Storage"])

        let deep = try s.plan(spec: base, subspecs: ["Core/Sync"])
        XCTAssertEqual(codes(deep), ["E_EXPLICIT_ROOT_CONTENT"], "Core has files of its own but is only an ancestor of Sync")

        let both = try s.plan(spec: base, subspecs: ["Core", "Core/Sync"])
        XCTAssertEqual(both.status, "ok", "\(both.diagnostics)")
        XCTAssertEqual(both.sources, ["Core/Core.swift", "Storage/Storage.swift", "Sync/Sync.swift"])
    }

    func testAncestorDependenciesAreInherited() throws {
        let s = try Scratch()
        try s.write("Core/Core.swift")
        try s.write("UI/UI.swift")
        let plan = try s.plan(spec: spec([
            "dependencies": ["Kit/Core": []],
            "subspecs": [["name": "Core", "source_files": "Core/*.swift"], ["name": "UI", "source_files": "UI/*.swift"]],
        ]), subspecs: ["UI"])
        XCTAssertEqual(plan.status, "ok", "the root has no files, only a dependency every subspec inherits: \(plan.diagnostics)")
        XCTAssertEqual(plan.selectedSubspecs, ["Kit", "Kit/Core", "Kit/UI"])
    }

    func testMergedConsumersActivateTheRootForEveryone() throws {
        let s = try Scratch()
        try s.write("Root.swift")
        try s.write("Core/Core.swift")
        try s.write("Extras/Extras.swift")
        let base = spec(["source_files": "Root.swift", "default_subspecs": "Core", "subspecs": [
            ["name": "Core", "source_files": "Core/*.swift"], ["name": "Extras", "source_files": "Extras/*.swift"],
        ]])
        let consumers = #"{"consumers":[{"target":"App"},{"target":"Widget","subspecs":["Extras"]}]}"#
        XCTAssertTrue(codes(try s.plan(spec: base, consumers: consumers)).contains("E_SUBSPEC_MISMATCH"))

        var options = try s.options(spec: base, consumers: consumers)
        options.mergeConsumers = true
        let merged = try Planner.plan(options)
        XCTAssertEqual(merged.status, "ok", "\(merged.diagnostics)")
        XCTAssertEqual(merged.sources, ["Core/Core.swift", "Extras/Extras.swift", "Root.swift"])
        // Widget only inherits from the root, yet the merged package compiles the root's own files.
        XCTAssertEqual(merged.consumers.map { $0.extraSubspecs }, [["Kit/Extras"], ["Kit", "Kit/Core"]])
        XCTAssertTrue(merged.consumers.allSatisfy { $0.matchesStagedPackage })
    }

    func testProblemsInUnselectedSubspecsOnlyWarn() throws {
        let s = try Scratch()
        try s.write("Core/Core.swift")
        let base = spec(["default_subspecs": "Core", "subspecs": [
            ["name": "Core", "source_files": "Core/*.swift"],
            ["name": "Legacy", "prepare_command": "make", "dependencies": ["OldNet": ["~> 1.0"], "Kit/Ghost": []]],
        ]])
        let plan = try s.plan(spec: base)
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(diagnostics(plan, "W_UNSELECTED_SUBSPEC_SKIPPED").map { $0.message },
                       ["not selected, so its 2 unsupported declaration(s) do not block: E_PREPARE_COMMAND, E_UNKNOWN_SUBSPEC"])
        let selected = try s.plan(spec: base, subspecs: ["Legacy"])
        XCTAssertEqual(Set(codes(selected)), ["E_PREPARE_COMMAND", "E_UNKNOWN_SUBSPEC", "E_EXTERNAL_DEPENDENCY", "E_NO_SOURCES"])
    }

    // MARK: Platforms

    func testPlatformBlocks() throws {
        let s = try Scratch()
        try s.write("Shared/A.swift")
        try s.write("iOS/Touch.swift")
        let single = try s.plan(spec: spec(["source_files": "Shared/*.swift", "ios": ["source_files": "iOS/*.swift", "frameworks": "UIKit"]]))
        XCTAssertEqual(single.status, "ok", "\(single.diagnostics)")
        XCTAssertEqual(single.sources, ["Shared/A.swift", "iOS/Touch.swift"], "with one platform the block simply applies")
        XCTAssertEqual(mainTarget(single)?.linkerSettings.first?.platforms, nil)

        let multi = try s.plan(spec: spec(["platforms": ["ios": "15.0", "tvos": "15.0"], "source_files": "Shared/*.swift",
                                            "ios": ["frameworks": ["UIKit"], "libraries": "z"], "tvos": ["frameworks": "UIKit"]]))
        XCTAssertEqual(multi.status, "ok", "\(multi.diagnostics)")
        XCTAssertEqual(mainTarget(multi)?.linkerSettings.map { "\($0.name):\($0.platforms ?? [])" }, ["UIKit:[\"ios\"]", "UIKit:[\"tvos\"]", "z:[\"ios\"]"])

        let unconditional = try s.plan(spec: spec(["platforms": ["ios": "15.0", "tvos": "15.0"], "source_files": "Shared/*.swift",
                                                    "frameworks": "UIKit", "ios": ["frameworks": "UIKit"]]))
        XCTAssertEqual(mainTarget(unconditional)?.linkerSettings.map { $0.platforms == nil }, [true], "an unconditional link wins")
    }

    func testSubspecPlatformsRaiseOrNarrow() throws {
        let s = try Scratch()
        try s.write("A.swift")
        try s.write("W/W.swift")
        let plan = try s.plan(spec: spec(["platforms": ["ios": "15.0", "osx": "12.0"], "source_files": "A.swift",
                                          "subspecs": [["name": "Widgets", "source_files": "W/*.swift", "platforms": ["ios": "16.4"]]]]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.swiftPackage?.platforms, ["ios": "16.4", "osx": "12.0"])
        XCTAssertEqual(diagnostics(plan, "W_PLATFORM_RAISED").count, 1)
        XCTAssertEqual(diagnostics(plan, "W_PLATFORM_NARROWED").map { $0.message },
                       ["the subspec omits osx; SwiftPM cannot stop consumers on those platforms"])
        XCTAssertTrue(PlatformMap.isNewer("13.1", than: "13"))
        XCTAssertFalse(PlatformMap.isNewer("13.0", than: "13"))
    }

    // MARK: Build settings

    func testSwiftLanguageModes() {
        let cases: [(String, String?)] = [("4", "4"), ("4.0", "4"), ("4.2", "4.2"), ("5", "5"), ("5.9", "5"), ("6.0", "6"),
                                          ("3.0", nil), ("7", nil), ("5.x", nil), ("", nil)]
        for (input, expected) in cases {
            XCTAssertEqual(BuildSettings.swiftLanguageMode(input), expected, input)
        }
    }

    func testXcconfigKeyQualifiers() {
        XCTAssertEqual(BuildSettings.splitKey("OTHER_SWIFT_FLAGS")?.key, "OTHER_SWIFT_FLAGS")
        XCTAssertEqual(BuildSettings.splitKey("A[config=Debug]")?.configuration, "debug")
        XCTAssertEqual(BuildSettings.splitKey("A[sdk=iphone*]")?.platform, "ios", "covers device and simulator")
        XCTAssertNil(BuildSettings.splitKey("A[sdk=iphonesimulator*]"), "simulator-only has no SwiftPM condition")
        XCTAssertNil(BuildSettings.splitKey("A[sdk=iphoneos*]"), "device-only has no SwiftPM condition")
        XCTAssertNil(BuildSettings.splitKey("A[sdk=iphoneos17.0]"), "a versioned SDK is not a platform")
        XCTAssertEqual(BuildSettings.splitKey("A[sdk=macosx*][config=Release]")?.platform, "osx")
        XCTAssertNil(BuildSettings.splitKey("A[config=Staging]"), "custom configurations have no SwiftPM condition")
        XCTAssertNil(BuildSettings.splitKey("A[arch=arm64]"))
        XCTAssertNil(BuildSettings.splitKey("A[sdk=android*]"))
    }

    func testXcconfigValues() {
        let (pod, diags) = parseSpec(rootSpec(["platforms": ["ios": "15.0", "osx": "12.0"], "pod_target_xcconfig": [
            "OTHER_SWIFT_FLAGS": "$(inherited) -DFAST -D SAFE",
            "SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=iphone*]": "TOUCH",
            "GCC_PREPROCESSOR_DEFINITIONS[config=Debug]": "LEVEL=2 TRACE",
            "OTHER_LDFLAGS": "-framework Network -weak_framework Combine -l sqlite3 -lz -ObjC",
            "OTHER_CFLAGS": "-Wno-deprecated -DCFLAG",
            "CLANG_CXX_LANGUAGE_STANDARD": "gnu++17",
            "GCC_C_LANGUAGE_STANDARD": "gnu11",
            "SWIFT_VERSION": "5.0",
            "CLANG_WARN_STRICT_PROTOTYPES": "YES",
        ]]))
        XCTAssertEqual(blockerCodes(diags), [])
        let root = pod?.root
        XCTAssertEqual(root?.swiftDefines.map { "\($0.name)|\($0.platform ?? "")" }.sorted(), ["FAST|", "SAFE|", "TOUCH|ios"])
        XCTAssertEqual(root?.cDefines.map { "\($0.name)=\($0.value ?? "")|\($0.configuration ?? "")" }.sorted(),
                       ["CFLAG=|", "LEVEL=2|debug", "TRACE=|debug"])
        XCTAssertEqual(root?.frameworks.map { $0.name }, ["Network", "Combine"])
        XCTAssertEqual(root?.libraries.map { $0.name }, ["sqlite3", "z"])
        XCTAssertEqual(root?.cxxLanguageStandard, "gnucxx17")
        XCTAssertEqual(root?.cLanguageStandard, "gnu11")
        XCTAssertEqual(root?.swiftVersions, ["5"])
        XCTAssertEqual(Set(warningCodes(diags)), ["W_WEAK_FRAMEWORK_LINKED", "W_XCCONFIG_IGNORED"])

        let refused: [[String: Any]] = [
            ["OTHER_SWIFT_FLAGS": "-Xfrontend"],
            ["OTHER_SWIFT_FLAGS": "-DVALUE=1"],                 // Swift conditions take no value
            ["GCC_PREPROCESSOR_DEFINITIONS": "NAME=\"two words\""],
            ["GCC_PREPROCESSOR_DEFINITIONS": "NAME=$(VERSION)"],
            ["HEADER_SEARCH_PATHS": "include"],
            ["HEADER_SEARCH_PATHS": "$(PODS_ROOT)/Headers/Public"],
            ["CLANG_ENABLE_OBJC_ARC": "NO"],
            ["CLANG_CXX_LANGUAGE_STANDARD": "c++2b"],
            ["OTHER_SWIFT_FLAGS[config=Beta]": "-DX"],
            ["OTHER_LDFLAGS": "-force_load libX.a"],
        ]
        for xc in refused {
            let (_, d) = parseSpec(rootSpec(["pod_target_xcconfig": xc]))
            XCTAssertTrue(blockerCodes(d).allSatisfy { $0 == "E_CUSTOM_XCCONFIG" } && !blockerCodes(d).isEmpty, "\(xc): \(d)")
        }
        let (_, sdkMissing) = parseSpec(rootSpec(["pod_target_xcconfig": ["OTHER_SWIFT_FLAGS[sdk=macosx*]": "-DMAC"]]))
        XCTAssertEqual(warningCodes(sdkMissing), ["W_XCCONFIG_IGNORED"], "the pod does not declare macOS")
    }

    func testCompilerFlags() {
        let (pod, diags) = parseSpec(rootSpec(["compiler_flags": ["-DFOO=1 -Wno-unused", "-D BAR", "-fobjc-arc"]]))
        XCTAssertEqual(blockerCodes(diags), [])
        XCTAssertEqual(warningCodes(diags), ["W_COMPILER_FLAG_IGNORED"])
        XCTAssertEqual(pod?.root.cDefines.map { "\($0.name)=\($0.value ?? "")" }, ["FOO=1", "BAR="])
        XCTAssertTrue(pod?.root.hasCompilerFlags == true)
    }

    func testSettingsReachTheRightTargets() throws {
        let s = try Scratch()
        try s.write("Sources/Kit.swift")
        try s.write("Sources/Native.mm", "// C++\n")
        try s.write("Sources/Native.h", "// header\n")
        let plan = try s.plan(spec: spec([
            "source_files": "Sources/*.{swift,h,mm}",
            "compiler_flags": "-DNATIVE",
            "pod_target_xcconfig": ["OTHER_SWIFT_FLAGS": "-DSWIFTY", "CLANG_CXX_LANGUAGE_STANDARD": "c++17"],
            "swift_versions": "5.9",
        ]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        let pkg = try XCTUnwrap(plan.swiftPackage)
        let swift = try XCTUnwrap(pkg.targets.first { $0.kind == "swift" })
        let clang = try XCTUnwrap(pkg.targets.first { $0.kind == "clang" })
        XCTAssertEqual(swift.swiftSettings.map { $0.name }, ["SWIFTY"])
        XCTAssertEqual(clang.cSettings.map { $0.name }, ["NATIVE", "include/Kit"])
        XCTAssertEqual(clang.cxxSettings, clang.cSettings, "C++ files get the same definitions and search paths")
        XCTAssertEqual(pkg.cxxLanguageStandard, "cxx17")
        XCTAssertEqual(pkg.swiftLanguageVersions, ["5"])
        let manifest = try Generator.renderManifest(for: plan)
        XCTAssertTrue(manifest.contains("    cxxLanguageStandard: .cxx17\n"))
        XCTAssertTrue(manifest.contains("    swiftLanguageVersions: [.v5],\n"))
        XCTAssertTrue(manifest.contains(".define(\"NATIVE\")"))
    }
}
