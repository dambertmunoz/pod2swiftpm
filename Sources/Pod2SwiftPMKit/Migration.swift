import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// `pod2swiftpm migrate`: every pod of a CocoaPods project at once, read from `Podfile.lock`
/// and the `Pods/` folder `pod install` created. Nothing is fetched and no Ruby runs.
public struct MigrationOptions {
    /// The folder holding `Podfile.lock` (and `Pods/`).
    public var projectPath: String
    /// A new folder for the packages; nil means a dry run.
    public var outPath: String?
    /// `--map`: pods that already ship a Swift package, in the `--dependency-map` format.
    public var mapPath: String?
    /// Folders holding `<Pod>.podspec.json` files, searched before anything else.
    public var podspecDirs: [String]
    /// Spec repo folders; nil means CocoaPods' own (`~/.cocoapods/repos`).
    public var specRepoDirs: [String]?
    /// Only these pods (and the pods they need); empty means everything the Podfile asks for.
    public var pods: [String]
    public var umbrellaName: String
    /// Stage the pods that convert even when others are blocked.
    public var allowPartial: Bool
    public var maxFiles: Int
    /// Reference popular pods' official Swift packages instead of converting them.
    public var useKnownPackages: Bool

    public init(projectPath: String = ".", outPath: String? = nil, mapPath: String? = nil, podspecDirs: [String] = [],
                specRepoDirs: [String]? = nil, pods: [String] = [], umbrellaName: String = "AppDependencies",
                allowPartial: Bool = false, maxFiles: Int = Limits.maxFiles, useKnownPackages: Bool = true) {
        self.useKnownPackages = useKnownPackages
        self.projectPath = projectPath
        self.outPath = outPath
        self.mapPath = mapPath
        self.podspecDirs = podspecDirs
        self.specRepoDirs = specRepoDirs
        self.pods = pods
        self.umbrellaName = umbrellaName
        self.allowPartial = allowPartial
        self.maxFiles = maxFiles
    }
}

public struct MigrationReport: Codable, Equatable {
    public struct PodSource: Codable, Equatable {
        /// trunk, spec-repo, path, git or external
        public var kind: String
        public var podspec: String?
        public var sourceRoot: String?
    }
    public struct Mapping: Codable, Equatable {
        /// "map" (your --map file) or "known" (the built-in list of official packages)
        public var origin: String
        public var package: String
        public var url: String?
        public var path: String?
        public var products: [String]
        public var requirement: Plan.Requirement?
    }
    public struct PackageRef: Codable, Equatable {
        /// Folder under the output directory.
        public var directory: String
        public var product: String
        /// What app code imports.
        public var modules: [String]
        public var platforms: [String: String]
        public var hasResources: Bool
    }
    public struct Pod: Codable, Equatable {
        public var name: String
        public var version: String
        /// convert, map, skip or blocked
        public var action: String
        /// Asked for by the Podfile (or by --pod).
        public var direct: Bool
        public var source: PodSource
        /// Specs CocoaPods activated (Podfile.lock).
        public var specs: [String]
        public var dependsOn: [String]
        public var package: PackageRef?
        public var mappedTo: Mapping?
        public var reason: String?
        public var blockedBy: [String]
        /// The pod's public git repository; check whether it already ships a Package.swift.
        public var swiftPMCandidate: String?
        public var diagnostics: [Diagnostic]
    }
    public struct Umbrella: Codable, Equatable {
        public var name: String
        public var directory: String
        public var platforms: [String: String]
        public var products: [String]
        public var modules: [String]
    }
    public struct Summary: Codable, Equatable {
        public var pods: Int
        public var convert: Int
        public var map: Int
        public var skip: Int
        public var blocked: Int
    }

    public var schema: String
    /// dry-run or write
    public var mode: String
    /// ok, partial or blocked
    public var status: String
    public var cocoapodsVersion: String?
    /// App targets that used CocoaPods (from Pods/Target Support Files).
    public var appTargets: [String]
    /// The project's deployment targets (from Pods/Pods.xcodeproj).
    public var platforms: [String: String]
    public var summary: Summary
    /// Converted pods in dependency order.
    public var buildOrder: [String]
    public var pods: [Pod]
    public var umbrella: Umbrella?
    public var diagnostics: [Diagnostic]
    public var nextSteps: [String]
    public var written: [String]?
}

public enum MigrationEncoder {
    public static func encode(_ report: MigrationReport) throws -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try e.encode(report), as: UTF8.self)
    }
}

/// A finished migration plan: the report plus what writing it needs.
public struct Migration {
    public var report: MigrationReport
    var options: MigrationOptions
    var work: [String: PodWork]
    var umbrella: UmbrellaSpec?
}

struct PodWork {
    var name: String
    var version: String
    var specs: [String]
    var deps: [String]
    var direct: Bool
    var source = MigrationReport.PodSource(kind: "trunk", podspec: nil, sourceRoot: nil)
    var podspecURL: URL?
    var sourceRootURL: URL?
    var mapEntries: [String: DependencyMapEntry] = [:]
    var mapOrigin = "map"
    var action = "convert"
    var reason: String?
    var blockedBy: [String] = []
    var sink = DiagnosticSink()
    var plan: Plan?
    var planOptions: PlanOptions?
    var candidate: String?

    var isMapped: Bool { !mapEntries.isEmpty }
}

struct UmbrellaSpec {
    var name: String
    var platforms: [String: String]
    var dependencies: [Plan.Dependency]
    var products: [Plan.TargetDependency]
    var modules: [String]
}

public enum Migrator {
    public static let reportFileName = "migration.json"
    public static let guideFileName = "MIGRATION.md"
    static let lockfileCap = 20_000_000
    static let pbxprojCap = 200_000_000

    // MARK: Planning

