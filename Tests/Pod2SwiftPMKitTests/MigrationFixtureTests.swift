import XCTest
@testable import Pod2SwiftPMKit

/// Recorded whole-project migrations under Fixtures/Migrations. Each case holds a synthetic
/// CocoaPods project after `pod install` (`project/`: Podfile.lock, Pods/ with Manifest.lock,
/// sources, Local Podspecs and a trimmed Pods.xcodeproj), spec repos (`repos/`), optional extra
/// arguments (`args.txt`) and the recorded outputs (`expected/`):
///
/// - `report.json` and `summary.txt`: the dry run, as JSON (`--json`) and as text
/// - `written.txt` and `packages/<dir>/Package.swift`: what `--out` writes (unless blocked)
///
/// Re-record after an intended change, then review the diff:
///   POD2SWIFTPM_RECORD=1 swift test --filter MigrationFixtureTests
final class MigrationFixtureTests: XCTestCase {
    private static let casesRoot = repoRoot.appendingPathComponent("Fixtures/Migrations")
    private let recording = ProcessInfo.processInfo.environment["POD2SWIFTPM_RECORD"] == "1"

    private func caseDirectories() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: Self.casesRoot, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Arguments relative to the case folder, as a user would type them there.
    private func arguments(for dir: URL) -> [String] {
        var args = ["migrate", "--project", "project"]
        if FileManager.default.fileExists(atPath: dir.appendingPathComponent("repos").path) { args += ["--spec-repos", "repos"] }
        if let text = try? String(contentsOf: dir.appendingPathComponent("args.txt"), encoding: .utf8) {
            args += text.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        }
        return args
    }

    private func golden(_ actual: String, _ file: URL, _ name: String) {
        if recording {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            XCTAssertNoThrow(try actual.write(to: file, atomically: true, encoding: .utf8))
            return
        }
        guard let expected = try? String(contentsOf: file, encoding: .utf8) else {
            return XCTFail("\(name): missing \(file.path); record with POD2SWIFTPM_RECORD=1")
        }
        XCTAssertEqual(actual, expected, "\(name): output differs from \(file.lastPathComponent)")
    }

    private func run(_ args: [String]) -> (Int32, String, String) {
        var out = "", err = ""
        let code = CLI.run(arguments: args, out: { out += $0 }, err: { err += $0 })
        return (code, out, err)
    }

    func testEveryMigrationMatchesItsGoldenFiles() throws {
        let cases = try caseDirectories()
        XCTAssertGreaterThanOrEqual(cases.count, 3)
        let scratch = try Scratch()
        let fm = FileManager.default
        let previous = fm.currentDirectoryPath
        defer { fm.changeCurrentDirectoryPath(previous) }
        for dir in cases {
            let name = dir.lastPathComponent
            let expected = dir.appendingPathComponent("expected")
            XCTAssertTrue(fm.changeCurrentDirectoryPath(dir.path), name)
            let args = arguments(for: dir)

            let (code, json, err) = run(args + ["--json"])
            XCTAssertEqual(err, "", name)
            let report = try JSONDecoder().decode(MigrationReport.self, from: Data(json.utf8))
            let allowPartial = args.contains("--allow-partial")
            XCTAssertEqual(code, report.status == "ok" || (report.status == "partial" && allowPartial) ? 0 : 1, name)
            XCTAssertEqual(report.mode, "dry-run", name)
            let allDiagnostics = report.diagnostics + report.pods.flatMap { $0.diagnostics }
            XCTAssertTrue(allDiagnostics.allSatisfy { $0.remediation != "See README limitations." },
                          "\(name): \(allDiagnostics.filter { $0.remediation == "See README limitations." }.map { $0.code })")
            XCTAssertFalse(json.contains(dir.path), "\(name): the report must not contain absolute paths")
            golden(json, expected.appendingPathComponent("report.json"), name)

            let (_, text, _) = run(args)
            golden(text, expected.appendingPathComponent("summary.txt"), name)

            let writtenFile = expected.appendingPathComponent("written.txt")
            let packagesDir = expected.appendingPathComponent("packages")
            guard report.status == "ok" || (report.status == "partial" && allowPartial) else {
                if recording { try? fm.removeItem(at: writtenFile); try? fm.removeItem(at: packagesDir) }
                XCTAssertFalse(fm.fileExists(atPath: writtenFile.path), "\(name): blocked cases write nothing")
                continue
            }
            let out = scratch.dir.appendingPathComponent(name)
            let (writeCode, _, writeErr) = run(args + ["--out", out.path])
            XCTAssertEqual(writeCode, 0, "\(name): \(writeErr)")
            let files = (fm.enumerator(atPath: out.path)?.allObjects as? [String] ?? [])
                .filter { (try? fm.attributesOfItem(atPath: out.appendingPathComponent($0).path)[.type] as? FileAttributeType) != .typeDirectory }
                .sorted()
            golden(files.joined(separator: "\n") + "\n", writtenFile, name)
            if recording { try? fm.removeItem(at: packagesDir) }
            for manifest in files where manifest.hasSuffix("/Package.swift") {
                golden(try String(contentsOf: out.appendingPathComponent(manifest), encoding: .utf8),
                       packagesDir.appendingPathComponent(manifest), name)
            }
            let written = try JSONDecoder().decode(MigrationReport.self, from: Data(contentsOf: out.appendingPathComponent(Migrator.reportFileName)))
            XCTAssertEqual(written.mode, "write", name)
            XCTAssertEqual(written.summary, report.summary, name)
            XCTAssertTrue(try String(contentsOf: out.appendingPathComponent(Migrator.guideFileName), encoding: .utf8).contains("## Checklist"), name)
            // Every copied file is byte-for-byte the pod's file.
            for p in written.pods where p.action == "convert" {
                guard let root = p.source.sourceRoot else { continue }
                for file in files where file.hasPrefix("\(p.name)/Sources/") && !file.hasSuffix(Planner.exportsFileName) {
                    let parts = file.split(separator: "/").dropFirst(3).joined(separator: "/")
                    let original = dir.appendingPathComponent("project/\(root)/\(parts)")
                    if fm.fileExists(atPath: original.path) {
                        XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent(file)), try Data(contentsOf: original), "\(name): \(file)")
                    }
                }
            }
        }
    }

    func testReadmeListsEveryCase() throws {
        let readme = try String(contentsOf: Self.casesRoot.appendingPathComponent("README.md"), encoding: .utf8)
        for dir in try caseDirectories() {
            XCTAssertTrue(readme.contains("](\(dir.lastPathComponent)/)"), "README.md does not link \(dir.lastPathComponent)")
        }
    }
}
