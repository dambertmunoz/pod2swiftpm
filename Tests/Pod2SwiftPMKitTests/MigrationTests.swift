import XCTest
@testable import Pod2SwiftPMKit

/// A CocoaPods project after `pod install`, built in a scratch folder.
final class MiniProject {
    let scratch: Scratch
    var project: URL { scratch.dir.appendingPathComponent("app") }
    var repos: URL { scratch.dir.appendingPathComponent("repos") }
    private var pods: [String] = []
    private var deps: [String: [String]] = [:]
    private var direct: [String] = []
    private var external: [String: String] = [:]
    private var specRepo: [String: String] = [:]
    private var checksums: [String: String] = [:]
    var deploymentTargets = "IPHONEOS_DEPLOYMENT_TARGET = 15.0;"

    init() throws {
        scratch = try Scratch()
        try FileManager.default.createDirectory(at: project.appendingPathComponent("Pods"), withIntermediateDirectories: true)
    }

    func file(_ rel: String, _ text: String = "// x\n") throws {
        try scratch.write(rel, text, under: project)
    }

    func specJSON(_ name: String, _ version: String, _ extra: [String: Any]) throws -> Data {
        var s: [String: Any] = ["name": name, "version": version, "platforms": ["ios": "13.0"],
                                "source": ["git": "https://example.invalid/\(name.lowercased()).git"]]
        for (k, v) in extra { s[k] = v }
        return try JSONSerialization.data(withJSONObject: s, options: [.sortedKeys, .prettyPrinted])
    }

    /// A pod from trunk: its spec in the sharded trunk layout, its files under Pods/<name>.
    /// "Base (~> 1.0)" -> ["Base": ["~> 1.0"]], for the podspec's own `dependencies`.
    func specDependencies(_ podDeps: [String]) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: podDeps.map { d in
            let r = Lockfile.requirement(d)
            return (r.name, r.requirements)
        })
    }

    func trunk(_ name: String, _ version: String = "1.0.0", spec extra: [String: Any] = ["source_files": "*.swift"],
               files: [String] = ["Code.swift"], deps podDeps: [String] = [], isDirect: Bool = true, repo: String = "trunk") throws {
        var extra = extra
        if !podDeps.isEmpty { extra["dependencies"] = specDependencies(podDeps) }
        let data = try specJSON(name, version, extra)
        let shard = (Migrator.md5Hex(name) ?? "000").prefix(3).map(String.init).joined(separator: "/")
        let dir = repo == "trunk" ? repos.appendingPathComponent("trunk/Specs/\(shard)/\(name)/\(version)")
                                  : repos.appendingPathComponent("\(repo)/\(name)/\(version)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: dir.appendingPathComponent("\(name).podspec.json"))
        checksums[name] = Migrator.sha1Hex(data)
        for f in files { try file("Pods/\(name)/\(f)", "public enum \(name)_\(f.filter { $0.isLetter }) {}\n") }
        add(name, version, podDeps, isDirect)
        specRepo[name] = repo == "trunk" ? "trunk" : "https://example.invalid/\(repo).git"
    }

    /// A development pod: its JSON in Pods/Local Podspecs, its files at `path`.
    func pathPod(_ name: String, at path: String, spec extra: [String: Any] = ["source_files": "*.swift"],
                 files: [String] = ["Code.swift"], deps podDeps: [String] = []) throws {
        var extra = extra
        if !podDeps.isEmpty { extra["dependencies"] = specDependencies(podDeps) }
        try file("Pods/Local Podspecs/\(name).podspec.json", String(decoding: try specJSON(name, "1.0.0", extra), as: UTF8.self))
        for f in files { try file("\(path)/\(f)") }
        add(name, "1.0.0", podDeps, true)
        external[name] = path
    }

    func add(_ name: String, _ version: String, _ podDeps: [String], _ isDirect: Bool) {
        pods.append("\(name) (\(version))")
        deps["\(name) (\(version))"] = podDeps
        if isDirect { direct.append(name) }
    }

    func lockText() -> String {
        var s = "PODS:\n"
        for p in pods.sorted() {
            let d = deps[p] ?? []
            s += d.isEmpty ? "  - \(p)\n" : "  - \(p):\n" + d.map { "    - \($0)\n" }.joined()
        }
        s += "\nDEPENDENCIES:\n" + direct.sorted().map { external[$0] != nil ? "  - \($0) (from `\(external[$0]!)`)\n" : "  - \($0)\n" }.joined()
        let byRepo = Dictionary(grouping: specRepo.keys, by: { specRepo[$0]! })
        if !byRepo.isEmpty {
            s += "\nSPEC REPOS:\n" + byRepo.keys.sorted().map { "  \($0):\n" + byRepo[$0]!.sorted().map { "    - \($0)\n" }.joined() }.joined()
        }
        if !external.isEmpty {
            s += "\nEXTERNAL SOURCES:\n" + external.keys.sorted().map { "  \($0):\n    :path: \"\(external[$0]!)\"\n" }.joined()
        }
        s += "\nSPEC CHECKSUMS:\n" + checksums.keys.sorted().map { "  \($0): \(checksums[$0]!)\n" }.joined()
        return s + "\nCOCOAPODS: 1.16.2\n"
    }

    /// Writes Podfile.lock, Manifest.lock and the Pods project, as `pod install` leaves them.
    func install(manifest: String? = nil) throws {
        let lock = lockText()
        try file("Podfile.lock", lock)
        try file("Pods/Manifest.lock", manifest ?? lock)
        try file("Pods/Pods.xcodeproj/project.pbxproj", "\t\t\t\t\(deploymentTargets)\n")
        try file("Pods/Target Support Files/Pods-App/Pods-App.debug.xcconfig", "")
    }

    func options(_ change: (inout MigrationOptions) -> Void = { _ in }) -> MigrationOptions {
        var o = MigrationOptions(projectPath: project.path, specRepoDirs: [repos.path])
        change(&o)
        return o
    }

    func plan(_ change: (inout MigrationOptions) -> Void = { _ in }) throws -> MigrationReport {
        try Migrator.plan(options(change)).report
    }
}