    public static func plan(_ o: MigrationOptions) throws -> Migration {
        let fm = FileManager.default
        let project = URL(fileURLWithPath: o.projectPath).resolvingSymlinksInPath().standardized
        let lockURL = project.appendingPathComponent("Podfile.lock")
        guard fm.fileExists(atPath: lockURL.path) else {
            throw Pod2SwiftPMError.input("no Podfile.lock in \(o.projectPath); run this in the folder with your Podfile (after `pod install`), or pass --project")
        }
        let lockData = try Planner.readCapped(lockURL.path, cap: lockfileCap, what: "Podfile.lock")
        let lock: Lockfile
        do {
            lock = try Lockfile.parse(String(decoding: lockData, as: UTF8.self))
        } catch let e as Lockfile.Failure {
            throw Pod2SwiftPMError.input(e.reason)
        }
        let global = DiagnosticSink()
        let pods = project.appendingPathComponent("Pods")
        let manifest = pods.appendingPathComponent("Manifest.lock")
        if !fm.fileExists(atPath: manifest.path) {
            global.blocker("E_PODS_NOT_INSTALLED", "Pods", "Pods/Manifest.lock is missing, so the pods' files are not on disk")
        } else if (try? Planner.readCapped(manifest.path, cap: lockfileCap, what: "Manifest.lock")) != lockData {
            global.blocker("E_PODS_OUT_OF_SYNC", "Pods", "Pods/Manifest.lock differs from Podfile.lock")
        }
        if lock.specs.contains(where: { $0.root == "Flutter" }) {
            global.warning("W_FLUTTER_PROJECT", "Podfile.lock", "this is a Flutter app; Flutter's plugins and engine are managed by Flutter itself")
        }
        if lock.specs.contains(where: { $0.root == "React-Core" || $0.root == "React" }) {
            global.warning("W_REACT_NATIVE_PROJECT", "Podfile.lock", "this is a React Native app; React Native's own pods cannot be converted")
        }

        var userMap: [String: DependencyMapEntry] = [:]
        if let mp = o.mapPath {
            userMap = DependencyMap.parse(try Planner.readCapped(mp, cap: Limits.maxSpecBytes, what: "map"), sink: global)
            for name in userMap.keys.sorted() where lock.version(of: String(name.split(separator: "/").first ?? "")) == nil {
                global.warning("W_MAP_ENTRY_UNUSED", "map.\(name)", "'\(name)' is not in Podfile.lock")
            }
        }
        let floor = projectPlatforms(pods.appendingPathComponent("Pods.xcodeproj/project.pbxproj"))
        if floor.isEmpty && global.items.allSatisfy({ $0.code != "E_PODS_NOT_INSTALLED" }) {
            global.warning("W_PROJECT_PLATFORMS_UNKNOWN", "Pods/Pods.xcodeproj",
                           "no deployment targets found; packages keep their podspecs' deployment targets")
        }
        let appTargets = ((try? fm.contentsOfDirectory(atPath: pods.appendingPathComponent("Target Support Files").path)) ?? [])
            .filter { $0.hasPrefix("Pods-") && $0.count > 5 }.map { String($0.dropFirst(5)) }.sorted()

        // Every root pod, with what Podfile.lock says about it.
        var work: [String: PodWork] = [:]
        for name in lock.rootPods {
            var w = PodWork(name: name, version: lock.version(of: name) ?? "", specs: lock.activatedSpecs(of: name),
                            deps: lock.podDependencies(of: name), direct: lock.direct[name] != nil)
            for key in [name] + w.specs {
                if let e = userMap[key] { w.mapEntries[key] = e }
            }
            if w.mapEntries.isEmpty && o.useKnownPackages && lock.externalSources[name] == nil {
                w.mapEntries = KnownPackages.entries(for: name, specs: w.specs)
                w.mapOrigin = "known"
            }
            work[name] = w
        }

        // What to migrate: the Podfile's pods (or --pod), and what they need. A mapped pod's
        // dependencies come with its Swift package.
        let requested: [String]
        if o.pods.isEmpty {
            let direct = lock.rootPods.filter { lock.direct[$0] != nil }
            requested = direct.isEmpty ? lock.rootPods : direct
        } else {
            for p in o.pods where work[p] == nil {
                global.blocker("E_UNKNOWN_POD", p, "'\(PathRules.printableToken(p))' is not a pod in Podfile.lock")
            }
            requested = o.pods.filter { work[$0] != nil }
            for name in work.keys { work[name]?.direct = requested.contains(name) }
        }
        var needed = Set<String>()
        var queue = requested
        while let n = queue.popLast() {
            guard needed.insert(n).inserted, let w = work[n] else { continue }
            if !w.isMapped { queue.append(contentsOf: w.deps) }
        }
        func closure(from start: String) -> Set<String> {
            var seen = Set<String>(), q = work[start]?.deps ?? []
            while let n = q.popLast() { if seen.insert(n).inserted { q.append(contentsOf: work[n]?.deps ?? []) } }
            return seen
        }
        let mappedNeeded = needed.filter { work[$0]?.isMapped == true }.sorted()
        let providedBy = Dictionary(uniqueKeysWithValues: mappedNeeded.map { ($0, closure(from: $0)) })
        for name in work.keys.sorted() where !needed.contains(name) {
            work[name]?.action = "skip"
            if let m = mappedNeeded.first(where: { providedBy[$0]?.contains(name) == true }) {
                work[name]?.reason = "only needed by \(m), which maps to a Swift package"
            } else {
                work[name]?.reason = "not requested (--pod)"
            }
        }
        for name in needed.sorted() where work[name]?.isMapped == false {
            if let m = mappedNeeded.first(where: { providedBy[$0]?.contains(name) == true }) {
                work[name]?.sink.warning("W_SHARED_WITH_MAPPED", name,
                                         "\(m) maps to a Swift package and also depends on \(name), which is converted; the app may get two copies")
            }
        }

        // Mapped pods: one entry per activated spec, a version for the umbrella.
        for name in mappedNeeded {
            work[name]?.action = "map"
        }

        // Find each converted pod's JSON podspec and files.
        let repoRoots = specRepoRoots(o)
        for name in needed.sorted() where work[name]?.action == "convert" {
            guard var w = work[name] else { continue }
            locate(&w, lock: lock, project: project, podspecDirs: o.podspecDirs, repoRoots: repoRoots)
            work[name] = w
        }

        // Dependency order (Kahn), alphabetical among equals.
        let converting = needed.filter { work[$0]?.action == "convert" }
        var indegree: [String: Int] = [:]
        var dependents: [String: [String]] = [:]
        for n in converting {
            let deps = (work[n]?.deps ?? []).filter { converting.contains($0) }
            indegree[n] = deps.count
            for d in deps { dependents[d, default: []].append(n) }
        }
        var ready = converting.filter { indegree[$0] == 0 }.sorted()
        var order: [String] = []
        while !ready.isEmpty {
            let n = ready.removeFirst()
            order.append(n)
            for m in (dependents[n] ?? []).sorted() {
                indegree[m, default: 0] -= 1
                if indegree[m] == 0 { ready.append(m); ready.sort() }
            }
        }
        for n in converting.sorted() where !order.contains(n) {
            work[n]?.sink.blocker("E_POD_CYCLE", n, "\(n) is part of a dependency cycle between pods")
            work[n]?.action = "blocked"
        }

        // Plan each pod with the existing planner, dependencies first.
        var products: [String: (module: String, platforms: [String: String])] = [:]
        for name in order {
            guard var w = work[name] else { continue }
            var entries: [String: DependencyMapEntry] = [:]
            for (other, ow) in work where ow.isMapped {
                let fallback = DependencyMap.normalizedVersion(ow.version).map { Plan.Requirement(kind: "from", value: $0, upper: nil) }
                for (key, var e) in ow.mapEntries {
                    if e.url != nil && e.rule == nil { e.fallback = fallback }
                    entries[key] = e
                }
                _ = other
            }
            var fromDependencies: [String: String] = [:]
            for d in w.deps where converting.contains(d) {
                let module = products[d]?.module ?? PathRules.c99Identifier(d)
                entries[d] = DependencyMapEntry(url: nil, path: "../\(d)", product: module, package: d, rule: nil)
                for (k, v) in products[d]?.platforms ?? [:] where PlatformMap.isNewer(v, than: fromDependencies[k] ?? "0") {
                    fromDependencies[k] = v
                }
            }
            if w.action == "convert", let spec = w.podspecURL, let root = w.sourceRootURL {
                var po = PlanOptions(podspecPath: spec.path, sourceRoot: root.path, subspecs: w.specs, maxFiles: o.maxFiles)
                po.dependencyMapEntries = entries
                po.minimumPlatforms = floor
                po.dependencyPlatforms = fromDependencies
                po.fallbackPlatforms = floor
                po.projectPlatforms = Set(floor.keys)
                po.lenientMissingPaths = true
                po.userTargetSettingsAsAdvice = true
                po.maxBinaryFiles = max(Limits.maxBinaryFiles, 50_000)
                do {
                    let plan = try Planner.plan(po)
                    w.plan = plan
                    w.planOptions = po
                    for d in plan.diagnostics where d.code != "W_NO_CONSUMERS" {
                        w.sink.add(d.severity, d.code, d.subject, d.message)
                    }
                    checkSelection(&w, plan: plan)
                    if plan.status != "ok" { w.action = "blocked" }
                    if let pod = plan.pod {
                        products[name] = (pod.module, plan.swiftPackage?.platforms ?? pod.platforms)
                    }
                } catch {
                    w.sink.blocker("E_POD_UNREADABLE", name, PathRules.printable("\(error)"))
                    w.action = "blocked"
                }
            }
            let blockedDeps = w.deps.filter { converting.contains($0) && work[$0]?.action == "blocked" }
            if !blockedDeps.isEmpty {
                w.blockedBy = blockedDeps
                w.sink.blocker("E_DEPENDENCY_BLOCKED", name, "needs \(blockedDeps.joined(separator: ", ")), which cannot be converted")
                w.action = "blocked"
            }
            work[name] = w
        }

        // The umbrella package: one thing to add in Xcode.
        let umbrellaName = o.umbrellaName
        var umbrella: UmbrellaSpec?
        let taken = Set(work.values.flatMap { w -> [String] in
            [w.name.lowercased(), (w.plan?.pod?.module ?? "").lowercased()] + w.mapEntries.values.map { $0.package.lowercased() }
        })
        if !PathRules.isIdentifier(umbrellaName) || taken.contains(umbrellaName.lowercased()) {
            global.blocker("E_UMBRELLA_NAME", umbrellaName, "'\(PathRules.printableToken(umbrellaName))' is not a Swift identifier or is already used by a pod")
        } else {
            umbrella = makeUmbrella(name: umbrellaName, work: work, requested: requested, floor: floor, global: global)
        }

        // The report.
        var reportPods: [MigrationReport.Pod] = []
        for name in lock.rootPods {
            guard let w = work[name] else { continue }
            reportPods.append(podReport(w, umbrella: umbrella))
        }
        let count = { (a: String) in reportPods.filter { $0.action == a }.count }
        let anyUsable = count("convert") + count("map") > 0
        let status: String
        if global.hasBlockers || !anyUsable {
            status = "blocked"
        } else {
            status = count("blocked") > 0 ? "partial" : "ok"
        }
        var report = MigrationReport(
            schema: "pod2swiftpm.migration/1", mode: o.outPath == nil ? "dry-run" : "write", status: status,
            cocoapodsVersion: lock.cocoapodsVersion.flatMap { PathRules.isSafeToken($0, max: 40) ? $0 : nil },
            appTargets: appTargets.filter { PathRules.isSafeToken($0, max: 100) },
            platforms: floor,
            summary: .init(pods: reportPods.count, convert: count("convert"), map: count("map"), skip: count("skip"), blocked: count("blocked")),
            buildOrder: order.filter { work[$0]?.action == "convert" },
            pods: reportPods, umbrella: nil, diagnostics: global.sorted, nextSteps: [], written: nil)
        if let u = umbrella, status != "blocked" {
            report.umbrella = .init(name: u.name, directory: u.name, platforms: u.platforms,
                                    products: u.products.map { "\($0.product ?? "") (\($0.package ?? ""))" }, modules: u.modules)
        }
        var migration = Migration(report: report, options: o, work: work, umbrella: status == "blocked" ? nil : umbrella)
        migration.report.nextSteps = nextSteps(migration)
        return migration
    }

