import XCTest
@testable import Pod2SwiftPMKit

/// How each podspec attribute is read, converted, warned about or refused.
final class SpecParserTests: XCTestCase {

    // MARK: Names and modules

    func testHyphenatedPodNameDerivesModule() throws {
        let (pod, diags) = parseSpec(rootSpec(["name": "orbit-ui"]))
        XCTAssertEqual(pod?.name, "orbit-ui")
        XCTAssertEqual(pod?.module, "orbit_ui")
        XCTAssertEqual(blockerCodes(diags), [])
    }

    func testExplicitModuleNameWins() throws {
        let (pod, diags) = parseSpec(rootSpec(["name": "Prism.swift", "module_name": "Prism"]))
        XCTAssertEqual(pod?.module, "Prism")
        XCTAssertEqual(blockerCodes(diags), [])
    }

    func testInvalidModuleNameIsFatal() {
        for bad: Any in ["1Prism", "Prism-UI", "", 42] {
            let (pod, diags) = parseSpec(rootSpec(["module_name": bad]))
            XCTAssertNil(pod, "\(bad)")
            XCTAssertEqual(blockerCodes(diags), ["E_MODULE_NAME"], "\(bad)")
        }
    }

    func testModuleNameIsRootOnly() {
        let (_, diags) = parseSpec(rootSpec(["subspecs": [["name": "Core", "module_name": "CoreKit"]]]))
        XCTAssertEqual(blockerCodes(diags), ["E_SPEC_UNSUPPORTED_ATTRIBUTE"])
    }

    func testInvalidRootNameOrVersionIsFatal() {
        for spec in [rootSpec(["name": "has space"]), rootSpec(["name": 42]), rootSpec(["version": "1.0 beta"]),
                     rootSpec(["version": 1.0])] {
            let (pod, diags) = parseSpec(spec)
            XCTAssertNil(pod)
            XCTAssertEqual(blockerCodes(diags), ["E_SPEC_INVALID"])
        }
    }

    // MARK: Platforms

    func testAllApplePlatformsAreRead() throws {
        let (pod, diags) = parseSpec(rootSpec(["platforms": [
            "ios": "13.0", "osx": "10.15", "tvos": "13", "watchos": "6.0", "visionos": "1.0",
        ]]))
        XCTAssertEqual(pod?.platforms, ["ios": "13.0", "osx": "10.15", "tvos": "13", "watchos": "6.0", "visionos": "1.0"])
        XCTAssertEqual(blockerCodes(diags), [])
    }

    func testMacosAliasIsCanonicalizedToOsx() {
        let (pod, _) = parseSpec(rootSpec(["platforms": ["macos": "12.0"]]))
        XCTAssertEqual(pod?.platforms, ["osx": "12.0"])
        let (_, twice) = parseSpec(rootSpec(["platforms": ["macos": "12.0", "osx": "11.0"]]))
        XCTAssertEqual(blockerCodes(twice), ["E_SPEC_INVALID"])
    }

    func testPlatformProblems() {
        let cases: [([String: Any], [String])] = [
            (["platforms": ["ios": NSNull()]], ["E_PLATFORM_UNSUPPORTED", "E_SPEC_INVALID"]),  // `s.platform = :ios`
            (["platforms": ["ios": "latest"]], ["E_PLATFORM_UNSUPPORTED", "E_SPEC_INVALID"]),
            (["platforms": ["ios": "15.0", "android": "8.0"]], ["E_PLATFORM_UNSUPPORTED"]),
            (["platforms": [String: Any]()], ["E_PLATFORM_UNSUPPORTED"]),
            (["platforms": "ios"], ["E_PLATFORM_UNSUPPORTED", "E_SPEC_INVALID"]),
            (["platforms": ["ios": "15.0", "osx": "12.0"], "osx": ["source_files": "Mac/*.swift"]], ["E_PLATFORM_OVERRIDE"]),
            (["platforms": ["ios": "15.0", "osx": "12.0"], "ios": ["ios": ["frameworks": "UIKit"]]], ["E_PLATFORM_OVERRIDE"]),
            (["subspecs": [["name": "UI", "platforms": ["osx": "12.0"]]]], ["E_PLATFORM_OVERRIDE"]),
            // These convert: a block for the only platform applies, an undeclared platform's
            // block never applies, and a subspec may raise a deployment target.
            (["ios": ["frameworks": "UIKit", "source_files": "Lib/*.swift"]], []),
            (["osx": ["source_files": "Mac/*.swift"]], []),
            (["subspecs": [["name": "UI", "platforms": ["ios": "16.0"]]]], []),
        ]
        for (extra, expected) in cases {
            let (_, diags) = parseSpec(rootSpec(extra))
            XCTAssertEqual(blockerCodes(diags), expected, "\(extra)")
        }
        let (_, missing) = parseSpec(["name": "Pod", "version": "1.0"])
        XCTAssertEqual(blockerCodes(missing), ["E_PLATFORM_UNSUPPORTED"])
    }

