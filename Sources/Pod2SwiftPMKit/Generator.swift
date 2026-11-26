import Foundation

public enum Generator {
    /// Escapes a string for use inside a Swift string literal.
    public static func swiftLiteral(_ s: String) -> String {
        var r = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\\": r += "\\\\"
            case "\"": r += "\\\""
            case "\n": r += "\\n"
            case "\r": r += "\\r"
            case "\t": r += "\\t"
            case "\0": r += "\\0"
            default:
                if u.value < 0x20 || u.value == 0x7f {
                    r += "\\u{" + String(u.value, radix: 16) + "}"
                } else {
                    r.unicodeScalars.append(u)
                }
            }
        }
        return r + "\""
    }

    /// SwiftPM wants at least "major.minor"; podspecs may say "15".
    static func swiftPMVersion(_ v: String) -> String { v.contains(".") ? v : v + ".0" }

    static let swiftModes: [String: String] = ["4": ".v4", "4.2": ".v4_2", "5": ".v5", "6": ".version(\"6\")"]
    static let cStandards = Set(BuildSettings.cStandards.values)
    static let cxxStandards = Set(BuildSettings.cxxStandards.values)

    struct Invalid: Error { let what: String }

    static func check(_ ok: Bool, _ what: String) throws {
        if !ok { throw Invalid(what: what) }
    }

    static func isStrictPath(_ p: String) -> Bool {
        guard case .success(let segs) = PathRules.parse(p, allowGlob: false) else { return false }
        return segs.allSatisfy { if case .literal = $0 { return true } else { return false } }
    }

    static func isLocale(_ s: String) -> Bool {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false).flatMap { $0.split(separator: "_", omittingEmptySubsequences: false) }
        guard let first = parts.first, (2...3).contains(first.count), first.unicodeScalars.allSatisfy({ PathRules.isAlnum($0.value) }) else { return false }
        return parts.dropFirst().allSatisfy { (1...8).contains($0.count) && $0.unicodeScalars.allSatisfy { PathRules.isAlnum($0.value) } }
    }

    static func condition(platforms: [String]?, configuration: String?) throws -> String? {
        var parts: [String] = []
        if let platforms {
            let mapped = try platforms.map { p -> String in
                guard let s = PlatformMap.swiftPM(p) else { throw Invalid(what: "platform \(p)") }
                return "." + s
            }
            try check(!mapped.isEmpty, "empty platform list")
            parts.append("platforms: [\(mapped.joined(separator: ", "))]")
        }
        if let configuration {
            try check(configuration == "debug" || configuration == "release", "configuration")
            parts.append("configuration: .\(configuration)")
        }
        return parts.isEmpty ? nil : ".when(\(parts.joined(separator: ", ")))"
    }

    static func renderSetting(_ s: Plan.Setting, tool: String) throws -> String {
        let cond = try condition(platforms: s.platforms, configuration: s.configuration)
        let tail = cond.map { ", \($0)" } ?? ""
        switch (s.kind, tool) {
        case ("define", "swift"):
            try check(PathRules.isIdentifier(s.name) && s.value == nil, "swift define")
            return ".define(\(swiftLiteral(s.name))\(tail))"
        case ("define", "c"), ("define", "cxx"):
            try check(PathRules.isIdentifier(s.name) && (s.value.map(BuildSettings.isDefineValue) ?? true), "c define")
            let value = s.value.map { ", to: \(swiftLiteral($0))" } ?? ""
            return ".define(\(swiftLiteral(s.name))\(value)\(tail))"
        case ("headerSearchPath", "c"), ("headerSearchPath", "cxx"):
            try check((s.name == "." || isStrictPath(s.name)) && s.value == nil, "header search path")
            return ".headerSearchPath(\(swiftLiteral(s.name))\(tail))"
        case ("linkedFramework", "linker"):
            try check(PathRules.isIdentifier(s.name), "framework")
            return ".linkedFramework(\(swiftLiteral(s.name))\(tail))"
        case ("linkedLibrary", "linker"):
            try check(PathRules.isPodName(s.name), "library")
            return ".linkedLibrary(\(swiftLiteral(s.name))\(tail))"
        default:
            throw Invalid(what: "setting \(s.kind) for \(tool)")
        }
    }

    static func renderDependency(_ d: Plan.TargetDependency, targets: Set<String>) throws -> String {
        let cond: String?
        if let platforms = d.platforms {
            let mapped = try platforms.map { p -> String in
                guard let s = PlatformMap.swiftPM(p) else { throw Invalid(what: "platform \(p)") }
                return "." + s
            }
            cond = ".when(platforms: [\(mapped.joined(separator: ", "))])"
        } else {
            cond = nil
        }
        if let t = d.target {
            try check(d.product == nil && d.package == nil && targets.contains(t), "target dependency \(t)")
            return ".target(name: \(swiftLiteral(t))\(cond.map { ", condition: \($0)" } ?? ""))"
        }
        guard let product = d.product, let package = d.package else { throw Invalid(what: "product dependency") }
        try check(PathRules.isPodName(product) && PathRules.isPodName(package), "product dependency")
        return ".product(name: \(swiftLiteral(product)), package: \(swiftLiteral(package))\(cond.map { ", condition: \($0)" } ?? ""))"
    }

    static func renderPackageDependency(_ d: Plan.Dependency) throws -> String {
        try check(PathRules.isPodName(d.package), "package identity")
        if let path = d.path {
            try check(d.url == nil && d.requirement == nil && DependencyMap.isRelativePackagePath(path), "package path")
            return ".package(path: \(swiftLiteral(path)))"
        }
        guard let url = d.url, DependencyMap.isPackageURL(url), let r = d.requirement else { throw Invalid(what: "package url") }
        let lit = swiftLiteral(url)
        func version(_ v: String) throws -> String {
            try check(DependencyMap.normalizedVersion(v) == v, "version \(v)")
            return swiftLiteral(v)
        }
        switch r.kind {
        case "from": return ".package(url: \(lit), from: \(try version(r.value)))"
        case "exact": return ".package(url: \(lit), exact: \(try version(r.value)))"
        case "upToNextMinor": return ".package(url: \(lit), .upToNextMinor(from: \(try version(r.value))))"
        case "range":
            guard let upper = r.upper else { throw Invalid(what: "range") }
            return ".package(url: \(lit), \(try version(r.value))..<\(try version(upper)))"
        case "branch", "revision":
            try check(PathRules.isSafeToken(r.value, max: 100, allowSlash: true), "branch or revision")
            return ".package(url: \(lit), \(r.kind): \(swiftLiteral(r.value)))"
        default:
            throw Invalid(what: "requirement \(r.kind)")
        }
    }

    static func list(_ label: String, _ items: [String], indent: String) -> String? {
        guard !items.isEmpty else { return nil }
        return "\(indent)\(label): [\n" + items.map { "\(indent)    \($0),\n" }.joined() + "\(indent)]"
    }

    /// Renders Package.swift purely from a validated plan. Every interpolated value is
    /// re-validated and emitted through `swiftLiteral`.
    public static func renderManifest(for plan: Plan) throws -> String {
        guard plan.status == "ok", let pod = plan.pod, let pkg = plan.swiftPackage else {
            throw Pod2SwiftPMError.output("plan is blocked; no manifest is rendered")
        }
        do {
            return try render(pod: pod, pkg: pkg, plan: plan)
        } catch let e as Invalid {
            throw Pod2SwiftPMError.output("plan contains values that fail manifest validation (\(e.what))")
        }
    }

    static func render(pod: Plan.PodInfo, pkg: Plan.PackageInfo, plan: Plan) throws -> String {
        let known = Set(PlatformMap.ordered.map { $0.key })
        try check(PathRules.isIdentifier(pod.module) && PathRules.isPodName(pod.name) && pkg.name == pod.name
                  && pkg.product == pod.module && PathRules.isSafeToken(pod.version, max: 40), "names")
        try check(!pkg.platforms.isEmpty && pkg.platforms.allSatisfy { known.contains($0.key) && PathRules.isDeploymentVersion($0.value) }, "platforms")
        try check(pkg.swiftLanguageVersions.allSatisfy { swiftModes[$0] != nil }, "swift language versions")
        try check(pkg.cLanguageStandard.map(cStandards.contains) ?? true, "C standard")
        try check(pkg.cxxLanguageStandard.map(cxxStandards.contains) ?? true, "C++ standard")
        try check(pkg.defaultLocalization.map(isLocale) ?? true, "default localization")
        let targetNames = Set(pkg.targets.map { $0.name })
        try check(targetNames.count == pkg.targets.count && !pkg.productTargets.isEmpty
                  && pkg.productTargets.allSatisfy(targetNames.contains), "targets")
        for p in plan.sources { try check(isStrictPath(p), "path \(p)") }
        // Files inside copied directories (asset catalogs) may use relaxed names; they never
        // reach the manifest, only the directory does.
        for p in plan.resources + plan.binaries { try check(PathRules.isStagedPath(p), "path \(p)") }

        var targetBlocks: [String] = []
        for t in pkg.targets {
            try check(PathRules.isIdentifier(t.name), "target name \(t.name)")
            if t.kind == "binary" {
                try check(t.path == "Binaries/\(t.name).xcframework" && t.dependencies.isEmpty && t.resources.isEmpty
                          && t.exportedModules.isEmpty, "binary target \(t.name)")
                targetBlocks.append("        .binaryTarget(name: \(swiftLiteral(t.name)), path: \(swiftLiteral(t.path)))")
                continue
            }
            try check((t.kind == "swift" || t.kind == "clang") && t.path == "Sources/\(t.name)", "target \(t.name)")
            // A target re-exports targets of this package, or products it depends on (a wrapper
            // for a pod made only of dependencies).
            try check(t.exportedModules.allSatisfy { m in
                m != t.name && PathRules.isIdentifier(m) && (targetNames.contains(m) || t.dependencies.contains { $0.product == m })
            } && (t.exportedModules.isEmpty || t.kind == "swift"), "exported modules")
            try check(t.publicHeadersPath == nil || (t.kind == "clang" && t.publicHeadersPath == "include"), "public headers path")
            try check(t.kind == "clang" || (t.cSettings.isEmpty && t.cxxSettings.isEmpty), "C settings on a Swift target")
            try check(t.kind == "swift" || t.swiftSettings.isEmpty, "Swift settings on a C target")
            var args = ["            name: \(swiftLiteral(t.name))"]
            if let deps = list("dependencies", try t.dependencies.map { try renderDependency($0, targets: targetNames) }, indent: "            ") {
                args.append(deps)
            }
            args.append("            path: \(swiftLiteral(t.path))")
            let resources = try t.resources.map { r -> String in
                try check((r.rule == "copy" || r.rule == "process") && isStrictPath(r.path), "resource \(r.path)")
                return ".\(r.rule)(\(swiftLiteral(r.path)))"
            }
            if let block = list("resources", resources, indent: "            ") { args.append(block) }
            if let h = t.publicHeadersPath { args.append("            publicHeadersPath: \(swiftLiteral(h))") }
            if let block = list("cSettings", try t.cSettings.map { try renderSetting($0, tool: "c") }, indent: "            ") { args.append(block) }
            if let block = list("cxxSettings", try t.cxxSettings.map { try renderSetting($0, tool: "cxx") }, indent: "            ") { args.append(block) }
            if let block = list("swiftSettings", try t.swiftSettings.map { try renderSetting($0, tool: "swift") }, indent: "            ") { args.append(block) }
            if let block = list("linkerSettings", try t.linkerSettings.map { try renderSetting($0, tool: "linker") }, indent: "            ") { args.append(block) }
            targetBlocks.append("        .target(\n" + args.joined(separator: ",\n") + "\n        )")
        }

        let platforms = PlatformMap.ordered.compactMap { entry -> String? in
            guard let v = pkg.platforms[entry.key] else { return nil }
            return ".\(entry.swiftPM)(\(swiftLiteral(swiftPMVersion(v))))"
        }
        var packageArgs = ["    name: \(swiftLiteral(pkg.name))"]
        if let loc = pkg.defaultLocalization { packageArgs.append("    defaultLocalization: \(swiftLiteral(loc))") }
        packageArgs.append("    platforms: [\(platforms.joined(separator: ", "))]")
        packageArgs.append("    products: [\n        .library(name: \(swiftLiteral(pkg.product)), targets: [\(pkg.productTargets.map(swiftLiteral).joined(separator: ", "))]),\n    ]")
        if let deps = list("dependencies", try pkg.dependencies.map(renderPackageDependency), indent: "    ") { packageArgs.append(deps) }
        packageArgs.append("    targets: [\n" + targetBlocks.map { $0 + ",\n" }.joined() + "    ]")
        if !pkg.swiftLanguageVersions.isEmpty {
            packageArgs.append("    swiftLanguageVersions: [\(pkg.swiftLanguageVersions.compactMap { swiftModes[$0] }.joined(separator: ", "))]")
        }
        if let c = pkg.cLanguageStandard { packageArgs.append("    cLanguageStandard: .\(c)") }
        if let cxx = pkg.cxxLanguageStandard { packageArgs.append("    cxxLanguageStandard: .\(cxx)") }

        var m = ""
        m += "// swift-tools-version:5.9\n"
        m += "// Generated by pod2swiftpm from \(pod.name) \(pod.version). Review before use.\n"
        m += "// Only the selected sources, headers, resources and xcframeworks were copied. No\n"
        m += "// equivalence with the CocoaPods build is claimed.\n"
        m += "import PackageDescription\n\n"
        m += "let package = Package(\n"
        m += packageArgs.joined(separator: ",\n") + "\n"
        m += ")\n"
        return m
    }

    /// The re-export file for a target that stands for one CocoaPods module. Modules in
    /// `guarded` (binaries that may exist only on some platforms) are imported when available.
    public static func exportsFile(_ modules: [String], guarded: Set<String> = []) throws -> String {
        try check(!modules.isEmpty && modules.allSatisfy(PathRules.isIdentifier), "exported modules")
        return "// Generated by pod2swiftpm. CocoaPods built these as one module; SwiftPM needs separate\n"
            + "// targets, so they are re-exported here and every file keeps seeing their API.\n"
            + modules.map { m in
                guarded.contains(m) ? "#if canImport(\(m))\n@_exported import \(m)\n#endif\n" : "@_exported import \(m)\n"
            }.joined()
    }

    /// Copies a regular file without loading it whole, refusing to overwrite and checking the
    /// byte count; the destination keeps an executable bit if the source had one.
    static func copyStreaming(from source: String, to dest: URL, expected: UInt64, executable: Bool) throws {
        let inFD = open(source, O_RDONLY | O_NOFOLLOW)
        guard inFD >= 0 else { throw Pod2SwiftPMError.input("cannot open \(URL(fileURLWithPath: source).lastPathComponent)") }
        let input = FileHandle(fileDescriptor: inFD, closeOnDealloc: true)
        let fd = open(dest.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, executable ? 0o755 : 0o644)
        guard fd >= 0 else { throw Pod2SwiftPMError.output("cannot create \(dest.lastPathComponent)") }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close(); try? output.close() }
        var copied: UInt64 = 0
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            copied += UInt64(chunk.count)
            guard copied <= expected else { throw Pod2SwiftPMError.input("input changed during run: \(source)") }
            try output.write(contentsOf: chunk)
        }
        guard copied == expected else { throw Pod2SwiftPMError.input("input changed during run: \(source)") }
    }

    /// Plans, and if unblocked, stages into a NEW directory `outPath` (must not exist; parent must).
    /// Never touches the source root, the podspec, a Podfile or any .pbxproj.
    public static func stage(_ options: PlanOptions, outPath: String) throws -> Plan {
        let fm = FileManager.default
        let result = try Planner.run(options)
        var plan = result.plan
        plan.mode = "generate"
        guard plan.status == "ok" else { return plan }

        let outURL = URL(fileURLWithPath: outPath).standardized
        let last = outURL.lastPathComponent
        guard !last.isEmpty, last != "..", last != ".", last != "/" else {
            throw Pod2SwiftPMError.output("invalid output path")
        }
        let parent = outURL.deletingLastPathComponent().resolvingSymlinksInPath()
        guard let pa = try? fm.attributesOfItem(atPath: parent.path),
              (pa[.type] as? FileAttributeType) == .typeDirectory else {
            throw Pod2SwiftPMError.output("parent directory of the output path must already exist")
        }
        let target = parent.appendingPathComponent(last)
        if (try? fm.attributesOfItem(atPath: target.path)) != nil {
            throw Pod2SwiftPMError.output("output path already exists; refusing to overwrite")
        }
        let rp = result.root.path, tp = target.path
        func directoryID(_ u: URL) -> NSObject? {
            try? u.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject
        }
        let rootID = directoryID(result.root)
        var ancestor = parent
        var physicallyNested = false
        while true {
            if let rootID, let other = directoryID(ancestor), other == rootID {
                physicallyNested = true
                break
            }
            let next = ancestor.deletingLastPathComponent()
            if next.path == ancestor.path || ancestor.path == "/" { break }
            ancestor = next
        }
        if physicallyNested || tp == rp || tp.hasPrefix(rp + "/") || rp.hasPrefix(tp + "/") {
            throw Pod2SwiftPMError.output("output must not be nested inside, or contain, the source root")
        }

        let manifest = try renderManifest(for: plan)
        // Re-validate the layout before writing anything.
        var exports: [String: [String]] = [:]
        for t in plan.swiftPackage?.targets ?? [] where !t.exportedModules.isEmpty {
            exports["\(t.path)/\(Planner.exportsFileName)"] = t.exportedModules
        }
        var destinations = Set<String>()
        let linkEntries = plan.layout.filter { $0.kind == "symlink" }
        let links = Dictionary(linkEntries.map { ($0.to, $0.link ?? "") }, uniquingKeysWith: { a, _ in a })
        if !PathRules.entriesBelowLinks(plan.layout.map { $0.to }, links: linkEntries.map { $0.to }).isEmpty {
            throw Pod2SwiftPMError.output("a staged file would be written through a symlink")
        }
        for e in plan.layout {
            guard PathRules.isStagedPath(e.to), e.to.hasPrefix("Sources/") || e.to.hasPrefix("Binaries/"),
                  destinations.insert(e.to.lowercased()).inserted else {
                throw Pod2SwiftPMError.output("unsafe staging destination in plan: \(e.to)")
            }
            switch e.kind {
            case "file":
                guard let from = e.from, PathRules.isStagedPath(from), result.files[from] != nil else {
                    throw Pod2SwiftPMError.output("unsafe staging source in plan")
                }
            case "symlink":
                let parts = e.to.split(separator: "/")
                guard let link = e.link, parts.count > 2, parts[0] == "Binaries",
                      PathRules.resolveLink(link, from: e.to, within: parts.prefix(2).joined(separator: "/"), links: links) != nil else {
                    throw Pod2SwiftPMError.output("unsafe symlink in plan: \(e.to)")
                }
            case "generated":
                guard exports[e.to] != nil else { throw Pod2SwiftPMError.output("unexpected generated file in plan: \(e.to)") }
            default:
                throw Pod2SwiftPMError.output("unknown staging entry kind")
            }
        }

        let tree = SourceTree(root: result.root)
        var staged: [String] = ["Package.swift"]
        // Acquire a new directory before the cleanup scope. If creation fails, the
        // tool never removes a pre-existing directory created by another process.
        try fm.createDirectory(at: target, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        let realTarget = target.resolvingSymlinksInPath().path
        /// The deepest existing ancestor of `dir` must really be inside the output, so no
        /// directory is ever created or written through a link that leads elsewhere.
        func ensureInside(_ dir: URL) throws {
            var probe = dir
            while (try? fm.attributesOfItem(atPath: probe.path)) == nil && probe.path.count > realTarget.count {
                probe.deleteLastPathComponent()
            }
            let real = probe.resolvingSymlinksInPath().path
            guard real == realTarget || real.hasPrefix(realTarget + "/") else {
                throw Pod2SwiftPMError.output("refusing to write outside the output directory")
            }
        }
        do {
            for e in plan.layout {
                let dest = target.appendingPathComponent(e.to)
                try ensureInside(dest.deletingLastPathComponent())
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try ensureInside(dest.deletingLastPathComponent())
                switch e.kind {
                case "file":
                    guard let from = e.from, let f = result.files[from] else { throw Pod2SwiftPMError.output("missing staging source") }
                    guard let before = tree.checkedFile(f.rel), before.size == f.size, before.mtime == f.mtime else {
                        throw Pod2SwiftPMError.input("input changed during run: \(f.rel)")
                    }
                    let perms = (try? fm.attributesOfItem(atPath: tree.path(f.rel))[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
                    try copyStreaming(from: tree.path(f.rel), to: dest, expected: f.size, executable: perms & 0o111 != 0)
                    guard let after = tree.checkedFile(f.rel), after.size == f.size, after.mtime == f.mtime else {
                        throw Pod2SwiftPMError.input("input changed during run: \(f.rel)")
                    }
                case "symlink":
                    try fm.createSymbolicLink(atPath: dest.path, withDestinationPath: e.link ?? "")
                default:
                    // Binaries may exist only on some platforms, and a dependency's module name is
                    // only assumed from its product: both are imported when available.
                    let local = Set(plan.swiftPackage?.targets.filter { $0.kind != "binary" }.map { $0.name } ?? [])
                    let modules = exports[e.to] ?? []
                    try Data(try exportsFile(modules, guarded: Set(modules).subtracting(local)).utf8).write(to: dest, options: .withoutOverwriting)
                }
                staged.append(e.to)
            }
            try Data(manifest.utf8).write(to: target.appendingPathComponent("Package.swift"), options: .withoutOverwriting)
            let again = try Planner.readCapped(options.podspecPath, cap: Limits.maxSpecBytes, what: "podspec")
            if again != result.specData {
                throw Pod2SwiftPMError.input("podspec changed during run")
            }
        } catch {
            try? fm.removeItem(at: target)   // we created it in this run
            throw error
        }
        plan.stagedFiles = staged.sorted()
        return plan
    }
}