    static func makeUmbrella(name: String, work: [String: PodWork], requested: [String], floor: [String: String],
                             global: DiagnosticSink) -> UmbrellaSpec? {
        var packages: [String: Plan.Dependency] = [:]
        var products: [Plan.TargetDependency] = []
        var modules: [String] = []
        var platforms = floor
        // No older than any package it depends on, on any platform (SwiftPM checks each).
        for w in work.values where w.action == "convert" {
            for (k, v) in w.plan?.swiftPackage?.platforms ?? [:] where PlatformMap.isNewer(v, than: platforms[k] ?? "0") {
                platforms[k] = v
            }
        }
        for n in requested.sorted() {
            guard let w = work[n] else { continue }
            if w.action == "convert", let plan = w.plan, let pkg = plan.swiftPackage {
                packages["../\(n)"] = .init(pods: [n], package: n, url: nil, path: "../\(n)", requirement: nil)
                products.append(.init(target: nil, product: pkg.product, package: n, platforms: nil))
                modules += importableModules(pkg)
            } else if w.action == "map" {
                for key in w.mapEntries.keys.sorted() {
                    guard let e = w.mapEntries[key] else { continue }
                    var requirement: Plan.Requirement?
                    if e.url != nil {
                        requirement = e.rule ?? DependencyMap.normalizedVersion(w.version).map { .init(kind: "from", value: $0, upper: nil) }
                        if requirement == nil {
                            global.blocker("E_DEPENDENCY_REQUIREMENT", "map.\(key)",
                                           "the pod version '\(PathRules.printableToken(w.version))' is not a SwiftPM version; give the map entry a version rule")
                            continue
                        }
                    }
                    let location = e.url ?? e.path ?? ""
                    if let existing = packages[location], existing.requirement != requirement {
                        global.blocker("E_DEPENDENCY_CONFLICT", location, "'\(location)' is required with two different version rules")
                    }
                    packages[location] = .init(pods: Array(Set((packages[location]?.pods ?? []) + [key])).sorted(), package: e.package,
                                               url: e.url, path: e.path, requirement: requirement)
                    products.append(.init(target: nil, product: e.product, package: e.package, platforms: nil))
                    if PathRules.isIdentifier(e.product) { modules.append(e.product) }
                }
            }
        }
        guard !products.isEmpty else { return nil }
        var seen = Set<String>()
        products = products.filter { seen.insert("\($0.package ?? "")|\($0.product ?? "")").inserted }
            .sorted { ($0.package ?? "", $0.product ?? "") < ($1.package ?? "", $1.product ?? "") }
        if platforms.isEmpty { platforms = ["ios": "12.0"] }
        return UmbrellaSpec(name: name, platforms: platforms,
                            dependencies: packages.values.sorted { ($0.package.lowercased(), $0.url ?? $0.path ?? "") < ($1.package.lowercased(), $1.url ?? $1.path ?? "") },
                            products: products, modules: Array(Set(modules)).sorted())
    }

