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
        /// Podspec platform key ("ios", "osx", "tvos", "watchos", "visionos") -> deployment target.
        public var platforms: [String: String]
    }
    public struct GraphNode: Codable, Equatable {
        public var name: String
        public var parent: String?
        public var dependencies: [String]
        public var selected: Bool
        public var sourcePatterns: [String]
        public var excludePatterns: [String]
        public var resourcePatterns: [String]
        public var resourceBundlePatterns: [String: [String]]
        public var frameworks: [String]
        public var libraries: [String]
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
        /// The pod name; SwiftPM package names may contain "-" or ".".
        public var name: String
        /// Product and target use the module name, which consumers `import`.
        public var product: String
        public var target: String
        public var targetPath: String
        public var linkedFrameworks: [String]
        public var linkedLibraries: [String]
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
                if case .success = PathRules.compile(pattern) { return pattern }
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
                info = .init(name: p.name, version: p.version, module: p.module, platforms: p.platforms)
                graph = p.nodes.values.sorted { $0.name < $1.name }.map {
                    .init(name: $0.name, parent: $0.parent, dependencies: $0.dependencies.sorted(),
                          selected: selected.contains($0.name),
                          sourcePatterns: reviewPatterns($0.sourceFiles),
                          excludePatterns: reviewPatterns($0.excludeFiles),
                          resourcePatterns: reviewPatterns($0.resources),
                          resourceBundlePatterns: $0.resourceBundles.mapValues(reviewPatterns),
                          frameworks: $0.frameworks.sorted(), libraries: $0.libraries.sorted())
                }
                // Inherited attributes: the root's and every selected subspec's links apply.
                let selectedNodes = selected.compactMap { p.nodes[$0] }
                pkg = .init(name: p.name, product: p.module, target: p.module, targetPath: "Sources/\(p.module)",
                            linkedFrameworks: Set(selectedNodes.flatMap { $0.frameworks }).sorted(),
                            linkedLibraries: Set(selectedNodes.flatMap { $0.libraries }).sorted())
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
            if !selectsRoot, let root = pod.nodes[pod.name], root.hasOwnContent {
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
                    product: pod.module,
                    projectChanges: [
                        "add a local Swift package reference to the staged '\(pod.name)' directory (not performed)",
                        "link package product '\(pod.module)' to target '\(r.target)' (not performed)",
                        "remove pod '\(pod.name)' from the Podfile entry for '\(r.target)' by hand (not performed)",
                    ]))
            }
        }

        var srcMap: [String: FileEntry] = [:]
        var resMap: [String: FileEntry] = [:]
        if !selected.isEmpty && !sink.items.contains(where: { $0.code == "E_EXPLICIT_ROOT_CONTENT" }) {
            let tree = SourceTree(root: root)

            /// exclude_files of one spec, applied to that spec's own patterns (as in CocoaPods).
            struct Exclusion {
                var files = Set<String>()
                var directories: [String] = []
                func contains(_ rel: String) -> Bool {
                    let key = rel.lowercased()
                    return files.contains(key) || directories.contains { key.hasPrefix($0 + "/") }
                }
            }
            func exclusion(_ patterns: [String], subject: String) -> Exclusion {
                var ex = Exclusion()
                for p in patterns {
                    switch PathRules.compile(p) {
                    case .failure(let pr):
                        sink.blocker(pr.code, subject, pr.reason)
                    case .success(let alternatives):
                        let out = tree.expand(alternatives)
                        ex.files.formUnion(out.files.map { $0.rel.lowercased() })
                        // CocoaPods excludes a whole directory only when the pattern names it plainly.
                        if PathRules.isPlainPattern(p) {
                            ex.directories += out.directoryHits.map { $0.lowercased() }
                        }
                    }
                }
                return ex
            }

            let allowedResources: Set<String> = [
                "txt", "json", "csv", "md", "xml", "plist", "yaml", "yml", "html", "css", "js",
                "png", "jpg", "jpeg", "gif", "pdf", "svg", "webp", "heic",
                "ttf", "otf", "woff", "woff2",
                "mp3", "wav", "caf", "aif", "aiff", "m4a", "mp4", "mov",
                "der", "cer", "xcprivacy",
            ]
            func collect(_ patterns: [String], subject: String, isSource: Bool, excluded: Exclusion,
                         into map: inout [String: FileEntry]) {
                for p in patterns {
                    switch PathRules.compile(p) {
                    case .failure(let pr):
                        sink.blocker(pr.code, subject, pr.reason)
                    case .success(let alternatives):
                        let out = tree.expand(alternatives)
                        let plain = PathRules.isPlainPattern(p)
                        for i in out.issues { sink.blocker(i.code, subject, "'\(p)': \(i.reason)") }
                        var matched = out.files
                        for dh in out.directoryHits {
                            if !isSource {
                                sink.blocker("E_RESOURCE_DIRECTORY", subject, "'\(PathRules.printable(dh))' is a directory")
                            } else if plain {
                                sink.warning("W_SOURCE_DIRECTORY_EXPANDED", subject,
                                             "'\(dh)' selects only its own top-level source files, as in CocoaPods; list subdirectories separately")
                                let top = tree.topLevelSourceFiles(
                                    of: dh, extensions: PathRules.foreignSourceExtensions.union(["swift"]))
                                for i in top.issues { sink.blocker(i.code, subject, "'\(p)': \(i.reason)") }
                                if top.files.isEmpty && top.issues.isEmpty {
                                    sink.blocker("E_PATH_MISSING", subject, "directory '\(dh)' has no top-level source files")
                                }
                                matched += top.files
                            }
                            // A directory reached through a wildcard never matches source_files in CocoaPods.
                        }
                        // Directory hits already produced their own diagnostic above.
                        let reportedDirectory = !out.directoryHits.isEmpty && (!isSource || plain)
                        if matched.isEmpty && !reportedDirectory && out.issues.isEmpty {
                            if plain, let first = out.missing.first {
                                sink.blocker(first.code, subject, "'\(p)': \(first.reason)")
                            } else {
                                sink.blocker("E_PATH_MISSING", subject, "'\(p)': matched no files")
                            }
                        }
                        for f in matched where !excluded.contains(f.rel) {
                            guard case .success = PathRules.parse(f.rel, allowGlob: false) else {
                                sink.blocker("E_PATH_UNSAFE", subject, "a glob matched a name outside the safe literal path grammar")
                                continue
                            }
                            let ext = URL(fileURLWithPath: f.rel).pathExtension.lowercased()
                            if isSource {
                                if ext == "swift" {
                                    map[f.rel] = f
                                } else if PathRules.foreignSourceExtensions.contains(ext) {
                                    sink.blocker("E_MIXED_LANGUAGE", subject, "'\(f.rel)' is not Swift")
                                } else {
                                    sink.blocker("E_SOURCE_NOT_SWIFT", subject, "'\(f.rel)' is not a .swift file")
                                }
                            } else if allowedResources.contains(ext)
                                        && URL(fileURLWithPath: f.rel).lastPathComponent.lowercased() != "info.plist" {
                                map[f.rel] = f
                            } else {
                                sink.blocker("E_RESOURCE_TYPE", subject, "'\(f.rel)' is not a supported inert resource file")
                            }
                        }
                    }
                }
            }
            for name in selected {
                guard let node = pod.nodes[name] else { continue }
                let excluded = exclusion(node.excludeFiles, subject: "\(name).exclude_files")
                collect(node.sourceFiles, subject: "\(name).source_files", isSource: true, excluded: excluded, into: &srcMap)
                collect(node.resources, subject: "\(name).resources", isSource: false, excluded: excluded, into: &resMap)
                for bundle in node.resourceBundles.keys.sorted() {
                    let subject = "\(name).resource_bundles.\(bundle)"
                    sink.warning("W_RESOURCE_BUNDLE_MERGED", subject,
                                 "files are merged into the module's single SwiftPM bundle (Bundle.module); code that opens '\(bundle).bundle' must change")
                    collect(node.resourceBundles[bundle] ?? [], subject: subject, isSource: false, excluded: excluded, into: &resMap)
                }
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
            // On a case-insensitive disk these would be staged onto one file and fail mid-copy.
            let byFolded = Dictionary(grouping: Array(srcMap.keys) + Array(resMap.keys)) { $0.lowercased() }
            for group in byFolded.values where Set(group).count > 1 {
                let names = Set(group).sorted()
                sink.blocker("E_PATH_CASE_COLLISION", names[0],
                             "\(names.map { "'\($0)'" }.joined(separator: " and ")) differ only in letter case")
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
