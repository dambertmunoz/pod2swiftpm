import Foundation

enum PathRules {
    static let maxLength = 200
    static let maxSegments = 12

    struct Problem: Error, Equatable {
        let code: String
        let reason: String
    }

    enum Segment: Equatable {
        case literal(String)
        case star
        case starExt(String)   // includes the leading dot, e.g. ".swift"
        case doubleStar
    }

    static func isAlnum(_ v: UInt32) -> Bool {
        (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
    }

    static func isIdentifier(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 64 else { return false }
        for (i, u) in s.unicodeScalars.enumerated() {
            let ok = isAlnum(u.value) || u == "_"
            if !ok { return false }
            if i == 0 && u.value >= 48 && u.value <= 57 { return false }
        }
        return true
    }

    /// Letters, digits and "._-+" only; used for target names and version strings.
    static func isSafeToken(_ s: String, max: Int = 64, allowSlash: Bool = false) -> Bool {
        guard !s.isEmpty, s.count <= max else { return false }
        return s.unicodeScalars.allSatisfy {
            isAlnum($0.value) || $0 == "_" || $0 == "-" || $0 == "." || $0 == "+" || (allowSlash && $0 == "/")
        }
    }

    static func isSpecName(_ s: String) -> Bool {
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        return (1...2).contains(parts.count) && parts.allSatisfy { isIdentifier(String($0)) }
    }

    static func isDeploymentVersion(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.count <= 4 && $0.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 } }
    }

    static func parse(_ pattern: String, allowGlob: Bool) -> Result<[Segment], Problem> {
        func fail(_ code: String, _ why: String) -> Result<[Segment], Problem> {
            .failure(Problem(code: code, reason: why))
        }
        if pattern.isEmpty { return fail("E_PATH_UNSAFE", "empty path") }
        if pattern.count > maxLength { return fail("E_PATH_UNSAFE", "path longer than \(maxLength) characters") }
        if pattern.hasPrefix("/") { return fail("E_PATH_UNSAFE", "absolute path") }
        for u in pattern.unicodeScalars {
            if isAlnum(u.value) || u == "." || u == "_" || u == "-" || u == "+" || u == "/" { continue }
            if u == "*" {
                if allowGlob { continue }
                return fail("E_GLOB_UNSUPPORTED", "wildcards are not allowed here")
            }
            if u == "{" || u == "}" || u == "[" || u == "]" || u == "?" {
                return fail("E_GLOB_UNSUPPORTED", "unsupported glob syntax")
            }
            return fail("E_PATH_UNSAFE", "disallowed character (backslash, space, control, '~' or non-ASCII)")
        }
        let raw = pattern.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if raw.count > maxSegments { return fail("E_PATH_UNSAFE", "too many path segments") }
        var segs: [Segment] = []
        for (i, s) in raw.enumerated() {
            if s.isEmpty { return fail("E_PATH_UNSAFE", "empty path segment") }
            if s == "." || s == ".." { return fail("E_PATH_UNSAFE", "'.' or '..' segment escapes or aliases the root") }
            if s.hasPrefix(".") { return fail("E_PATH_UNSAFE", "hidden path segment") }
            if s.contains("*") {
                if s == "**" {
                    if i == raw.count - 1 { return fail("E_GLOB_UNSUPPORTED", "'**' cannot be the final segment") }
                    segs.append(.doubleStar)
                } else if s == "*" {
                    segs.append(.star)
                } else if s.hasPrefix("*."), s.count > 2, !s.dropFirst().contains("*") {
                    segs.append(.starExt(String(s.dropFirst())))
                } else {
                    return fail("E_GLOB_UNSUPPORTED", "only '*', '*.ext' and '**' whole-segment globs are supported")
                }
            } else {
                segs.append(.literal(s))
            }
        }
        return .success(segs)
    }
}

struct FileEntry: Equatable {
    let rel: String
    let size: UInt64
    let mtime: Date?
}

struct ExpandOutcome {
    var files: [FileEntry] = []
    var directoryHits: [String] = []
    var issues: [PathRules.Problem] = []
}

/// Read-only view of the source root. Never follows symlinks: any symlink encountered
/// while resolving a pattern is reported and skipped.
final class SourceTree {
    let root: URL
    private let fm = FileManager.default
    private var visited = 0
    static let maxVisited = 5000
    private(set) var capExceeded = false

    init(root: URL) { self.root = root }

    func path(_ rel: String) -> String { rel.isEmpty ? root.path : root.path + "/" + rel }

    func attrs(_ rel: String) -> (type: FileAttributeType, size: UInt64, mtime: Date?)? {
        guard let a = try? fm.attributesOfItem(atPath: path(rel)),
              let t = a[.type] as? FileAttributeType else { return nil }
        let size = (a[.size] as? NSNumber)?.uint64Value ?? (a[.size] as? UInt64) ?? 0
        return (t, size, a[.modificationDate] as? Date)
    }