    /// The modules app code imports from a converted package: the Swift or C-family target the
    /// product exposes, or the xcframeworks a binary package (or its wrapper) carries.
    static func importableModules(_ pkg: Plan.PackageInfo) -> [String] {
        var out: [String] = []
        for name in pkg.productTargets {
            guard let t = pkg.targets.first(where: { $0.name == name }) else { continue }
            if t.kind == "binary" || t.name == pkg.product {
                out.append(t.name)
            } else {
                out += t.exportedModules
            }
        }
        return out
    }

    static func podReport(_ w: PodWork, umbrella: UmbrellaSpec?) -> MigrationReport.Pod {
        var package: MigrationReport.PackageRef?
        if w.action == "convert", let plan = w.plan, let pkg = plan.swiftPackage {
            package = .init(directory: w.name, product: pkg.product, modules: importableModules(pkg), platforms: pkg.platforms,
                            hasResources: !plan.resources.isEmpty)
        }
        var mapping: MigrationReport.Mapping?
        if w.action == "map", let first = w.mapEntries.keys.sorted().first, let e = w.mapEntries[first] {
            let rule = e.rule ?? DependencyMap.normalizedVersion(w.version).map { Plan.Requirement(kind: "from", value: $0, upper: nil) }
            mapping = .init(origin: w.mapOrigin, package: e.package, url: e.url, path: e.path,
                            products: Array(Set(w.mapEntries.values.map { $0.product })).sorted(),
                            requirement: e.url == nil ? nil : rule)
        }
        let diags = w.sink.sorted
        var reason = w.reason
        if w.action == "blocked", reason == nil {
            if let own = MigrationText.primaryBlocker(diags) {
                reason = "\(own.code) \(own.subject): \(own.message)"
            } else if !w.blockedBy.isEmpty {
                reason = "needs \(w.blockedBy.joined(separator: ", ")), which cannot be converted"
            }
        }
        return .init(name: w.name, version: PathRules.isSafeToken(w.version, max: 40) ? w.version : "<unsupported-value>",
                     action: w.action, direct: w.direct, source: w.source, specs: w.specs, dependsOn: w.deps,
                     package: package, mappedTo: mapping, reason: reason, blockedBy: w.blockedBy,
                     swiftPMCandidate: (w.action == "convert" || w.action == "blocked") ? w.candidate : nil,
                     diagnostics: diags)
    }

