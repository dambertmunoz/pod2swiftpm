import Foundation

/// `--dependency-map`: how pods this pod depends on are found as Swift packages.
///
///     {"dependencies": {
///       "NetLayer":   {"url": "https://example.com/netlayer.git", "product": "NetLayer"},
///       "Firebase/Analytics": {"url": "https://example.com/firebase.git", "product": "FirebaseAnalytics",
///                              "from": "10.0.0"},
///       "LocalKit":   {"path": "../LocalKit", "product": "LocalKit"}
///     }}
///
/// A version rule (`from`, `exact`, `upToNextMinor`, `range`, `branch`, `revision`) may be
/// given; without one, the podspec requirement is translated (`~> 5.0` -> `from: "5.0.0"`).
struct DependencyMapEntry: Equatable {
    var url: String?
    var path: String?
    var product: String
    var package: String
    var rule: Plan.Requirement?
    /// Used only when the podspec gives no requirement at all (`migrate` passes the version
    /// CocoaPods resolved, as `from:`).
    var fallback: Plan.Requirement?
}

enum DependencyMap {
    static let maxEntries = 100

    struct Failure: Error, Equatable { let reason: String }

    static func parse(_ data: Data, sink: DiagnosticSink) -> [String: DependencyMapEntry] {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              obj.keys.allSatisfy({ $0 == "dependencies" }),
              let deps = obj["dependencies"] as? [String: Any] else {
            sink.blocker("E_DEPENDENCY_MAP_INVALID", "dependency-map", "top level must be {\"dependencies\": {...}} and nothing else")
            return [:]
        }
        guard deps.count <= maxEntries else {
            sink.blocker("E_DEPENDENCY_MAP_INVALID", "dependency-map", "more than \(maxEntries) entries")
            return [:]
        }
        var result: [String: DependencyMapEntry] = [:]
        let allowed: Set<String> = ["url", "path", "product", "package", "from", "exact", "upToNextMinor", "range", "branch", "revision"]
        for name in deps.keys.sorted() {
            let parts = name.split(separator: "/", omittingEmptySubsequences: false)
            guard (1...SpecParser.maxDepth).contains(parts.count), parts.allSatisfy({ PathRules.isPodName(String($0)) }) else {
                sink.blocker("E_DEPENDENCY_MAP_INVALID", "dependency-map", "entry names must be pod names such as \"NetLayer\" or \"Firebase/Analytics\"")
                continue
            }
            let subject = "dependency-map.\(name)"
            guard let e = deps[name] as? [String: Any], e.keys.allSatisfy(allowed.contains) else {
                sink.blocker("E_DEPENDENCY_MAP_INVALID", subject, "entry must be an object with keys \(allowed.sorted().joined(separator: ", "))")
                continue
            }
            let url = e["url"] as? String, path = e["path"] as? String
            guard (url == nil) != (path == nil) else {
                sink.blocker("E_DEPENDENCY_MAP_INVALID", subject, "give exactly one of 'url' or 'path'")
                continue
            }
            if let url, !isPackageURL(url) {
                sink.blocker("E_DEPENDENCY_MAP_INVALID", subject, "'url' must be https://, ssh:// or git@host:path made of URL-safe characters")
                continue
            }
            if let path, !isRelativePackagePath(path) {
                sink.blocker("E_DEPENDENCY_MAP_INVALID", subject, "'path' must be a relative path such as \"../LocalKit\"")
                continue
            }
            guard let product = e["product"] as? String, PathRules.isPodName(product) else {
                sink.blocker("E_DEPENDENCY_MAP_INVALID", subject, "'product' is required and must be made of [A-Za-z0-9._+-]")
                continue
            }
            let location = url ?? path ?? ""
            let identity = (e["package"] as? String) ?? identityFor(location)
            guard PathRules.isPodName(identity) else {
                sink.blocker("E_DEPENDENCY_MAP_INVALID", subject, "cannot derive a package identity; set 'package'")
                continue
            }
            var rule: Plan.Requirement?
            let ruleKeys = ["from", "exact", "upToNextMinor", "range", "branch", "revision"].filter { e[$0] != nil }
            if ruleKeys.count > 1 {
                sink.blocker("E_DEPENDENCY_MAP_INVALID", subject, "give at most one version rule")
                continue
            }
            if let key = ruleKeys.first {
                guard url != nil else {
                    sink.blocker("E_DEPENDENCY_MAP_INVALID", subject, "a local 'path' package takes no version rule")
                    continue
                }
                switch key {
                case "range":
                    guard let r = e["range"] as? [String], r.count == 2,
                          let lo = normalizedVersion(r[0]), let hi = normalizedVersion(r[1]) else {
                        sink.blocker("E_DEPENDENCY_MAP_INVALID", subject, "'range' must be [\"1.2.0\", \"2.0.0\"]")
                        continue
                    }
                    rule = .init(kind: "range", value: lo, upper: hi)
                case "branch", "revision":
                    guard let s = e[key] as? String, PathRules.isSafeToken(s, max: 100, allowSlash: true) else {
                        sink.blocker("E_DEPENDENCY_MAP_INVALID", subject, "'\(key)' must be a plain branch name or commit")
                        continue
                    }
                    rule = .init(kind: key, value: s, upper: nil)
                default:
                    guard let s = e[key] as? String, let v = normalizedVersion(s) else {
                        sink.blocker("E_DEPENDENCY_MAP_INVALID", subject, "'\(key)' must be a version such as \"5.0.0\"")
                        continue
                    }
                    rule = .init(kind: key, value: v, upper: nil)
                }
            }
            result[name] = DependencyMapEntry(url: url, path: path, product: product, package: identity, rule: rule)
        }
        return result
    }