    private func children(_ rel: String) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: path(rel))) ?? []).sorted()
    }

    private func matches(_ seg: PathRules.Segment, _ name: String) -> Bool {
        switch seg {
        case .star: return true
        case .starExt(let ext): return name.hasSuffix(ext) && name.count > ext.count
        default: return false
        }
    }

    /// Refuses symlinks in any selected path component, not only the final entry.
    func checkedFile(_ rel: String) -> (type: FileAttributeType, size: UInt64, mtime: Date?)? {
        let parts = rel.split(separator: "/")
        var path: String = ""
        for (i, part) in parts.enumerated() {
            path += (path.isEmpty ? "" : "/") + part
            guard let a = attrs(path) else { return nil }
            if i == parts.count - 1 { return a.type == .typeRegular ? a : nil }
            if a.type != .typeDirectory { return nil }
        }
        return nil
    }

    private func allowVisit() -> Bool {
        if capExceeded { return false }
        visited += 1
        if visited > Self.maxVisited { capExceeded = true; return false }
        return true
    }

    func expand(_ segs: [PathRules.Segment], pattern: String) -> ExpandOutcome {
        var out = ExpandOutcome()
        walk(dir: "", index: 0, depth: 0, segs: segs, pattern: pattern, out: &out)
        var seen = Set<String>()
        out.files = out.files.filter { seen.insert($0.rel).inserted }.sorted { $0.rel < $1.rel }
        out.directoryHits = Array(Set(out.directoryHits)).sorted()
        if out.files.isEmpty && out.directoryHits.isEmpty && out.issues.isEmpty {
            out.issues.append(.init(code: "E_PATH_MISSING", reason: "pattern '\(pattern)' matched no files"))
        }
        return out
    }

    private func walk(dir: String, index: Int, depth: Int, segs: [PathRules.Segment],
                      pattern: String, out: inout ExpandOutcome) {
        guard allowVisit() else { return }
        let isLast = index == segs.count - 1
        func join(_ n: String) -> String { dir.isEmpty ? n : dir + "/" + n }

        switch segs[index] {
        case .literal(let name):
            let rel = join(name)
            guard let a = attrs(rel) else {
                out.issues.append(.init(code: "E_PATH_MISSING", reason: "'\(rel)' does not exist"))
                return
            }
            if a.type == .typeSymbolicLink {
                out.issues.append(.init(code: "E_SYMLINK", reason: "'\(rel)' is a symlink"))
                return
            }
            if isLast {
                if a.type == .typeRegular {
                    out.files.append(FileEntry(rel: rel, size: a.size, mtime: a.mtime))
                } else if a.type == .typeDirectory {
                    out.directoryHits.append(rel)
                } else {
                    out.issues.append(.init(code: "E_PATH_UNSAFE", reason: "'\(rel)' is not a regular file"))
                }
            } else if a.type == .typeDirectory {
                walk(dir: rel, index: index + 1, depth: depth, segs: segs, pattern: pattern, out: &out)
            } else {
                out.issues.append(.init(code: "E_PATH_MISSING", reason: "'\(rel)' is not a directory"))
            }
        case .star, .starExt:
            for name in children(dir) {
                guard allowVisit() else { break }
                guard !name.hasPrefix("."), matches(segs[index], name) else { continue }
                let rel = join(name)
                guard let a = attrs(rel) else { continue }
                if a.type == .typeSymbolicLink {
                    out.issues.append(.init(code: "E_SYMLINK", reason: "'\(rel)' is a symlink"))
                    continue
                }
                if isLast {
                    if a.type == .typeRegular { out.files.append(FileEntry(rel: rel, size: a.size, mtime: a.mtime)) }
                } else if a.type == .typeDirectory {
                    walk(dir: rel, index: index + 1, depth: depth, segs: segs, pattern: pattern, out: &out)
                }
            }
        case .doubleStar:
            walk(dir: dir, index: index + 1, depth: depth, segs: segs, pattern: pattern, out: &out)
            guard depth < PathRules.maxSegments else { return }
            for name in children(dir) {
                guard allowVisit() else { break }
                guard !name.hasPrefix(".") else { continue }
                let rel = join(name)
                guard let a = attrs(rel) else { continue }
                if a.type == .typeSymbolicLink {
                    out.issues.append(.init(code: "E_SYMLINK", reason: "'\(rel)' is a symlink"))
                } else if a.type == .typeDirectory {
                    walk(dir: rel, index: index, depth: depth + 1, segs: segs, pattern: pattern, out: &out)
                }
            }
        }
    }
}