    // MARK: Same-pod dependencies

    func testSamePodRequirementSpellings() {
        let accepted: [Any] = [[String](), ["1.2.0"], ["= 1.2.0"], ["=1.2.0"], [" = 1.2.0 "], ["1.2.0", "= 1.2.0"]]
        let refused: [Any] = [["~> 1.2"], ["1.2.1"], ["> 1.0"], [">= 1.0", "< 2.0"], "1.2.0", [1.2]]
        for requirement in accepted {
            let (pod, diags) = parseSpec(rootSpec(["subspecs": [
                ["name": "Core"], ["name": "UI", "dependencies": ["Pod/Core": requirement]],
            ]]))
            XCTAssertEqual(blockerCodes(diags), [], "\(requirement) should be accepted")
            XCTAssertEqual(pod?.nodes["Pod/UI"]?.dependencies, ["Pod/Core"])
        }
        for requirement in refused {
            let (_, diags) = parseSpec(rootSpec(["subspecs": [
                ["name": "Core"], ["name": "UI", "dependencies": ["Pod/Core": requirement]],
            ]]))
            XCTAssertEqual(blockerCodes(diags), ["E_INTERNAL_REQUIREMENT"], "\(requirement) should be refused")
        }
    }

    func testDependencyClassification() {
        let (pod, diags) = parseSpec(rootSpec([
            "dependencies": ["Pod": [], "NetLayer": ["~> 5.0"], "has space": [], "Pod/Core/Deep": [], "Pod/A/B/C/D": []],
        ]))
        XCTAssertEqual(diags.filter { $0.severity == .blocker }.map { "\($0.code) \($0.subject)" }, [
            "E_EXTERNAL_DEPENDENCY Pod.dependencies",             // unsafe name is not echoed
            "E_INTERNAL_REQUIREMENT Pod.dependencies.Pod",
            "E_NESTED_SUBSPECS Pod.dependencies.Pod/A/B/C/D",
        ])
        // Other pods are resolved later through --dependency-map, and only if the spec is selected.
        XCTAssertEqual(pod?.root.externalDependencies, [ExternalDependency(name: "NetLayer", requirements: ["~> 5.0"], platform: nil)])
        XCTAssertEqual(pod?.root.dependencies, ["Pod/Core/Deep"])
        let (_, wrongType) = parseSpec(rootSpec(["dependencies": ["NetLayer"]]))
        XCTAssertEqual(blockerCodes(wrongType), ["E_SPEC_INVALID"])
    }

    // MARK: Links

