import Foundation

struct PlanResult {
    var plan: Plan
    /// Every copied file by its source-relative path, for the integrity checks while staging.
    var files: [String: FileEntry]
    var root: URL
    var specData: Data
}

public enum Planner {
    public static let exportsFileName = "_Pod2SwiftPMExports.swift"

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

    /// A podspec without `platforms` builds for whatever the app targets; one that names a
    /// platform without a version (`"ios": null`) uses the app's deployment target there.
    static func applyFallbackPlatforms(_ spec: [String: Any], _ fallback: [String: String], sink: DiagnosticSink) -> [String: Any] {
        var d = spec
        guard let declared = d["platforms"] else {
            d["platforms"] = fallback
            sink.warning("W_PLATFORM_FROM_PROJECT", "platforms",
                         "the podspec declares no platform; the project's \(fallback.keys.sorted().joined(separator: ", ")) deployment targets are used")
            return d
        }
        guard var p = declared as? [String: Any] else { return d }
        for key in p.keys.sorted() where !(p[key] is String) {
            guard let canonical = PlatformMap.canonical(key), let v = fallback[canonical] else { continue }
            p[key] = v
            sink.warning("W_PLATFORM_FROM_PROJECT", "platforms.\(canonical)",
                         "the podspec names \(canonical) without a version; the project's \(v) is used")
        }
        d["platforms"] = p
        return d
    }

    /// Keeps only the app's platforms (when the pod supports at least one of them), in the root
    /// and in every subspec's `platforms`.
    static func narrowPlatforms(_ spec: [String: Any], to keep: Set<String>, sink: DiagnosticSink) -> [String: Any] {
        guard let declared = spec["platforms"] as? [String: Any] else { return spec }
        let kept = declared.filter { PlatformMap.canonical($0.key).map(keep.contains) ?? false }
        guard !kept.isEmpty, kept.count < declared.count else { return spec }
        let dropped = declared.keys.filter { kept[$0] == nil }.compactMap { PlatformMap.canonical($0) }.sorted()
        sink.warning("W_PLATFORMS_NARROWED", "platforms",
                     "the app does not build for \(dropped.joined(separator: ", ")); the package only targets \(kept.keys.compactMap { PlatformMap.canonical($0) }.sorted().joined(separator: ", "))")
        let droppedKeys = Set(SpecParser.platformKeys.filter { PlatformMap.canonical($0).map { !keep.contains($0) } ?? false })
        func strip(_ d: [String: Any], root: Bool) -> [String: Any] {
            var d = d
            for key in droppedKeys { d.removeValue(forKey: key) }   // blocks for platforms the app never builds
            if root {
                d["platforms"] = kept
            } else if let p = d["platforms"] as? [String: Any] {
                let filtered = p.filter { PlatformMap.canonical($0.key).map(keep.contains) ?? true }
                d["platforms"] = filtered.isEmpty ? nil : filtered
            }
            if let subs = d["subspecs"] as? [Any] {
                d["subspecs"] = subs.map { ($0 as? [String: Any]).map { strip($0, root: false) } ?? $0 }
            }
            return d
        }
        return strip(spec, root: true)
    }

    /// `user_target_xcconfig` changes the app target, which a package cannot do; `migrate`
    /// turns it into a warning that names each setting to add by hand.
    static func adviseUserTargetSettings(_ spec: [String: Any], path: String, sink: DiagnosticSink) -> [String: Any] {
        var d = spec
        if let settings = d.removeValue(forKey: "user_target_xcconfig") {
            let pairs = (settings as? [String: Any] ?? [:]).keys.sorted().map { key -> String in
                let value = (settings as? [String: Any])?[key] as? String ?? ""
                return "\(PathRules.printableToken(key)) = \(PathRules.printable(value.replacingOccurrences(of: " ", with: "_")))"
            }
            sink.warning("W_APP_TARGET_SETTINGS", "\(path).user_target_xcconfig",
                         "the pod asks the app target for these build settings: \(pairs.joined(separator: "; "))")
        }
        for key in SpecParser.platformKeys {
            if var block = d[key] as? [String: Any], let settings = block.removeValue(forKey: "user_target_xcconfig") {
                let keys = (settings as? [String: Any] ?? [:]).keys.sorted().map(PathRules.printableToken)
                sink.warning("W_APP_TARGET_SETTINGS", "\(path).\(key).user_target_xcconfig",
                             "the pod asks the app target for these build settings on \(key): \(keys.joined(separator: ", "))")
                d[key] = block
            }
        }
        if let subs = d["subspecs"] as? [Any] {
            d["subspecs"] = subs.map { s -> Any in
                guard let sd = s as? [String: Any] else { return s }
                return adviseUserTargetSettings(sd, path: "\(path)/\((sd["name"] as? String).map(PathRules.printableToken) ?? "subspec")", sink: sink)
            }
        }
        return d
    }

    static func reviewPatterns(_ patterns: [String]) -> [String] {
        patterns.map { pattern in
            if case .success = PathRules.compile(pattern) { return pattern }
            return "<unsupported-pattern>"
        }.sorted()
    }