    /// CocoaPods activated exactly the specs Podfile.lock lists; the planner's selection
    /// should be those specs plus their ancestors (which lend attributes, not files).
    static func checkSelection(_ w: inout PodWork, plan: Plan) {
        let selected = Set(plan.selectedSubspecs)
        let locked = Set(w.specs)
        let ancestors = Set(locked.flatMap { name -> [String] in
            let parts = name.split(separator: "/")
            return parts.indices.dropLast().map { parts[...$0].joined(separator: "/") }
        })
        let extra = selected.subtracting(locked).subtracting(ancestors).sorted()
        let missing = locked.subtracting(selected).sorted()
        if plan.status == "ok" && (!extra.isEmpty || !missing.isEmpty) {
            w.sink.warning("W_LOCKFILE_SELECTION_DIFFERS", w.name,
                           "selected specs differ from Podfile.lock (extra: \(extra.joined(separator: ", ")); missing: \(missing.joined(separator: ", ")))")
        }
    }

    // MARK: Finding podspecs

    struct RepoRoot {
        var url: URL
        var display: String
    }

    static func specRepoRoots(_ o: MigrationOptions) -> [RepoRoot] {
        if let dirs = o.specRepoDirs {
            return dirs.map { RepoRoot(url: URL(fileURLWithPath: $0).standardized, display: $0) }
        }
        if let home = ProcessInfo.processInfo.environment["CP_HOME_DIR"], !home.isEmpty {
            return [RepoRoot(url: URL(fileURLWithPath: home).appendingPathComponent("repos"), display: "$CP_HOME_DIR/repos")]
        }
        return [RepoRoot(url: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cocoapods/repos"),
                         display: "~/.cocoapods/repos")]
    }