    static func isPackageURL(_ s: String) -> Bool {
        guard s.count <= 300, s.hasPrefix("https://") || s.hasPrefix("ssh://") || s.hasPrefix("git@") else { return false }
        return s.unicodeScalars.allSatisfy {
            PathRules.isAlnum($0.value) || "._~:/@%+-".unicodeScalars.contains($0)
        } && !s.contains("..")
    }

    static func isRelativePackagePath(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 200, !s.hasPrefix("/"), !s.hasPrefix("~") else { return false }
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        return parts.allSatisfy { p in
            !p.isEmpty && (p == ".." || p == "." || (!p.hasPrefix(".") && PathRules.isSafeToken(String(p))))
        }
    }

    /// SwiftPM's identity: the last path component without ".git".
    static func identityFor(_ location: String) -> String {
        var last = location.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? ""
        if last.hasSuffix(".git") { last.removeLast(4) }
        return last
    }

    /// "5" -> "5.0.0", "5.1" -> "5.1.0", "5.1.2-beta.1" kept. Nil when it is not a version.
    static func normalizedVersion(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        let pieces = s.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let core = pieces.first else { return nil }
        let nums = core.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard (1...3).contains(nums.count),
              nums.allSatisfy({ !$0.isEmpty && $0.count <= 6 && $0.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 } }) else { return nil }
        var parts = nums
        while parts.count < 3 { parts.append("0") }
        var out = parts.joined(separator: ".")
        if pieces.count == 2 {
            guard pieces[1].count <= 40, !pieces[1].isEmpty,
                  pieces[1].unicodeScalars.allSatisfy({ PathRules.isAlnum($0.value) || $0 == "." || $0 == "-" }) else { return nil }
            out += "-" + pieces[1]
        }
        return out
    }

    /// Translates CocoaPods requirements into one SwiftPM rule, or explains why it cannot.
    static func translate(_ requirements: [String]) -> Result<Plan.Requirement, Failure> {
        let reqs = requirements.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        func split(_ r: String) -> (String, String) {
            for op in ["~>", ">=", "<=", "!=", "=", ">", "<"] where r.hasPrefix(op) {
                return (op, r.dropFirst(op.count).trimmingCharacters(in: .whitespaces))
            }
            return ("=", r)
        }
        if reqs.isEmpty { return .failure(Failure(reason: "the podspec gives no version; add from/exact to the map entry")) }
        if reqs.count == 1 {
            let (op, v) = split(reqs[0])
            switch op {
            case "~>":
                guard let norm = normalizedVersion(v) else { break }
                let n = v.split(separator: "-").first.map { $0.split(separator: ".").count } ?? 0
                return .success(n >= 3 ? .init(kind: "upToNextMinor", value: norm, upper: nil)
                                       : .init(kind: "from", value: norm, upper: nil))
            case "=":
                if let norm = normalizedVersion(v) { return .success(.init(kind: "exact", value: norm, upper: nil)) }
            default:
                break
            }
        }
        if reqs.count == 2 {
            let a = split(reqs[0]), b = split(reqs[1])
            let lower = [a, b].first { $0.0 == ">=" }, upper = [a, b].first { $0.0 == "<" }
            if let lower, let upper, let lo = normalizedVersion(lower.1), let hi = normalizedVersion(upper.1) {
                return .success(.init(kind: "range", value: lo, upper: hi))
            }
        }
        return .failure(Failure(reason: "requirement \(reqs.map(PathRules.printableToken).joined(separator: ", ")) has no direct SwiftPM rule; set from/exact/range in the map entry"))
    }
}