    static func run(_ o: PlanOptions) throws -> PlanResult {
        let sink = DiagnosticSink()
        let root = URL(fileURLWithPath: o.sourceRoot).resolvingSymlinksInPath().standardized
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            throw Pod2SwiftPMError.input("source root is not a directory: \(o.sourceRoot)")
        }
        let specData = try readCapped(o.podspecPath, cap: Limits.maxSpecBytes, what: "podspec")
        guard var dict = (try? JSONSerialization.jsonObject(with: specData)) as? [String: Any] else {
            throw Pod2SwiftPMError.input("podspec is not a JSON object (only JSON podspecs are read; Ruby is never evaluated)")
        }
        if !o.fallbackPlatforms.isEmpty {
            dict = applyFallbackPlatforms(dict, o.fallbackPlatforms, sink: sink)
        }
        if !o.projectPlatforms.isEmpty {
            dict = narrowPlatforms(dict, to: o.projectPlatforms, sink: sink)
        }
        if o.userTargetSettingsAsAdvice {
            dict = adviseUserTargetSettings(dict, path: (dict["name"] as? String) ?? "pod", sink: sink)
        }
        let basename = URL(fileURLWithPath: o.podspecPath).lastPathComponent
        let specName = PathRules.isSafeToken(basename) ? basename : "podspec.json"
        let limits = Plan.LimitInfo(maxFiles: o.maxFiles, maxFileBytes: Limits.maxFileBytes, maxTotalBytes: Limits.maxTotalBytes,
                                    maxBinaryFiles: o.maxBinaryFiles, maxBinaryTotalBytes: Limits.maxBinaryTotalBytes)

        var built = Built()
        func finish(pod: ParsedPod?, selected: Set<String>, consumers: [Plan.Consumer]) -> PlanResult {
            var info: Plan.PodInfo?
            var graph: [Plan.GraphNode] = []
            if let p = pod {
                info = .init(name: p.name, version: p.version, module: p.module, platforms: p.platforms)
                graph = p.nodes.values.sorted { $0.name < $1.name }.map { n in
                    .init(name: n.name, parent: n.parent, subspecs: n.children.sorted(), dependencies: n.dependencies.sorted(),
                          externalDependencies: Array(Set(n.externalDependencies.map { $0.name })).sorted(),
                          selected: selected.contains(n.name),
                          sourcePatterns: reviewPatterns(n.sourceFiles),
                          excludePatterns: reviewPatterns(n.excludeFiles),
                          resourcePatterns: reviewPatterns(n.resources),
                          resourceBundlePatterns: n.resourceBundles.mapValues(reviewPatterns),
                          vendoredFrameworkPatterns: reviewPatterns(n.vendoredFrameworks.map { $0.pattern }),
                          frameworks: Array(Set(n.frameworks.map { $0.name })).sorted(),
                          libraries: Array(Set(n.libraries.map { $0.name })).sorted())
                }
            }
            let blocked = sink.hasBlockers
            let plan = Plan(
                schema: "pod2swiftpm.plan/1", mode: "dry-run", status: blocked ? "blocked" : "ok",
                podspecFile: specName, pod: info, graph: graph, selectedSubspecs: selected.sorted(),
                sources: built.sources, resources: built.resources, binaries: built.binaries,
                consumers: consumers.map { c in
                    var copy = c
                    if blocked { copy.matchesStagedPackage = false }
                    return copy
                },
                swiftPackage: blocked ? nil : built.package, layout: blocked ? [] : built.layout,
                limits: limits, diagnostics: sink.sorted, stagedFiles: nil)
            return PlanResult(plan: plan, files: built.files, root: root, specData: specData)
        }

        guard let pod = SpecParser.parse(dict, sink: sink) else {
            return finish(pod: nil, selected: [], consumers: [])
        }

        // Structural problems belong to the spec they appear in.
        var nodeIssues: [String: DiagnosticSink] = [:]
        func issue(_ node: String, _ code: String, _ subject: String, _ message: String) {
            if node == pod.name { sink.blocker(code, subject, message); return }
            if nodeIssues[node] == nil { nodeIssues[node] = DiagnosticSink() }
            nodeIssues[node]?.blocker(code, subject, message)
        }
        for n in pod.nodes.values.sorted(by: { $0.name < $1.name }) {
            for d in n.dependencies where pod.nodes[d] == nil {
                issue(n.name, "E_UNKNOWN_SUBSPEC", n.name, "depends on unknown same-pod spec '\(d)'")
            }
            for d in n.defaultSubspecs ?? [] where pod.nodes[d]?.parent != n.name {
                issue(n.name, "E_UNKNOWN_SUBSPEC", "\(n.name).default_subspecs", "'\(d)' is not a direct subspec of '\(n.name)'")
            }
        }
        enum Visit { case examining, complete }
        var visits: [String: Visit] = [:]
        func checkCycle(_ name: String, stack: [String]) {
            if visits[name] == .complete { return }
            if visits[name] == .examining {
                issue(name, "E_DEPENDENCY_CYCLE", name, "same-pod dependency cycle: \((stack + [name]).joined(separator: " -> "))")
                return
            }
            guard let node = pod.nodes[name] else { return }
            visits[name] = .examining
            for edge in node.dependencies.sorted() { checkCycle(edge, stack: stack + [name]) }
            visits[name] = .complete
        }
        for name in pod.nodes.keys.sorted() { checkCycle(name, stack: []) }

        var requests: [ConsumerRequest] = []
        if let cp = o.consumersPath {
            requests = ConsumerParser.parse(try readCapped(cp, cap: Limits.maxSpecBytes, what: "consumers file"), sink: sink)
        }
        var dependencyMap: [String: DependencyMapEntry] = [:]
        if let entries = o.dependencyMapEntries {
            dependencyMap = entries
        } else if let mp = o.dependencyMapPath {
            dependencyMap = DependencyMap.parse(try readCapped(mp, cap: Limits.maxSpecBytes, what: "dependency map"), sink: sink)
        }

