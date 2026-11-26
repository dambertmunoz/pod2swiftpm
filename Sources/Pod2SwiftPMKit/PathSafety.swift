import Foundation

enum PathRules {
    static let maxLength = 200
    static let maxSegments = 12
    static let maxBraceGroups = 4
    static let maxAlternatives = 64

    /// CocoaPods' SOURCE_FILE_EXTENSIONS minus Swift: the files a directory pattern in
    /// `source_files` also picks up, and that make a module mixed-language.
    static let foreignSourceExtensions: Set<String> = [
        "m", "mm", "i", "c", "cc", "cxx", "cpp", "c++",
        "h", "hh", "hpp", "ipp", "tpp", "hxx", "def", "inl", "inc",
    ]

    struct Problem: Error, Equatable {
        let code: String
        let reason: String
    }

    enum Segment: Equatable {
        case literal(String)
        case wildcard(String)   // one segment containing '*', matched like Ruby's File.fnmatch
        case doubleStar         // a whole '**' segment followed by '/': zero or more directories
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

    /// A pod or subspec name such as "AuroraKit", "lottie-ios" or "R.swift".
    static func isPodName(_ s: String) -> Bool {
        isSafeToken(s) && !s.hasPrefix(".") && !s.hasPrefix("-")
    }

    /// "Pod", "Pod/Subspec" or nested "Pod/A/B" (up to SpecParser.maxDepth parts).
    static func isSpecName(_ s: String) -> Bool {
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        return (1...SpecParser.maxDepth).contains(parts.count) && parts.allSatisfy { isPodName(String($0)) }
    }

    /// CocoaPods' header extensions (Xcodeproj HEADER_FILES_EXTENSIONS).
    static let headerExtensions: Set<String> = ["h", "hh", "hpp", "ipp", "tpp", "hxx", "def", "inl", "inc"]
    /// C-family files that are compiled, and the subset that needs C++ settings.
    static let compiledForeignExtensions: Set<String> = ["m", "mm", "i", "c", "cc", "cxx", "cpp", "c++"]
    static let cxxExtensions: Set<String> = ["mm", "cc", "cxx", "cpp", "c++"]

    /// A name inside a copied directory (asset catalog, xcframework). It never reaches the
    /// manifest, so spaces are allowed; separators, quotes, wildcards and control characters
    /// are not, and neither are hidden names.
    static func isRelaxedName(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 255, !s.hasPrefix("."), !s.hasPrefix(" "), !s.hasSuffix(" ") else { return false }
        return s.unicodeScalars.allSatisfy { u in
            u.value >= 0x20 && u.value < 0x7f && !"/\\:*?\"<>|`$".unicodeScalars.contains(u)
        }
    }

    /// A relative path whose every segment is a relaxed name (no "." or ".." segments).
    static func isStagedPath(_ s: String) -> Bool {
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        return !s.isEmpty && s.count <= 1024 && parts.count <= 64 && parts.allSatisfy { isRelaxedName(String($0)) }
    }

    /// Resolves a symlink target written relative to `linkRel` the way the filesystem would,
    /// expanding the other links of the same bundle (`links`: link path -> target) as it goes,
    /// and returns the real path, or nil as soon as any step leaves `boundary`. Comparing
    /// names case-insensitively keeps a case-insensitive output disk from aliasing a link.
    static func resolveLink(_ target: String, from linkRel: String, within boundary: String,
                            links: [String: String] = [:], depth: Int = 0) -> String? {
        guard depth < 16, !target.isEmpty, !target.hasPrefix("/") else { return nil }
        let boundaryParts = boundary.split(separator: "/").map(String.init)
        let folded = Dictionary(links.map { ($0.key.lowercased(), ($0.key, $0.value)) }, uniquingKeysWith: { a, _ in a })
        func inside(_ parts: [String]) -> Bool {
            parts.count >= boundaryParts.count && zip(parts, boundaryParts).allSatisfy { $0.lowercased() == $1.lowercased() }
        }
        var parts = linkRel.split(separator: "/").map(String.init)
        parts.removeLast()
        guard inside(parts) else { return nil }
        for t in target.split(separator: "/", omittingEmptySubsequences: false).map(String.init) {
            switch t {
            case "", ".":
                continue
            case "..":
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            default:
                guard isRelaxedName(t) else { return nil }
                parts.append(t)
                let here = parts.joined(separator: "/")
                if let (linkPath, linkTarget) = folded[here.lowercased()] {
                    guard let real = resolveLink(linkTarget, from: linkPath, within: boundary,
                                                 links: links, depth: depth + 1) else { return nil }
                    parts = real.split(separator: "/").map(String.init)
                }
            }
            guard inside(parts) else { return nil }
        }
        return parts.joined(separator: "/")
    }

