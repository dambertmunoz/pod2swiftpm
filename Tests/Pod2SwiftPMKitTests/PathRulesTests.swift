import XCTest
@testable import Pod2SwiftPMKit

/// The path grammar and glob semantics every podspec pattern goes through.
final class PathRulesTests: XCTestCase {

    // MARK: Braces

    func testBraceExpansionFollowsCocoaPodsSpelling() throws {
        XCTAssertEqual(try PathRules.expandBraces("Sources/**/*.{h,m,swift}").get(),
                       ["Sources/**/*.h", "Sources/**/*.m", "Sources/**/*.swift"])
        XCTAssertEqual(try PathRules.expandBraces("{Core,UI}/*.swift").get(), ["Core/*.swift", "UI/*.swift"])
        XCTAssertEqual(try PathRules.expandBraces("Kit{,Extras}.swift").get(), ["Kit.swift", "KitExtras.swift"])
        XCTAssertEqual(try PathRules.expandBraces("{A,B}/{x,y}.txt").get(), ["A/x.txt", "A/y.txt", "B/x.txt", "B/y.txt"])
        XCTAssertEqual(try PathRules.expandBraces("*.{swift}").get(), ["*.swift"])
        XCTAssertEqual(try PathRules.expandBraces("{a,a}.swift").get(), ["a.swift"], "duplicates collapse")
        XCTAssertEqual(try PathRules.expandBraces("Plain/Path.swift").get(), ["Plain/Path.swift"])
    }

    func testBraceExpansionIsBounded() {
        let rejected = [
            "Lib/{A,{B,C}}.swift",          // nested
            "Lib/{A,B.swift",                // unbalanced open
            "Lib/A,B}.swift",                // unbalanced close
            "{a}/{b}/{c}/{d}/{e}.swift",     // more than four groups
            "{a,b,c,d,e}/{a,b,c,d,e}/{a,b,c,d,e}.swift",   // 125 alternatives
        ]
        for pattern in rejected {
            guard case .failure(let problem) = PathRules.expandBraces(pattern) else {
                return XCTFail("\(pattern) should be rejected")
            }
            XCTAssertEqual(problem.code, "E_GLOB_UNSUPPORTED", pattern)
        }
    }

    // MARK: Wildcards

    func testWildcardMatchingIsCaseInsensitiveLikeFnmatchCasefold() {
        let cases: [(String, String, Bool)] = [
            ("*.swift", "View.swift", true),
            ("*.swift", "View.SWIFT", true),
            ("*.swift", "View.swiftx", false),
            ("*Tests.swift", "ParserTests.swift", true),
            ("*Tests.swift", "Parser.swift", false),
            ("Debug*", "DebugMenu.swift", true),
            ("Debug*.swift", "DebugMenu.swift", true),
            ("Debug*.swift", "Menu.swift", false),
            ("*a*b*", "xaybz", true),
            ("a*b", "ab", true),
            ("a*b", "acb", true),
            ("a*b", "acbd", false),
            ("**", "anything.txt", true),
            ("*", "", true),
            ("x", "x", true),
            ("x", "y", false),
        ]
        for (pattern, name, expected) in cases {
            XCTAssertEqual(PathRules.wildcardMatch(pattern, name), expected, "\(pattern) vs \(name)")
        }
    }

    func testCompileProducesSegmentsPerAlternative() throws {
        XCTAssertEqual(try PathRules.compile("Sources/Kit/").get(), [[.literal("Sources"), .literal("Kit")]],
                       "a trailing slash is CocoaPods' directory spelling")
        XCTAssertEqual(try PathRules.compile("Res/icon@2x.png").get(), [[.literal("Res"), .literal("icon@2x.png")]])
        XCTAssertEqual(try PathRules.compile("**/*.swift").get(), [[.doubleStar, .wildcard("*.swift")]])
        XCTAssertEqual(try PathRules.compile("A/**").get(), [[.literal("A"), .wildcard("**")]],
                       "a final ** behaves like * (fnmatch with FNM_PATHNAME)")
        XCTAssertEqual(try PathRules.compile("{A,B}/*.swift").get(),
                       [[.literal("A"), .wildcard("*.swift")], [.literal("B"), .wildcard("*.swift")]])
        XCTAssertTrue(PathRules.isPlainPattern("Sources/Kit/"))
        XCTAssertFalse(PathRules.isPlainPattern("Sources/*"))
        XCTAssertFalse(PathRules.isPlainPattern("Sources/{A,B}"))
        XCTAssertFalse(PathRules.isPlainPattern("Sources/{Kit}"), "braces are expanded after CocoaPods' directory check")
    }