        // MARK: Selection

        func closure(_ requested: [String], subject: String) -> Closure {
            let valid = requested.filter { PathRules.isSpecName($0) }
            if valid.count != requested.count {
                sink.blocker("E_UNKNOWN_SUBSPEC", subject, "invalid request; use a local subspec name")
            }
            let names = valid.isEmpty && requested.isEmpty ? [pod.name] : valid.map { Selector.fullName($0, pod: pod) }
            if valid.contains(pod.name) && pod.nodes[pod.name + "/" + pod.name] != nil {
                sink.warning("W_AMBIGUOUS_SUBSPEC_NAME", subject,
                             "'\(pod.name)' names the subspec '\(pod.name)/\(pod.name)'; use [] to select the root")
            }
            for n in names where pod.nodes[n] == nil {
                sink.blocker("E_UNKNOWN_SUBSPEC", n, "requested subspec '\(n)' does not exist")
            }
            return Selector.closure(of: names, pod: pod)
        }

        var final = Closure()
        var relevant = Set<String>()
        var consumers: [Plan.Consumer] = []
        var selectionUsable = true
        if requests.isEmpty {
            if o.consumersPath == nil {
                sink.warning("W_NO_CONSUMERS", "consumers", "no consumer mapping given; target wiring is not reported")
            }
            final = closure(o.subspecs, subject: "selection")
            for a in final.ancestorsWithContent(pod) {
                sink.blocker("E_EXPLICIT_ROOT_CONTENT", "selection",
                             "explicit selection without '\(a)' does not establish parity with its own sources, resources or dependencies")
            }
            relevant = final.members
        } else {
            let closures = requests.map { closure($0.subspecs, subject: $0.target) }
            relevant = closures.reduce(into: Set<String>()) { $0.formUnion($1.members) }
            if o.mergeConsumers {
                for c in closures {
                    final.activated.formUnion(c.activated)
                    final.members.formUnion(c.members)
                    final.defaultAllNodes = Array(Set(final.defaultAllNodes + c.defaultAllNodes)).sorted()
                }
                for a in final.ancestorsWithContent(pod) {
                    sink.blocker("E_EXPLICIT_ROOT_CONTENT", "consumers",
                                 "no consumer selects '\(a)' itself, so its own sources, resources or dependencies have no CocoaPods parity")
                }
            } else {
                for (r, c) in zip(requests, closures) {
                    for a in c.ancestorsWithContent(pod) {
                        sink.blocker("E_EXPLICIT_ROOT_CONTENT", r.target,
                                     "explicit selection without '\(a)' does not establish parity with its own sources, resources or dependencies")
                    }
                }
                if Set(closures.map { $0.members }).count == 1 {
                    final = closures[0]
                } else {
                    selectionUsable = false
                    let detail = zip(requests, closures).map { "\($0.target)=[\($1.members.sorted().joined(separator: ","))]" }
                        .joined(separator: "; ")
                    sink.blocker("E_SUBSPEC_MISMATCH", "consumers", "consumers resolve to different effective subspec sets: \(detail)")
                }
            }
            for (r, c) in zip(requests, closures) {
                // What the consumer gets beyond its own selection: specs, and specs whose own
                // files the merged package compiles although this consumer only inherits from them.
                let compiledForOthers = final.activated.subtracting(c.activated).filter { pod.nodes[$0]?.hasOwnContent == true }
                let extra = selectionUsable ? final.members.subtracting(c.members).union(compiledForOthers).sorted() : []
                if !extra.isEmpty {
                    sink.warning("W_CONSUMER_SUPERSET", r.target, "also receives \(extra.joined(separator: ", ")) from the merged package")
                }
                consumers.append(.init(
                    target: r.target,
                    requestedSubspecs: r.subspecs.filter { PathRules.isSpecName($0) }.map { Selector.fullName($0, pod: pod) }.sorted(),
                    effectiveSubspecs: c.members.sorted(), extraSubspecs: extra,
                    matchesStagedPackage: selectionUsable && c.members.isSubset(of: final.members),
                    product: pod.module,
                    projectChanges: [
                        "add a local Swift package reference to the staged '\(pod.name)' directory (not performed)",
                        "link package product '\(pod.module)' to target '\(r.target)' (not performed)",
                        "remove pod '\(pod.name)' from the Podfile entry for '\(r.target)' by hand (not performed)",
                    ]))
            }
        }
        for n in final.defaultAllNodes {
            sink.warning("W_DEFAULT_ALL_SUBSPECS", n, "no default_subspecs; all of its subspecs are selected")
        }

        // Problems in a subspec only count when the subspec is selected.
        for name in pod.nodes.keys.sorted() where name != pod.name {
            let diags = (pod.nodes[name]?.diagnostics ?? []) + (nodeIssues[name]?.items ?? [])
            if relevant.contains(name) {
                diags.forEach { sink.add($0.severity, $0.code, $0.subject, $0.message) }
            } else {
                let blockers = diags.filter { $0.severity == .blocker }
                if !blockers.isEmpty {
                    sink.warning("W_UNSELECTED_SUBSPEC_SKIPPED", name,
                                 "not selected, so its \(blockers.count) unsupported declaration(s) do not block: \(Set(blockers.map { $0.code }).sorted().joined(separator: ", "))")
                }
            }
        }