final class MigrationTests: XCTestCase {
    func pod(_ r: MigrationReport, _ name: String) -> MigrationReport.Pod? { r.pods.first { $0.name == name } }

    func testMissingLockfileIsAnInputError() throws {
        let s = try Scratch()
        var err = ""
        let code = CLI.run(arguments: ["migrate", "--project", s.dir.path], out: { _ in }, err: { err += $0 })
        XCTAssertEqual(code, 3)
        XCTAssertTrue(err.contains("no Podfile.lock"), err)
        XCTAssertEqual(CLI.run(arguments: ["migrate", "--bogus"], out: { _ in }, err: { _ in }), 2)
        XCTAssertEqual(CLI.run(arguments: ["migrate", "--pod"], out: { _ in }, err: { _ in }), 2)
    }

    func testPodsMustBeInstalledAndInSync() throws {
        let p = try MiniProject()
        try p.trunk("Kit")
        try p.install(manifest: "PODS:\n  - Kit (0.9.0)\n")
        let stale = try p.plan()
        XCTAssertEqual(stale.status, "blocked")
        XCTAssertEqual(stale.diagnostics.map { $0.code }, ["E_PODS_OUT_OF_SYNC"])
        XCTAssertTrue(stale.nextSteps.first?.contains("pod install") == true)

        try FileManager.default.removeItem(at: p.project.appendingPathComponent("Pods/Manifest.lock"))
        XCTAssertEqual(try p.plan().diagnostics.map { $0.code }, ["E_PODS_NOT_INSTALLED"])
    }

