import XCTest
@testable import Pod2SwiftPMKit

/// Dependency maps, processed and localized resources, Objective-C layouts and xcframeworks.
final class PackagingTests: XCTestCase {

    private func spec(_ extra: [String: Any]) -> [String: Any] {
        var s: [String: Any] = ["name": "Kit", "version": "2.0.0", "platforms": ["ios": "15.0"]]
        for (k, v) in extra { s[k] = v }
        return s
    }

    private func writeMap(_ s: Scratch, _ json: String) throws -> String {
        let p = s.dir.appendingPathComponent("map.json")
        try Data(json.utf8).write(to: p)
        return p.path
    }

    // MARK: Dependency map

    func testDependencyMapParsing() {
        func parse(_ json: String) -> ([String: DependencyMapEntry], [String]) {
            let sink = DiagnosticSink()
            let r = DependencyMap.parse(Data(json.utf8), sink: sink)
            return (r, blockerCodes(sink.sorted))
        }
        let (ok, none) = parse(#"""
        {"dependencies": {
          "NetLayer": {"url": "https://example.invalid/NetLayer.git", "product": "NetLayer"},
          "Firebase/Analytics": {"url": "git@example.invalid:fb/sdk.git", "product": "FirebaseAnalytics", "from": "10.1"},
          "LocalKit": {"path": "../LocalKit", "product": "LocalKit", "package": "local-kit"},
          "Pinned": {"url": "https://example.invalid/p", "product": "P", "range": ["1.2", "2"]},
          "Edge": {"url": "https://example.invalid/e", "product": "E", "branch": "release/1.x"}
        }}
        """#)
        XCTAssertEqual(none, [])
        XCTAssertEqual(ok["NetLayer"]?.package, "NetLayer")
        XCTAssertEqual(ok["Firebase/Analytics"]?.rule, .init(kind: "from", value: "10.1.0", upper: nil))
        XCTAssertEqual(ok["LocalKit"]?.package, "local-kit")
        XCTAssertEqual(ok["Pinned"]?.rule, .init(kind: "range", value: "1.2.0", upper: "2.0.0"))
        XCTAssertEqual(ok["Edge"]?.rule?.kind, "branch")

        let invalid = [
            #"{"dependencies": {"A": {"url": "https://x/a", "path": "../a", "product": "A"}}}"#,
            #"{"dependencies": {"A": {"url": "http://x/a", "product": "A"}}}"#,
            #"{"dependencies": {"A": {"url": "https://x/a b", "product": "A"}}}"#,
            #"{"dependencies": {"A": {"path": "/abs/a", "product": "A"}}}"#,
            #"{"dependencies": {"A": {"path": "../a", "product": "A", "from": "1.0.0"}}}"#,
            #"{"dependencies": {"A": {"url": "https://x/a", "product": "A", "from": "1.0.0", "exact": "1.0.0"}}}"#,
            #"{"dependencies": {"A": {"url": "https://x/a", "product": "A", "from": "latest"}}}"#,
            #"{"dependencies": {"A": {"url": "https://x/a"}}}"#,
            #"{"dependencies": {"A": {"url": "https://x/a", "product": "A", "script": "x"}}}"#,
            #"{"dependencies": {"has space": {"url": "https://x/a", "product": "A"}}}"#,
            #"{"deps": {}}"#,
        ]
        for json in invalid {
            XCTAssertEqual(Set(parse(json).1), ["E_DEPENDENCY_MAP_INVALID"], json)
        }
    }

    func testRequirementTranslation() {
        let cases: [([String], Plan.Requirement?)] = [
            (["~> 5.0"], .init(kind: "from", value: "5.0.0", upper: nil)),
            (["~> 5"], .init(kind: "from", value: "5.0.0", upper: nil)),
            (["~> 2.1.3"], .init(kind: "upToNextMinor", value: "2.1.3", upper: nil)),
            (["~> 5.0.0-beta.1"], .init(kind: "upToNextMinor", value: "5.0.0-beta.1", upper: nil)),
            (["= 1.2"], .init(kind: "exact", value: "1.2.0", upper: nil)),
            (["1.2.3"], .init(kind: "exact", value: "1.2.3", upper: nil)),
            ([">= 1.2", "< 2.0"], .init(kind: "range", value: "1.2.0", upper: "2.0.0")),
            ([], nil), ([">= 1.0"], nil), (["> 1.0"], nil), (["~> latest"], nil), (["!= 1.0"], nil),
        ]
        for (reqs, expected) in cases {
            let result = DependencyMap.translate(reqs)
            if let expected {
                XCTAssertEqual(try? result.get(), expected, "\(reqs)")
            } else if case .success(let r) = result {
                XCTFail("\(reqs) should not translate, got \(r)")
            }
        }
    }

    func testDependenciesShareAPackageOrConflict() throws {
        let s = try Scratch()
        try s.write("A.swift")
        let map = try writeMap(s, #"""
        {"dependencies": {
          "Firebase/Analytics": {"url": "https://example.invalid/fb.git", "product": "FirebaseAnalytics", "from": "10.0.0"},
          "Firebase/Crashlytics": {"url": "https://example.invalid/fb.git", "product": "FirebaseCrashlytics", "from": "10.0.0"},
          "Other": {"url": "https://example.invalid/fb.git", "product": "Other", "exact": "9.0.0"}
        }}
        """#)
        var options = try s.options(spec: spec(["source_files": "A.swift",
                                                "dependencies": ["Firebase/Analytics": [], "Firebase/Crashlytics": []]]))
        options.dependencyMapPath = map
        let plan = try Planner.plan(options)
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.swiftPackage?.dependencies.count, 1)
        XCTAssertEqual(plan.swiftPackage?.dependencies.first?.pods, ["Firebase/Analytics", "Firebase/Crashlytics"])
        XCTAssertEqual(mainTarget(plan)?.dependencies.compactMap { $0.product }, ["FirebaseAnalytics", "FirebaseCrashlytics"])

        options = try s.options(spec: spec(["source_files": "A.swift", "dependencies": ["Firebase/Analytics": [], "Other": []]]))
        options.dependencyMapPath = map
        XCTAssertEqual(codes(try Planner.plan(options)), ["E_DEPENDENCY_CONFLICT"])
    }

    func testPlatformScopedDependencyAndMissingVersion() throws {
        let s = try Scratch()
        try s.write("A.swift")
        let map = try writeMap(s, #"{"dependencies": {"TouchKit": {"url": "https://example.invalid/touch.git", "product": "TouchKit"}}}"#)
        var options = try s.options(spec: spec(["platforms": ["ios": "15.0", "osx": "12.0"], "source_files": "A.swift",
                                                "ios": ["dependencies": ["TouchKit": ["~> 3.1"]]]]))
        options.dependencyMapPath = map
        let plan = try Planner.plan(options)
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(mainTarget(plan)?.dependencies.first?.platforms, ["ios"])
        XCTAssertTrue(try Generator.renderManifest(for: plan).contains(
            ".product(name: \"TouchKit\", package: \"touch\", condition: .when(platforms: [.iOS]))"))

        options = try s.options(spec: spec(["source_files": "A.swift", "dependencies": ["TouchKit": []]]))
        options.dependencyMapPath = map
        XCTAssertEqual(codes(try Planner.plan(options)), ["E_DEPENDENCY_REQUIREMENT"], "no version anywhere")
    }

    // MARK: Resources

    func testDefaultLocalizationChoice() throws {
        let s = try Scratch()
        try s.write("A.swift")
        try s.write("Res/fr.lproj/L.strings")
        try s.write("Res/de.lproj/L.strings")
        let plan = try s.plan(spec: spec(["source_files": "A.swift", "resources": "Res/*.lproj"]))
        XCTAssertEqual(plan.swiftPackage?.defaultLocalization, "de")
        try s.write("Res/en.lproj/L.strings")
        XCTAssertEqual(try s.plan(spec: spec(["source_files": "A.swift", "resources": "Res/*.lproj"])).swiftPackage?.defaultLocalization, "en")
        XCTAssertTrue(try Generator.renderManifest(for: s.plan(spec: spec(["source_files": "A.swift", "resources": "Res/*.lproj"])))
            .contains("    defaultLocalization: \"en\",\n"))
    }

    func testLocalizedCollisionsAndEmptyFolders() throws {
        let s = try Scratch()
        try s.write("A.swift")
        try s.write("Res/en.lproj/Localizable.strings")
        try s.write("More/en.lproj/Localizable.strings")
        try s.write("More/en.lproj/Extra.strings")
        try s.mkdir("Empty")
        let collide = try s.plan(spec: spec(["source_files": "A.swift", "resources": ["Res/en.lproj", "More/en.lproj"]]))
        XCTAssertEqual(diagnostics(collide, "E_RESOURCE_COLLISION").map { $0.subject }, ["Res/en.lproj"])

        let empty = try s.plan(spec: spec(["source_files": "A.swift", "resources": "Empty"]))
        XCTAssertEqual(empty.status, "ok", "\(empty.diagnostics)")
        XCTAssertEqual(diagnostics(empty, "W_EMPTY_RESOURCE_DIRECTORY").count, 1)
    }

    func testSymlinkInsideAResourceFolderBlocks() throws {
        let s = try Scratch()
        try s.write("A.swift")
        try s.write("Assets/a.png")
        try s.write("secret.txt", under: s.outside)
        try FileManager.default.createSymbolicLink(atPath: s.src.appendingPathComponent("Assets/link.txt").path,
                                                   withDestinationPath: s.outside.appendingPathComponent("secret.txt").path)
        let plan = try s.plan(spec: spec(["source_files": "A.swift", "resources": "Assets"]))
        XCTAssertEqual(codes(plan), ["E_SYMLINK"])
    }

    // MARK: Objective-C

    func testHeaderDirMappingsAndModuleName() throws {
        let s = try Scratch()
        try s.write("Classes/Sub/Widget.h")
        try s.write("Classes/Widget.m")
        let plan = try s.plan(spec: ["name": "widget-kit", "version": "1.0.0", "platforms": ["ios": "15.0"],
                                     "source_files": "Classes/**/*.{h,m}", "header_dir": "WidgetKit",
                                     "header_mappings_dir": "Classes"])
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.pod?.module, "WidgetKit", "CocoaPods derives the module from header_dir before the name")
        XCTAssertTrue(plan.layout.contains { $0.from == "Classes/Sub/Widget.h" && $0.to == "Sources/WidgetKit/include/WidgetKit/Sub/Widget.h" })
        XCTAssertEqual(mainTarget(plan)?.publicHeadersPath, "include")
    }

    func testHeaderProblems() throws {
        let s = try Scratch()
        try s.write("A/Thing.h")
        try s.write("B/Thing.h")
        try s.write("A/Thing.m")
        try s.write("Kit.swift")
        let collide = try s.plan(spec: spec(["source_files": ["A/*.{h,m}", "B/*.h"]]))
        XCTAssertEqual(codes(collide), ["E_HEADER_COLLISION"])

        let privateOnly = try s.plan(spec: spec(["source_files": ["A/*.{h,m}", "B/*.h"], "private_header_files": "B/*.h"]))
        XCTAssertEqual(privateOnly.status, "ok", "a private header stays in place: \(privateOnly.diagnostics)")
        XCTAssertTrue(mainTarget(privateOnly)?.cSettings.contains { $0.kind == "headerSearchPath" && $0.name == "B" } == true)

        // A Swift pod's umbrella header is dropped; SwiftPM exposes the Swift module itself.
        let umbrella = try s.plan(spec: spec(["source_files": ["Kit.swift", "A/Thing.h"]]))
        XCTAssertEqual(umbrella.status, "ok", "\(umbrella.diagnostics)")
        XCTAssertEqual(diagnostics(umbrella, "W_HEADERS_DROPPED").count, 1)
        XCTAssertEqual(umbrella.sources, ["Kit.swift"])
        XCTAssertFalse(umbrella.layout.contains { $0.to.contains("Thing.h") })

        let headersOnly = try s.plan(spec: spec(["source_files": ["A/Thing.h"]]))
        XCTAssertEqual(codes(headersOnly), ["E_NO_SOURCES"])
    }

    func testObjectiveCImportingTheSwiftHeaderBlocks() throws {
        let s = try Scratch()
        try s.write("Kit.swift")
        try s.write("Bridge.m", "#import \"Kit-Swift.h\"\n")
        let plan = try s.plan(spec: spec(["source_files": "*.{swift,m}"]))
        XCTAssertEqual(diagnostics(plan, "E_MIXED_LANGUAGE").map { $0.subject }, ["Bridge.m"])
    }

    // MARK: Binaries

    private func xcframework(_ s: Scratch, _ rel: String) throws {
        try s.write("\(rel)/Info.plist", "<plist/>")
        try s.write("\(rel)/ios-arm64/X.framework/X", "binary")
    }

    func testBinaryTargetsAndWrapper() throws {
        let s = try Scratch()
        try xcframework(s, "Vendor/Core.xcframework")
        let plain = try s.plan(spec: spec(["vendored_frameworks": "Vendor/Core.xcframework"]))
        XCTAssertEqual(plain.status, "ok", "\(plain.diagnostics)")
        XCTAssertEqual(plain.swiftPackage?.productTargets, ["Core"], "a binary-only pod needs no wrapper")
        XCTAssertTrue(try Generator.renderManifest(for: plain).contains(".binaryTarget(name: \"Core\", path: \"Binaries/Core.xcframework\")"))

        let wrapped = try s.plan(spec: spec(["vendored_frameworks": "Vendor/Core.xcframework", "frameworks": "Security"]))
        XCTAssertEqual(wrapped.swiftPackage?.productTargets, ["KitWrapper"])
        XCTAssertEqual(mainTarget(wrapped)?.exportedModules, ["Core"])

        try s.write("Sources/Kit.swift")
        try xcframework(s, "Vendor/Kit.xcframework")
        let clash = try s.plan(spec: spec(["source_files": "Sources/*.swift", "vendored_frameworks": "Vendor/Kit.xcframework"]))
        XCTAssertEqual(codes(clash), ["E_TARGET_NAME_COLLISION"])
    }

    func testVendoredBinaryShapes() throws {
        let s = try Scratch()
        try s.write("A.swift")
        try s.write("Old.framework/Old", "binary")
        try xcframework(s, "Escape.xcframework")
        try FileManager.default.createSymbolicLink(atPath: s.src.appendingPathComponent("Escape.xcframework/ios-arm64/out").path,
                                                   withDestinationPath: "../../../outside")
        try xcframework(s, "Absolute.xcframework")
        try FileManager.default.createSymbolicLink(atPath: s.src.appendingPathComponent("Absolute.xcframework/link").path,
                                                   withDestinationPath: "/etc")
        XCTAssertEqual(codes(try s.plan(spec: spec(["source_files": "A.swift", "vendored_frameworks": "Old.framework"]))), ["E_VENDORED_BINARY"])
        XCTAssertEqual(codes(try s.plan(spec: spec(["source_files": "A.swift", "vendored_frameworks": "Escape.xcframework"]))), ["E_SYMLINK"])
        XCTAssertEqual(codes(try s.plan(spec: spec(["source_files": "A.swift", "vendored_frameworks": "Absolute.xcframework"]))), ["E_SYMLINK"])
        XCTAssertNil(PathRules.resolveLink("../../x", from: "F.xcframework/a/link", within: "F.xcframework"))
        XCTAssertEqual(PathRules.resolveLink("Versions/Current/X", from: "F.xcframework/m/X.framework/X", within: "F.xcframework"),
                       "F.xcframework/m/X.framework/Versions/Current/X")
    }

    func testStagingRecreatesLinksPermissionsAndExports() throws {
        let s = try Scratch()
        try s.write("Sources/Kit.swift")
        try s.write("Sources/Bridge.h", "#import <Foundation/Foundation.h>\n")
        try s.write("Sources/Bridge.m", "#import \"Bridge.h\"\n")
        let mac = "Vendor/Fast.xcframework/macos-arm64/Fast.framework"
        try s.write("Vendor/Fast.xcframework/Info.plist", "<plist/>")
        try s.write("\(mac)/Versions/A/Fast", "binary")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.src.appendingPathComponent("\(mac)/Versions/A/Fast").path)
        try FileManager.default.createSymbolicLink(atPath: s.src.appendingPathComponent("\(mac)/Versions/Current").path, withDestinationPath: "A")
        try FileManager.default.createSymbolicLink(atPath: s.src.appendingPathComponent("\(mac)/Fast").path, withDestinationPath: "Versions/Current/Fast")
        let options = try s.options(spec: spec(["platforms": ["ios": "15.0", "osx": "12.0"], "source_files": "Sources/*.{swift,h,m}",
                                                "vendored_frameworks": "Vendor/*.xcframework"]))
        let out = s.dir.appendingPathComponent("Out")
        let plan = try Generator.stage(options, outPath: out.path)
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        let fm = FileManager.default
        let stagedMac = out.appendingPathComponent("Binaries/Fast.xcframework/macos-arm64/Fast.framework")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: stagedMac.appendingPathComponent("Fast").path), "Versions/Current/Fast")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: stagedMac.appendingPathComponent("Versions/Current").path), "A")
        let perms = try fm.attributesOfItem(atPath: stagedMac.appendingPathComponent("Versions/A/Fast").path)[.posixPermissions] as? NSNumber
        XCTAssertEqual((perms?.intValue ?? 0) & 0o111 != 0, true, "the executable bit survives")
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent("Sources/Kit/_Pod2SwiftPMExports.swift"), encoding: .utf8),
                       try Generator.exportsFile(["KitObjC"]))
        XCTAssertTrue(fm.fileExists(atPath: out.appendingPathComponent("Sources/KitObjC/include/Kit/Bridge.h").path))
        XCTAssertEqual(plan.stagedFiles?.count, plan.layout.count + 1, "every layout entry plus Package.swift")
    }
}