        let selected = selectionUsable ? final.members : []
        let selectionBlocked = sink.items.contains { $0.code == "E_EXPLICIT_ROOT_CONTENT" }
        if selectionUsable && !selected.isEmpty && !selectionBlocked {
            let tree = SourceTree(root: root, maxVisited: o.maxVisited)
            let collector = Collector(pod: pod, tree: tree, sink: sink, missingIsWarning: o.lenientMissingPaths)
            let activated = final.activated.sorted()
            let collection = collector.collect(activated)
            if tree.capExceeded {
                sink.blocker("E_FILE_CAP", "source_files", "directory traversal limit (\(o.maxVisited)) exceeded")
            }
            var builder = PackageBuilder(pod: pod, sink: sink, options: o, dependencyMap: dependencyMap,
                                         activated: activated, members: final.members.sorted(), collection: collection, root: root)
            built = builder.build()
        }
        return finish(pod: pod, selected: selected, consumers: consumers)
    }
}

/// What the planner hands to `finish` once files are collected and targets are decided.
struct Built {
    func resources(of items: [ResourceItem]) -> [String] {
        Array(Set(items.flatMap { $0.files.map { $0.rel } })).sorted()
    }

    var package: Plan.PackageInfo?
    var layout: [Plan.StagedEntry] = []
    var sources: [String] = []
    var resources: [String] = []
    var binaries: [String] = []
    var files: [String: FileEntry] = [:]
}

/// Decides the SwiftPM targets for the collected files: one Swift target, one C-family
/// target, or both for a mixed pod (re-exported so Swift code keeps seeing the Objective-C
/// API), plus binary targets for xcframeworks and a wrapper when a binary-only pod needs one.
struct PackageBuilder {
    let pod: ParsedPod
    let sink: DiagnosticSink
    let options: PlanOptions
    let dependencyMap: [String: DependencyMapEntry]
    let activated: [String]
    let members: [String]
    let collection: Collection
    let root: URL

    var memberNodes: [SpecNode] { members.compactMap { pod.nodes[$0] } }

    func settingPlatforms(_ p: String?) -> [String]? { p.map { [$0] } }

    /// Merges duplicates: an unconditional item wins over conditional ones of the same name.
    func links(_ items: [LinkItem], kind: String) -> [Plan.Setting] {
        let unconditional = Set(items.filter { $0.platform == nil && $0.configuration == nil }.map { $0.name })
        var seen = Set<String>()
        var out: [Plan.Setting] = []
        for item in items.sorted(by: { ($0.name, $0.platform ?? "", $0.configuration ?? "") < ($1.name, $1.platform ?? "", $1.configuration ?? "") }) {
            if (item.platform != nil || item.configuration != nil) && unconditional.contains(item.name) { continue }
            let key = item.name + "|" + (item.platform ?? "") + "|" + (item.configuration ?? "")
            guard seen.insert(key).inserted else { continue }
            out.append(.init(kind: kind, name: item.name, value: nil, platforms: settingPlatforms(item.platform),
                             configuration: item.configuration))
        }
        return out
    }

    func defines(_ items: [DefineItem]) -> [Plan.Setting] {
        var seen = Set<DefineItem>()
        return items.filter { seen.insert($0).inserted }
            .sorted { ($0.name, $0.platform ?? "", $0.configuration ?? "") < ($1.name, $1.platform ?? "", $1.configuration ?? "") }
            .map { .init(kind: "define", name: $0.name, value: $0.value, platforms: settingPlatforms($0.platform), configuration: $0.configuration) }
    }