    /// Entries staged below a symlink (compared case-insensitively) would be written through it.
    static func entriesBelowLinks(_ paths: [String], links: [String]) -> [String] {
        let foldedLinks = links.map { $0.lowercased() }
        return paths.filter { p in foldedLinks.contains { p.lowercased().hasPrefix($0 + "/") } }.sorted()
    }

    /// A value from the podspec or a map, safe to quote in a diagnostic: printable ASCII
    /// without quotes or backslashes, at most 64 characters.
    static func printableToken(_ s: String) -> String {
        s.count <= 64 && !s.isEmpty && s.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value < 0x7f && $0 != "\"" && $0 != "\\" && $0 != "`" }
            ? s : "<unsupported-value>"
    }

    /// CocoaPods' `c99ext_identifier` (cocoapods-core specification.rb):
    /// `gsub(/^([0-9])/, '_\1').gsub(/[^a-zA-Z0-9_]/, '_').gsub(/_+/, '_')`.
    /// "lottie-ios" -> "lottie_ios", "3DKit" -> "_3DKit", "R.swift" -> "R_swift", "a--b" -> "a_b".
    static func c99Identifier(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            out += (isAlnum(u.value) || u == "_") ? String(u) : "_"
        }
        if let first = out.unicodeScalars.first, first.value >= 48 && first.value <= 57 {
            out = "_" + out
        }
        while out.contains("__") { out = out.replacingOccurrences(of: "__", with: "_") }
        return out
    }

    static func isDeploymentVersion(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.count <= 4 && $0.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 } }
    }

    static func isPathScalar(_ u: Unicode.Scalar) -> Bool {
        isAlnum(u.value) || u == "." || u == "_" || u == "-" || u == "+" || u == "@" || u == "/"
    }

    /// Expands non-nested `{a,b}` alternatives the way CocoaPods does before matching
    /// (`dir_glob_equivalent_patterns`). Bounded in groups and total alternatives.
    static func expandBraces(_ pattern: String) -> Result<[String], Problem> {
        func fail(_ why: String) -> Result<[String], Problem> {
            .failure(Problem(code: "E_GLOB_UNSUPPORTED", reason: why))
        }
        var results = [""]
        var groups = 0
        var i = pattern.startIndex
        while i < pattern.endIndex {
            let c = pattern[i]
            if c == "}" { return fail("unbalanced '}' in brace pattern") }
            guard c == "{" else {
                results = results.map { $0 + String(c) }
                i = pattern.index(after: i)
                continue
            }
            guard let close = pattern[i...].firstIndex(of: "}") else { return fail("unbalanced '{' in brace pattern") }
            let body = pattern[pattern.index(after: i)..<close]
            if body.contains("{") { return fail("nested brace patterns are not supported") }
            groups += 1
            if groups > maxBraceGroups { return fail("more than \(maxBraceGroups) brace groups") }
            let alternatives = body.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            results = results.flatMap { prefix in alternatives.map { prefix + $0 } }
            if results.count > maxAlternatives { return fail("brace pattern expands to more than \(maxAlternatives) alternatives") }
            i = pattern.index(after: close)
        }
        var seen = Set<String>()
        return .success(results.filter { seen.insert($0).inserted })
    }

    /// Validates a podspec file pattern and returns one segment list per brace alternative.
    /// A single trailing "/" (CocoaPods' directory spelling, e.g. "Sources/Kit/") is accepted.
    static func compile(_ pattern: String) -> Result<[[Segment]], Problem> {
        if pattern.isEmpty { return .failure(Problem(code: "E_PATH_UNSAFE", reason: "empty path")) }
        if pattern.count > maxLength {
            return .failure(Problem(code: "E_PATH_UNSAFE", reason: "path longer than \(maxLength) characters"))
        }
        var p = pattern
        if p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        switch characterClassesAsBraces(p) {
        case .failure(let problem): return .failure(problem)
        case .success(let rewritten): p = rewritten
        }
        let alternatives: [String]
        switch expandBraces(p) {
        case .failure(let problem): return .failure(problem)
        case .success(let list): alternatives = list
        }
        var compiled: [[Segment]] = []
        for alternative in alternatives {
            switch parse(alternative, allowGlob: true) {
            case .failure(let problem): return .failure(problem)
            case .success(let segs): compiled.append(segs)
            }
        }
        return .success(compiled)
    }

    /// `*.[hm]` (a common CocoaPods spelling) means `*.{h,m}`: a class of plain letters or digits
    /// becomes a brace group. Ranges and negation (`[a-z]`, `[!x]`) are refused.
    static func characterClassesAsBraces(_ pattern: String) -> Result<String, Problem> {
        guard pattern.contains("[") || pattern.contains("]") else { return .success(pattern) }
        var out = ""
        var i = pattern.startIndex
        while i < pattern.endIndex {
            let c = pattern[i]
            if c == "]" { return .failure(Problem(code: "E_GLOB_UNSUPPORTED", reason: "unbalanced ']' in pattern")) }
            guard c == "[" else {
                out.append(c)
                i = pattern.index(after: i)
                continue
            }
            guard let close = pattern[i...].firstIndex(of: "]") else {
                return .failure(Problem(code: "E_GLOB_UNSUPPORTED", reason: "unbalanced '[' in pattern"))
            }
            let body = pattern[pattern.index(after: i)..<close]
            guard !body.isEmpty, body.count <= 16,
                  body.unicodeScalars.allSatisfy({ isAlnum($0.value) || $0 == "_" }) else {
                return .failure(Problem(code: "E_GLOB_UNSUPPORTED", reason: "only character classes of plain letters or digits, such as '[hm]', are supported"))
            }
            out += body.count == 1 ? String(body) : "{" + body.map(String.init).joined(separator: ",") + "}"
            i = pattern.index(after: close)
        }
        return .success(out)
    }

    /// True when the pattern is one plain relative path: no wildcard and no braces. Only such a
    /// pattern can name a directory for CocoaPods (`directory?(pattern)` runs before brace expansion).
    static func isPlainPattern(_ pattern: String) -> Bool {
        !pattern.contains("*") && !pattern.contains("{") && !pattern.contains("[")
    }

    /// A name read from a directory listing, safe to print in a diagnostic.
    static func printable(_ rel: String) -> String {
        rel.count <= maxLength && rel.unicodeScalars.allSatisfy(isPathScalar) ? rel : "<unsafe-name>"
    }

    static func parse(_ pattern: String, allowGlob: Bool) -> Result<[Segment], Problem> {
        func fail(_ code: String, _ why: String) -> Result<[Segment], Problem> {
            .failure(Problem(code: code, reason: why))
        }
        if pattern.isEmpty { return fail("E_PATH_UNSAFE", "empty path") }
        if pattern.count > maxLength { return fail("E_PATH_UNSAFE", "path longer than \(maxLength) characters") }
        if pattern.hasPrefix("/") { return fail("E_PATH_UNSAFE", "absolute path") }
        for u in pattern.unicodeScalars {
            if isPathScalar(u) { continue }
            if u == "*" {
                if allowGlob { continue }
                return fail("E_GLOB_UNSUPPORTED", "wildcards are not allowed here")
            }
            if u == "{" || u == "}" || u == "[" || u == "]" || u == "?" {
                return fail("E_GLOB_UNSUPPORTED", "unsupported glob syntax ('?', '[...]' or misplaced braces)")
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
                // As in fnmatch with FNM_PATHNAME, '**' only recurses when followed by '/';
                // anywhere else it behaves like '*'.
                segs.append(s == "**" && i < raw.count - 1 ? .doubleStar : .wildcard(s))
            } else {
                segs.append(.literal(s))
            }
        }
        return .success(segs)
    }

    /// Case-insensitive '*' matching within one path segment (CocoaPods uses FNM_CASEFOLD).
    static func wildcardMatch(_ pattern: String, _ name: String) -> Bool {
        let p = Array(pattern.lowercased().unicodeScalars)
        let n = Array(name.lowercased().unicodeScalars)
        var pi = 0, ni = 0, star = -1, mark = 0
        while ni < n.count {
            if pi < p.count && p[pi] == "*" {
                star = pi
                mark = ni
                pi += 1
            } else if pi < p.count && p[pi] == n[ni] {
                pi += 1
                ni += 1
            } else if star >= 0 {
                pi = star + 1
                mark += 1
                ni = mark
            } else {
                return false
            }
        }
        while pi < p.count && p[pi] == "*" { pi += 1 }
        return pi == p.count
    }
}

