import Foundation

public struct PlanOptions {
    public var podspecPath: String
    public var sourceRoot: String
    public var consumersPath: String?
    public var subspecs: [String]
    public var maxFiles: Int

    public init(podspecPath: String, sourceRoot: String, consumersPath: String? = nil,
                subspecs: [String] = [], maxFiles: Int = Limits.maxFiles) {
        self.podspecPath = podspecPath
        self.sourceRoot = sourceRoot
        self.consumersPath = consumersPath
        self.subspecs = subspecs
        self.maxFiles = maxFiles
    }
}

public enum Limits {
    public static let maxFiles = 200
    public static let maxFileBytes: UInt64 = 5_000_000
    public static let maxTotalBytes: UInt64 = 50_000_000
    public static let maxSpecBytes = 1_000_000
}

public struct Plan: Codable, Equatable {
    public struct PodInfo: Codable, Equatable {
        public var name: String
        public var version: String
        public var module: String
        public var iosDeployment: String?
    }
    public struct GraphNode: Codable, Equatable {
        public var name: String
        public var parent: String?
        public var dependencies: [String]
        public var selected: Bool
        public var sourcePatterns: [String]
        public var resourcePatterns: [String]
    }
    public struct Consumer: Codable, Equatable {
        public var target: String
        public var requestedSubspecs: [String]
        public var effectiveSubspecs: [String]
        public var matchesStagedPackage: Bool
        public var product: String
        public var projectChanges: [String]
    }
    public struct PackageInfo: Codable, Equatable {
        public var name: String
        public var product: String
        public var target: String
        public var targetPath: String
    }
    public struct LimitInfo: Codable, Equatable {
        public var maxFiles: Int
        public var maxFileBytes: UInt64
        public var maxTotalBytes: UInt64
    }

    public var schema: String
    public var mode: String
    public var status: String
    public var podspecFile: String
    public var pod: PodInfo?
    public var graph: [GraphNode]
    public var selectedSubspecs: [String]
    public var sources: [String]
    public var resources: [String]
    public var consumers: [Consumer]
    public var swiftPackage: PackageInfo?
    public var limits: LimitInfo
    public var diagnostics: [Diagnostic]
    public var stagedFiles: [String]?
}

struct PlanResult {
    var plan: Plan
    var sources: [FileEntry]
    var resources: [FileEntry]
    var root: URL
    var specData: Data
}

public enum PlanEncoder {
    public static func encode(_ plan: Plan) throws -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try e.encode(plan), as: UTF8.self)
    }
}

public enum Planner {
    public static func plan(_ options: PlanOptions) throws -> Plan {
        try run(options).plan
    }