    mutating func build() -> Built {
        var built = Built()
        let c = collection
        let module = pod.module
        let hasSwift = !c.swift.isEmpty
        let hasClang = !c.clang.isEmpty
        let publicHeaders = c.headers.values.filter { $0.isPublic }.sorted { $0.entry.rel < $1.entry.rel }

        // Package dependencies from --dependency-map (inherited by subspecs, so members).
        var packages: [String: Plan.Dependency] = [:]
        var productDeps: [Plan.TargetDependency] = []
        for n in memberNodes {
            for dep in n.externalDependencies {
                let subject = "\(n.name).dependencies.\(dep.name)"
                let rootName = String(dep.name.split(separator: "/").first ?? "")
                guard let entry = dependencyMap[dep.name] ?? dependencyMap[rootName] else {
                    sink.blocker("E_EXTERNAL_DEPENDENCY", subject,
                                 "dependency '\(dep.name)' is outside this pod; map it to a Swift package with --dependency-map")
                    continue
                }
                var requirement: Plan.Requirement?
                if entry.url != nil {
                    if let rule = entry.rule {
                        requirement = rule
                        if !dep.requirements.isEmpty {
                            sink.warning("W_DEPENDENCY_RULE_FROM_MAP", subject,
                                         "podspec asks for \(dep.requirements.map(PathRules.printableToken).joined(separator: ", ")); the map's \(rule.kind) \(rule.value) is used")
                        }
                    } else if let locked = entry.fallback {
                        // migrate: the version CocoaPods resolved, the same for every pod of this package.
                        requirement = locked
                    } else {
                        switch DependencyMap.translate(dep.requirements) {
                        case .success(let r): requirement = r
                        case .failure(let why):
                            sink.blocker("E_DEPENDENCY_REQUIREMENT", subject, why.reason)
                            continue
                        }
                    }
                }
                let location = entry.url ?? entry.path ?? ""
                if var existing = packages[location] {
                    if existing.requirement != requirement {
                        sink.blocker("E_DEPENDENCY_CONFLICT", subject, "'\(location)' is required with two different version rules")
                    }
                    existing.pods = Array(Set(existing.pods + [dep.name])).sorted()
                    packages[location] = existing
                } else {
                    packages[location] = .init(pods: [dep.name], package: entry.package, url: entry.url, path: entry.path,
                                               requirement: requirement)
                }
                productDeps.append(.init(target: nil, product: entry.product, package: entry.package,
                                         platforms: settingPlatforms(dep.platform)))
            }
        }
        productDeps = dedupeDependencies(productDeps)
        let identities = Dictionary(grouping: packages.values) { $0.package.lowercased() }
        for (identity, group) in identities.sorted(by: { $0.key < $1.key }) where group.count > 1 {
            sink.blocker("E_DEPENDENCY_CONFLICT", identity,
                         "\(group.count) different packages share the identity '\(identity)'; set 'package' in the map or use one url")
        }

        // Headers only make a C-family target together with compiled C-family files. A Swift
        // pod's umbrella header is not needed: SwiftPM exposes the Swift module to Objective-C.
        let headers = hasClang ? c.headers : [:]
        if !c.headers.isEmpty && !hasClang {
            if hasSwift {
                sink.warning("W_HEADERS_DROPPED", "source_files",
                             "\(c.headers.count) header file(s) next to Swift code are not staged: \(c.headers.keys.sorted().prefix(3).joined(separator: ", "))\(c.headers.count > 3 ? ", ..." : "")")
            } else {
                sink.blocker("E_NO_SOURCES", "source_files",
                             "header files without any compiled C-family file cannot form a SwiftPM target")
            }
        }
        if !hasSwift && !hasClang && c.binaries.isEmpty && productDeps.isEmpty {
            if c.headers.isEmpty {   // otherwise already reported just above
                sink.blocker("E_NO_SOURCES", "source_files", "selected specs contribute no sources and no xcframework")
            }
            return built
        }
        // requires_arc: false (or a file list) only matters for Objective-C files.
        if let arcSubject = memberNodes.compactMap({ $0.arcDisabledFor }).sorted().first {
            let objc = c.clang.keys.filter { ["m", "mm"].contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) }
            if objc.isEmpty {
                sink.warning("W_REQUIRES_ARC_IGNORED", arcSubject, "requires_arc only affects Objective-C files, and the pod compiles none")
            } else {
                sink.blocker("E_SPEC_UNSUPPORTED_ATTRIBUTE", arcSubject,
                             "only requires_arc: true is supported; SwiftPM compiles every Objective-C file with ARC")
            }
        }

        // A mixed module cannot be split when Objective-C imports the generated Swift header.
        if hasSwift && hasClang {
            for rel in (Array(c.clang.keys) + Array(headers.keys)).sorted() {
                guard let data = try? Planner.readCapped(root.appendingPathComponent(rel).path,
                                                         cap: Int(Limits.maxFileBytes), what: "source") else { continue }
                if String(decoding: data, as: UTF8.self).contains("-Swift.h") {
                    sink.blocker("E_MIXED_LANGUAGE", rel,
                                 "Objective-C imports the generated Swift header; SwiftPM cannot split this module into two targets")
                }
            }
            sink.warning("W_MIXED_LANGUAGE_SPLIT", module,
                         "Swift and Objective-C become targets '\(module)' and '\(module)ObjC'; Objective-C consumers must import '\(module)ObjC'")
        }

        // Platforms, raised or narrowed by selected subspecs.
        var platforms = pod.platforms
        for n in memberNodes {
            guard let override = n.platformOverride else { continue }
            for (k, v) in override.sorted(by: { $0.key < $1.key }) where PlatformMap.isNewer(v, than: platforms[k] ?? "0") {
                sink.warning("W_PLATFORM_RAISED", "\(n.name).platforms", "\(k) deployment target raised to \(v) for the whole package")
                platforms[k] = v
            }
            let missing = pod.platforms.keys.filter { override[$0] == nil }.sorted()
            if !missing.isEmpty {
                sink.warning("W_PLATFORM_NARROWED", "\(n.name).platforms",
                             "the subspec omits \(missing.joined(separator: ", ")); SwiftPM cannot stop consumers on those platforms")
            }
        }
        for (k, v) in options.minimumPlatforms.sorted(by: { $0.key < $1.key })
        where platforms[k] != nil && PlatformMap.isNewer(v, than: platforms[k] ?? "0") {
            platforms[k] = v
        }
        for (k, v) in options.dependencyPlatforms.sorted(by: { $0.key < $1.key })
        where PlatformMap.isNewer(v, than: platforms[k] ?? "0") {
            platforms[k] = v
        }

        // Settings collected from every member (inherited attributes).
        let swiftDefines = defines(memberNodes.flatMap { $0.swiftDefines })
        let cDefines = defines(memberNodes.flatMap { $0.cDefines })
        let linker = links(memberNodes.flatMap { $0.frameworks }, kind: "linkedFramework")
            + links(memberNodes.flatMap { $0.libraries }, kind: "linkedLibrary")
        let order = ["4", "4.2", "5", "6"]
        let swiftVersions = Array(Set(memberNodes.flatMap { $0.swiftVersions })).sorted { (order.firstIndex(of: $0) ?? 9) < (order.firstIndex(of: $1) ?? 9) }
        func single(_ values: [String], _ what: String) -> String? {
            let distinct = Set(values)
            if distinct.count > 1 {
                sink.blocker("E_CUSTOM_XCCONFIG", what, "selected specs ask for different values: \(distinct.sorted().joined(separator: ", "))")
            }
            return distinct.sorted().first
        }
        let cStandard = single(memberNodes.compactMap { $0.cLanguageStandard }, "GCC_C_LANGUAGE_STANDARD")
        let cxxStandard = single(memberNodes.compactMap { $0.cxxLanguageStandard }, "CLANG_CXX_LANGUAGE_STANDARD")
        let flagNodes = activated.filter { pod.nodes[$0]?.hasCompilerFlags == true }
        if !flagNodes.isEmpty && !c.clangNodes.isSubset(of: Set(flagNodes)) {
            sink.warning("W_COMPILER_FLAGS_WIDENED", flagNodes.joined(separator: ","),
                         "compiler_flags of some specs now apply to every C-family file of the target")
        }