struct FileEntry: Equatable {
    let rel: String
    let size: UInt64
    let mtime: Date?
}

struct ExpandOutcome {
    var files: [FileEntry] = []
    /// Directories matched by the final segment. Callers decide what a directory means.
    var directoryHits: [String] = []
    /// Always reported: symlinks and special files.
    var issues: [PathRules.Problem] = []
    /// Literal components that did not exist. Only meaningful when nothing matched at all,
    /// because a literal reached through a wildcard is expected to be absent in some places.
    var missing: [PathRules.Problem] = []
}

struct TreeListing {
    var files: [FileEntry] = []
    var symlinks: [(rel: String, target: String)] = []
    var issues: [PathRules.Problem] = []
}

/// Read-only view of the source root. Never follows symlinks: any symlink encountered
/// while resolving a pattern is reported and skipped.
final class SourceTree {
    let root: URL
    private let fm = FileManager.default
    private var visited = 0
    let maxVisited: Int
    private(set) var capExceeded = false

    init(root: URL, maxVisited: Int = Limits.maxVisited) {
        self.root = root
        self.maxVisited = maxVisited
    }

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

    /// Stats through a symlink without reading it: could the link hide matches below it?
    private func linksToDirectory(_ rel: String) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: path(rel), isDirectory: &isDir) && isDir.boolValue
    }

    private func symlinkIssue(_ rel: String) -> PathRules.Problem {
        .init(code: "E_SYMLINK", reason: "'\(PathRules.printable(rel))' is a symlink")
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
        if visited > maxVisited { capExceeded = true; return false }
        return true
    }

    /// Every file below `dir`, for directories copied or processed as a whole. Names must be
    /// relaxed names; hidden entries are skipped. Symlinks are refused unless `keepLinks`,
    /// in which case relative links that stay inside `dir` are returned to be recreated
    /// (xcframeworks contain such links); a link is never followed.
    func listTree(_ dir: String, keepLinks: Bool) -> TreeListing {
        var out = walkTree(dir, keepLinks: keepLinks, depth: 0)
        guard !out.symlinks.isEmpty else { return out }
        // Validate links only once every link of the bundle is known: a link may only resolve
        // through the bundle's own links, and never leave it at any step.
        let links = Dictionary(out.symlinks.map { ($0.rel, $0.target) }, uniquingKeysWith: { a, _ in a })
        var kept: [(rel: String, target: String)] = []
        for l in out.symlinks {
            if PathRules.resolveLink(l.target, from: l.rel, within: dir, links: links) != nil {
                kept.append(l)
            } else {
                out.issues.append(.init(code: "E_SYMLINK", reason: "'\(PathRules.printable(l.rel))' points outside its .xcframework"))
            }
        }
        out.symlinks = kept
        for below in PathRules.entriesBelowLinks(out.files.map { $0.rel } + kept.map { $0.rel }, links: kept.map { $0.rel }) {
            out.issues.append(.init(code: "E_SYMLINK", reason: "'\(PathRules.printable(below))' would be written through a symlink"))
        }
        return out
    }

    private func walkTree(_ dir: String, keepLinks: Bool, depth: Int) -> TreeListing {
        var out = TreeListing()
        guard depth < 32 else {
            out.issues.append(.init(code: "E_PATH_UNSAFE", reason: "'\(PathRules.printable(dir))' is nested too deeply"))
            return out
        }
        for name in children(dir) {
            guard allowVisit() else { break }
            if name.hasPrefix(".") { continue }
            let rel = dir + "/" + name
            guard PathRules.isRelaxedName(name) else {
                out.issues.append(.init(code: "E_PATH_UNSAFE", reason: "'\(PathRules.printable(dir))' contains a file name with unsafe characters"))
                continue
            }
            guard let a = attrs(rel) else { continue }
            switch a.type {
            case .typeRegular:
                out.files.append(FileEntry(rel: rel, size: a.size, mtime: a.mtime))
            case .typeDirectory:
                let sub = walkTree(rel, keepLinks: keepLinks, depth: depth + 1)
                out.files += sub.files
                out.symlinks += sub.symlinks
                out.issues += sub.issues
            case .typeSymbolicLink:
                guard keepLinks, let target = try? fm.destinationOfSymbolicLink(atPath: path(rel)), !target.hasPrefix("/") else {
                    out.issues.append(symlinkIssue(rel))
                    continue
                }
                out.symlinks.append((rel, target))
            default:
                out.issues.append(.init(code: "E_PATH_UNSAFE", reason: "'\(PathRules.printable(rel))' is not a regular file"))
            }
        }
        return out
    }


    /// Resolves every brace alternative of one pattern and merges the results.
    func expand(_ alternatives: [[PathRules.Segment]]) -> ExpandOutcome {
        var out = ExpandOutcome()
        for segs in alternatives where !segs.isEmpty {
            walk(dir: "", index: 0, depth: 0, segs: segs, out: &out)
        }
        var seen = Set<String>()
        out.files = out.files.filter { seen.insert($0.rel).inserted }.sorted { $0.rel < $1.rel }
        out.directoryHits = Array(Set(out.directoryHits)).sorted()
        return out
    }

    /// CocoaPods expands a directory listed in `source_files` to `dir/*{source extensions}`:
    /// the directory's own files with a source extension, never its subdirectories.
    func topLevelSourceFiles(of dir: String, extensions: Set<String>) -> ExpandOutcome {
        var out = ExpandOutcome()
        for name in children(dir) {
            guard allowVisit() else { break }
            guard !name.hasPrefix("."),
                  extensions.contains(URL(fileURLWithPath: name).pathExtension.lowercased()) else { continue }
            let rel = dir + "/" + name
            guard let a = attrs(rel) else { continue }
            if a.type == .typeSymbolicLink {
                out.issues.append(symlinkIssue(rel))
            } else if a.type == .typeRegular {
                out.files.append(FileEntry(rel: rel, size: a.size, mtime: a.mtime))
            }
        }
        return out
    }

    private func walk(dir: String, index: Int, depth: Int, segs: [PathRules.Segment],
                      out: inout ExpandOutcome) {
        guard allowVisit() else { return }
        let isLast = index == segs.count - 1
        func join(_ n: String) -> String { dir.isEmpty ? n : dir + "/" + n }

        switch segs[index] {
        case .literal(let name):
            let rel = join(name)
            guard let a = attrs(rel) else {
                out.missing.append(.init(code: "E_PATH_MISSING", reason: "'\(rel)' does not exist"))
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
                walk(dir: rel, index: index + 1, depth: depth, segs: segs, out: &out)
            } else {
                out.missing.append(.init(code: "E_PATH_MISSING", reason: "'\(rel)' is not a directory"))
            }
        case .wildcard(let pattern):
            for name in children(dir) {
                guard allowVisit() else { break }
                guard !name.hasPrefix("."), PathRules.wildcardMatch(pattern, name) else { continue }
                let rel = join(name)
                guard let a = attrs(rel) else { continue }
                if a.type == .typeSymbolicLink {
                    // A final segment selects the link itself; a middle one only matters if the
                    // link stands for a directory the rest of the pattern would descend into.
                    if isLast || linksToDirectory(rel) { out.issues.append(symlinkIssue(rel)) }
                    continue
                }
                if isLast {
                    if a.type == .typeRegular {
                        out.files.append(FileEntry(rel: rel, size: a.size, mtime: a.mtime))
                    } else if a.type == .typeDirectory {
                        out.directoryHits.append(rel)
                    }
                } else if a.type == .typeDirectory {
                    walk(dir: rel, index: index + 1, depth: depth, segs: segs, out: &out)
                }
            }
        case .doubleStar:
            walk(dir: dir, index: index + 1, depth: depth, segs: segs, out: &out)
            guard depth < PathRules.maxSegments else { return }
            for name in children(dir) {
                guard allowVisit() else { break }
                guard !name.hasPrefix(".") else { continue }
                let rel = join(name)
                guard let a = attrs(rel) else { continue }
                if a.type == .typeSymbolicLink {
                    // Symlinked files are judged by the next segment, which reports them only if
                    // they match; a symlinked directory could hide matches, so it blocks.
                    if linksToDirectory(rel) { out.issues.append(symlinkIssue(rel)) }
                } else if a.type == .typeDirectory {
                    walk(dir: rel, index: index, depth: depth + 1, segs: segs, out: &out)
                }
            }
        }
    }
}
