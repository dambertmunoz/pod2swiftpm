import XCTest
@testable import Pod2SwiftPMKit

final class LockfileTests: XCTestCase {
    /// Shapes copied from real lockfiles: quoted names with '+', two-part requirements,
    /// backticks in DEPENDENCIES, quoted :path values and checkout options.
    let sample = """
    PODS:
      - AppAuth (1.7.6):
        - AppAuth/Core (= 1.7.6)
        - AppAuth/ExternalUserAgent (= 1.7.6)
      - AppAuth/Core (1.7.6)
      - "GoogleUtilities/NSData+zlib (8.1.0)":
        - GoogleUtilities/Privacy
      - FirebaseAuth (12.8.0):
        - "GoogleUtilities/NSData+zlib (~> 8.1)"
        - GTMSessionFetcher/Core (< 6.0, >= 3.4)
      - Flutter (1.0.0)
      - GTMSessionFetcher/Core (3.5.0)
      - GoogleUtilities/Privacy (8.1.0)

    DEPENDENCIES:
      - AppAuth
      - "FirebaseFirestore (from `https://github.com/invertase/firestore-ios-sdk-frameworks.git`, tag `12.8.0`)"
      - Flutter (from `Flutter`)

    SPEC REPOS:
      trunk:
        - AppAuth
        - FirebaseAuth
        - GoogleUtilities
        - GTMSessionFetcher
      git@example.invalid:company/specs.git:
        - Private

    EXTERNAL SOURCES:
      Flutter:
        :path: Flutter
      plugin:
        :path: ".symlinks/plugins/plugin/ios"
      FirebaseFirestore:
        :git: https://github.com/invertase/firestore-ios-sdk-frameworks.git
        :tag: 12.8.0

    CHECKOUT OPTIONS:
      FirebaseFirestore:
        :git: https://github.com/invertase/firestore-ios-sdk-frameworks.git
        :tag: 12.8.0

    SPEC CHECKSUMS:
      AppAuth: d4f13a8fe0baf391b2108511793e4b479691fb73

    PODFILE CHECKSUM: 0000000000000000000000000000000000000000

    COCOAPODS: 1.16.2

    """

    func testParsesRealShapes() throws {
        let lock = try Lockfile.parse(sample)
        XCTAssertEqual(lock.rootPods, ["AppAuth", "FirebaseAuth", "Flutter", "GoogleUtilities", "GTMSessionFetcher"])
        XCTAssertEqual(lock.activatedSpecs(of: "AppAuth"), ["AppAuth", "AppAuth/Core"])
        XCTAssertEqual(lock.activatedSpecs(of: "GoogleUtilities"), ["GoogleUtilities/NSData+zlib", "GoogleUtilities/Privacy"])
        XCTAssertEqual(lock.version(of: "GoogleUtilities"), "8.1.0")
        XCTAssertEqual(lock.podDependencies(of: "FirebaseAuth"), ["GoogleUtilities", "GTMSessionFetcher"])
        XCTAssertEqual(lock.podDependencies(of: "AppAuth"), [], "same-pod subspecs are not pod dependencies")
        let auth = lock.specs.first { $0.name == "FirebaseAuth" }
        XCTAssertEqual(auth?.dependencies.last, .init(name: "GTMSessionFetcher/Core", requirements: ["< 6.0", ">= 3.4"]))
        XCTAssertEqual(Set(lock.direct.keys), ["AppAuth", "FirebaseFirestore", "Flutter"])
        XCTAssertEqual(lock.externalSources["plugin"]?[":path"], ".symlinks/plugins/plugin/ios")
        XCTAssertEqual(lock.externalSources["FirebaseFirestore"]?[":git"], "https://github.com/invertase/firestore-ios-sdk-frameworks.git")
        XCTAssertEqual(lock.specRepo(of: "AppAuth"), "trunk")
        XCTAssertEqual(lock.specRepo(of: "Private"), "git@example.invalid:company/specs.git")
        XCTAssertEqual(lock.checksums["AppAuth"], "d4f13a8fe0baf391b2108511793e4b479691fb73")
        XCTAssertEqual(lock.cocoapodsVersion, "1.16.2")
    }

    func testEntrySplitting() {
        XCTAssertEqual(Lockfile.splitEntry("Name (from `a (b)`)").0, "Name")
        XCTAssertEqual(Lockfile.splitEntry("Flutter").1, nil)
        XCTAssertEqual(Lockfile.requirement("X (~> 1.0)").requirements, ["~> 1.0"])
        XCTAssertEqual(Lockfile.requirement("X").requirements, [])
    }

    func testRefusesWhatIsNotAPodfileLock() {
        XCTAssertThrowsError(try Lockfile.parse("PODS: [A, B]\n"))
        XCTAssertThrowsError(try Lockfile.parse("PODS:\n\t- A (1.0)\n"))
        XCTAssertThrowsError(try Lockfile.parse("DEPENDENCIES:\n  - A\n"), "no PODS section")
        XCTAssertThrowsError(try Lockfile.parse("PODS:\n  - A\n"), "an entry without a version")
        XCTAssertThrowsError(try Lockfile.parse("PODS:\n  - \"A (1.0)\n"), "unterminated quote")
    }

    func testYAMLSubset() throws {
        let node = try YAMLSubset.parse("a:\n- x\n- 'it''s'\nb: \"q\\\"uote\"\nc:\n  :path: \"p\"\n")
        XCTAssertEqual(node["a"]?.items.compactMap { $0.string }, ["x", "it's"])
        XCTAssertEqual(node["b"]?.string, "q\"uote")
        XCTAssertEqual(node["c"]?[":path"]?.string, "p")
        XCTAssertThrowsError(try YAMLSubset.parse("a: 1\na: 2\n"), "duplicate key")
        XCTAssertThrowsError(try YAMLSubset.parse("a:\n  - x\n  y: 1\n"), "list and map mixed")
    }
}