        // Targets.
        let swiftName = module
        let clangName = hasSwift ? module + "ObjC" : module
        let needsWrapper = !hasSwift && !hasClang
            && (!c.resources.isEmpty || !linker.isEmpty || !productDeps.isEmpty || !swiftDefines.isEmpty)
        let wrapperName = module + "Wrapper"
        var targets: [Plan.Target] = []
        func emptyTarget(_ name: String, _ kind: String, _ path: String) -> Plan.Target {
            .init(name: name, kind: kind, path: path, dependencies: [], resources: [], publicHeadersPath: nil, exportedModules: [],
                  cSettings: [], cxxSettings: [], swiftSettings: [], linkerSettings: [])
        }
        let binaryDeps = c.binaries.map { Plan.TargetDependency(target: $0.name, product: nil, package: nil, platforms: settingPlatforms($0.platform)) }

        var swiftTarget: Plan.Target?
        if hasSwift {
            var t = emptyTarget(swiftName, "swift", "Sources/\(swiftName)")
            if hasClang {
                t.dependencies.append(.init(target: clangName, product: nil, package: nil, platforms: nil))
                t.exportedModules = [clangName]
            }
            t.dependencies += binaryDeps + productDeps
            t.swiftSettings = swiftDefines
            swiftTarget = t
        }
        var clangTarget: Plan.Target?
        if hasClang {
            var t = emptyTarget(clangName, "clang", "Sources/\(clangName)")
            if !publicHeaders.isEmpty { t.publicHeadersPath = "include" }
            t.dependencies = binaryDeps + productDeps
            // CocoaPods lets any file `#import "Header.h"` by name; SwiftPM needs search paths.
            var searchPaths = Set(publicHeaders.map { $0.includePrefix.isEmpty ? "include" : "include/" + $0.includePrefix })
            for h in headers.values where !h.isPublic {
                searchPaths.insert(h.entry.rel.split(separator: "/").dropLast().joined(separator: "/"))
            }
            var paths = searchPaths.filter { !$0.isEmpty }.sorted().map {
                Plan.Setting(kind: "headerSearchPath", name: $0, value: nil, platforms: nil, configuration: nil)
            }
            // HEADER_SEARCH_PATHS under $(PODS_TARGET_SRCROOT): files keep their relative paths.
            var seenPaths = Set(paths.map { $0.name })
            for item in memberNodes.flatMap({ $0.headerSearchPaths })
                .sorted(by: { ($0.name, $0.platform ?? "", $0.configuration ?? "") < ($1.name, $1.platform ?? "", $1.configuration ?? "") }) {
                let name = item.name.isEmpty ? "." : item.name
                let key = name + "|" + (item.platform ?? "") + "|" + (item.configuration ?? "")
                if item.platform == nil && item.configuration == nil {
                    guard seenPaths.insert(name).inserted else { continue }
                } else if seenPaths.contains(name) || !seenPaths.insert(key).inserted {
                    continue
                }
                paths.append(.init(kind: "headerSearchPath", name: name, value: nil, platforms: settingPlatforms(item.platform),
                                   configuration: item.configuration))
            }
            t.cSettings = cDefines + paths
            if c.hasCxx { t.cxxSettings = cDefines + paths }
            clangTarget = t
        } else {
            if !cDefines.isEmpty {
                sink.warning("W_SETTING_UNUSED", "cDefines", "C preprocessor definitions are dropped: the package has no C-family files")
            }
            if memberNodes.contains(where: { !$0.headerSearchPaths.isEmpty }) {
                sink.warning("W_SETTING_UNUSED", "HEADER_SEARCH_PATHS", "header search paths are dropped: the package has no C-family files")
            }
        }
        if !hasSwift && !swiftDefines.isEmpty && !needsWrapper {
            sink.warning("W_SETTING_UNUSED", "swiftDefines", "Swift compilation conditions are dropped: the package has no Swift files")
        }
        var wrapper: Plan.Target?
        if needsWrapper {
            var t = emptyTarget(wrapperName, "swift", "Sources/\(wrapperName)")
            t.dependencies = binaryDeps + productDeps
            t.swiftSettings = swiftDefines
            if c.binaries.isEmpty {
                // A pod made only of dependencies (an umbrella pod): re-export what it brings.
                t.exportedModules = Array(Set(productDeps.compactMap { $0.product }.filter(PathRules.isIdentifier))).sorted()
                if t.exportedModules.isEmpty {
                    sink.blocker("E_NO_SOURCES", "source_files", "selected specs contribute no sources, and their dependencies' products are not module names")
                    return built
                }
                sink.warning("W_DEPENDENCY_WRAPPER", wrapperName,
                             "the pod has no files of its own; a small Swift target re-exports its dependencies")
            } else {
                t.exportedModules = c.binaries.map { $0.name }
                sink.warning("W_BINARY_WRAPPER", wrapperName,
                             "a small Swift target re-exports the xcframework(s) so the package can carry resources, links or dependencies")
            }
            wrapper = t
        }
        let topName = swiftTarget?.name ?? clangTarget?.name ?? wrapper?.name
        // Linker settings and resources live on the target the product exposes.
        let owner = topName
        if var t = swiftTarget { if t.name == owner { t.linkerSettings = linker }; swiftTarget = t }
        if var t = clangTarget { if t.name == owner { t.linkerSettings = linker }; clangTarget = t }
        if var t = wrapper { if t.name == owner { t.linkerSettings = linker }; wrapper = t }
        let ownerPath = owner.map { "Sources/\($0)" }