    func testCompileRejectsUnsafeOrUnsupportedPatterns() {
        let cases: [(String, String)] = [
            ("", "E_PATH_UNSAFE"),
            ("../outside/*.swift", "E_PATH_UNSAFE"),
            ("Lib/../../x.swift", "E_PATH_UNSAFE"),
            ("/etc/*.swift", "E_PATH_UNSAFE"),
            ("Lib//A.swift", "E_PATH_UNSAFE"),
            ("Lib/./A.swift", "E_PATH_UNSAFE"),
            (".git/config", "E_PATH_UNSAFE"),
            ("Lib/.hidden/A.swift", "E_PATH_UNSAFE"),
            ("Lib/My File.swift", "E_PATH_UNSAFE"),
            ("Lib\\A.swift", "E_PATH_UNSAFE"),
            ("~/A.swift", "E_PATH_UNSAFE"),
            ("Lib/Café.swift", "E_PATH_UNSAFE"),
            ("Lib/A.swift\n", "E_PATH_UNSAFE"),
            ("Sources//", "E_PATH_UNSAFE"),
            (String(repeating: "a/", count: 12) + "x.swift", "E_PATH_UNSAFE"),
            (String(repeating: "a", count: 201), "E_PATH_UNSAFE"),
            ("Lib/?.swift", "E_GLOB_UNSUPPORTED"),
            ("Lib/[A-Z].swift", "E_GLOB_UNSUPPORTED"),
            ("Lib/[!A].swift", "E_GLOB_UNSUPPORTED"),
            ("Lib/A].swift", "E_GLOB_UNSUPPORTED"),
            ("Lib/{A,{B}}.swift", "E_GLOB_UNSUPPORTED"),
        ]
        for (pattern, code) in cases {
            guard case .failure(let problem) = PathRules.compile(pattern) else {
                return XCTFail("\(pattern.debugDescription) should be rejected")
            }
            XCTAssertEqual(problem.code, code, pattern.debugDescription)
        }
    }

    func testLiteralParseRefusesWildcards() {
        guard case .failure(let problem) = PathRules.parse("Lib/*.swift", allowGlob: false) else {
            return XCTFail("wildcards must not pass the literal grammar")
        }
        XCTAssertEqual(problem.code, "E_GLOB_UNSUPPORTED")
    }

    // MARK: Names

    func testPodAndSpecNames() {
        for ok in ["AuroraKit", "lottie-ios", "R.swift", "Kit+Extras", "_Private", "3DKit"] {
            XCTAssertTrue(PathRules.isPodName(ok), ok)
        }
        for bad in ["", ".hidden", "-flag", "has space", "a/b", "Café", String(repeating: "a", count: 65)] {
            XCTAssertFalse(PathRules.isPodName(bad), bad)
        }
        XCTAssertTrue(PathRules.isSpecName("Pod"))
        XCTAssertTrue(PathRules.isSpecName("Pod/Core-Swift"))
        XCTAssertTrue(PathRules.isSpecName("Pod/Core/Deep"))
        XCTAssertTrue(PathRules.isSpecName("Pod/A/B/C"))
        XCTAssertFalse(PathRules.isSpecName("Pod/A/B/C/D"), "deeper than three subspec levels")
        XCTAssertFalse(PathRules.isSpecName("Pod//Core"))
        XCTAssertFalse(PathRules.isSpecName("/Core"))
    }

    func testModuleNameDerivationMatchesCocoaPodsC99Identifier() {
        let cases = [
            ("lottie-ios", "lottie_ios"),
            ("3DKit", "_3DKit"),
            ("R.swift", "R_swift"),
            ("Kit+Extras", "Kit_Extras"),
            ("a--b", "a_b"),          // CocoaPods collapses runs with gsub(/_+/, '_')
            ("Foo-_Bar", "Foo_Bar"),
            ("Plain", "Plain"),
        ]
        for (name, module) in cases {
            XCTAssertEqual(PathRules.c99Identifier(name), module, name)
            XCTAssertTrue(PathRules.isIdentifier(module), module)
        }
    }

    func testPrintableNames() {
        XCTAssertEqual(PathRules.printable("Assets/icon@2x.png"), "Assets/icon@2x.png")
        XCTAssertEqual(PathRules.printable("Assets/é-dir"), "<unsafe-name>")
        XCTAssertEqual(PathRules.printable("Assets/\u{1b}[31m"), "<unsafe-name>")
        XCTAssertEqual(PathRules.printable("My File.swift"), "<unsafe-name>")
    }

    func testDeploymentVersions() {
        for ok in ["15", "15.0", "10.15", "10.15.1"] { XCTAssertTrue(PathRules.isDeploymentVersion(ok), ok) }
        for bad in ["", "15.", ".15", "v15", "15.0.0.1", "15.0-beta", "99999"] {
            XCTAssertFalse(PathRules.isDeploymentVersion(bad), bad)
        }
    }
}