    func testDependencyOrderPathWiringAndPlatforms() throws {
        let p = try MiniProject()
        p.deploymentTargets = "IPHONEOS_DEPLOYMENT_TARGET = 15.0;\nIPHONEOS_DEPLOYMENT_TARGET = 12.0;"
        try p.trunk("Base", spec: ["source_files": "*.swift", "platforms": ["ios": "13.0", "osx": "12.0"]], isDirect: false)
        try p.trunk("Middle", deps: ["Base (~> 1.0)"], isDirect: false)
        try p.pathPod("App", at: "Modules/App", deps: ["Middle"])
        try p.install()
        let m = try Migrator.plan(p.options())
        XCTAssertEqual(m.report.status, "ok", "\(m.report.pods.map { ($0.name, $0.diagnostics) })")
        XCTAssertEqual(m.report.buildOrder, ["Base", "Middle", "App"])
        XCTAssertEqual(m.report.platforms, ["ios": "15.0"])
        XCTAssertEqual(pod(m.report, "Base")?.package?.platforms, ["ios": "15.0"], "narrowed to the app's platforms, raised to its target")
        XCTAssertEqual(pod(m.report, "App")?.source.kind, "path")
        XCTAssertEqual(pod(m.report, "Base")?.source.kind, "trunk")
        let middle = m.work["Middle"]?.plan?.swiftPackage
        XCTAssertEqual(middle?.dependencies.map { $0.path }, ["../Base"])
        XCTAssertEqual(m.report.umbrella?.products, ["App (App)"], "only what the Podfile asks for")
        XCTAssertEqual(m.report.appTargets, ["App"])
    }

    func testDependencyPlatformsAreAddedEvenWhenThePodOmitsThem() throws {
        let p = try MiniProject()
        p.deploymentTargets = "IPHONEOS_DEPLOYMENT_TARGET = 15.0;\nMACOSX_DEPLOYMENT_TARGET = 12.0;"
        try p.trunk("Base", spec: ["source_files": "*.swift", "platforms": ["ios": "13.0", "osx": "11.0"]], isDirect: false)
        try p.trunk("Top", spec: ["source_files": "*.swift", "platforms": ["ios": "13.0"]], deps: ["Base"])
        try p.install()
        let r = try p.plan()
        XCTAssertEqual(pod(r, "Base")?.package?.platforms, ["ios": "15.0", "osx": "12.0"])
        XCTAssertEqual(pod(r, "Top")?.package?.platforms, ["ios": "15.0", "osx": "12.0"], "SwiftPM refuses a package older than its dependency")
        XCTAssertEqual(r.umbrella?.platforms, ["ios": "15.0", "osx": "12.0"])
    }

    func testKnownPackagesAreReferencedAndTheirDependenciesSkipped() throws {
        let p = try MiniProject()
        try p.trunk("Alamofire", "5.9.1")
        try p.trunk("Kingfisher", "8.1.0", deps: ["Helper (~> 1.0)"])
        try p.trunk("Helper", isDirect: false)
        try p.trunk("Feed", deps: ["Alamofire (~> 5.0)", "Kingfisher (= 8.1.0)"])
        try p.install()
        let m = try Migrator.plan(p.options())
        let r = m.report
        XCTAssertEqual(r.status, "ok", "\(r.pods.map { ($0.name, $0.diagnostics) })")
        XCTAssertEqual(pod(r, "Alamofire")?.action, "map")
        XCTAssertEqual(pod(r, "Alamofire")?.mappedTo?.origin, "known")
        XCTAssertEqual(pod(r, "Alamofire")?.mappedTo?.requirement, .init(kind: "from", value: "5.9.1", upper: nil))
        XCTAssertEqual(pod(r, "Helper")?.action, "skip")
        XCTAssertEqual(pod(r, "Helper")?.reason, "only needed by Kingfisher, which maps to a Swift package")
        // The version CocoaPods resolved, whatever the podspec's requirement says.
        let feed = m.work["Feed"]?.plan?.swiftPackage
        XCTAssertEqual(feed?.dependencies.map { $0.requirement?.value }, ["5.9.1", "8.1.0"])
        XCTAssertTrue(r.nextSteps.contains { $0.contains("--no-known-packages") })

        let off = try p.plan { $0.useKnownPackages = false }
        XCTAssertEqual(pod(off, "Alamofire")?.action, "convert")
        XCTAssertEqual(pod(off, "Helper")?.action, "convert")
    }