        // Resources: bundle collisions (identical files are staged once), overlaps and rules.
        let allResourceItems = c.resources.sorted { $0.rel < $1.rel }
        var bundlePaths: [String: String] = [:]
        var dropped = Set<String>()
        for item in allResourceItems {
            var duplicateOf: String?
            for bp in item.bundlePaths {
                let key = bp.lowercased()
                if let previous = bundlePaths[key], previous != item.rel {
                    if let prev = allResourceItems.first(where: { $0.rel == previous }), sameSingleFile(prev, item) {
                        duplicateOf = previous
                    } else {
                        sink.blocker("E_RESOURCE_COLLISION", item.rel,
                                     "'\(PathRules.printable(bp))' would collide with '\(previous)' in the SwiftPM bundle")
                    }
                } else {
                    bundlePaths[key] = item.rel
                }
            }
            if let previous = duplicateOf {
                dropped.insert(item.rel)
                sink.warning("W_RESOURCE_DEDUPED", item.rel, "identical to '\(previous)'; Bundle.module gets one copy")
            }
        }
        let resourceItems = allResourceItems.filter { !dropped.contains($0.rel) }
        var rules: [Plan.ResourceRule] = []
        var seenRel = Set<String>()
        for item in resourceItems {
            if !seenRel.insert(item.rel).inserted { continue }
            if let outer = resourceItems.first(where: { $0.isDirectory && $0.rel != item.rel && item.rel.hasPrefix($0.rel + "/") }) {
                sink.blocker("E_RESOURCE_OVERLAP", item.rel, "is also inside the selected resource directory '\(outer.rel)'")
                continue
            }
            rules.append(.init(rule: item.rule, path: item.rel))
        }
        if let loc = chooseDefaultLocalization(c.localizations) {
            sink.warning("W_DEFAULT_LOCALIZATION", "resources", "defaultLocalization set to '\(loc)' for the localized resources; review it")
        }
        if var t = swiftTarget, t.name == owner { t.resources = rules; swiftTarget = t }
        if var t = clangTarget, t.name == owner { t.resources = rules; clangTarget = t }
        if var t = wrapper, t.name == owner { t.resources = rules; wrapper = t }

        targets = [swiftTarget, clangTarget, wrapper].compactMap { $0 }
        for b in c.binaries {
            targets.append(emptyTarget(b.name, "binary", "Binaries/\(b.name).xcframework"))
        }
        var names = Set<String>()
        for t in targets where !names.insert(t.name.lowercased()).inserted {
            sink.blocker("E_TARGET_NAME_COLLISION", t.name, "two targets would be named '\(t.name)'")
        }

        // Layout: where every file is staged.
        var layout: [Plan.StagedEntry] = []
        func stage(_ f: FileEntry, to: String) {
            layout.append(.init(kind: "file", from: f.rel, to: to, link: nil))
            built.files[f.rel] = f
        }
        for f in c.swift.values { stage(f, to: "Sources/\(swiftName)/\(f.rel)") }
        for f in c.clang.values { stage(f, to: "Sources/\(clangName)/\(f.rel)") }
        var includeSeen: [String: String] = [:]
        for h in headers.values.sorted(by: { $0.entry.rel < $1.entry.rel }) {
            if h.isPublic {
                let key = h.includePath.lowercased()
                if let previous = includeSeen[key] {
                    sink.blocker("E_HEADER_COLLISION", h.entry.rel, "public header '\(h.includePath)' is also provided by '\(previous)'")
                    continue
                }
                includeSeen[key] = h.entry.rel
                stage(h.entry, to: "Sources/\(clangName)/include/\(h.includePath)")
            } else {
                stage(h.entry, to: "Sources/\(clangName)/\(h.entry.rel)")
            }
        }
        if let ownerPath {
            for item in resourceItems { for f in item.files { stage(f, to: "\(ownerPath)/\(f.rel)") } }
        }
        for b in c.binaries {
            let base = "Binaries/\(b.name).xcframework"
            for f in b.files { stage(f, to: base + "/" + String(f.rel.dropFirst(b.rel.count + 1))) }
            for l in b.symlinks {
                layout.append(.init(kind: "symlink", from: l.rel, to: base + "/" + String(l.rel.dropFirst(b.rel.count + 1)), link: l.target))
            }
        }
        for t in targets where !t.exportedModules.isEmpty {
            layout.append(.init(kind: "generated", from: nil, to: "\(t.path)/\(Planner.exportsFileName)", link: nil))
        }
        layout.sort { ($0.to, $0.from ?? "") < ($1.to, $1.from ?? "") }
        let compiled = Set(c.swift.keys).union(c.clang.keys).union(headers.keys)
        for rel in built.resources(of: resourceItems) where compiled.contains(rel) {
            sink.blocker("E_SPEC_INVALID", rel, "file is selected as both source and resource")
        }
        for below in PathRules.entriesBelowLinks(layout.map { $0.to }, links: layout.filter { $0.kind == "symlink" }.map { $0.to }) {
            sink.blocker("E_SYMLINK", below, "would be written through a symlink of an .xcframework")
        }
        var destinations: [String: String] = [:]
        for e in layout {
            let key = e.to.lowercased()
            let name = e.from ?? e.to
            guard let previous = destinations[key] else {
                destinations[key] = name
                continue
            }
            if previous == name { continue }   // reported above as source and resource
            let message = previous.lowercased() == name.lowercased()
                ? "'\(min(previous, name))' and '\(max(previous, name))' differ only in letter case"
                : "'\(name)' and '\(previous)' would both be staged as '\(e.to)'"
            sink.blocker("E_PATH_CASE_COLLISION", min(previous, name), message)
        }

