import XCTest
@testable import Pod2SwiftPMKit

let repoRoot: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

func fixture(_ rel: String) -> String { repoRoot.appendingPathComponent("Fixtures/" + rel).path }

func auroraOptions(consumers: String? = "consumers.aurora.json") -> PlanOptions {
    PlanOptions(podspecPath: fixture("AuroraKit/AuroraKit.podspec.json"),
                sourceRoot: fixture("AuroraKit"),
                consumersPath: consumers.map(fixture))
}

/// A scratch directory with a `src` tree and helpers to write specs/files.
final class Scratch {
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

    func mkdir(_ rel: String) throws {
        try FileManager.default.createDirectory(at: src.appendingPathComponent(rel), withIntermediateDirectories: true)
    }

    /// Writes `spec` verbatim (no defaults) and returns options for it.
    func options(spec: [String: Any], subspecs: [String] = [], consumers: String? = nil) throws -> PlanOptions {
        let data = try JSONSerialization.data(withJSONObject: spec, options: [.sortedKeys])
        let p = dir.appendingPathComponent("Spec.podspec.json")
        try data.write(to: p)
        var consumersPath: String?
        if let consumers {
            let c = dir.appendingPathComponent("consumers.json")
            try Data(consumers.utf8).write(to: c)
            consumersPath = c.path
        }
        return PlanOptions(podspecPath: p.path, sourceRoot: src.path, consumersPath: consumersPath, subspecs: subspecs)
    }

    /// A minimal valid "Demo" spec with `extra` keys merged over it.
    func options(_ extra: [String: Any] = [:]) throws -> PlanOptions {
        var spec: [String: Any] = ["name": "Demo", "version": "1.0", "platforms": ["ios": "15.0"],
                                   "source_files": "Lib/*.swift"]
        for (k, v) in extra { spec[k] = v }
        return try options(spec: spec)
    }

    func plan(spec: [String: Any], subspecs: [String] = [], consumers: String? = nil) throws -> Plan {
        try Planner.plan(options(spec: spec, subspecs: subspecs, consumers: consumers))
    }
}

func codes(_ plan: Plan, _ sev: Severity = .blocker) -> [String] {
    plan.diagnostics.filter { $0.severity == sev }.map { $0.code }
}

func diagnostics(_ plan: Plan, _ code: String) -> [Diagnostic] {
    plan.diagnostics.filter { $0.code == code }
}

/// Runs the spec parser alone and returns the parsed pod plus every diagnostic.
func parseSpec(_ spec: [String: Any]) -> (ParsedPod?, [Diagnostic]) {
    let sink = DiagnosticSink()
    let pod = SpecParser.parse(spec, sink: sink)
    // Subspec problems are kept per spec (they only block when selected); show them all here.
    for node in pod?.nodes.values ?? [:].values {
        node.diagnostics.forEach { sink.add($0.severity, $0.code, $0.subject, $0.message) }
    }
    return (pod, sink.sorted)
}

func blockerCodes(_ diags: [Diagnostic]) -> [String] {
    diags.filter { $0.severity == .blocker }.map { $0.code }
}

func warningCodes(_ diags: [Diagnostic]) -> [String] {
    diags.filter { $0.severity == .warning }.map { $0.code }
}

/// The smallest root spec the parser accepts, with `extra` merged over it.
func rootSpec(_ extra: [String: Any] = [:]) -> [String: Any] {
    var spec: [String: Any] = ["name": "Pod", "version": "1.2.0", "platforms": ["ios": "15.0"]]
    for (k, v) in extra { spec[k] = v }
    return spec
}

/// The product's main target (Swift, C-family or wrapper).
func mainTarget(_ plan: Plan) -> Plan.Target? {
    guard let pkg = plan.swiftPackage, let name = pkg.productTargets.first else { return nil }
    return pkg.targets.first { $0.name == name }
}

/// Names of the linker settings of one kind on the main target.
func settingNames(_ plan: Plan, _ kind: String) -> [String] {
    mainTarget(plan)?.linkerSettings.filter { $0.kind == kind }.map { $0.name } ?? []
}