    static func isDirectory(_ u: URL) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: u.path, isDirectory: &d) && d.boolValue
    }

    static func isFile(_ u: URL) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: u.path, isDirectory: &d) && !d.boolValue
    }

    static func locate(_ w: inout PodWork, lock: Lockfile, project: URL, podspecDirs: [String], repoRoots: [RepoRoot]) {
        let name = w.name
        guard PathRules.isPodName(name) else {
            w.sink.blocker("E_PODSPEC_NOT_FOUND", PathRules.printableToken(name), "the pod name is not made of [A-Za-z0-9._+-]")
            w.action = "blocked"
            return
        }
        let external = lock.externalSources[name]
        let localSpecs = project.appendingPathComponent("Pods/Local Podspecs")
        var json: URL?
        var ruby: (URL, String)?
        var display: String?
        var checksumApplies = false

        for dir in podspecDirs {
            let u = URL(fileURLWithPath: dir).appendingPathComponent("\(name).podspec.json")
            if isFile(u) { json = u; display = "\(dir)/\(name).podspec.json"; break }
        }
        if let ext = external {
            if let path = ext[":path"] {
                w.source.kind = "path"
                let root = path.hasPrefix("/") ? URL(fileURLWithPath: path) : project.appendingPathComponent(path)
                w.sourceRootURL = root.standardized
                w.source.sourceRoot = path
            } else {
                w.source.kind = ext[":git"] != nil ? "git" : "external"
                w.sourceRootURL = project.appendingPathComponent("Pods/\(name)")
                w.source.sourceRoot = "Pods/\(name)"
            }
            if json == nil {
                let u = localSpecs.appendingPathComponent("\(name).podspec.json")
                if isFile(u) { json = u; display = "Pods/Local Podspecs/\(name).podspec.json" }
            }
            if json == nil, let path = ext[":path"] {
                let base = path.hasPrefix("/") ? URL(fileURLWithPath: path) : project.appendingPathComponent(path)
                let j = base.appendingPathComponent("\(name).podspec.json"), r = base.appendingPathComponent("\(name).podspec")
                if isFile(j) { json = j; display = "\(path)/\(name).podspec.json" }
                else if isFile(r) { ruby = (r, "\(path)/\(name).podspec") }
            }
        } else {
            let repoKey = lock.specRepo(of: name)
            w.source.kind = repoKey == "trunk" ? "trunk" : "spec-repo"
            w.sourceRootURL = project.appendingPathComponent("Pods/\(name)")
            w.source.sourceRoot = "Pods/\(name)"
            if json == nil {
                checksumApplies = true
                var candidates: [(URL, String)] = []
                for root in repoRoots {
                    let repos = ((try? FileManager.default.contentsOfDirectory(atPath: root.url.path)) ?? [])
                        .filter { !$0.hasPrefix(".") && isDirectory(root.url.appendingPathComponent($0)) }
                        .sorted { (a, b) in
                            let pa = (repoKey == "trunk" && a == "trunk") ? 0 : 1, pb = (repoKey == "trunk" && b == "trunk") ? 0 : 1
                            return (pa, a) < (pb, b)
                        }
                    for repo in repos {
                        var rels: [String] = []
                        if let shard = md5Hex(name)?.prefix(3) {
                            rels.append("Specs/" + shard.map(String.init).joined(separator: "/") + "/\(name)/\(w.version)/\(name)")
                        }
                        rels += ["Specs/\(name)/\(w.version)/\(name)", "\(name)/\(w.version)/\(name)"]
                        for rel in rels {
                            let base = root.url.appendingPathComponent(repo).appendingPathComponent(rel)
                            let j = URL(fileURLWithPath: base.path + ".podspec.json"), r = URL(fileURLWithPath: base.path + ".podspec")
                            if isFile(j) { candidates.append((j, "\(root.display)/\(repo)/\(rel).podspec.json")) }
                            if isFile(r) && ruby == nil { ruby = (r, "\(root.display)/\(repo)/\(rel).podspec") }
                        }
                    }
                }
                let expected = lock.checksums[name]
                let matching = candidates.first { c in expected != nil && (try? Data(contentsOf: c.0)).flatMap(sha1Hex) == expected }
                if let pick = matching ?? candidates.first {
                    json = pick.0
                    display = pick.1
                    if matching == nil, expected != nil, sha1Hex(Data()) != nil {
                        w.sink.warning("W_SPEC_CHECKSUM_MISMATCH", name, "the podspec found differs from the one CocoaPods installed (SPEC CHECKSUMS)")
                    }
                }
            }
        }
        _ = checksumApplies
        guard let specURL = json else {
            if let (_, rubyDisplay) = ruby {
                w.source.podspec = rubyDisplay
                w.sink.blocker("E_PODSPEC_RUBY", name, "only a Ruby podspec exists (\(rubyDisplay)); the tool never runs Ruby")
            } else {
                w.sink.blocker("E_PODSPEC_NOT_FOUND", name, "no JSON podspec for \(name) \(w.version) was found")
            }
            w.action = "blocked"
            return
        }
        w.source.podspec = display
        guard let data = try? Planner.readCapped(specURL.path, cap: Limits.maxSpecBytes, what: "podspec"),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            w.sink.blocker("E_POD_UNREADABLE", name, "the podspec is not a readable JSON object")
            w.action = "blocked"
            return
        }
        if (dict["name"] as? String) != name || (dict["version"] as? String) != w.version {
            w.sink.blocker("E_PODSPEC_MISMATCH", name, "the podspec found is not \(name) \(PathRules.printableToken(w.version)) from Podfile.lock")
            w.action = "blocked"
            return
        }
        if let source = dict["source"] as? [String: Any], let git = source["git"] as? String,
           git.hasPrefix("https://"), DependencyMap.isPackageURL(git) {
            w.candidate = git
        }
        guard let root = w.sourceRootURL, isDirectory(root) else {
            w.sink.blocker("E_SOURCE_MISSING", name, "the pod's files are not at \(w.source.sourceRoot ?? "its source folder")")
            w.action = "blocked"
            return
        }
        w.podspecURL = specURL
    }

    static func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func sha1Hex(_ data: Data) -> String? {
        #if canImport(CryptoKit)
        return hex(Insecure.SHA1.hash(data: data))
        #else
        return nil
        #endif
    }

    static func md5Hex(_ s: String) -> String? {
        #if canImport(CryptoKit)
        return hex(Insecure.MD5.hash(data: Data(s.utf8)))
        #else
        return nil
        #endif
    }

    /// The highest deployment target per platform in the Pods project: the Podfile's
    /// `platform`, or a pod's own target when higher.
    static func projectPlatforms(_ pbxproj: URL) -> [String: String] {
        guard let data = try? Planner.readCapped(pbxproj.path, cap: pbxprojCap, what: "Pods.xcodeproj") else { return [:] }
        let keys = ["IPHONEOS_DEPLOYMENT_TARGET": "ios", "MACOSX_DEPLOYMENT_TARGET": "osx", "TVOS_DEPLOYMENT_TARGET": "tvos",
                    "WATCHOS_DEPLOYMENT_TARGET": "watchos", "XROS_DEPLOYMENT_TARGET": "visionos"]
        var out: [String: String] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where line.contains("_DEPLOYMENT_TARGET = ") {
            let parts = line.trimmingCharacters(in: .whitespaces).components(separatedBy: " = ")
            guard parts.count == 2, let platform = keys[parts[0]] else { continue }
            let value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"; "))
            guard PathRules.isDeploymentVersion(value) else { continue }
            if PlatformMap.isNewer(value, than: out[platform] ?? "0") { out[platform] = value }
        }
        return out
    }

    // MARK: Next steps

    static func shellWord(_ s: String) -> String {
        s.unicodeScalars.allSatisfy({ PathRules.isAlnum($0.value) || "._+-/~@=:".unicodeScalars.contains($0) }) ? s : "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func command(_ o: MigrationOptions, out: String?, allowPartial: Bool) -> String {
        var words = ["pod2swiftpm", "migrate"]
        if o.projectPath != "." { words += ["--project", shellWord(o.projectPath)] }
        if let m = o.mapPath { words += ["--map", shellWord(m)] }
        for d in o.podspecDirs { words += ["--podspec-dir", shellWord(d)] }
        for d in o.specRepoDirs ?? [] { words += ["--spec-repos", shellWord(d)] }
        for p in o.pods { words += ["--pod", shellWord(p)] }
        if o.umbrellaName != "AppDependencies" { words += ["--umbrella", shellWord(o.umbrellaName)] }
        if o.maxFiles != Limits.maxFiles { words += ["--max-files", String(o.maxFiles)] }
        if !o.useKnownPackages { words.append("--no-known-packages") }
        if let out { words += ["--out", shellWord(out)] }
        if allowPartial { words.append("--allow-partial") }
        return words.joined(separator: " ")
    }

    static func nextSteps(_ m: Migration) -> [String] {
        let r = m.report
        let o = m.options
        var steps: [String] = []
        for d in r.diagnostics where d.severity == .blocker {
            steps.append("Fix \(d.code) (\(d.subject)): \(d.message). \(d.remediation)")
        }
        if r.diagnostics.contains(where: { $0.code == "E_PODS_NOT_INSTALLED" || $0.code == "E_PODS_OUT_OF_SYNC" }) {
            return steps
        }
        let ruby = r.pods.filter { p in p.diagnostics.contains { $0.code == "E_PODSPEC_RUBY" } }
        if !ruby.isEmpty {
            let exports = ruby.map { "pod ipc spec \(shellWord($0.source.podspec ?? "\($0.name).podspec")) > podspecs/\($0.name).podspec.json" }
            steps.append("Export the Ruby podspecs once (after reviewing them; this runs Ruby): mkdir -p podspecs && "
                         + exports.joined(separator: " && ") + ". Then add --podspec-dir podspecs.")
        }
        // One step per cause, not per pod: details stay in pods[].diagnostics and MIGRATION.md.
        let ownBlocked = r.pods.filter { MigrationText.ownBlocker($0) != nil && MigrationText.ownBlocker($0)?.code != "E_PODSPEC_RUBY" }
        let groups = Dictionary(grouping: ownBlocked) { MigrationText.ownBlocker($0)?.code ?? "" }
        for code in groups.keys.sorted(by: { (groups[$0]?.count ?? 0, $1) > (groups[$1]?.count ?? 0, $0) }) {
            guard let pods = groups[code], let first = MigrationText.ownBlocker(pods[0]) else { continue }
            steps.append("\(code) blocks \(pods.map { $0.name }.joined(separator: ", ")). Fix each pod (see its diagnostics) or keep it on CocoaPods: \(first.remediation)")
        }
        let blockedCandidates = ownBlocked.filter { $0.swiftPMCandidate != nil }
        if !blockedCandidates.isEmpty {
            steps.append("Some blocked pods may already ship a Package.swift; if one does, add it to a --map file instead of converting it: "
                         + blockedCandidates.map { "\($0.name) (\($0.swiftPMCandidate ?? ""))" }.joined(separator: ", ") + ".")
        }
        let held = r.pods.filter { $0.action == "blocked" && !$0.blockedBy.isEmpty && !ownBlocked.contains($0) }
        if !held.isEmpty {
            steps.append("These pods wait for the blocked pods they need: \(held.map { "\($0.name) (needs \($0.blockedBy.joined(separator: ", ")))" }.joined(separator: "; ")).")
        }
        let usable = r.status == "ok" || r.status == "partial"
        guard usable else { return steps }
        let converted = r.pods.filter { $0.action == "convert" }
        let known = r.pods.filter { $0.action == "map" && $0.mappedTo?.origin == "known" }
        if !known.isEmpty {
            steps.append("\(known.count) pod(s) use their authors' official Swift packages instead of a conversion: \(known.map { $0.name }.joined(separator: ", ")). Pass --no-known-packages to convert them instead.")
        }
        let candidates = converted.filter { $0.swiftPMCandidate != nil }
        if !candidates.isEmpty {
            steps.append("Optional: \(candidates.count) converted pod(s) have a public repository (swiftPMCandidate in --json). Where one already ships a Package.swift, prefer it: add the pod to a --map file and re-run.")
        }
        let advice = converted.flatMap { p in p.diagnostics.filter { $0.code == "W_APP_TARGET_SETTINGS" }.map { "\(p.name): \($0.message)" } }
        if !advice.isEmpty {
            steps.append("Add the build settings these pods asked of the app target (user_target_xcconfig) to your app target by hand: \(advice.joined(separator: " | ")).")
        }
        if r.mode == "dry-run" {
            let partial = r.status == "partial"
            let out = o.projectPath == "." ? "SwiftPackages" : (o.projectPath.hasSuffix("/") ? o.projectPath : o.projectPath + "/") + "SwiftPackages"
            steps.append((partial ? "Stage what converts now (blocked pods stay on CocoaPods): " : "Stage the packages: ")
                         + command(o, out: out, allowPartial: partial))
            return steps
        }
        let out = o.outPath ?? "SwiftPackages"
        if let u = r.umbrella {
            steps.append("In Xcode: File > Add Package Dependencies > Add Local..., and choose \(out)/\(u.directory).")
            let targets = r.appTargets.isEmpty ? "each app target that used CocoaPods" : r.appTargets.joined(separator: ", ")
            steps.append("Link the \(u.name) product to \(targets) (target > General > Frameworks, Libraries, and Embedded Content). Existing `import` lines keep working; if Xcode cannot find a module, also link that package's product.")
        }
        let removed = r.pods.filter { $0.action == "convert" || $0.action == "map" }.filter { $0.direct }.map { $0.name }
        if r.status == "ok" && o.pods.isEmpty {
            steps.append("Nothing needs CocoaPods any more: run `pod deintegrate`, delete Podfile, Podfile.lock and Pods/, and open the .xcodeproj instead of the .xcworkspace.")
        } else if !removed.isEmpty {
            steps.append("Remove these pods from the Podfile and run `pod install`: \(removed.joined(separator: ", ")). Pods that are still blocked stay on CocoaPods.")
        }
        if converted.contains(where: { $0.package?.hasResources == true }) {
            steps.append("Resources now live in each package's Bundle.module: code that found them with Bundle(for:) or a named .bundle must use Bundle.module (see the W_RESOURCE_BUNDLE_MERGED warnings).")
        }
        let mappedNoRule = r.pods.filter { $0.action == "map" && m.work[$0.name]?.mapEntries.values.contains(where: { $0.url != nil && $0.rule == nil }) == true }
        if !mappedNoRule.isEmpty {
            steps.append("Check the versions of mapped packages: \(mappedNoRule.map { "\($0.name) uses from: \($0.mappedTo?.requirement?.value ?? "?")" }.joined(separator: ", ")) (the pod version); set a rule in the map if the package is versioned differently.")
        }
        steps.append("Build and run the app in Xcode, then commit \(out).")
        return steps
    }

    // MARK: Writing

    /// Plans, and when allowed, writes every package, the umbrella, `MIGRATION.md` and
    /// `migration.json` into a new folder. All or nothing: on failure the folder is removed.
    public static func run(_ o: MigrationOptions) throws -> MigrationReport {
        var m = try plan(o)
        guard let outPath = o.outPath else { return m.report }
        let writable = m.report.status == "ok" || (m.report.status == "partial" && o.allowPartial)
        guard writable else { return m.report }
        let fm = FileManager.default
        let outURL = URL(fileURLWithPath: outPath).standardized
        let last = outURL.lastPathComponent
        guard !last.isEmpty, last != "..", last != ".", last != "/" else { throw Pod2SwiftPMError.output("invalid output path") }
        let parent = outURL.deletingLastPathComponent().resolvingSymlinksInPath()
        guard isDirectory(parent) else { throw Pod2SwiftPMError.output("parent directory of the output path must already exist") }
        let target = parent.appendingPathComponent(last)
        if (try? fm.attributesOfItem(atPath: target.path)) != nil {
            throw Pod2SwiftPMError.output("output path already exists; refusing to overwrite")
        }
        let tp = target.path
        let converting = m.report.buildOrder.compactMap { m.work[$0] }
        for w in converting {
            guard let root = w.sourceRootURL?.resolvingSymlinksInPath().path else { continue }
            if tp == root || tp.hasPrefix(root + "/") || root.hasPrefix(tp + "/") {
                throw Pod2SwiftPMError.output("the output folder must not be inside \(w.name)'s source folder (\(w.source.sourceRoot ?? "")); choose another --out")
            }
        }
        var written: [String] = []
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        do {
            for w in converting {
                guard let po = w.planOptions else { continue }
                let staged = try Generator.stage(po, outPath: target.appendingPathComponent(w.name).path)
                guard staged.status == "ok" else { throw Pod2SwiftPMError.input("\(w.name) changed during the run") }
                written.append("\(w.name)/")
            }
            if let u = m.umbrella {
                let dir = target.appendingPathComponent(u.name)
                let src = dir.appendingPathComponent("Sources/\(u.name)")
                try fm.createDirectory(at: src, withIntermediateDirectories: true)
                try Data(try Generator.renderUmbrella(u).utf8).write(to: dir.appendingPathComponent("Package.swift"), options: .withoutOverwriting)
                try Data(try Generator.umbrellaExports(u).utf8).write(to: src.appendingPathComponent("\(u.name).swift"), options: .withoutOverwriting)
                written.append("\(u.name)/")
            }
            written += [guideFileName, reportFileName]
            m.report.written = written.sorted()
            try Data(MigrationText.guide(m.report).utf8).write(to: target.appendingPathComponent(guideFileName), options: .withoutOverwriting)
            try Data((try MigrationEncoder.encode(m.report) + "\n").utf8).write(to: target.appendingPathComponent(reportFileName), options: .withoutOverwriting)
        } catch {
            try? fm.removeItem(at: target)   // created in this run
            throw error
        }
        return m.report
    }
}