        // Caps.
        let regular = layout.filter { $0.kind == "file" && !$0.to.hasPrefix("Binaries/") }
        let binaryFiles = layout.filter { $0.kind != "generated" && $0.to.hasPrefix("Binaries/") }
        if regular.count > options.maxFiles {
            sink.blocker("E_FILE_CAP", "files", "\(regular.count) files exceed the cap of \(options.maxFiles)")
        }
        if binaryFiles.count > options.maxBinaryFiles {
            sink.blocker("E_FILE_CAP", "vendored_frameworks", "\(binaryFiles.count) xcframework files exceed the cap of \(options.maxBinaryFiles)")
        }
        var total: UInt64 = 0, binaryTotal: UInt64 = 0
        for e in layout where e.kind == "file" {
            guard let f = e.from.flatMap({ built.files[$0] }) else { continue }
            if e.to.hasPrefix("Binaries/") {
                binaryTotal += f.size
                if f.size > Limits.maxBinaryFileBytes {
                    sink.blocker("E_FILE_TOO_LARGE", f.rel, "file is larger than \(Limits.maxBinaryFileBytes) bytes")
                }
            } else {
                total += f.size
                if f.size > Limits.maxFileBytes {
                    sink.blocker("E_FILE_TOO_LARGE", f.rel, "file is larger than \(Limits.maxFileBytes) bytes")
                }
            }
        }
        if total > Limits.maxTotalBytes { sink.blocker("E_FILE_TOO_LARGE", "files", "total size exceeds \(Limits.maxTotalBytes) bytes") }
        if binaryTotal > Limits.maxBinaryTotalBytes {
            sink.blocker("E_FILE_TOO_LARGE", "vendored_frameworks", "xcframeworks exceed \(Limits.maxBinaryTotalBytes) bytes")
        }

        built.sources = (Array(c.swift.keys) + Array(c.clang.keys) + Array(headers.keys)).sorted()
        built.resources = Array(Set(resourceItems.flatMap { $0.files.map { $0.rel } })).sorted()
        built.binaries = c.binaries.flatMap { $0.files.map { $0.rel } + $0.symlinks.map { $0.rel } }.sorted()
        built.layout = layout
        let productTargets = topName.map { [$0] } ?? c.binaries.map { $0.name }
        built.package = .init(name: pod.name, product: module, productTargets: productTargets, platforms: platforms,
                              defaultLocalization: chooseDefaultLocalization(c.localizations),
                              swiftLanguageVersions: (hasSwift || needsWrapper) ? swiftVersions : [],
                              cLanguageStandard: hasClang ? cStandard : nil, cxxLanguageStandard: hasClang && c.hasCxx ? cxxStandard : nil,
                              dependencies: packages.values.sorted { ($0.package.lowercased(), $0.url ?? $0.path ?? "") < ($1.package.lowercased(), $1.url ?? $1.path ?? "") },
                              targets: targets)
        return built
    }

    func dedupeDependencies(_ deps: [Plan.TargetDependency]) -> [Plan.TargetDependency] {
        let unconditional = Set(deps.filter { $0.platforms == nil }.map { "\($0.product ?? "")|\($0.package ?? "")" })
        var seen = Set<String>()
        var out: [Plan.TargetDependency] = []
        for d in deps.sorted(by: { ($0.package ?? "", $0.product ?? "", $0.platforms?.first ?? "") < ($1.package ?? "", $1.product ?? "", $1.platforms?.first ?? "") }) {
            let base = "\(d.product ?? "")|\(d.package ?? "")"
            if d.platforms != nil && unconditional.contains(base) { continue }
            guard seen.insert(base + "|" + (d.platforms?.first ?? "")).inserted else { continue }
            out.append(d)
        }
        return out
    }

    /// Two single-file resources with the same bytes (e.g. one PrivacyInfo.xcprivacy shipped by
    /// two subspecs) can share one place in Bundle.module.
    func sameSingleFile(_ a: ResourceItem, _ b: ResourceItem) -> Bool {
        guard !a.isDirectory, !b.isDirectory, a.files.count == 1, b.files.count == 1,
              a.files[0].size == b.files[0].size, a.files[0].size <= Limits.maxFileBytes,
              let x = try? Planner.readCapped(root.appendingPathComponent(a.files[0].rel).path, cap: Int(Limits.maxFileBytes), what: "resource"),
              let y = try? Planner.readCapped(root.appendingPathComponent(b.files[0].rel).path, cap: Int(Limits.maxFileBytes), what: "resource")
        else { return false }
        return x == y
    }

    func chooseDefaultLocalization(_ locales: Set<String>) -> String? {
        guard !locales.isEmpty else { return nil }
        if locales.contains("en") { return "en" }
        return locales.filter { $0.lowercased() != "base" }.sorted().first ?? "en"
    }
}
