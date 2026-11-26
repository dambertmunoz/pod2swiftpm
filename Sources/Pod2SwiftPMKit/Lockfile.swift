import Foundation

/// The subset of YAML that CocoaPods writes for `Podfile.lock` and `Pods/Manifest.lock`:
/// block lists and maps indented with spaces, plain scalars, and single- or double-quoted
/// strings. Flow collections, anchors, tags and multi-line scalars never appear there and are
/// refused rather than guessed.
indirect enum YAMLNode: Equatable {
    case scalar(String)
    case list([YAMLNode])
    case map([(String, YAMLNode)])

    static func == (a: YAMLNode, b: YAMLNode) -> Bool {
        switch (a, b) {
        case let (.scalar(x), .scalar(y)): return x == y
        case let (.list(x), .list(y)): return x == y
        case let (.map(x), .map(y)): return x.count == y.count && zip(x, y).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        default: return false
        }
    }

    var string: String? { if case .scalar(let s) = self { return s } else { return nil } }
    var items: [YAMLNode] { if case .list(let l) = self { return l } else { return [] } }
    var entries: [(String, YAMLNode)] { if case .map(let m) = self { return m } else { return [] } }

    subscript(key: String) -> YAMLNode? { entries.first { $0.0 == key }?.1 }
}

enum YAMLSubset {
    struct Failure: Error, Equatable, CustomStringConvertible {
        let line: Int
        let reason: String
        var description: String { "line \(line): \(reason)" }
    }

    private struct Line {
        let number: Int
        let indent: Int
        let text: String
    }

    static func parse(_ text: String) throws -> YAMLNode {
        var lines: [Line] = []
        for (i, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            var s = String(raw)
            if s.hasSuffix("\r") { s.removeLast() }
            let body = s.drop { $0 == " " }
            if body.isEmpty || body.hasPrefix("#") || body == "---" { continue }
            if body.hasPrefix("\t") || s.prefix(s.count - body.count).contains("\t") {
                throw Failure(line: i + 1, reason: "tabs are not allowed for indentation")
            }
            lines.append(Line(number: i + 1, indent: s.count - body.count, text: String(body)))
        }
        guard !lines.isEmpty else { return .map([]) }
        var index = 0
        let node = try block(lines, &index, indent: lines[0].indent)
        if index < lines.count {
            throw Failure(line: lines[index].number, reason: "unexpected indentation")
        }
        return node
    }

