import XCTest
@testable import Pod2SwiftPMKit

// MARK: - Helpers

private let repoRoot: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func fixture(_ rel: String) -> String { repoRoot.appendingPathComponent("Fixtures/" + rel).path }

private func auroraOptions(consumers: String? = "consumers.aurora.json") -> PlanOptions {
    PlanOptions(podspecPath: fixture("AuroraKit/AuroraKit.podspec.json"),
                sourceRoot: fixture("AuroraKit"),
                consumersPath: consumers.map(fixture))
}

/// A scratch directory with a `src` tree and helpers to write specs/files.
private final class Scratch {
    let dir: URL
    var src: URL { dir.appendingPathComponent("src") }
    var outside: URL { dir.appendingPathComponent("outside") }

    init() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("p2s-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("src"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("outside"), withIntermediateDirectories: true)
        dir = base.resolvingSymlinksInPath()
    }

    deinit { try? FileManager.default.removeItem(at: dir) }

    func write(_ rel: String, _ text: String = "// x\n", under: URL? = nil) throws {
        let u = (under ?? src).appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: u, atomically: true, encoding: .utf8)
    }

    func options(_ extra: [String: Any] = [:]) throws -> PlanOptions {
        var spec: [String: Any] = ["name": "Demo", "version": "1.0", "platforms": ["ios": "15.0"],
                                   "source_files": "Lib/*.swift"]
        for (k, v) in extra { spec[k] = v }
        let data = try JSONSerialization.data(withJSONObject: spec)
        let p = dir.appendingPathComponent("Demo.podspec.json")
        try data.write(to: p)
        return PlanOptions(podspecPath: p.path, sourceRoot: src.path)
    }
}

private func codes(_ plan: Plan, _ sev: Severity = .blocker) -> [String] {
    plan.diagnostics.filter { $0.severity == sev }.map { $0.code }
}

// MARK: - Tests

final class Pod2SwiftPMKitTests: XCTestCase {

