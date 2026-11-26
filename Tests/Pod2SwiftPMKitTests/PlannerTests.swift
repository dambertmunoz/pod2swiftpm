import XCTest
@testable import Pod2SwiftPMKit

/// Selection, globbing and file collection on real (scratch) source trees.
final class PlannerTests: XCTestCase {

    private func spec(_ extra: [String: Any]) -> [String: Any] {
        var s: [String: Any] = ["name": "Kit", "version": "2.0.0", "platforms": ["ios": "15.0"]]
        for (k, v) in extra { s[k] = v }
        return s
    }

    // MARK: Glob regressions and CocoaPods fidelity

    func testDoubleStarFollowedByLiteralDoesNotInventMissingPaths() throws {
        let s = try Scratch()
        try s.write("Sources/A/Internal/A.swift")
        try s.write("Sources/B/B.swift")
        try s.write("Sources/C/Deep/Internal/C.swift")
        let plan = try s.plan(spec: spec(["source_files": "Sources/**/Internal/*.swift"]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.sources, ["Sources/A/Internal/A.swift", "Sources/C/Deep/Internal/C.swift"])
    }

    func testLiteralAfterSingleStarIsOptionalPerDirectory() throws {
        let s = try Scratch()
        try s.write("Modules/Auth/Public/Auth.swift")
        try s.write("Modules/Auth/Private/Secret.swift")
        try s.write("Modules/Feed/Feed.swift")
        let plan = try s.plan(spec: spec(["source_files": "Modules/*/Public/*.swift"]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.sources, ["Modules/Auth/Public/Auth.swift"])
    }

    func testPatternThatMatchesNothingStillBlocks() throws {
        let s = try Scratch()
        try s.write("Sources/A.swift")
        for pattern in ["Sources/**/Internal/*.swift", "Lib/{X,Y}.swift", "Sources/*.json"] {
            let plan = try s.plan(spec: spec(["source_files": ["Sources/A.swift", pattern]]))
            XCTAssertEqual(diagnostics(plan, "E_PATH_MISSING").map { $0.message }, ["'\(pattern)': matched no files"], pattern)
        }
        let literal = try s.plan(spec: spec(["source_files": "Sources/Missing.swift"]))
        XCTAssertEqual(diagnostics(literal, "E_PATH_MISSING").map { $0.message }, ["'Sources/Missing.swift' does not exist"])
    }

    func testBraceAlternativesThatDoNotExistAreFine() throws {
        let s = try Scratch()
        try s.write("Sources/Core/Kit.swift")
        try s.write("Sources/Core/Model.swift")
        let plan = try s.plan(spec: spec(["source_files": ["Sources/**/*.{h,m,swift}", "Sources/Core/{Kit,Gone}.swift"]]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.sources, ["Sources/Core/Kit.swift", "Sources/Core/Model.swift"])
    }

    func testWildcardsMatchExtensionsCaseInsensitively() throws {
        let s = try Scratch()
        try s.write("Lib/Lower.swift")
        try s.write("Lib/Upper.SWIFT")
        let plan = try s.plan(spec: spec(["source_files": "Lib/*.swift"]))
        XCTAssertEqual(plan.sources, ["Lib/Lower.swift", "Lib/Upper.SWIFT"])
    }

    // MARK: Symlinks

    private func link(_ s: Scratch, _ rel: String, to target: String) throws {
        try FileManager.default.createSymbolicLink(atPath: s.src.appendingPathComponent(rel).path,
                                                   withDestinationPath: target)
    }

    func testSymlinkedDirectoryUnderDoubleStarBlocks() throws {
        let s = try Scratch()
        try s.write("Sources/A/A.swift")
        try s.write("Escape.swift", under: s.outside)
        try link(s, "Sources/A/Linked", to: s.outside.path)
        let plan = try s.plan(spec: spec(["source_files": "Sources/**/*.swift"]))
        XCTAssertEqual(diagnostics(plan, "E_SYMLINK").map { $0.message },
                       ["'Sources/**/*.swift': 'Sources/A/Linked' is a symlink"])
        XCTAssertEqual(plan.sources, ["Sources/A/A.swift"], "nothing behind the link is read")
    }

    func testUnrelatedSymlinkedFileUnderDoubleStarIsIgnored() throws {
        let s = try Scratch()
        try s.write("Sources/A/A.swift")
        try s.write("README.md", under: s.outside)
        try link(s, "Sources/A/README.md", to: s.outside.appendingPathComponent("README.md").path)
        try link(s, "Sources/A/Dangling.md", to: s.dir.appendingPathComponent("missing").path)
        let plan = try s.plan(spec: spec(["source_files": "Sources/**/*.swift"]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")

        let matching = try s.plan(spec: spec(["source_files": "Sources/**/*.md"]))
        XCTAssertEqual(diagnostics(matching, "E_SYMLINK").count, 2, "a link the pattern selects still blocks")
    }

    func testSymlinksInMiddleSegmentsDirectoriesAndResources() throws {
        let s = try Scratch()
        try s.write("Modules/Auth/Public/Auth.swift")
        try s.write("Stray.swift", under: s.outside)
        try link(s, "Modules/Stray.swift", to: s.outside.appendingPathComponent("Stray.swift").path)
        let middle = try s.plan(spec: spec(["source_files": "Modules/*/Public/*.swift"]))
        XCTAssertEqual(middle.status, "ok", "a symlinked file cannot be a path component: \(middle.diagnostics)")

        try link(s, "Modules/Shadow", to: s.outside.path)
        let middleDir = try s.plan(spec: spec(["source_files": "Modules/*/Public/*.swift"]))
        XCTAssertEqual(diagnostics(middleDir, "E_SYMLINK").map { $0.message },
                       ["'Modules/*/Public/*.swift': 'Modules/Shadow' is a symlink"])

        try s.write("Kit/Kit.swift")
        try link(s, "Kit/Linked.swift", to: s.outside.appendingPathComponent("Stray.swift").path)
        let directory = try s.plan(spec: spec(["source_files": "Kit/"]))
        XCTAssertEqual(diagnostics(directory, "E_SYMLINK").map { $0.message }, ["'Kit/': 'Kit/Linked.swift' is a symlink"])
        XCTAssertEqual(directory.sources, ["Kit/Kit.swift"])

        try s.write("Res/a.png")
        try s.write("b.png", under: s.outside)
        try link(s, "Res/b.png", to: s.outside.appendingPathComponent("b.png").path)
        let resources = try s.plan(spec: spec(["source_files": "Kit/Kit.swift", "resources": "Res/*.png"]))
        XCTAssertEqual(codes(resources), ["E_SYMLINK"])
        XCTAssertEqual(resources.resources, ["Res/a.png"])
    }

    func testTreeNamesOutsideTheSafeGrammarAreNotEchoed() throws {
        let s = try Scratch()
        try s.write("Lib/A.swift")
        try s.write("Assets/é-dir/a.txt")
        let plan = try s.plan(spec: spec(["source_files": "Lib/A.swift", "resources": "Assets/*"]))
        XCTAssertEqual(diagnostics(plan, "E_PATH_UNSAFE").map { $0.message },
                       ["a glob matched a directory name outside the safe literal path grammar"])
        XCTAssertFalse(try PlanEncoder.encode(plan).contains("é"))
    }

    // MARK: Limits

    func testTraversalCapStopsLargeTrees() throws {
        let s = try Scratch()
        for i in 0..<60 { try s.write("Lib/Sub\(i % 6)/F\(i).swift") }
        var options = try s.options(spec: spec(["source_files": "Lib/**/*.swift"]))
        options.maxVisited = 50
        let plan = try Planner.plan(options)
        XCTAssertTrue(diagnostics(plan, "E_FILE_CAP").map { $0.message }
                        .contains("directory traversal limit (50) exceeded"), "\(plan.diagnostics)")
        XCTAssertEqual(plan.status, "blocked")
        options.maxVisited = Limits.maxVisited
        XCTAssertEqual(try Planner.plan(options).status, "ok", "the default budget is far above a normal pod")
    }

    func testLiteralsThatDifferOnlyInCaseBlockInsteadOfFailingMidCopy() throws {
        let s = try Scratch()
        try s.write("Lib/A.swift")
        let options = try s.options(spec: spec(["source_files": ["Lib/a.swift", "Lib/A.swift"]]))
        let plan = try Planner.plan(options)
        XCTAssertEqual(diagnostics(plan, "E_PATH_CASE_COLLISION").map { $0.message },
                       ["'Lib/A.swift' and 'Lib/a.swift' differ only in letter case"])
        let out = s.dir.appendingPathComponent("Out")
        XCTAssertEqual(try Generator.stage(options, outPath: out.path).status, "blocked")
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    // MARK: Directories in source_files

    func testDirectorySourceIsNonRecursiveLikeCocoaPods() throws {
        let s = try Scratch()
        try s.write("Sources/Relay/Relay.swift")
        try s.write("Sources/Relay/README.md", "not a source extension, ignored like CocoaPods does")
        try s.write("Sources/Relay/Plugins/Logger.swift")
        try s.write("Sources/Relay/Plugins/Deep/Unlisted.swift")
        let plan = try s.plan(spec: spec(["source_files": ["Sources/Relay/", "Sources/Relay/Plugins"]]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.sources, ["Sources/Relay/Plugins/Logger.swift", "Sources/Relay/Relay.swift"])
        XCTAssertEqual(diagnostics(plan, "W_SOURCE_DIRECTORY_EXPANDED").count, 2)
    }

    func testDirectorySourcePicksUpObjectiveCAndSplitsTheModule() throws {
        let s = try Scratch()
        try s.write("Sources/Kit.swift")
        try s.write("Sources/Bridge.h")
        try s.write("Sources/Bridge.m")
        let plan = try s.plan(spec: spec(["source_files": "Sources"]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.swiftPackage?.targets.map { "\($0.name):\($0.kind)" }, ["Kit:swift", "KitObjC:clang"])
        XCTAssertEqual(diagnostics(plan, "W_MIXED_LANGUAGE_SPLIT").count, 1)
    }

    func testDirectoryWithoutTopLevelSourcesBlocks() throws {
        let s = try Scratch()
        try s.write("Sources/Kit/Nested/Kit.swift")
        try s.write("Sources/Kit/notes.txt")
        let plan = try s.plan(spec: spec(["source_files": "Sources/Kit"]))
        XCTAssertEqual(diagnostics(plan, "E_PATH_MISSING").map { $0.message },
                       ["directory 'Sources/Kit' has no top-level source files"])
    }

    func testSingleAlternativeBraceIsNotADirectoryPath() throws {
        let s = try Scratch()
        try s.write("Kit/K.swift")
        let plan = try s.plan(spec: spec(["source_files": "{Kit}"]))
        XCTAssertEqual(diagnostics(plan, "E_PATH_MISSING").map { $0.message }, ["'{Kit}': matched no files"])
        XCTAssertTrue(diagnostics(plan, "W_SOURCE_DIRECTORY_EXPANDED").isEmpty)
    }

    func testDirectoriesReachedThroughWildcardsNeverMatchSources() throws {
        let s = try Scratch()
        try s.write("Sources/Kit.swift")
        try s.write("Sources/Feature/Feature.swift")
        let plan = try s.plan(spec: spec(["source_files": "Sources/*"]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.sources, ["Sources/Kit.swift"])
        XCTAssertTrue(diagnostics(plan, "W_SOURCE_DIRECTORY_EXPANDED").isEmpty)

        let onlyDirectories = try s.plan(spec: spec(["source_files": ["Sources/Kit.swift", "Sources/F*"]]))
        XCTAssertEqual(diagnostics(onlyDirectories, "E_PATH_MISSING").map { $0.message }, ["'Sources/F*': matched no files"])
    }

    // MARK: exclude_files

    func testExcludeFilesByFileDirectoryAndWildcard() throws {
        let s = try Scratch()
        try s.write("Sources/Quill/Quill.swift")
        try s.write("Sources/Quill/QuillTests.swift")
        try s.write("Sources/Quill/DebugMenu.swift")
        try s.write("Sources/Internal/Secret.swift")
        try s.write("Sources/Internal/Deep/More.swift")
        let plan = try s.plan(spec: spec([
            "source_files": "Sources/**/*.swift",
            "exclude_files": ["Sources/Internal", "Sources/**/*Tests.swift", "sources/quill/debugmenu.swift"],
        ]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.sources, ["Sources/Quill/Quill.swift"])
    }

    func testExcludeAppliesOnlyToItsOwnSpec() throws {
        let s = try Scratch()
        try s.write("Shared/Common.swift")
        try s.write("UI/View.swift")
        let plan = try s.plan(spec: spec([
            "source_files": "Shared/*.swift",
            "subspecs": [["name": "UI", "source_files": ["UI/*.swift"], "exclude_files": "Shared/Common.swift"]],
        ]))
        XCTAssertEqual(plan.sources, ["Shared/Common.swift", "UI/View.swift"])
    }

    func testExcludeThroughWildcardDirectoryDoesNotRemoveTheTree() throws {
        // CocoaPods only expands a plain directory path; "Sources/*/Internal" matches no file.
        let s = try Scratch()
        try s.write("Sources/A/Internal/X.swift")
        let plan = try s.plan(spec: spec(["source_files": "Sources/**/*.swift", "exclude_files": "Sources/*/Internal"]))
        XCTAssertEqual(plan.sources, ["Sources/A/Internal/X.swift"])
    }

    func testExcludeAlsoFiltersResourcesAndRejectsUnsafePatterns() throws {
        let s = try Scratch()
        try s.write("Lib/A.swift")
        try s.write("Res/keep.json")
        try s.write("Res/draft.json")
        let plan = try s.plan(spec: spec(["source_files": "Lib/*.swift", "resources": "Res/*.json",
                                          "exclude_files": ["Res/draft.json", "Res/absent.json"]]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.resources, ["Res/keep.json"])

        let unsafe = try s.plan(spec: spec(["source_files": "Lib/*.swift", "exclude_files": "../Lib/A.swift"]))
        XCTAssertTrue(codes(unsafe).contains("E_PATH_UNSAFE"))
        XCTAssertTrue(try PlanEncoder.encode(unsafe).contains("<unsupported-pattern>"))
    }

    // MARK: Resources

    func testCommonResourceTypes() throws {
        let s = try Scratch()
        try s.write("Lib/A.swift")
        for name in ["star@2x.png", "star@3x.png", "Brand.ttf", "Brand.otf", "tap.caf", "config.yaml", "intro.mp4"] {
            try s.write("Res/\(name)")
        }
        let plan = try s.plan(spec: spec(["source_files": "Lib/*.swift", "resources": "Res/*"]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.resources.count, 7)
        XCTAssertTrue(plan.resources.contains("Res/star@3x.png"))
    }

    func testBuildProcessedResourcesAreProcessed() throws {
        let s = try Scratch()
        try s.write("Lib/A.swift")
        try s.write("Res/Main.storyboard")
        try s.write("Res/Cell.xib")
        try s.write("Res/Loose.strings")
        try s.write("Res/Info.plist")
        try s.write("Res/Media.xcassets/Contents.json", "{}")
        try s.write("Res/Media.xcassets/Logo.imageset/Logo 1.png", "png")
        let plan = try s.plan(spec: spec(["source_files": "Lib/*.swift", "resources": ["Res/*.{storyboard,xib,strings}", "Res/Media.xcassets"]]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(mainTarget(plan)?.resources.map { "\($0.rule) \($0.path)" }, [
            "process Res/Cell.xib", "copy Res/Loose.strings", "process Res/Main.storyboard", "process Res/Media.xcassets",
        ])
        XCTAssertTrue(plan.resources.contains("Res/Media.xcassets/Logo.imageset/Logo 1.png"), "inner names may contain spaces")

        let plist = try s.plan(spec: spec(["source_files": "Lib/*.swift", "resources": "Res/Info.plist"]))
        XCTAssertEqual(codes(plist), ["E_RESOURCE_TYPE"])
    }

    func testResourceDirectoryReachedThroughWildcardIsCopiedAsAFolder() throws {
        // CocoaPods copies a matched folder as a folder reference; SwiftPM's .copy(dir) does the same.
        let s = try Scratch()
        try s.write("Lib/A.swift")
        try s.write("Assets/logo.png")
        try s.write("Assets/Fonts/Brand.ttf")
        let plan = try s.plan(spec: spec(["source_files": "Lib/*.swift", "resources": "Assets/*"]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(mainTarget(plan)?.resources.map { "\($0.rule) \($0.path)" }, ["copy Assets/Fonts", "copy Assets/logo.png"])

        let overlap = try s.plan(spec: spec(["source_files": "Lib/*.swift", "resources": ["Assets/Fonts", "Assets/Fonts/Brand.ttf"]]))
        XCTAssertEqual(codes(overlap), ["E_RESOURCE_OVERLAP"])
    }

    func testResourceBundlesMergeIntoTheModuleBundle() throws {
        let s = try Scratch()
        try s.write("Lib/A.swift")
        try s.write("Res/strings.json")
        try s.write("PrivacyInfo.xcprivacy")
        let plan = try s.plan(spec: spec(["source_files": "Lib/*.swift", "resources": "Res/*.json",
                                          "resource_bundles": ["Kit_Privacy": "PrivacyInfo.xcprivacy"]]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.resources, ["PrivacyInfo.xcprivacy", "Res/strings.json"])
        XCTAssertEqual(diagnostics(plan, "W_RESOURCE_BUNDLE_MERGED").count, 0, "no code opens a privacy-only bundle")

        let named = try s.plan(spec: spec(["source_files": "Lib/*.swift",
                                           "resource_bundles": ["KitAssets": ["Res/*.json", "PrivacyInfo.xcprivacy"]]]))
        XCTAssertEqual(diagnostics(named, "W_RESOURCE_BUNDLE_MERGED").map { $0.subject }, ["Kit.resource_bundles.KitAssets"])
    }

    func testResourceBundleCollisionsAreCaughtAcrossBundles() throws {
        let s = try Scratch()
        try s.write("Lib/A.swift")
        try s.write("Light/logo.png", "light")
        try s.write("Dark/Logo.PNG", "dark")
        let plan = try s.plan(spec: spec(["source_files": "Lib/*.swift", "resources": "Light/*.png",
                                          "resource_bundles": ["Dark": "Dark/*.png"]]))
        XCTAssertEqual(codes(plan), ["E_RESOURCE_COLLISION"])
    }

    /// Two subspecs shipping the same PrivacyInfo.xcprivacy (gtm-session-fetcher does) share it.
    func testIdenticalResourcesAreStagedOnce() throws {
        let s = try Scratch()
        try s.write("Lib/A.swift")
        try s.write("Core/PrivacyInfo.xcprivacy", "<plist/>")
        try s.write("Full/PrivacyInfo.xcprivacy", "<plist/>")
        let plan = try s.plan(spec: spec(["source_files": "Lib/*.swift",
                                          "resource_bundles": ["Core_Privacy": "Core/PrivacyInfo.xcprivacy",
                                                               "Full_Privacy": "Full/PrivacyInfo.xcprivacy"]]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.resources, ["Core/PrivacyInfo.xcprivacy"])
        XCTAssertEqual(diagnostics(plan, "W_RESOURCE_DEDUPED").map { $0.subject }, ["Full/PrivacyInfo.xcprivacy"])
        XCTAssertEqual(mainTarget(plan)?.resources.map { $0.path }, ["Core/PrivacyInfo.xcprivacy"])
    }

    func testUnselectedResourceBundlesDoNotWarn() throws {
        let s = try Scratch()
        try s.write("Lib/A.swift")
        let plan = try s.plan(spec: spec(["source_files": "Lib/*.swift", "default_subspecs": "none",
                                          "subspecs": [["name": "Extras", "resource_bundles": ["X": "x.json"]]]]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertTrue(diagnostics(plan, "W_RESOURCE_BUNDLE_MERGED").isEmpty)
    }

    func testOnlyResourcesMeansNoSources() throws {
        let s = try Scratch()
        try s.write("Res/a.json")
        let plan = try s.plan(spec: spec(["resources": "Res/*.json"]))
        XCTAssertEqual(codes(plan), ["E_NO_SOURCES"])
    }

    func testOversizedFileBlocks() throws {
        let s = try Scratch()
        try s.write("Lib/A.swift")
        try s.write("Res/big.json", String(repeating: "x", count: Int(Limits.maxFileBytes) + 1))
        let plan = try s.plan(spec: spec(["source_files": "Lib/*.swift", "resources": "Res/big.json"]))
        XCTAssertEqual(codes(plan), ["E_FILE_TOO_LARGE"])
    }

    // MARK: Links

    func testLinksComeFromRootAndSelectedSubspecsOnly() throws {
        let s = try Scratch()
        try s.write("Root.swift")
        try s.write("Audio/Player.swift")
        try s.write("Maps/Map.swift")
        let plan = try s.plan(spec: spec([
            "source_files": "Root.swift",
            "frameworks": ["Foundation"],
            "libraries": "z",
            "default_subspecs": "Audio",
            "subspecs": [
                ["name": "Audio", "source_files": "Audio/*.swift", "frameworks": ["AVFoundation", "Foundation"]],
                ["name": "Maps", "source_files": "Maps/*.swift", "frameworks": "MapKit", "libraries": "sqlite3"],
            ],
        ]))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(settingNames(plan, "linkedFramework"), ["AVFoundation", "Foundation"])
        XCTAssertEqual(settingNames(plan, "linkedLibrary"), ["z"])
        XCTAssertEqual(plan.graph.first { $0.name == "Kit/Maps" }?.frameworks, ["MapKit"])
    }

    // MARK: Selection

    private func layered(_ s: Scratch) throws -> [String: Any] {
        for f in ["Core", "Geo", "Routing", "Maps", "Labs"] { try s.write("\(f)/\(f).swift") }
        return spec([
            "default_subspecs": "Maps",
            "subspecs": [
                ["name": "Core", "source_files": "Core/*.swift"],
                ["name": "Geo", "source_files": "Geo/*.swift", "dependencies": ["Kit/Core": ["2.0.0"]]],
                ["name": "Routing", "source_files": "Routing/*.swift",
                 "dependencies": ["Kit/Geo": ["= 2.0.0"], "Kit/Core": []]],
                ["name": "Maps", "source_files": "Maps/*.swift", "dependencies": ["Kit/Routing": [], "Kit/Geo": []]],
                ["name": "Labs", "source_files": "Labs/*.swift"],
            ],
        ])
    }

    func testDiamondClosureFromDefaultSubspec() throws {
        let s = try Scratch()
        let plan = try s.plan(spec: try layered(s))
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.selectedSubspecs, ["Kit", "Kit/Core", "Kit/Geo", "Kit/Maps", "Kit/Routing"])
        XCTAssertFalse(plan.sources.contains("Labs/Labs.swift"))
    }

    func testExplicitSelectionPullsOnlyItsClosure() throws {
        let s = try Scratch()
        let plan = try s.plan(spec: try layered(s), subspecs: ["Geo"])
        XCTAssertEqual(plan.selectedSubspecs, ["Kit", "Kit/Core", "Kit/Geo"])
        XCTAssertEqual(plan.sources, ["Core/Core.swift", "Geo/Geo.swift"])
    }

    func testRootPlusExtraSubspecAddsToDefaults() throws {
        let s = try Scratch()
        let plan = try s.plan(spec: try layered(s), subspecs: ["Kit", "Kit/Labs"])
        XCTAssertEqual(plan.selectedSubspecs, ["Kit", "Kit/Core", "Kit/Geo", "Kit/Labs", "Kit/Maps", "Kit/Routing"])
    }

    func testDefaultSubspecsNoneSelectsRootOnly() throws {
        let s = try Scratch()
        try s.write("Root.swift")
        try s.write("Extras/X.swift")
        let plan = try s.plan(spec: spec(["source_files": "Root.swift", "default_subspecs": "none",
                                          "subspecs": [["name": "Extras", "source_files": "Extras/*.swift"]]]))
        XCTAssertEqual(plan.selectedSubspecs, ["Kit"])
        XCTAssertEqual(plan.sources, ["Root.swift"])
        XCTAssertTrue(diagnostics(plan, "W_DEFAULT_ALL_SUBSPECS").isEmpty)
    }

    func testUnknownOrInvalidRequestsBlock() throws {
        let s = try Scratch()
        let base = try layered(s)
        XCTAssertTrue(codes(try s.plan(spec: base, subspecs: ["Nope"])).contains("E_UNKNOWN_SUBSPEC"))
        XCTAssertTrue(codes(try s.plan(spec: base, subspecs: ["Kit/Geo/Deep"])).contains("E_UNKNOWN_SUBSPEC"))
        XCTAssertTrue(codes(try s.plan(spec: base, subspecs: ["Other/Geo"])).contains("E_UNKNOWN_SUBSPEC"))
    }

    func testSubspecDependingOnUnknownSiblingBlocks() throws {
        let s = try Scratch()
        try s.write("A.swift")
        let plan = try s.plan(spec: spec(["source_files": "A.swift",
                                          "subspecs": [["name": "UI", "dependencies": ["Kit/Ghost": []]]]]))
        XCTAssertEqual(diagnostics(plan, "E_UNKNOWN_SUBSPEC").map { $0.message }, ["depends on unknown same-pod spec 'Kit/Ghost'"])
    }

    // MARK: Consumers

    func testEqualClosuresMatchWhenRootHasNoContent() throws {
        let s = try Scratch()
        try s.write("Core/Core.swift")
        try s.write("Extras/X.swift")
        let plan = try s.plan(spec: spec([
            "default_subspecs": ["Core"],
            "subspecs": [["name": "Core", "source_files": "Core/*.swift"],
                         ["name": "Extras", "source_files": "Extras/*.swift"]],
        ]), consumers: #"{"consumers":[{"target":"AppA"},{"target":"AppB","subspecs":["Core"]}]}"#)
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.consumers.map { $0.effectiveSubspecs }, [["Kit", "Kit/Core"], ["Kit", "Kit/Core"]])
        XCTAssertTrue(plan.consumers.allSatisfy { $0.matchesStagedPackage })
        XCTAssertEqual(plan.consumers[1].requestedSubspecs, ["Kit/Core"])
    }

    func testConsumerWiringNamesTheModuleProduct() throws {
        let s = try Scratch()
        try s.write("Lib/A.swift")
        let plan = try s.plan(spec: spec(["name": "orbit-ui", "source_files": "Lib/*.swift"]),
                              consumers: #"{"consumers":[{"target":"App"}]}"#)
        XCTAssertEqual(plan.consumers.first?.product, "orbit_ui")
        XCTAssertEqual(plan.consumers.first?.projectChanges, [
            "add a local Swift package reference to the staged 'orbit-ui' directory (not performed)",
            "link package product 'orbit_ui' to target 'App' (not performed)",
            "remove pod 'orbit-ui' from the Podfile entry for 'App' by hand (not performed)",
        ])
    }

    func testEmptyConsumerListFallsBackToRootSelection() throws {
        let s = try Scratch()
        try s.write("Lib/A.swift")
        let plan = try s.plan(spec: spec(["source_files": "Lib/*.swift"]), consumers: #"{"consumers":[]}"#)
        XCTAssertEqual(plan.status, "ok", "\(plan.diagnostics)")
        XCTAssertEqual(plan.consumers, [])
        XCTAssertTrue(diagnostics(plan, "W_NO_CONSUMERS").isEmpty, "a consumers file was given")
    }

    // MARK: Determinism

    func testComplexPlanIsDeterministic() throws {
        let s = try Scratch()
        let base = try layered(s)
        let a = try PlanEncoder.encode(s.plan(spec: base))
        let b = try PlanEncoder.encode(s.plan(spec: base))
        XCTAssertEqual(a, b)
        XCTAssertFalse(a.contains(s.dir.path))
    }
}
