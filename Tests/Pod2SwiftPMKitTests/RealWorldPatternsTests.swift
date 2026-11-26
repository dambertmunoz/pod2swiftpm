import XCTest
@testable import Pod2SwiftPMKit

/// Podspec shapes found when migrating real apps (Firebase, Google, RevenueCat and Flutter
/// plugin pods), each reduced to a synthetic case.
final class RealWorldPatternsTests: XCTestCase {

    private func spec(_ extra: [String: Any]) -> [String: Any] {
        var s: [String: Any] = ["name": "Kit", "version": "1.0.0", "platforms": ["ios": "15.0"]]
        for (k, v) in extra { s[k] = v }
        return s
    }

    /// Firebase's pods use `*.[hm]`.
    func testCharacterClassesInGlobs() throws {
        guard case .success(let alternatives) = PathRules.compile("Interop/**/*.[hm]") else { return XCTFail("[hm] should compile") }
        XCTAssertEqual(alternatives.count, 2)
        XCTAssertEqual(PathRules.characterClassesAsBraces("a/*.[h]"), .success("a/*.h"))
        XCTAssertFalse(PathRules.isPlainPattern("Lib/[hm]"))

        let s = try Scratch()
        try s.write("Interop/Public/KitInterop.h")
        try s.write("Interop/KitInterop.m")
        let plan = try s.plan(spec: spec(["source_files": "Interop/**/*.[hm]"]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.sources, ["Interop/KitInterop.m", "Interop/Public/KitInterop.h"])
    }

    /// PromisesObjC: `header_dir: "./"` puts headers at the include root.
    func testHeaderDirAtTheIncludeRoot() throws {
        let s = try Scratch()
        try s.write("Sources/FBLPromise.h")
        try s.write("Sources/FBLPromise.m")
        let plan = try s.plan(spec: spec(["module_name": "FBLPromises", "header_dir": "./", "source_files": "Sources/*.{h,m}"]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertTrue(plan.layout.contains { $0.to == "Sources/FBLPromises/include/FBLPromise.h" }, "\(plan.layout)")
        XCTAssertTrue(mainTarget(plan)?.cSettings.contains { $0.kind == "headerSearchPath" && $0.name == "include" } == true)
        XCTAssertNoThrow(try Generator.renderManifest(for: plan))
    }

    /// FirebaseCore, GoogleUtilities, leveldb: `HEADER_SEARCH_PATHS = "$(PODS_TARGET_SRCROOT)"`.
    func testHeaderSearchPathsInsideThePod() throws {
        let s = try Scratch()
        try s.write("Sources/Kit.m")
        try s.write("Sources/Private/KitPrivate.h")
        let plan = try s.plan(spec: spec([
            "source_files": "Sources/**/*.{h,m}",
            "pod_target_xcconfig": ["HEADER_SEARCH_PATHS": "$(inherited) \"$(PODS_TARGET_SRCROOT)\" \"${PODS_TARGET_SRCROOT}/Sources/**\""],
        ]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        let paths = mainTarget(plan)?.cSettings.filter { $0.kind == "headerSearchPath" }.map { $0.name } ?? []
        XCTAssertTrue(paths.contains(".") && paths.contains("Sources"), "\(paths)")
        XCTAssertEqual(diagnostics(plan, "W_HEADER_SEARCH_NOT_RECURSIVE").count, 1)
        XCTAssertTrue(try Generator.renderManifest(for: plan).contains(".headerSearchPath(\".\")"))

        XCTAssertNil(BuildSettings.podRelativeSearchPath("$(PODS_TARGET_SRCROOT)/../Other"))
        XCTAssertNil(BuildSettings.podRelativeSearchPath("$(PODS_ROOT)/Headers"))
        XCTAssertEqual(BuildSettings.words("a \"b c\" 'd'"), ["a", "b c", "d"])
        XCTAssertNil(BuildSettings.words("\"open"))
    }

    /// Flutter plugins and many SDKs: `LIBRARY_VERSION=\@\"6.1.2\"`, an Objective-C string.
    func testObjectiveCStringDefines() throws {
        let s = try Scratch()
        try s.write("Kit.m")
        let plan = try s.plan(spec: spec(["source_files": "Kit.m",
                                          "pod_target_xcconfig": ["GCC_PREPROCESSOR_DEFINITIONS": "$(inherited) LIBRARY_VERSION=\\@\\\"6.1.2\\\" PLAIN=1"]]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        let manifest = try Generator.renderManifest(for: plan)
        XCTAssertTrue(manifest.contains(#".define("LIBRARY_VERSION", to: "@\"6.1.2\"")"#), manifest)
        XCTAssertTrue(BuildSettings.isDefineValue("\"x\"") && !BuildSettings.isDefineValue("\"a b\"") && !BuildSettings.isDefineValue("@\""))
    }

    /// Settings SwiftPM or the app decide are dropped even with qualifiers SwiftPM cannot express.
    func testIrrelevantSettingsAreDroppedWhateverTheirQualifiers() {
        let (_, diags) = parseSpec(rootSpec(["pod_target_xcconfig": [
            "EXCLUDED_ARCHS[sdk=iphonesimulator*]": "i386",
            "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/Frameworks",
            "COMBINE_HIDPI_IMAGES": "YES",
            "LIBRARY_SEARCH_PATHS": "$(TOOLCHAIN_DIR)/usr/lib/swift/$(PLATFORM_NAME)/ $(SDKROOT)/usr/lib/swift",
            "CLANG_CXX_LIBRARY": "libc++",
        ]]))
        XCTAssertEqual(blockerCodes(diags), [], "\(diags)")
        XCTAssertEqual(warningCodes(diags).filter { $0 == "W_XCCONFIG_IGNORED" }.count, 5)

        // RevenueCat: a visionOS-device-only condition in a pod that does not target visionOS.
        let (_, vision) = parseSpec(rootSpec(["pod_target_xcconfig": ["SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=xros*]": "VISION"]]))
        XCTAssertEqual(blockerCodes(vision), [])
        XCTAssertEqual(BuildSettings.platform(forSDK: "xros*"), .partial("visionos"))
    }

    /// nanopb and leveldb set `requires_arc: false` but compile only C.
    func testRequiresArcOnlyMattersForObjectiveC() throws {
        let s = try Scratch()
        try s.write("pb.c")
        try s.write("pb.h")
        try s.write("Legacy.m")
        let c = try s.plan(spec: spec(["source_files": "pb.{c,h}", "requires_arc": false]))
        XCTAssertEqual(c.status, "ok", "\(c.diagnostics)")
        XCTAssertEqual(diagnostics(c, "W_REQUIRES_ARC_IGNORED").count, 1)
        let objc = try s.plan(spec: spec(["source_files": "Legacy.m", "requires_arc": false]))
        XCTAssertEqual(codes(objc), ["E_SPEC_UNSUPPORTED_ATTRIBUTE"])
        let list = try s.plan(spec: spec(["source_files": "Legacy.m", "requires_arc": ["Other.m"]]))
        XCTAssertEqual(codes(list), ["E_SPEC_UNSUPPORTED_ATTRIBUTE"], "a file list means the others compile without ARC")
    }

    /// An umbrella pod made only of dependencies (FirebaseFirestore from a binary distribution).
    func testPodMadeOnlyOfDependenciesGetsAWrapper() throws {
        let s = try Scratch()
        try s.mkdir("Empty")
        let map = s.dir.appendingPathComponent("map.json")
        try Data(#"{"dependencies": {"KitBinary": {"path": "../KitBinary", "product": "KitBinary"}}}"#.utf8).write(to: map)
        var options = try s.options(spec: spec(["dependencies": ["KitBinary": ["= 1.0.0"]]]))
        options.dependencyMapPath = map.path
        let plan = try Planner.plan(options)
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(mainTarget(plan)?.name, "KitWrapper")
        XCTAssertEqual(mainTarget(plan)?.exportedModules, ["KitBinary"])
        XCTAssertEqual(diagnostics(plan, "W_DEPENDENCY_WRAPPER").count, 1)

        let out = s.dir.appendingPathComponent("Out")
        let staged = try Generator.stage(options, outPath: out.path)
        XCTAssertEqual(staged.status, "ok")
        let exports = try String(contentsOf: out.appendingPathComponent("Sources/KitWrapper/\(Planner.exportsFileName)"), encoding: .utf8)
        XCTAssertTrue(exports.contains("#if canImport(KitBinary)\n@_exported import KitBinary\n#endif"), exports)

        let nothing = try s.plan(spec: spec([:]))
        XCTAssertEqual(codes(nothing), ["E_NO_SOURCES"], "no files and no dependencies is still nothing")
    }

    // MARK: Options only `migrate` sets

    func testNarrowingToTheAppsPlatforms() throws {
        let s = try Scratch()
        try s.write("Kit.swift")
        try s.write("Mac.swift")
        var options = try s.options(spec: spec([
            "platforms": ["ios": "13.0", "osx": "10.15", "tvos": "13.0"],
            "source_files": "Kit.swift",
            "osx": ["source_files": "Mac.swift", "dependencies": ["FlutterMacOS": []]],
            "subspecs": [["name": "TV", "platforms": ["tvos": "14.0"], "source_files": "Kit.swift"]],
        ]))
        XCTAssertEqual(codes(try Planner.plan(options)), ["E_EXTERNAL_DEPENDENCY", "E_PLATFORM_OVERRIDE"])
        options.projectPlatforms = ["ios"]
        let plan = try Planner.plan(options)
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.swiftPackage?.platforms, ["ios": "13.0"])
        XCTAssertEqual(diagnostics(plan, "W_PLATFORMS_NARROWED").count, 1)
        XCTAssertEqual(diagnostics(plan, "W_PLATFORM_BLOCK_UNUSED").count, 0, "blocks for dropped platforms are removed silently")
    }

    func testLenientMissingPatternsAndAppTargetSettings() throws {
        let s = try Scratch()
        try s.write("Kit.swift")
        var options = try s.options(spec: spec([
            "source_files": ["Kit.swift", "macOS/*.swift"],
            "user_target_xcconfig": ["OTHER_LDFLAGS": "-ObjC"],
            "subspecs": [["name": "Core", "source_files": "Kit.swift", "ios": ["user_target_xcconfig": ["GCC_X": "1"]]]],
        ]))
        XCTAssertEqual(Set(codes(try Planner.plan(options))), ["E_PATH_MISSING", "E_CUSTOM_XCCONFIG"])
        options.lenientMissingPaths = true
        options.userTargetSettingsAsAdvice = true
        options.subspecs = ["Kit", "Core"]
        let plan = try Planner.plan(options)
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(diagnostics(plan, "W_PATH_MISSING").count, 1)
        XCTAssertEqual(diagnostics(plan, "W_APP_TARGET_SETTINGS").map { $0.message },
                       ["the pod asks the app target for these build settings: OTHER_LDFLAGS = -ObjC",
                        "the pod asks the app target for these build settings on ios: GCC_X"])
    }

    func testFallbackAndMinimumPlatforms() throws {
        let s = try Scratch()
        try s.write("Kit.swift")
        var options = try s.options(spec: ["name": "Kit", "version": "1.0.0", "source_files": "Kit.swift"])
        XCTAssertEqual(codes(try Planner.plan(options)), ["E_PLATFORM_UNSUPPORTED"])
        options.fallbackPlatforms = ["ios": "14.0"]
        options.minimumPlatforms = ["ios": "15.0", "osx": "12.0"]
        let plan = try Planner.plan(options)
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.swiftPackage?.platforms, ["ios": "15.0"], "raised, and no platform added")
        XCTAssertEqual(diagnostics(plan, "W_PLATFORM_FROM_PROJECT").count, 1)

        let null = try s.options(spec: ["name": "Kit", "version": "1.0.0", "source_files": "Kit.swift", "platforms": ["ios": NSNull()]])
        var withFallback = null
        withFallback.fallbackPlatforms = ["ios": "13.0"]
        XCTAssertEqual(try Planner.plan(withFallback).swiftPackage?.platforms, ["ios": "13.0"])
    }
}