    func testUserMapWinsAndUnusedEntriesWarn() throws {
        let p = try MiniProject()
        try p.trunk("Alamofire", "5.9.1")
        try p.install()
        let map = p.scratch.dir.appendingPathComponent("map.json")
        try Data(#"{"dependencies": {"Alamofire": {"url": "https://example.invalid/fork.git", "product": "Alamofire", "exact": "5.9.0"}, "Nope": {"path": "../Nope", "product": "Nope"}}}"#.utf8).write(to: map)
        let r = try p.plan { $0.mapPath = map.path }
        XCTAssertEqual(pod(r, "Alamofire")?.mappedTo?.origin, "map")
        XCTAssertEqual(pod(r, "Alamofire")?.mappedTo?.requirement, .init(kind: "exact", value: "5.9.0", upper: nil))
        XCTAssertEqual(r.diagnostics.map { $0.code }, ["W_MAP_ENTRY_UNUSED"])
    }

    func testPodSubsetAndUnknownPods() throws {
        let p = try MiniProject()
        try p.trunk("Base", isDirect: false)
        try p.trunk("One", deps: ["Base"])
        try p.trunk("Two")
        try p.install()
        let r = try p.plan { $0.pods = ["One"] }
        XCTAssertEqual(r.pods.filter { $0.action == "convert" }.map { $0.name }, ["Base", "One"])
        XCTAssertEqual(pod(r, "Two")?.reason, "not requested (--pod)")
        XCTAssertTrue(r.nextSteps.contains { $0.contains("--pod One") })
        let unknown = try p.plan { $0.pods = ["Ghost"] }
        XCTAssertEqual(unknown.status, "blocked")
        XCTAssertEqual(unknown.diagnostics.map { $0.code }, ["E_UNKNOWN_POD"])
    }

    func testFindingPodspecs() throws {
        let p = try MiniProject()
        try p.trunk("Repo", repo: "company")
        try p.trunk("Stale")
        try p.install()
        // A podspec that is not the version in Podfile.lock.
        let shard = (Migrator.md5Hex("Stale") ?? "").prefix(3).map(String.init).joined(separator: "/")
        let staleSpec = p.repos.appendingPathComponent("trunk/Specs/\(shard)/Stale/1.0.0/Stale.podspec.json")
        try p.specJSON("Stale", "0.9.0", ["source_files": "*.swift"]).write(to: staleSpec)
        let r = try p.plan()
        XCTAssertEqual(pod(r, "Repo")?.action, "convert")
        XCTAssertEqual(pod(r, "Repo")?.source.kind, "spec-repo")
        XCTAssertEqual(pod(r, "Stale")?.diagnostics.filter { $0.severity == .blocker }.map { $0.code }, ["E_PODSPEC_MISMATCH"])

        // --podspec-dir comes first.
        let dir = p.scratch.dir.appendingPathComponent("podspecs")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try p.specJSON("Stale", "1.0.0", ["source_files": "*.swift"]).write(to: dir.appendingPathComponent("Stale.podspec.json"))
        let fixed = try p.plan { $0.podspecDirs = [dir.path] }
        XCTAssertEqual(pod(fixed, "Stale")?.action, "convert")
    }

    func testChecksumPicksTheInstalledPodspec() throws {
        let p = try MiniProject()
        try p.trunk("Twin", repo: "a-repo")
        try p.install()
        // Another repo with the same pod and version but different content sorts first.
        let other = p.repos.appendingPathComponent("0-other/Twin/1.0.0")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try p.specJSON("Twin", "1.0.0", ["source_files": "Missing/*.swift"]).write(to: other.appendingPathComponent("Twin.podspec.json"))
        let r = try p.plan()
        XCTAssertEqual(pod(r, "Twin")?.source.podspec?.contains("a-repo"), true, "\(String(describing: pod(r, "Twin")?.source))")
        XCTAssertEqual(pod(r, "Twin")?.action, "convert")
    }

    func testUmbrellaNameAndCycles() throws {
        let p = try MiniProject()
        try p.trunk("A", deps: ["B"])
        try p.trunk("B", deps: ["A"], isDirect: false)
        try p.trunk("Kit")
        try p.install()
        let r = try p.plan()
        XCTAssertEqual(pod(r, "A")?.diagnostics.first?.code, "E_POD_CYCLE")
        XCTAssertEqual(r.status, "partial")
        XCTAssertEqual(try p.plan { $0.umbrellaName = "Kit" }.diagnostics.map { $0.code }, ["E_UMBRELLA_NAME"])
        XCTAssertEqual(try p.plan { $0.umbrellaName = "not-valid" }.status, "blocked")
    }

    func testWritingIsAllOrNothingAndNeverInsideAPod() throws {
        let p = try MiniProject()
        try p.pathPod("Root", at: ".", files: ["Root.swift"])
        try p.install()
        // The output would sit inside the :path pod's own folder.
        XCTAssertThrowsError(try Migrator.run(p.options { $0.outPath = p.project.appendingPathComponent("SwiftPackages").path }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: p.project.appendingPathComponent("SwiftPackages").path))

        let out = p.scratch.dir.appendingPathComponent("out")
        let r = try Migrator.run(p.options { $0.outPath = out.path })
        XCTAssertEqual(r.written, ["AppDependencies/", "MIGRATION.md", "Root/", "migration.json"])
        XCTAssertThrowsError(try Migrator.run(p.options { $0.outPath = out.path }), "never overwrites")
    }

    func testPartialWritesOnlyWithAllowPartial() throws {
        let p = try MiniProject()
        try p.trunk("Good")
        try p.trunk("Bad", spec: ["source_files": "*.swift", "prepare_command": "make"])
        try p.install()
        let out = p.scratch.dir.appendingPathComponent("out")
        var code = CLI.run(arguments: ["migrate", "--project", p.project.path, "--spec-repos", p.repos.path, "--out", out.path], out: { _ in }, err: { _ in })
        XCTAssertEqual(code, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
        var text = ""
        code = CLI.run(arguments: ["migrate", "--project", p.project.path, "--spec-repos", p.repos.path, "--out", out.path, "--allow-partial"],
                       out: { text += $0 }, err: { _ in })
        XCTAssertEqual(code, 0, text)
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent("Good/Package.swift").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.appendingPathComponent("Bad").path))
        XCTAssertTrue(text.contains("E_PREPARE_COMMAND blocks Bad"), text)
    }

    func testFrameworkProjectsAreNamed() throws {
        let p = try MiniProject()
        try p.pathPod("Flutter", at: "Flutter", spec: ["vendored_frameworks": "Flutter.xcframework"], files: [])
        try p.install()
        let r = try p.plan()
        XCTAssertTrue(r.diagnostics.contains { $0.code == "W_FLUTTER_PROJECT" })
    }

    func testCommandQuotesWordsForTheShell() {
        XCTAssertEqual(Migrator.shellWord("ios/App"), "ios/App")
        XCTAssertEqual(Migrator.shellWord("My App"), "'My App'")
        XCTAssertEqual(Migrator.shellWord("it's"), "'it'\\''s'")
        let o = MigrationOptions(projectPath: "ios", mapPath: "map.json", pods: ["A"], useKnownPackages: false)
        XCTAssertEqual(Migrator.command(o, out: "ios/SwiftPackages", allowPartial: true),
                       "pod2swiftpm migrate --project ios --map map.json --pod A --no-known-packages --out ios/SwiftPackages --allow-partial")
    }
}