extension Generator {
    static func renderUmbrella(_ u: UmbrellaSpec) throws -> String {
        do {
            try check(PathRules.isIdentifier(u.name), "umbrella name")
            let known = Set(PlatformMap.ordered.map { $0.key })
            try check(!u.platforms.isEmpty && u.platforms.allSatisfy { known.contains($0.key) && PathRules.isDeploymentVersion($0.value) }, "platforms")
            let platforms = PlatformMap.ordered.compactMap { entry -> String? in
                guard let v = u.platforms[entry.key] else { return nil }
                return ".\(entry.swiftPM)(\(swiftLiteral(swiftPMVersion(v))))"
            }
            let deps = try u.dependencies.map(renderPackageDependency)
            let products = try u.products.map { try renderDependency($0, targets: []) }
            var args = ["    name: \(swiftLiteral(u.name))"]
            args.append("    platforms: [\(platforms.joined(separator: ", "))]")
            args.append("    products: [\n        .library(name: \(swiftLiteral(u.name)), targets: [\(swiftLiteral(u.name))]),\n    ]")
            if let block = list("dependencies", deps, indent: "    ") { args.append(block) }
            var target = ["            name: \(swiftLiteral(u.name))"]
            if let block = list("dependencies", products, indent: "            ") { target.append(block) }
            target.append("            path: \(swiftLiteral("Sources/\(u.name)"))")
            args.append("    targets: [\n        .target(\n" + target.joined(separator: ",\n") + "\n        ),\n    ]")
            var m = "// swift-tools-version:5.9\n"
            m += "// Generated by pod2swiftpm migrate from Podfile.lock. Review before use.\n"
            m += "// Add this one package to the app in Xcode: it depends on every migrated pod.\n"
            m += "import PackageDescription\n\n"
            m += "let package = Package(\n" + args.joined(separator: ",\n") + "\n)\n"
            return m
        } catch let e as Invalid {
            throw Pod2SwiftPMError.output("umbrella package fails manifest validation (\(e.what))")
        }
    }

    static func umbrellaExports(_ u: UmbrellaSpec) throws -> String {
        let modules = u.modules.filter(PathRules.isIdentifier)
        var s = "// Generated by pod2swiftpm migrate. Linking \(u.name) gives a target every migrated pod:\n"
        s += "// existing `import` lines keep working, and `import \(u.name)` imports them all.\n"
        if modules.isEmpty { return s + "public enum \(u.name) {}\n" }
        for m in modules { s += "#if canImport(\(m))\n@_exported import \(m)\n#endif\n" }
        return s
    }
}