    private static func block(_ lines: [Line], _ i: inout Int, indent: Int) throws -> YAMLNode {
        let isList = lines[i].text == "-" || lines[i].text.hasPrefix("- ")
        var listItems: [YAMLNode] = []
        var mapItems: [(String, YAMLNode)] = []
        while i < lines.count, lines[i].indent == indent {
            let line = lines[i]
            let itemIsList = line.text == "-" || line.text.hasPrefix("- ")
            if isList && !itemIsList { break }   // a list written at its key's indentation ends at the next key
            guard itemIsList == isList else { throw Failure(line: line.number, reason: "list and map items mixed at one level") }
            if isList {
                let rest = line.text == "-" ? "" : String(line.text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                i += 1
                if rest.isEmpty {
                    guard i < lines.count, lines[i].indent > indent else { listItems.append(.scalar("")); continue }
                    listItems.append(try block(lines, &i, indent: lines[i].indent))
                } else if let (key, value) = try keyValue(rest, line: line.number) {
                    // "- key:" followed by a nested block, or "- key: value".
                    if let value {
                        listItems.append(.map([(key, .scalar(value))]))
                    } else if i < lines.count, lines[i].indent > indent {
                        listItems.append(.map([(key, try block(lines, &i, indent: lines[i].indent))]))
                    } else {
                        listItems.append(.map([(key, .scalar(""))]))
                    }
                } else {
                    listItems.append(.scalar(try scalar(rest, line: line.number)))
                }
            } else {
                guard let (key, value) = try keyValue(line.text, line: line.number) else {
                    throw Failure(line: line.number, reason: "expected 'key:' or '- item'")
                }
                i += 1
                if mapItems.contains(where: { $0.0 == key }) {
                    throw Failure(line: line.number, reason: "duplicate key")
                }
                if let value {
                    mapItems.append((key, .scalar(value)))
                } else if i < lines.count, lines[i].indent > indent {
                    mapItems.append((key, try block(lines, &i, indent: lines[i].indent)))
                } else if i < lines.count, lines[i].indent == indent, lines[i].text.hasPrefix("- ") {
                    // YAML allows a list at the same indentation as its key.
                    mapItems.append((key, try block(lines, &i, indent: indent)))
                } else {
                    mapItems.append((key, .scalar("")))
                }
            }
        }
        if i < lines.count, lines[i].indent > indent {
            throw Failure(line: lines[i].number, reason: "unexpected indentation")
        }
        return isList ? .list(listItems) : .map(mapItems)
    }

    /// Splits `key: value` or `key:` outside quotes. Nil when the text is a plain scalar.
    private static func keyValue(_ text: String, line: Int) throws -> (String, String?)? {
        let chars = Array(text)
        var quote: Character?
        var j = 0
        if let first = chars.first, first == "\"" || first == "'" {
            // A quoted key: find its end, honoring escapes.
            quote = first
            j = 1
            while j < chars.count {
                if quote == "\"" && chars[j] == "\\" { j += 2; continue }
                if chars[j] == quote {
                    if quote == "'" && j + 1 < chars.count && chars[j + 1] == "'" { j += 2; continue }
                    break
                }
                j += 1
            }
            guard j < chars.count else { throw Failure(line: line, reason: "unterminated quoted string") }
            j += 1
            guard j < chars.count, chars[j] == ":" else { return nil }
            let key = try scalar(String(chars[0..<j]), line: line)
            let rest = String(chars[(j + 1)...]).trimmingCharacters(in: .whitespaces)
            return (key, rest.isEmpty ? nil : try scalar(rest, line: line))
        }
        // Plain key: the first ": " or a trailing ":" ends it. A leading ':' (":path") is part of the key.
        while j < chars.count {
            if chars[j] == ":" && j > 0 {
                if j == chars.count - 1 {
                    return (String(chars[0..<j]), nil)
                }
                if chars[j + 1] == " " {
                    let rest = String(chars[(j + 1)...]).trimmingCharacters(in: .whitespaces)
                    return (String(chars[0..<j]), rest.isEmpty ? nil : try scalar(rest, line: line))
                }
            }
            j += 1
        }
        return nil
    }

    private static func scalar(_ raw: String, line: Int) throws -> String {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if let first = s.first, "[{&*!|>%@`".contains(first) {
            throw Failure(line: line, reason: "YAML feature outside the Podfile.lock subset")
        }
        if s.hasPrefix("\"") {
            guard s.count >= 2, s.hasSuffix("\"") else { throw Failure(line: line, reason: "unterminated quoted string") }
            var out = ""
            var chars = Array(s.dropFirst().dropLast())[...]
            while let c = chars.popFirst() {
                guard c == "\\" else { out.append(c); continue }
                guard let e = chars.popFirst() else { throw Failure(line: line, reason: "bad escape") }
                switch e {
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                case "/": out.append("/")
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "u":
                    let hex = String(chars.prefix(4))
                    guard hex.count == 4, let v = UInt32(hex, radix: 16), let u = Unicode.Scalar(v) else {
                        throw Failure(line: line, reason: "bad escape")
                    }
                    chars = chars.dropFirst(4)
                    out.unicodeScalars.append(u)
                default: throw Failure(line: line, reason: "bad escape")
                }
            }
            return out
        }
        if s.hasPrefix("'") {
            guard s.count >= 2, s.hasSuffix("'") else { throw Failure(line: line, reason: "unterminated quoted string") }
            return String(s.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        return s
    }
}

/// What `Podfile.lock` records: every activated spec and its dependencies, where each pod
/// came from, and the checksum of the podspec CocoaPods installed.
struct Lockfile: Equatable {
    struct Requirement: Equatable {
        var name: String            // "GoogleUtilities/Environment"
        var requirements: [String]  // ["~> 8.0"], ["< 6.0", ">= 3.4"], or []
    }
    struct SpecEntry: Equatable {
        var name: String            // full spec name, "AppAuth/Core"
        var version: String
        var dependencies: [Requirement]
        var root: String { String(name.split(separator: "/").first ?? "") }
    }

    var specs: [SpecEntry] = []
    /// Root pod names the Podfile asks for (DEPENDENCIES), with what follows each name.
    var direct: [String: String] = [:]
    /// Spec repo key ("trunk", or the repo URL) -> pod names.
    var specRepos: [String: [String]] = [:]
    /// Pod -> {":path": "...", ":git": "...", ...}.
    var externalSources: [String: [String: String]] = [:]
    var checksums: [String: String] = [:]
    var cocoapodsVersion: String?

    struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }

    /// "Name (rest)" -> ("Name", "rest"); "Name" -> ("Name", nil).
    static func splitEntry(_ s: String) -> (String, String?) {
        let t = s.trimmingCharacters(in: .whitespaces)
        // A pod name never contains a space, so the first " (" ends it.
        guard t.hasSuffix(")"), let open = t.range(of: " (") else { return (t, nil) }
        let name = String(t[..<open.lowerBound])
        let inner = String(t[open.upperBound..<t.index(before: t.endIndex)])
        return (name, inner)
    }

    static func requirement(_ s: String) -> Requirement {
        let (name, inner) = splitEntry(s)
        let reqs = inner.map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } } ?? []
        return Requirement(name: name, requirements: reqs)
    }

