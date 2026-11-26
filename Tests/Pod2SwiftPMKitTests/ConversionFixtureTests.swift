import XCTest
@testable import Pod2SwiftPMKit

/// Golden conversions under Fixtures/Conversions. Each case holds a podspec and its source
/// tree in `pod/`, optional CLI arguments in `args.txt`, and the recorded outputs in
/// `expected/`: `plan.json` (stdout of `plan`) and, for convertible cases, `Package.swift`
/// and `staged-files.txt` (what `generate` writes).
///
/// Re-record after an intended behavior change, then review the diff:
///   POD2SWIFTPM_RECORD=1 swift test --filter ConversionFixtureTests
final class ConversionFixtureTests: XCTestCase {
    private static let casesRoot = repoRoot.appendingPathComponent("Fixtures/Conversions")
    private let recording = ProcessInfo.processInfo.environment["POD2SWIFTPM_RECORD"] == "1"

    private func caseDirectories() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: Self.casesRoot, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func arguments(_ command: String, for dir: URL) throws -> [String] {
        let pod = dir.appendingPathComponent("pod")
        let specs = try FileManager.default.contentsOfDirectory(atPath: pod.path).filter { $0.hasSuffix(".podspec.json") }
        XCTAssertEqual(specs.count, 1, "\(dir.lastPathComponent): exactly one podspec in pod/")
        var args = [command, "--podspec", pod.appendingPathComponent(specs.first ?? "").path, "--source-root", pod.path]
        if let text = try? String(contentsOf: dir.appendingPathComponent("args.txt"), encoding: .utf8) {
            var previous = ""
            for line in text.split(separator: "\n").map(String.init) where !line.isEmpty {
                args.append(["--consumers", "--dependency-map"].contains(previous) ? dir.appendingPathComponent(line).path : line)
                previous = line
            }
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
            return XCTFail("\(name): missing \(file.lastPathComponent); record with POD2SWIFTPM_RECORD=1")
        }
        XCTAssertEqual(actual, expected, "\(name): output differs from expected/\(file.lastPathComponent)")
    }

    func testEveryConversionMatchesItsGoldenFiles() throws {
        let cases = try caseDirectories()
        XCTAssertGreaterThanOrEqual(cases.count, 34)
        let scratch = try Scratch()
        for dir in cases {
            let name = dir.lastPathComponent
            let expected = dir.appendingPathComponent("expected")
            var out = "", err = ""
            let code = CLI.run(arguments: try arguments("plan", for: dir), out: { out += $0 }, err: { err += $0 })
            XCTAssertEqual(err, "", name)
            let plan = try JSONDecoder().decode(Plan.self, from: Data(out.utf8))
            XCTAssertEqual(code, plan.status == "ok" ? 0 : 1, name)
            XCTAssertEqual(plan.status, name.contains("-blocked-") ? "blocked" : "ok",
                           "\(name): the case name says whether it must convert; \(plan.diagnostics.filter { $0.severity == .blocker })")
            XCTAssertTrue(plan.diagnostics.allSatisfy { $0.remediation != "See README limitations." }, name)
            golden(out, expected.appendingPathComponent("plan.json"), name)

            let manifestFile = expected.appendingPathComponent("Package.swift")
            let stagedFile = expected.appendingPathComponent("staged-files.txt")
            guard plan.status == "ok" else {
                if recording {
                    try? FileManager.default.removeItem(at: manifestFile)
                    try? FileManager.default.removeItem(at: stagedFile)
                }
                XCTAssertFalse(FileManager.default.fileExists(atPath: manifestFile.path), "\(name): blocked cases have no manifest")
                continue
            }

            let outDir = scratch.dir.appendingPathComponent(name)
            var genOut = "", genErr = ""
            let genCode = CLI.run(arguments: try arguments("generate", for: dir) + ["--out", outDir.path],
                                  out: { genOut += $0 }, err: { genErr += $0 })
            XCTAssertEqual(genCode, 0, "\(name): \(genErr)")
            let staged = try JSONDecoder().decode(Plan.self, from: Data(genOut.utf8))
            let manifest = try String(contentsOf: outDir.appendingPathComponent("Package.swift"), encoding: .utf8)
            golden(manifest, manifestFile, name)
            golden((staged.stagedFiles ?? []).joined(separator: "\n") + "\n", stagedFile, name)

            // Every staged file is a byte-for-byte copy of its input; symlinks keep their target.
            for entry in staged.layout {
                let dest = outDir.appendingPathComponent(entry.to)
                switch entry.kind {
                case "file":
                    XCTAssertEqual(try Data(contentsOf: dest), try Data(contentsOf: dir.appendingPathComponent("pod/\(entry.from ?? "")")),
                                   "\(name): \(entry.to)")
                case "symlink":
                    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: dest.path), entry.link, "\(name): \(entry.to)")
                default:
                    XCTAssertTrue(try String(contentsOf: dest, encoding: .utf8).contains("@_exported import"), "\(name): \(entry.to)")
                }
            }
        }
    }

    func testGalleryReadmeListsEveryCase() throws {
        let readme = try String(contentsOf: Self.casesRoot.appendingPathComponent("README.md"), encoding: .utf8)
        for dir in try caseDirectories() {
            XCTAssertTrue(readme.contains("](\(dir.lastPathComponent)/)"), "README.md does not link \(dir.lastPathComponent)")
        }
    }
}