    func testAuroraPlanSelectsDefaultUIAndCoreClosure() throws {
        let plan = try Planner.plan(auroraOptions())
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.selectedSubspecs, ["AuroraKit", "AuroraKit/Core", "AuroraKit/UI"])
        XCTAssertEqual(plan.sources, [
            "AuroraKit/Classes/Base/AuroraBase.swift",
            "AuroraKit/Classes/Core/AuroraCore.swift",
            "AuroraKit/Classes/UI/AuroraBanner.swift",
        ])
        XCTAssertEqual(plan.resources, ["AuroraKit/Assets/greeting.txt"])
        XCTAssertFalse(plan.sources.contains { $0.contains("Extras") })
        XCTAssertEqual(plan.graph.first { $0.name == "AuroraKit/Extras" }?.selected, false)
        XCTAssertEqual(plan.consumers.map { $0.target }, ["AppA", "AppB"])
        XCTAssertTrue(plan.consumers.allSatisfy { $0.matchesStagedPackage && $0.product == "AuroraKit" })
    }

    func testPlanIsDeterministicAndHasNoAbsolutePaths() throws {
        let a = try PlanEncoder.encode(Planner.plan(auroraOptions()))
        let b = try PlanEncoder.encode(Planner.plan(auroraOptions()))
        XCTAssertEqual(a, b)
        XCTAssertFalse(a.contains(repoRoot.path))
        XCTAssertFalse(a.contains("/Users/"))
        XCTAssertFalse(a.contains("/private/"))
    }

    func testUnsafePatternIsNotEchoedIntoReviewArtifact() throws {
        let s = try Scratch()
        let plan = try Planner.plan(s.options(["source_files": "/private/synthetic-root/*.swift"]))
        let text = try PlanEncoder.encode(plan)
        XCTAssertTrue(codes(plan).contains("E_PATH_UNSAFE"))
        XCTAssertTrue(text.contains("<unsupported-pattern>"))
        XCTAssertFalse(text.contains("/private/synthetic-root/"))
    }

    func testManifestIsPlainAndDerivedFromPlan() throws {
        let manifest = try Generator.renderManifest(for: Planner.plan(auroraOptions()))
        XCTAssertTrue(manifest.hasPrefix("// swift-tools-version:5.9\n"))
        XCTAssertTrue(manifest.contains("platforms: [.iOS(\"15.0\")]"))
        XCTAssertTrue(manifest.contains(".library(name: \"AuroraKit\", targets: [\"AuroraKit\"])"))
        XCTAssertTrue(manifest.contains("path: \"Sources/AuroraKit\""))
        XCTAssertTrue(manifest.contains(".copy(\"AuroraKit/Assets/greeting.txt\")"))
        XCTAssertFalse(manifest.contains("Extras"))
    }

    func testSwiftLiteralEscaping() {
        XCTAssertEqual(Generator.swiftLiteral("a\"b\\c\n"), "\"a\\\"b\\\\c\\n\"")
        XCTAssertEqual(Generator.swiftLiteral("\u{1}"), "\"\\u{1}\"")
    }

    func testExplicitSubspecSelectionWithoutRootFileDeclarations() throws {
        let s = try Scratch()
        try s.write("Lib/A.swift")
        var options = try s.options(["source_files": [], "subspecs": [
            ["name": "Extras", "source_files": "Lib/A.swift"]
        ]])
        options.subspecs = ["Extras"]
        let plan = try Planner.plan(options)
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.selectedSubspecs, ["Demo", "Demo/Extras"])
        XCTAssertEqual(plan.sources, ["Lib/A.swift"])
        XCTAssertTrue(codes(plan, .warning).contains("W_NO_CONSUMERS"))
    }

    func testMixedRootAndExplicitWithSameClosureBlocksGeneration() throws {
        let s = try Scratch()
        let cons = s.dir.appendingPathComponent("c.json")
        try Data(#"{"consumers":[{"target":"AppA","subspecs":[]},{"target":"AppB","subspecs":["UI"]}]}"#.utf8).write(to: cons)
        var o = auroraOptions()
        o.consumersPath = cons.path
        let out = s.dir.appendingPathComponent("NewPackage")
        let plan = try Generator.stage(o, outPath: out.path)
        XCTAssertEqual(plan.status, "blocked")
        XCTAssertTrue(codes(plan).contains("E_EXPLICIT_ROOT_CONTENT"))
        XCTAssertEqual(plan.consumers[0].effectiveSubspecs, plan.consumers[1].effectiveSubspecs)
        XCTAssertTrue(plan.sources.isEmpty)
        XCTAssertTrue(plan.consumers.allSatisfy { !$0.matchesStagedPackage })
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    func testUnknownSubspecBehaviorIsConservative() throws {
        let s = try Scratch()
        try s.write("Lib/A.swift")
        let plan = try Planner.plan(s.options(["subspecs": [
            ["name": "A", "dependencies": ["Demo/B": ["> 9"]]],
            ["name": "B", "dependencies": ["Demo/A": []]],
            ["name": "C", "subspecs": [["name": "Nested"]]]
        ]]))
        XCTAssertTrue(codes(plan).contains("E_INTERNAL_REQUIREMENT"))
        XCTAssertTrue(codes(plan).contains("E_DEPENDENCY_CYCLE"))
        XCTAssertTrue(codes(plan).contains("E_NESTED_SUBSPECS"))
    }

    func testResourceAndWildcardSafety() throws {
        let s = try Scratch()
        try s.write("Lib/A.swift")
        try s.write("A/greeting.txt", "first")
        try s.write("B/Greeting.txt", "second")
        try s.write("A/Info.plist", "not a bundle identifier")
        try s.write("Lib/Quoted File.swift")
        let plan = try Planner.plan(s.options(["resources": ["A/*.txt", "B/*.txt", "A/Info.plist"]]))
        XCTAssertTrue(codes(plan).contains("E_PATH_UNSAFE"))
        XCTAssertTrue(codes(plan).contains("E_RESOURCE_TYPE"))
        XCTAssertTrue(codes(plan).contains("E_RESOURCE_COLLISION"))
    }

    func testMismatchedConsumersBlockAndShipNothing() throws {
        let s = try Scratch()
        let cons = s.dir.appendingPathComponent("c.json")
        try Data(#"{"consumers":[{"target":"AppA","subspecs":["UI"]},{"target":"AppB","subspecs":["Extras"]}]}"#.utf8).write(to: cons)
        var o = auroraOptions()
        o.consumersPath = cons.path
        let plan = try Planner.plan(o)
        XCTAssertEqual(plan.status, "blocked")
        XCTAssertTrue(codes(plan).contains("E_SUBSPEC_MISMATCH"))
        XCTAssertEqual(plan.selectedSubspecs, [])
        XCTAssertTrue(plan.sources.isEmpty)
        XCTAssertTrue(plan.consumers.allSatisfy { !$0.matchesStagedPackage })
    }

    func testSecondSpecTiny() throws {
        let plan = try Planner.plan(PlanOptions(podspecPath: fixture("TinyKit/TinyKit.podspec.json"),
                                                sourceRoot: fixture("TinyKit")))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.sources, ["Lib/Greeter.swift"])
        let m = try Generator.renderManifest(for: plan)
        XCTAssertTrue(m.contains(".iOS(\"16.0\")"))
        XCTAssertFalse(m.contains("resources:"))
    }

    // MARK: Blockers

    func testRepresentativeBlockers() throws {
        let cases: [(String, [String: Any])] = [
            ("E_PREPARE_COMMAND", ["prepare_command": "echo hi"]),
            ("E_SCRIPT_PHASE", ["script_phases": [["name": "x", "script": "y"]]]),
            ("E_VENDORED_BINARY", ["vendored_frameworks": "Foo.xcframework"]),
            ("E_CUSTOM_XCCONFIG", ["pod_target_xcconfig": ["A": "B"]]),
            ("E_OBJC_HEADERS", ["public_header_files": "Lib/*.h"]),
            ("E_EXTERNAL_DEPENDENCY", ["dependencies": ["Alamofire": ["~> 5.0"]]]),
            ("E_PLATFORM_UNSUPPORTED", ["platforms": ["ios": "15.0", "osx": "12.0"]]),
            ("E_PLATFORM_OVERRIDE", ["ios": ["deployment_target": "16.0"]]),
            ("E_PLATFORM_OVERRIDE", ["subspecs": [["name": "A", "platforms": ["ios": "16.0"], "source_files": "Lib/*.swift"]]]),
            ("E_SPEC_UNSUPPORTED_ATTRIBUTE", ["resource_bundles": ["B": ["x/*"]]]),
            ("E_PATH_MISSING", ["source_files": "Lib/Missing.swift"]),
            ("E_PATH_UNSAFE", ["source_files": "../outside/*.swift"]),
            ("E_PATH_UNSAFE", ["source_files": "/etc/*.swift"]),
            ("E_PATH_UNSAFE", ["source_files": "Lib\\A.swift"]),
            ("E_GLOB_UNSUPPORTED", ["source_files": "Lib/{A,B}.swift"]),
            ("E_MIXED_LANGUAGE", ["source_files": ["Lib/*.swift", "Lib/Legacy.m"]]),
            ("E_SOURCE_DIRECTORY", ["source_files": "Lib"]),
            ("E_RESOURCE_DIRECTORY", ["resources": "Lib"]),
            ("E_UNKNOWN_SUBSPEC", ["default_subspecs": ["Nope"]]),
        ]
        for (code, extra) in cases {
            let s = try Scratch()
            try s.write("Lib/A.swift")
            try s.write("Lib/Legacy.m")
            let plan = try Planner.plan(s.options(extra))
            XCTAssertEqual(plan.status, "blocked", code)
            XCTAssertTrue(codes(plan).contains(code), "expected \(code), got \(plan.diagnostics)")
            XCTAssertTrue(plan.diagnostics.allSatisfy { !$0.remediation.isEmpty })
            XCTAssertThrowsError(try Generator.renderManifest(for: plan))
        }
    }

    func testSymlinkEscapesAreRejected() throws {
        let s = try Scratch()
        try s.write("Secret.swift", under: s.outside)
        try s.write("X.swift", under: s.outside)
        try s.write("Lib/A.swift")
        try FileManager.default.createSymbolicLink(
            atPath: s.src.appendingPathComponent("Lib/Link.swift").path,
            withDestinationPath: s.outside.appendingPathComponent("Secret.swift").path)
        var plan = try Planner.plan(s.options())
        XCTAssertTrue(codes(plan).contains("E_SYMLINK"))
        XCTAssertFalse(plan.sources.contains { $0.contains("Link") })

        try FileManager.default.createSymbolicLink(
            atPath: s.src.appendingPathComponent("Lib2").path,
            withDestinationPath: s.outside.path)
        plan = try Planner.plan(s.options(["source_files": "Lib2/X.swift"]))
        XCTAssertTrue(codes(plan).contains("E_SYMLINK"))
        XCTAssertTrue(plan.sources.isEmpty)
    }

    func testFileCountCap() throws {
        let s = try Scratch()
        for i in 0..<5 { try s.write("Lib/F\(i).swift") }
        var o = try s.options()
        o.maxFiles = 3
        XCTAssertTrue(codes(try Planner.plan(o)).contains("E_FILE_CAP"))
    }

    // MARK: Staging

    func testStageCopiesOnlySelectedFilesAndRefusesOverwrite() throws {
        let s = try Scratch()
        let out = s.dir.appendingPathComponent("Staged")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: false)
        let pkgDir = out.appendingPathComponent("AuroraKit").path

        let plan = try Generator.stage(auroraOptions(), outPath: pkgDir)
        XCTAssertEqual(plan.mode, "generate")
        XCTAssertEqual(plan.stagedFiles, [
            "Package.swift",
            "Sources/AuroraKit/AuroraKit/Assets/greeting.txt",
            "Sources/AuroraKit/AuroraKit/Classes/Base/AuroraBase.swift",
            "Sources/AuroraKit/AuroraKit/Classes/Core/AuroraCore.swift",
            "Sources/AuroraKit/AuroraKit/Classes/UI/AuroraBanner.swift",
        ])
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: pkgDir + "/Package.swift"))
        XCTAssertFalse(fm.fileExists(atPath: pkgDir + "/Sources/AuroraKit/AuroraKit/Classes/Extras"))
        let text = try String(contentsOfFile: pkgDir + "/Sources/AuroraKit/AuroraKit/Assets/greeting.txt", encoding: .utf8)
        XCTAssertTrue(text.contains("Hello from the AuroraKit text resource"))

        XCTAssertThrowsError(try Generator.stage(auroraOptions(), outPath: pkgDir))
    }

    func testStageRejectsNestedOutputAndMissingParent() throws {
        let s = try Scratch()
        try s.write("Lib/A.swift")
        let o = try s.options()
        XCTAssertThrowsError(try Generator.stage(o, outPath: s.src.appendingPathComponent("Out").path))
        XCTAssertThrowsError(try Generator.stage(o, outPath: s.dir.appendingPathComponent("no/such/Out").path))
        XCTAssertThrowsError(try Generator.stage(o, outPath: s.dir.path))   // contains the source root
        XCTAssertFalse(FileManager.default.fileExists(atPath: s.src.appendingPathComponent("Out").path))
    }

    func testBlockedPlanCreatesNothing() throws {
        let s = try Scratch()
        try s.write("Lib/A.swift")
        let out = s.dir.appendingPathComponent("Out")
        let plan = try Generator.stage(s.options(["prepare_command": "x"]), outPath: out.path)
        XCTAssertEqual(plan.status, "blocked")
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    // MARK: CLI

    func testCLIExitCodes() throws {
        func run(_ args: [String]) -> (Int32, String) {
            var o = ""
            let c = CLI.run(arguments: args, out: { o += $0 }, err: { o += $0 })
            return (c, o)
        }
        XCTAssertEqual(run([]).0, 2)
        XCTAssertEqual(run(["help"]).0, 0)
        XCTAssertEqual(run(["plan", "--bogus"]).0, 2)
        XCTAssertEqual(run(["generate", "--podspec", "a", "--source-root", "b"]).0, 2)
        XCTAssertEqual(run(["plan", "--podspec", "/nonexistent.json", "--source-root", "/nonexistent"]).0, 3)
        let ok = run(["plan", "--podspec", fixture("AuroraKit/AuroraKit.podspec.json"),
                      "--source-root", fixture("AuroraKit"), "--consumers", fixture("consumers.aurora.json")])
        XCTAssertEqual(ok.0, 0)
        XCTAssertTrue(ok.1.contains("\"status\" : \"ok\""))
    }
}