    static func readCapped(_ path: String, cap: Int, what: String) throws -> Data {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path),
              (a[.type] as? FileAttributeType) == .typeRegular else {
            throw Pod2SwiftPMError.input("\(what) is not a readable regular file: \(path)")
        }
        let size = (a[.size] as? NSNumber)?.intValue ?? 0
        if size > cap { throw Pod2SwiftPMError.input("\(what) exceeds \(cap) bytes") }
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        let data = try handle.read(upToCount: cap + 1) ?? Data()
        guard data.count <= cap else {
            throw Pod2SwiftPMError.input("\(what) exceeds \(cap) bytes")
        }
        return data
    }

    static func run(_ o: PlanOptions) throws -> PlanResult {
        let sink = DiagnosticSink()
        let root = URL(fileURLWithPath: o.sourceRoot).resolvingSymlinksInPath().standardized
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            throw Pod2SwiftPMError.input("source root is not a directory: \(o.sourceRoot)")
        }
        let specData = try readCapped(o.podspecPath, cap: Limits.maxSpecBytes, what: "podspec")
        guard let dict = (try? JSONSerialization.jsonObject(with: specData)) as? [String: Any] else {
            throw Pod2SwiftPMError.input("podspec is not a JSON object (only JSON podspecs are read; Ruby is never evaluated)")
        }
        let basename = URL(fileURLWithPath: o.podspecPath).lastPathComponent
        let specName = PathRules.isSafeToken(basename) ? basename : "podspec.json"
        func reviewPatterns(_ patterns: [String]) -> [String] {
            patterns.map { pattern in
                if case .success = PathRules.parse(pattern, allowGlob: true) { return pattern }
                return "<unsupported-pattern>"
            }.sorted()
        }
        let limits = Plan.LimitInfo(maxFiles: o.maxFiles, maxFileBytes: Limits.maxFileBytes,
                                    maxTotalBytes: Limits.maxTotalBytes)

        func finish(pod: ParsedPod?, selected: [String], srcs: [FileEntry], ress: [FileEntry],
                    consumers: [Plan.Consumer]) -> PlanResult {
            var info: Plan.PodInfo?
            var graph: [Plan.GraphNode] = []
            var pkg: Plan.PackageInfo?
            if let p = pod {
                info = .init(name: p.name, version: p.version, module: p.name, iosDeployment: p.ios)
                graph = p.nodes.values.sorted { $0.name < $1.name }.map {
                    .init(name: $0.name, parent: $0.parent, dependencies: $0.dependencies.sorted(),
                          selected: selected.contains($0.name),
                          sourcePatterns: reviewPatterns($0.sourceFiles), resourcePatterns: reviewPatterns($0.resources))
                }
                pkg = .init(name: p.name, product: p.name, target: p.name, targetPath: "Sources/\(p.name)")
            }
            let plan = Plan(
                schema: "pod2swiftpm.plan/1", mode: "dry-run",
                status: sink.hasBlockers ? "blocked" : "ok",
                podspecFile: specName, pod: info, graph: graph, selectedSubspecs: selected,
                sources: srcs.map { $0.rel }, resources: ress.map { $0.rel },
                consumers: consumers.map { consumer in
                    guard sink.hasBlockers else { return consumer }
                    var blocked = consumer
                    blocked.matchesStagedPackage = false
                    return blocked
                }, swiftPackage: pkg, limits: limits,
                diagnostics: sink.sorted, stagedFiles: nil)
            return PlanResult(plan: plan, sources: srcs, resources: ress, root: root, specData: specData)
        }

        guard let pod = SpecParser.parse(dict, sink: sink) else {
            return finish(pod: nil, selected: [], srcs: [], ress: [], consumers: [])
        }

        for n in pod.nodes.values.sorted(by: { $0.name < $1.name }) {
            for d in n.dependencies where pod.nodes[d] == nil {
                sink.blocker("E_UNKNOWN_SUBSPEC", n.name, "depends on unknown same-pod spec '\(d)'")
            }
        }
        for d in pod.defaultSubspecs ?? [] where pod.nodes[d] == nil {
            sink.blocker("E_UNKNOWN_SUBSPEC", "default_subspecs", "unknown default subspec '\(d)'")
        }

        enum Visit { case examining, complete }
        var visits: [String: Visit] = [:]
        func checkCycle(_ name: String, stack: [String]) {
            if visits[name] == .complete { return }
            if visits[name] == .examining {
                sink.blocker("E_DEPENDENCY_CYCLE", name,
                             "same-pod dependency cycle: \((stack + [name]).joined(separator: " -> "))")
                return
            }
            guard let node = pod.nodes[name] else { return }
            visits[name] = .examining
            for edge in node.dependencies.sorted() { checkCycle(edge, stack: stack + [name]) }
            visits[name] = .complete
        }
        for name in pod.nodes.keys.sorted() { checkCycle(name, stack: []) }

        func full(_ s: String) -> String {
            (s == pod.name || s.hasPrefix(pod.name + "/")) ? s : pod.name + "/" + s
        }

        func effective(_ requested: [String], subject: String) -> [String] {
            let valid = requested.filter { PathRules.isSpecName($0) }
            if valid.count != requested.count {
                sink.blocker("E_UNKNOWN_SUBSPEC", subject, "invalid request; use a local subspec name")
            }
            let requestedNames = valid.map(full)
            let selectsRoot = requestedNames.isEmpty || requestedNames.contains(pod.name)
            if !selectsRoot, let root = pod.nodes[pod.name],
               !root.sourceFiles.isEmpty || !root.resources.isEmpty || !root.dependencies.isEmpty {
                sink.blocker("E_EXPLICIT_ROOT_CONTENT", subject,
                             "explicit-only subspec selection does not establish parity with root-declared sources, resources or dependencies")
            }
            var start = requestedNames.filter { $0 != pod.name }
            if selectsRoot {
                if let d = pod.defaultSubspecs {
                    start.append(contentsOf: d)
                } else {
                    start.append(contentsOf: pod.topLevel)
                    if !start.isEmpty {
                        sink.warning("W_DEFAULT_ALL_SUBSPECS", pod.name, "no default_subspecs; all top-level subspecs are selected")
                    }
                }
            }
            for s in start where pod.nodes[s] == nil {
                sink.blocker("E_UNKNOWN_SUBSPEC", s, "requested subspec '\(s)' does not exist")
            }
            var seen = Set<String>()
            var stack = [pod.name] + start
            while let n = stack.popLast() {
                guard !seen.contains(n), let node = pod.nodes[n] else { continue }
                seen.insert(n)
                if let p = node.parent { stack.append(p) }
                stack.append(contentsOf: node.dependencies)
            }
            return seen.sorted()
        }

        var requests: [ConsumerRequest] = []
        if let cp = o.consumersPath {
            let cdata = try readCapped(cp, cap: Limits.maxSpecBytes, what: "consumers file")
            requests = ConsumerParser.parse(cdata, sink: sink)
        }

        var selected: [String] = []
        var consumers: [Plan.Consumer] = []
        if requests.isEmpty {
            if o.consumersPath == nil {
                sink.warning("W_NO_CONSUMERS", "consumers", "no consumer mapping given; target wiring is not reported")
            }
            selected = effective(o.subspecs, subject: "selection")
        } else {
            let effs = requests.map { effective($0.subspecs, subject: $0.target) }
            let distinct = Set(effs.map { $0.joined(separator: ",") })
            if distinct.count == 1 {
                selected = effs[0]
            } else {
                let detail = zip(requests, effs).map { "\($0.target)=[\($1.joined(separator: ","))]" }.joined(separator: "; ")
                sink.blocker("E_SUBSPEC_MISMATCH", "consumers",
                             "consumers resolve to different effective subspec sets: \(detail)")
            }
            for (r, e) in zip(requests, effs) {
                consumers.append(.init(
                    target: r.target,
                    requestedSubspecs: r.subspecs.filter { PathRules.isSpecName($0) }.map(full).sorted(),
                    effectiveSubspecs: e,
                    matchesStagedPackage: !sink.hasBlockers && !selected.isEmpty && e == selected,
                    product: pod.name,
                    projectChanges: [
                        "add a local Swift package reference to the staged '\(pod.name)' directory (not performed)",
                        "link package product '\(pod.name)' to target '\(r.target)' (not performed)",
                        "remove pod '\(pod.name)' from the Podfile entry for '\(r.target)' by hand (not performed)",
                    ]))
            }
        }

        var srcMap: [String: FileEntry] = [:]
        var resMap: [String: FileEntry] = [:]
        if !selected.isEmpty && !sink.items.contains(where: { $0.code == "E_EXPLICIT_ROOT_CONTENT" }) {
            let tree = SourceTree(root: root)
            func collect(_ patterns: [String], subject: String, isSource: Bool, into map: inout [String: FileEntry]) {
                for p in patterns {
                    switch PathRules.parse(p, allowGlob: true) {
                    case .failure(let pr):
                        sink.blocker(pr.code, subject, pr.reason)
                    case .success(let segs):
                        let out = tree.expand(segs, pattern: p)
                        for i in out.issues { sink.blocker(i.code, subject, "'\(p)': \(i.reason)") }
                        for dh in out.directoryHits {
                            sink.blocker(isSource ? "E_SOURCE_DIRECTORY" : "E_RESOURCE_DIRECTORY", subject,
                                         "'\(dh)' is a directory")
                        }
                        for f in out.files {
                            guard case .success = PathRules.parse(f.rel, allowGlob: false) else {
                                sink.blocker("E_PATH_UNSAFE", subject, "a glob matched a name outside the safe literal path grammar")
                                continue
                            }
                            if isSource {
                                let ext = URL(fileURLWithPath: f.rel).pathExtension.lowercased()
                                if ext == "swift" {
                                    map[f.rel] = f
                                } else if ["m", "mm", "c", "cc", "cpp", "cxx", "h", "hpp"].contains(ext) {
                                    sink.blocker("E_MIXED_LANGUAGE", subject, "'\(f.rel)' is not Swift")
                                } else {
                                    sink.blocker("E_SOURCE_NOT_SWIFT", subject, "'\(f.rel)' is not a .swift file")
                                }
                            } else {
                                let path = URL(fileURLWithPath: f.rel)
                                let ext = path.pathExtension.lowercased()
                                let allowed = ["txt", "json", "csv", "md", "png", "jpg", "jpeg", "gif", "pdf", "svg", "xml", "plist"]
                                if allowed.contains(ext) && path.lastPathComponent.lowercased() != "info.plist" {
                                    map[f.rel] = f
                                } else {
                                    sink.blocker("E_RESOURCE_TYPE", subject, "'\(f.rel)' is not a supported inert resource file")
                                }
                            }
                        }
                    }
                }
            }
            for name in selected {
                guard let node = pod.nodes[name] else { continue }
                collect(node.sourceFiles, subject: "\(name).source_files", isSource: true, into: &srcMap)
                collect(node.resources, subject: "\(name).resources", isSource: false, into: &resMap)
            }
            if tree.capExceeded {
                sink.blocker("E_FILE_CAP", "source_files", "directory traversal limit (\(SourceTree.maxVisited)) exceeded")
            }
            var bundleNames: [String: String] = [:]
            for rel in resMap.keys.sorted() {
                let key = URL(fileURLWithPath: rel).lastPathComponent.lowercased()
                if let previous = bundleNames[key] {
                    sink.blocker("E_RESOURCE_COLLISION", rel, "copying resources would collide with '\(previous)' in the SwiftPM bundle")
                } else {
                    bundleNames[key] = rel
                }
            }
            for rel in srcMap.keys where resMap[rel] != nil {
                sink.blocker("E_SPEC_INVALID", rel, "file is selected as both source and resource")
            }
            if srcMap.count + resMap.count > o.maxFiles {
                sink.blocker("E_FILE_CAP", "files", "\(srcMap.count + resMap.count) files exceed the cap of \(o.maxFiles)")
            }
            var total: UInt64 = 0
            for f in (Array(srcMap.values) + Array(resMap.values)).sorted(by: { $0.rel < $1.rel }) {
                total += f.size
                if f.size > Limits.maxFileBytes {
                    sink.blocker("E_FILE_TOO_LARGE", f.rel, "file is larger than \(Limits.maxFileBytes) bytes")
                }
            }
            if total > Limits.maxTotalBytes {
                sink.blocker("E_FILE_TOO_LARGE", "files", "total size exceeds \(Limits.maxTotalBytes) bytes")
            }
            if srcMap.isEmpty && !sink.hasBlockers {
                sink.blocker("E_NO_SOURCES", "source_files", "selected specs contribute no Swift sources")
            }
        }

        return finish(pod: pod, selected: selected,
                      srcs: srcMap.values.sorted { $0.rel < $1.rel },
                      ress: resMap.values.sorted { $0.rel < $1.rel },
                      consumers: consumers)
    }
}
