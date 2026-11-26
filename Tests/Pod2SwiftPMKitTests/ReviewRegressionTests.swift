import XCTest
@testable import Pod2SwiftPMKit

/// One test per finding of the independent review of the second pass.
final class ReviewRegressionTests: XCTestCase {

    private func spec(_ extra: [String: Any]) -> [String: Any] {
        var s: [String: Any] = ["name": "Kit", "version": "2.0.0", "platforms": ["ios": "15.0"]]
        for (k, v) in extra { s[k] = v }
        return s
    }

    private func link(_ s: Scratch, _ rel: String, _ target: String) throws {
        let url = s.src.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: target)
    }

    /// A chain of links that is harmless as text but leaves the bundle once the inner link is
    /// followed (the reviewer's probe reached /etc/hosts).
    func testSymlinkChainCannotEscapeTheXcframework() throws {
        let s = try Scratch()
        try s.write("A.swift")
        try s.write("F.xcframework/Info.plist", "<plist/>")
        try s.write("F.xcframework/x/keep.txt", "x")
        try link(s, "F.xcframework/x/S", "..")
        let hops = Array(repeating: "x/S", count: 15).joined(separator: "/")
        let ups = Array(repeating: "..", count: 30).joined(separator: "/")
        try link(s, "F.xcframework/L", "\(hops)/\(ups)/etc/hosts")
        let plan = try s.plan(spec: spec(["source_files": "A.swift", "vendored_frameworks": "F.xcframework"]))
        XCTAssertEqual(diagnostics(plan, "E_SYMLINK").map { $0.message }, ["'F.xcframework/L' points outside its .xcframework"])

        let links = ["F.xcframework/x/S": ".."]
        XCTAssertNil(PathRules.resolveLink("x/S/../../etc", from: "F.xcframework/L", within: "F.xcframework", links: links))
        XCTAssertEqual(PathRules.resolveLink("x/S/x/keep.txt", from: "F.xcframework/L", within: "F.xcframework", links: links),
                       "F.xcframework/x/keep.txt", "a chain that stays inside is fine")
        XCTAssertNil(PathRules.resolveLink("a", from: "F.xcframework/a", within: "F.xcframework", links: ["F.xcframework/a": "a"]),
                     "a self-referencing link is refused")
    }

    func testNothingIsStagedBelowALinkEvenWhenCaseDiffers() {
        XCTAssertEqual(PathRules.entriesBelowLinks(["B/F.xcframework/s/foo", "B/F.xcframework/S", "B/F.xcframework/t/foo"],
                                                   links: ["B/F.xcframework/S"]),
                       ["B/F.xcframework/s/foo"])
    }

    func testDebugOnlyLinksStayDebugOnly() throws {
        let s = try Scratch()
        try s.write("A.swift")
        let plan = try s.plan(spec: spec(["source_files": "A.swift",
                                          "pod_target_xcconfig": ["OTHER_LDFLAGS[config=Debug]": "-framework FLEXDebugOnly -lsqlite3"]]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        let manifest = try Generator.renderManifest(for: plan)
        XCTAssertTrue(manifest.contains(".linkedFramework(\"FLEXDebugOnly\", .when(configuration: .debug))"), manifest)
        XCTAssertTrue(manifest.contains(".linkedLibrary(\"sqlite3\", .when(configuration: .debug))"), manifest)
    }

    func testSimulatorOrDeviceOnlySettingsBlock() {
        let (_, sim) = parseSpec(rootSpec(["pod_target_xcconfig": ["GCC_PREPROCESSOR_DEFINITIONS[sdk=iphonesimulator*]": "SIMULATOR=1"]]))
        XCTAssertEqual(blockerCodes(sim), ["E_CUSTOM_XCCONFIG"])
        let (pod, both) = parseSpec(rootSpec(["pod_target_xcconfig": ["GCC_PREPROCESSOR_DEFINITIONS[sdk=iphone*]": "ANY_IOS=1"]]))
        XCTAssertEqual(blockerCodes(both), [])
        XCTAssertEqual(pod?.root.cDefines.first?.platform, nil, "the pod only targets iOS, so no condition is needed")
    }

    func testWrapperReExportsAPlatformOnlyBinaryConditionally() throws {
        let s = try Scratch()
        try s.write("Beam.xcframework/Info.plist", "<plist/>")
        try s.write("Beam.xcframework/ios-arm64/Beam.framework/Beam", "binary")
        let options = try s.options(spec: spec(["platforms": ["ios": "15.0", "osx": "12.0"], "frameworks": "Security",
                                                "ios": ["vendored_frameworks": "Beam.xcframework"]]))
        let out = s.dir.appendingPathComponent("Out")
        let plan = try Generator.stage(options, outPath: out.path)
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        let exports = try String(contentsOf: out.appendingPathComponent("Sources/KitWrapper/_Pod2SwiftPMExports.swift"), encoding: .utf8)
        XCTAssertTrue(exports.contains("#if canImport(Beam)\n@_exported import Beam\n#endif\n"), exports)
        XCTAssertTrue(try String(contentsOf: out.appendingPathComponent("Package.swift"), encoding: .utf8)
            .contains(".target(name: \"Beam\", condition: .when(platforms: [.iOS]))"))
    }

    func testPackagesThatShareAnIdentityAreRefusedDeterministically() throws {
        let s = try Scratch()
        try s.write("A.swift")
        let map = s.dir.appendingPathComponent("map.json")
        try Data(#"""
        {"dependencies": {
          "One": {"url": "https://a.example.invalid/kit.git", "product": "One", "from": "1.0.0"},
          "Two": {"url": "https://b.example.invalid/kit.git", "product": "Two", "from": "1.0.0"}
        }}
        """#.utf8).write(to: map)
        var options = try s.options(spec: spec(["source_files": "A.swift", "dependencies": ["One": [], "Two": []]]))
        options.dependencyMapPath = map.path
        let first = try PlanEncoder.encode(Planner.plan(options))
        for _ in 0..<5 { XCTAssertEqual(try PlanEncoder.encode(Planner.plan(options)), first) }
        XCTAssertEqual(codes(try Planner.plan(options)), ["E_DEPENDENCY_CONFLICT"])
    }

    func testSubspecNamedLikeThePod() throws {
        let s = try Scratch()
        try s.write("Inner/Inner.swift")
        let base = spec(["default_subspecs": ["Kit"], "subspecs": [["name": "Kit", "source_files": "Inner/*.swift"]]])
        let plan = try s.plan(spec: base)
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.selectedSubspecs, ["Kit", "Kit/Kit"])

        let explicit = try s.plan(spec: base, subspecs: ["Kit"])
        XCTAssertEqual(explicit.selectedSubspecs, ["Kit", "Kit/Kit"])
        XCTAssertEqual(diagnostics(explicit, "W_AMBIGUOUS_SUBSPEC_NAME").count, 1)
    }

    func testRawPodspecTextIsNotEchoed() throws {
        let weird = "attr\u{1b}[31m é\"quoted\""
        let (_, diags) = parseSpec(rootSpec([weird: true, "swift_versions": ["3.0\u{7}"]]))
        XCTAssertEqual(blockerCodes(diags), ["E_SPEC_UNSUPPORTED_ATTRIBUTE"])
        let text = diags.map { "\($0.subject) \($0.message)" }.joined(separator: "\n")
        XCTAssertFalse(text.contains("\u{1b}") || text.contains("é") || text.contains("\u{7}"), text)
        XCTAssertTrue(text.contains("<unsupported-value>"))
    }

    func testVersionsSwiftPMCannotParseAreRefused() {
        XCTAssertNil(DependencyMap.normalizedVersion("+1.2"))
        XCTAssertNil(DependencyMap.normalizedVersion("1.2.0-beta_1"))
        XCTAssertNil(DependencyMap.normalizedVersion("1.2.0-"))
        XCTAssertEqual(DependencyMap.normalizedVersion("1.2.0-rc.1"), "1.2.0-rc.1")
        XCTAssertEqual(DependencyMap.normalizedVersion("2"), "2.0.0")
    }
}