    func testFrameworksAndLibraries() throws {
        let (pod, diags) = parseSpec(rootSpec(["frameworks": "UIKit", "libraries": ["z", "c++", "sqlite3"]]))
        XCTAssertEqual(blockerCodes(diags), [])
        XCTAssertEqual(pod?.nodes["Pod"]?.frameworks.map { $0.name }, ["UIKit"])
        XCTAssertEqual(pod?.nodes["Pod"]?.libraries.map { $0.name }, ["z", "c++", "sqlite3"])

        let invalid: [[String: Any]] = [
            ["frameworks": ["UIKit", "Core Data"]],
            ["frameworks": ["UIKit.framework"]],
            ["frameworks": 42],
            ["libraries": ["../evil"]],
            ["libraries": ["-lz"]],
        ]
        for extra in invalid {
            let (_, d) = parseSpec(rootSpec(extra))
            XCTAssertEqual(blockerCodes(d), ["E_SPEC_INVALID"], "\(extra)")
        }
        let (weakPod, weak) = parseSpec(rootSpec(["weak_frameworks": "SwiftUI"]))
        XCTAssertEqual(blockerCodes(weak), [])
        XCTAssertEqual(warningCodes(weak), ["W_WEAK_FRAMEWORK_LINKED"], "SwiftPM cannot weak-link")
        XCTAssertEqual(weakPod?.root.frameworks.map { $0.name }, ["SwiftUI"])
    }

    // MARK: Resources and files

    func testResourceBundlesAndExcludes() throws {
        let (pod, diags) = parseSpec(rootSpec([
            "exclude_files": "Sources/Internal",
            "resource_bundles": ["Kit": "Res/*.txt", "Kit_Privacy": ["PrivacyInfo.xcprivacy"]],
        ]))
        XCTAssertEqual(blockerCodes(diags), [])
        XCTAssertEqual(pod?.nodes["Pod"]?.excludeFiles, ["Sources/Internal"])
        XCTAssertEqual(pod?.nodes["Pod"]?.resourceBundles, ["Kit": ["Res/*.txt"], "Kit_Privacy": ["PrivacyInfo.xcprivacy"]])

        for bad: [String: Any] in [["resource_bundles": "Res/*.txt"], ["resource_bundles": ["bad name": "x.txt"]],
                                   ["resource_bundles": ["Kit": [1]]], ["exclude_files": [true]]] {
            let (_, d) = parseSpec(rootSpec(bad))
            XCTAssertEqual(blockerCodes(d), ["E_SPEC_INVALID"], "\(bad)")
        }
    }

    // MARK: Ignored and refused attributes

    func testIgnoredAttributesOnlyWarn() {
        let (pod, diags) = parseSpec(rootSpec([
            "testspecs": [["name": "Tests", "test_type": "unit", "source_files": "Tests/*.swift"]],
            "appspecs": [["name": "Demo", "source_files": "Demo/*.swift"]],
            "preserve_paths": "scripts/*.sh",
            "swift_versions": ["5.9"],
            "static_framework": true,
            "requires_arc": true,
            "prefix_header_file": false,
            "summary": "s", "homepage": "https://example.invalid", "license": ["type": "MIT"],
        ]))
        XCTAssertNotNil(pod)
        XCTAssertEqual(blockerCodes(diags), [])
        XCTAssertEqual(Set(warningCodes(diags)), [
            "W_TEST_SPECS_IGNORED", "W_APP_SPECS_IGNORED", "W_PRESERVE_PATHS_IGNORED", "W_STATIC_FRAMEWORK_IGNORED",
        ])
        XCTAssertEqual(pod?.root.swiftVersions, ["5"], "swift_versions now become swiftLanguageVersions")
    }

    func testRefusedAttributesHaveSpecificCodes() {
        let cases: [(String, Any, String)] = [
            ("prepare_command", "make", "E_PREPARE_COMMAND"),
            ("script_phases", [["name": "x", "script": "y"]], "E_SCRIPT_PHASE"),
            ("vendored_libraries", "libcore.a", "E_VENDORED_BINARY"),
            ("pod_target_xcconfig", ["OTHER_SWIFT_FLAGS": "-enable-testing"], "E_CUSTOM_XCCONFIG"),
            ("pod_target_xcconfig", ["HEADER_SEARCH_PATHS": "$(PODS_ROOT)/x"], "E_CUSTOM_XCCONFIG"),
            ("user_target_xcconfig", ["A": "B"], "E_CUSTOM_XCCONFIG"),
            ("module_map", "Lib/module.modulemap", "E_OBJC_HEADERS"),
            ("prefix_header_file", "Lib/Prefix.pch", "E_OBJC_HEADERS"),
            ("requires_arc", false, "E_SPEC_UNSUPPORTED_ATTRIBUTE"),
            ("compiler_flags", "-O3", "E_SPEC_UNSUPPORTED_ATTRIBUTE"),
            ("compiler_flags", "-fno-objc-arc", "E_SPEC_UNSUPPORTED_ATTRIBUTE"),
            ("info_plist", ["A": "B"], "E_SPEC_UNSUPPORTED_ATTRIBUTE"),
        ]
        for (key, value, code) in cases {
            let (_, diags) = parseSpec(rootSpec([key: value]))
            XCTAssertEqual(blockerCodes(diags), [code], key)
            XCTAssertTrue(diags.allSatisfy { !$0.remediation.isEmpty && $0.remediation != "See README limitations." }, key)
        }
    }