    static func parse(_ text: String) throws -> Lockfile {
        let root: YAMLNode
        do {
            root = try YAMLSubset.parse(text)
        } catch let e as YAMLSubset.Failure {
            throw Failure(reason: "Podfile.lock is not in the expected format (\(e))")
        }
        guard case .map = root, let pods = root["PODS"] else {
            throw Failure(reason: "Podfile.lock has no PODS section")
        }
        var lock = Lockfile()
        for item in pods.items {
            let head: String
            var deps: [Requirement] = []
            switch item {
            case .scalar(let s):
                head = s
            case .map(let m) where m.count == 1:
                head = m[0].0
                for d in m[0].1.items {
                    guard let ds = d.string else { throw Failure(reason: "PODS: '\(m[0].0)' has a malformed dependency") }
                    deps.append(requirement(ds))
                }
            default:
                throw Failure(reason: "PODS has a malformed entry")
            }
            let (name, version) = splitEntry(head)
            guard let version, !name.isEmpty else { throw Failure(reason: "PODS entry without a version") }
            lock.specs.append(SpecEntry(name: name, version: version, dependencies: deps))
        }
        for item in root["DEPENDENCIES"]?.items ?? [] {
            guard let s = item.string else { continue }
            let (name, rest) = splitEntry(s)
            let rootName = String(name.split(separator: "/").first ?? "")
            if lock.direct[rootName] == nil || rest != nil { lock.direct[rootName] = rest ?? "" }
        }
        for (repo, list) in root["SPEC REPOS"]?.entries ?? [] {
            lock.specRepos[repo] = list.items.compactMap { $0.string }
        }
        for (pod, opts) in root["EXTERNAL SOURCES"]?.entries ?? [] {
            var d: [String: String] = [:]
            for (k, v) in opts.entries { if let s = v.string { d[k] = s } }
            lock.externalSources[pod] = d
        }
        for (pod, sum) in root["SPEC CHECKSUMS"]?.entries ?? [] {
            if let s = sum.string { lock.checksums[pod] = s }
        }
        lock.cocoapodsVersion = root["COCOAPODS"]?.string
        return lock
    }

    static func byName(_ a: String, _ b: String) -> Bool {
        a.lowercased() < b.lowercased() || (a.lowercased() == b.lowercased() && a < b)
    }

    /// Root pod names in the lockfile, sorted.
    var rootPods: [String] { Array(Set(specs.map { $0.root })).sorted(by: Lockfile.byName) }

    func version(of pod: String) -> String? { specs.first { $0.root == pod }?.version }

    func activatedSpecs(of pod: String) -> [String] { specs.filter { $0.root == pod }.map { $0.name }.sorted() }

    /// Other root pods this pod's activated specs depend on.
    func podDependencies(of pod: String) -> [String] {
        let names = specs.filter { $0.root == pod }.flatMap { $0.dependencies.map { String($0.name.split(separator: "/").first ?? "") } }
        return Array(Set(names)).filter { $0 != pod }.sorted(by: Lockfile.byName)
    }

    /// The spec repo key a pod came from, if any.
    func specRepo(of pod: String) -> String? {
        specRepos.keys.sorted().first { specRepos[$0]?.contains(pod) == true }
    }
}