    // MARK: Subspec structure

    func testSubspecStructure() {
        let (pod, ok) = parseSpec(rootSpec([
            "default_subspecs": ["Pod/UI", "Core-Swift"],
            "subspecs": [["name": "Core-Swift"], ["name": "UI"]],
        ]))
        XCTAssertEqual(blockerCodes(ok), [])
        XCTAssertEqual(pod?.root.children, ["Pod/Core-Swift", "Pod/UI"])
        XCTAssertEqual(pod?.root.defaultSubspecs, ["Pod/UI", "Pod/Core-Swift"])

        let (none, _) = parseSpec(rootSpec(["default_subspecs": "none", "subspecs": [["name": "UI"]]]))
        XCTAssertEqual(none?.root.defaultSubspecs, [], "`:none` exports as \"none\"")

        let cases: [([String: Any], String)] = [
            (["subspecs": [["name": "UI"], ["name": "UI"]]], "E_SPEC_INVALID"),
            (["subspecs": [["source_files": "x.swift"]]], "E_SPEC_INVALID"),
            (["subspecs": ["UI"]], "E_SPEC_INVALID"),
            (["subspecs": [["name": "A", "subspecs": [["name": "B", "subspecs": [["name": "C", "subspecs": [["name": "D"]]]]]]]]], "E_NESTED_SUBSPECS"),
            (["default_subspecs": ["A/B/C/D/E"]], "E_UNKNOWN_SUBSPEC"),
            (["subspecs": Array(repeating: ["name": "X"], count: 101)], "E_FILE_CAP"),
        ]
        for (extra, code) in cases {
            let (_, diags) = parseSpec(rootSpec(extra))
            XCTAssertTrue(blockerCodes(diags).contains(code), "\(code): \(diags)")
        }
    }

    // MARK: Consumers file

    func testConsumerFileValidation() {
        func parse(_ json: String) -> ([ConsumerRequest], [Diagnostic]) {
            let sink = DiagnosticSink()
            let result = ConsumerParser.parse(Data(json.utf8), sink: sink)
            return (result, sink.sorted)
        }
        let (good, none) = parse(#"{"consumers":[{"target":"AppB","subspecs":["UI"]},{"target":"App-A"}]}"#)
        XCTAssertEqual(good.map { $0.target }, ["App-A", "AppB"], "sorted by target")
        XCTAssertEqual(good.map { $0.subspecs }, [[], ["UI"]])
        XCTAssertTrue(none.isEmpty)

        let many = (0..<21).map { #"{"target":"T\#($0)"}"# }.joined(separator: ",")
        for json in [
            #"{"consumers":[], "extra":1}"#,
            #"[{"target":"A"}]"#,
            #"{"consumers":[{"target":"App.Main"}]}"#,
            #"{"consumers":[{"target":"A","subspecs":[1]}]}"#,
            #"{"consumers":[{"target":"A","subspecs":["a/b/c/d/e"]}]}"#,
            #"{"consumers":[{"target":"A","linkage":"static"}]}"#,
            #"{"consumers":[{"target":"A"},{"target":"A"}]}"#,
            "{\"consumers\":[\(many)]}",
            "not json",
        ] {
            XCTAssertEqual(blockerCodes(parse(json).1), ["E_CONSUMER_INVALID"], json)
        }
    }
}
