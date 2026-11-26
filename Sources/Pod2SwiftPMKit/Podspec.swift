import Foundation

/// A framework or library to link, optionally only on one platform (podspec key).
struct LinkItem: Hashable {
    var name: String
    var platform: String?
    var configuration: String? = nil   // "debug" or "release" ([config=...] on OTHER_LDFLAGS)
}

/// A compilation condition (Swift) or preprocessor definition (C family).
struct DefineItem: Hashable {
    var name: String
    var value: String?
    var platform: String?
    var configuration: String?   // "debug" or "release"
}

struct ExternalDependency: Equatable {
    var name: String
    var requirements: [String]
    var platform: String?
}

struct VendoredItem: Equatable {
    var pattern: String
    var platform: String?
}

/// Where an attribute applies: everywhere, or only on one platform (a platform-scoped block).
enum Scope: Equatable {
    case all
    case platform(String)

    var platform: String? {
        if case .platform(let p) = self { return p }
        return nil
    }
}

struct SpecNode {
    var name: String
    var parent: String?
    var children: [String] = []
    var defaultSubspecs: [String]?          // nil = attribute absent; [] = explicit :none
    var sourceFiles: [String] = []
    var excludeFiles: [String] = []
    var resources: [String] = []
    var resourceBundles: [String: [String]] = [:]
    var publicHeaderFiles: [String] = []    // empty = every header is public (CocoaPods' default)
    var privateHeaderFiles: [String] = []   // private_header_files and project_header_files
    var headerDir: String?
    var headerMappingsDir: String?
    var vendoredFrameworks: [VendoredItem] = []
    var frameworks: [LinkItem] = []
    var libraries: [LinkItem] = []
    var dependencies: [String] = []         // same-pod full names
    var externalDependencies: [ExternalDependency] = []
    var swiftDefines: [DefineItem] = []
    var cDefines: [DefineItem] = []
    var swiftVersions: [String] = []
    var cLanguageStandard: String?
    var cxxLanguageStandard: String?
    var hasCompilerFlags = false
    var platformOverride: [String: String]?   // a subspec's own `platforms`
    /// HEADER_SEARCH_PATHS under $(PODS_TARGET_SRCROOT), relative to the pod ("" = its root).
    var headerSearchPaths: [LinkItem] = []
    /// The attribute path of `requires_arc: false` (or a file list), if present.
    var arcDisabledFor: String?
    /// Problems in this spec's own attributes. They only block when the spec is selected.
    var diagnostics: [Diagnostic] = []

    /// Files that only compile into the module when this spec itself is selected. Its
    /// dependencies, links and build settings are inherited by subspecs, as in CocoaPods.
    var hasOwnContent: Bool {
        !sourceFiles.isEmpty || !resources.isEmpty || !resourceBundles.isEmpty || !vendoredFrameworks.isEmpty
    }
}

struct ParsedPod {
    var name: String
    var version: String
    var module: String
    var platforms: [String: String] = [:]   // canonical podspec key ("ios", "osx", ...) -> version
    var nodes: [String: SpecNode] = [:]

    var root: SpecNode { nodes[name] ?? SpecNode(name: name) }
}

/// Podspec platform keys and their SwiftPM `SupportedPlatform` spelling, in manifest order.
public enum PlatformMap {
    public static let ordered: [(key: String, swiftPM: String)] = [
        ("ios", "iOS"), ("osx", "macOS"), ("tvos", "tvOS"), ("watchos", "watchOS"), ("visionos", "visionOS"),
    ]

    /// "macos" is the DSL alias CocoaPods exports as "osx".
    static func canonical(_ key: String) -> String? {
        let k = key == "macos" ? "osx" : key
        return ordered.contains { $0.key == k } ? k : nil
    }

    static func swiftPM(_ key: String) -> String? {
        ordered.first { $0.key == key }?.swiftPM
    }

    /// Numeric comparison of deployment targets ("13" < "13.1" < "14.0").
    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}

enum SpecParser {
    static let metadataKeys: Set<String> = [
        "summary", "description", "homepage", "license", "authors", "author", "source",
        "social_media_url", "documentation_url", "screenshots", "readme", "changelog",
        "cocoapods_version", "deprecated", "deprecated_in_favor_of",
    ]
    static let maxSubspecs = 100
    /// Pod/A/B/C: three levels of subspecs below the root.
    static let maxDepth = 4
    static let platformKeys: Set<String> = ["ios", "osx", "macos", "tvos", "watchos", "visionos"]
    static let fileAttributes: Set<String> = [
        "source_files", "exclude_files", "resources", "resource_bundles", "public_header_files",
        "private_header_files", "project_header_files", "header_dir", "header_mappings_dir",
    ]

    static func parse(_ d: [String: Any], sink: DiagnosticSink) -> ParsedPod? {
        guard let name = d["name"] as? String, PathRules.isPodName(name) else {
            sink.blocker("E_SPEC_INVALID", "name", "root 'name' is missing or is not made of [A-Za-z0-9._+-]")
            return nil
        }
        guard let version = d["version"] as? String, PathRules.isSafeToken(version, max: 40) else {
            sink.blocker("E_SPEC_INVALID", "version", "root 'version' must be a string of [A-Za-z0-9._+-]")
            return nil
        }
        // CocoaPods: module_name || c99ext_identifier(header_dir) || c99ext_identifier(name).
        let module: String
        if let declared = d["module_name"] {
            guard let s = declared as? String, PathRules.isIdentifier(s) else {
                sink.blocker("E_MODULE_NAME", "module_name", "module_name must be a valid Swift identifier")
                return nil
            }
            module = s
        } else {
            let base = (d["header_dir"] as? String).flatMap { PathRules.isPodName($0) ? $0 : nil } ?? name
            module = PathRules.c99Identifier(base)
            guard PathRules.isIdentifier(module) else {
                sink.blocker("E_MODULE_NAME", "name", "no valid Swift module name can be derived from '\(base)'")
                return nil
            }
        }
        var pod = ParsedPod(name: name, version: version, module: module)
        if let p = d["platforms"] {
            parseRootPlatforms(p, pod: &pod, sink: sink)
        }
        parseNode(d, full: name, parent: nil, depth: 1, pod: &pod, sink: sink)
        if pod.platforms.isEmpty {
            sink.blocker("E_PLATFORM_UNSUPPORTED", "platforms",
                         "root spec must declare at least one platform with a deployment target")
        }
        return pod
    }

    static func parseRootPlatforms(_ v: Any, pod: inout ParsedPod, sink: DiagnosticSink) {
        guard let p = v as? [String: Any] else {
            sink.blocker("E_SPEC_INVALID", "platforms", "must be an object")
            return
        }
        for pk in p.keys.sorted() {
            guard let canonical = PlatformMap.canonical(pk) else {
                sink.blocker("E_PLATFORM_UNSUPPORTED", "platforms.\(PathRules.printableToken(pk))", "platform '\(PathRules.printableToken(pk))' has no SwiftPM mapping")
                continue
            }
            guard let s = p[pk] as? String, PathRules.isDeploymentVersion(s) else {
                sink.blocker("E_SPEC_INVALID", "platforms.\(pk)",
                             "must be a deployment target like \"15.0\"; a platform without a version cannot be expressed in SwiftPM")
                continue
            }
            if pod.platforms[canonical] != nil {
                sink.blocker("E_SPEC_INVALID", "platforms.\(pk)", "platform declared twice (osx and macos)")
                continue
            }
            pod.platforms[canonical] = s
        }
    }

    static func stringList(_ v: Any, subject: String, sink: DiagnosticSink) -> [String]? {
        if let s = v as? String { return [s] }
        if let a = v as? [Any] {
            var r: [String] = []
            for e in a {
                guard let s = e as? String else {
                    sink.blocker("E_SPEC_INVALID", subject, "must be a string or an array of strings")
                    return nil
                }
                r.append(s)
            }
            return r
        }
        sink.blocker("E_SPEC_INVALID", subject, "must be a string or an array of strings")
        return nil
    }

    /// A same-pod requirement is accepted when it pins exactly the root version, written the
    /// way `ss.dependency 'Pod/Core', s.version.to_s` exports it ("1.0.0") or as "= 1.0.0".
    static func isExactSelfRequirement(_ reqs: [String], version: String) -> Bool {
        reqs.allSatisfy { r in
            var t = r.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("=") { t = String(t.dropFirst()).trimmingCharacters(in: .whitespaces) }
            return t == version
        }
    }

    static func unsupported(_ key: String, _ subject: String, _ sink: DiagnosticSink) {
        let code: String
        switch key {
        case "prepare_command": code = "E_PREPARE_COMMAND"
        case "script_phase", "script_phases": code = "E_SCRIPT_PHASE"
        case "vendored_libraries": code = "E_VENDORED_BINARY"
        case "user_target_xcconfig": code = "E_CUSTOM_XCCONFIG"
        case "module_map", "prefix_header_file", "prefix_header_contents": code = "E_OBJC_HEADERS"
        default: code = "E_SPEC_UNSUPPORTED_ATTRIBUTE"
        }
        sink.blocker(code, subject, "attribute '\(PathRules.printableToken(key))' is not supported")
    }

    static func parseNode(_ d: [String: Any], full: String, parent: String?, depth: Int,
                          pod: inout ParsedPod, sink parentSink: DiagnosticSink) {
        var node = SpecNode(name: full, parent: parent)
        let isRoot = parent == nil
        // Root problems always apply; a subspec's only apply if it ends up selected.
        let sink = isRoot ? parentSink : DiagnosticSink()
        var seenChildren = Set<String>()

        for key in d.keys.sorted() {
            guard let v = d[key] else { continue }
            let subject = "\(full).\(PathRules.printableToken(key))"
            if key == "name" || key == "version" || metadataKeys.contains(key) { continue }
            switch key {
            case "module_name" where isRoot:
                continue   // read by parse(_:sink:)
            case "platforms" where isRoot:
                continue   // read by parseRootPlatforms
            case "platforms":
                parseSubspecPlatforms(v, node: &node, subject: subject, pod: pod, sink: sink)
            case "subspecs":
                guard depth < maxDepth else {
                    sink.blocker("E_NESTED_SUBSPECS", subject, "subspecs nested deeper than \(maxDepth - 1) levels are not modeled")
                    continue
                }
                guard let arr = v as? [Any] else {
                    sink.blocker("E_SPEC_INVALID", subject, "must be an array of subspec objects")
                    continue
                }
                guard arr.count <= maxSubspecs else {
                    sink.blocker("E_FILE_CAP", subject, "more than \(maxSubspecs) subspecs")
                    continue
                }
                for e in arr {
                    guard let sd = e as? [String: Any], let sn = sd["name"] as? String, PathRules.isPodName(sn) else {
                        sink.blocker("E_SPEC_INVALID", subject, "each subspec needs a 'name' made of [A-Za-z0-9._+-]")
                        continue
                    }
                    let child = full + "/" + sn
                    if !seenChildren.insert(child).inserted {
                        sink.blocker("E_SPEC_INVALID", child, "duplicate subspec name")
                        continue
                    }
                    node.children.append(child)
                    parseNode(sd, full: child, parent: full, depth: depth + 1, pod: &pod, sink: sink)
                }
            case "default_subspecs":
                guard let l = stringList(v, subject: subject, sink: sink) else { continue }
                if l == ["none"] {
                    node.defaultSubspecs = []
                    continue
                }
                // Default subspec names are relative to this spec; a full "Pod/..." path is kept.
                let names = l.map { $0.hasPrefix(pod.name + "/") ? $0 : full + "/" + $0 }
                guard names.allSatisfy({ PathRules.isSpecName($0) }) else {
                    sink.blocker("E_UNKNOWN_SUBSPEC", subject, "invalid default subspec name")
                    continue
                }
                node.defaultSubspecs = names
            default:
                if platformKeys.contains(key) {
                    parsePlatformBlock(v, key: key, node: &node, subject: subject, pod: pod, sink: sink)
                } else {
                    parseAttribute(key, v, node: &node, scope: .all, subject: subject, isRoot: isRoot, pod: pod, sink: sink)
                }
            }
        }
        if !isRoot { node.diagnostics = sink.items }
        pod.nodes[full] = node
    }

    /// `"ios": {...}` blocks. With a single declared platform they simply apply; with several,
    /// links, flags, dependencies and xcframeworks become platform conditions, while files
    /// cannot (SwiftPM has no per-platform sources).
    static func parsePlatformBlock(_ v: Any, key: String, node: inout SpecNode, subject: String,
                                   pod: ParsedPod, sink: DiagnosticSink) {
        guard let block = v as? [String: Any] else {
            sink.blocker("E_SPEC_INVALID", subject, "platform block must be an object")
            return
        }
        guard let canonical = PlatformMap.canonical(key), pod.platforms[canonical] != nil else {
            sink.warning("W_PLATFORM_BLOCK_UNUSED", subject, "the pod does not declare platform '\(key)'; this block never applies")
            return
        }
        let scope: Scope = pod.platforms.count == 1 ? .all : .platform(canonical)
        for k in block.keys.sorted() {
            guard let value = block[k] else { continue }
            let s = "\(subject).\(k)"
            if k == "deployment_target" { continue }
            if platformKeys.contains(k) || k == "subspecs" || k == "default_subspecs" || k == "platforms" {
                sink.blocker("E_PLATFORM_OVERRIDE", s, "'\(k)' cannot appear inside a platform block")
                continue
            }
            if case .platform = scope, fileAttributes.contains(k) {
                sink.blocker("E_PLATFORM_OVERRIDE", s,
                             "per-platform '\(k)' has no SwiftPM equivalent; one target compiles the same files on every platform")
                continue
            }
            parseAttribute(k, value, node: &node, scope: scope, subject: s, isRoot: false, pod: pod, sink: sink)
        }
    }

    /// A subspec's own `platforms`: a higher deployment target raises the package minimum when
    /// the subspec is selected; a platform the root does not declare cannot be expressed.
    static func parseSubspecPlatforms(_ v: Any, node: inout SpecNode, subject: String, pod: ParsedPod,
                                      sink: DiagnosticSink) {
        guard let p = v as? [String: Any] else {
            sink.blocker("E_SPEC_INVALID", subject, "must be an object")
            return
        }
        var override: [String: String] = [:]
        for pk in p.keys.sorted() {
            guard let canonical = PlatformMap.canonical(pk) else {
                sink.blocker("E_PLATFORM_UNSUPPORTED", "\(subject).\(PathRules.printableToken(pk))", "platform '\(PathRules.printableToken(pk))' has no SwiftPM mapping")
                continue
            }
            guard let s = p[pk] as? String, PathRules.isDeploymentVersion(s) else {
                sink.blocker("E_SPEC_INVALID", "\(subject).\(pk)", "must be a deployment target like \"15.0\"")
                continue
            }
            guard pod.platforms[canonical] != nil else {
                sink.blocker("E_PLATFORM_OVERRIDE", "\(subject).\(pk)", "the subspec adds platform '\(pk)', which the root does not declare")
                continue
            }
            override[canonical] = s
        }
        node.platformOverride = override
    }

    static func parseDependencies(_ v: Any, node: inout SpecNode, scope: Scope, subject: String,
                                  pod: ParsedPod, sink: DiagnosticSink) {
        guard let deps = v as? [String: Any] else {
            sink.blocker("E_SPEC_INVALID", subject, "must be an object of name -> requirements")
            return
        }
        for dn in deps.keys.sorted() {
            let parts = dn.split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.isEmpty, parts.allSatisfy({ PathRules.isPodName(String($0)) }) else {
                sink.blocker("E_EXTERNAL_DEPENDENCY", subject, "unsupported dependency name")
                continue
            }
            let depSubject = "\(subject).\(dn)"
            guard let reqs = deps[dn] as? [String] else {
                sink.blocker(dn.hasPrefix(pod.name + "/") || dn == pod.name ? "E_INTERNAL_REQUIREMENT" : "E_SPEC_INVALID",
                             depSubject, "requirements must be an array of strings")
                continue
            }
            if dn == pod.name {
                sink.blocker("E_INTERNAL_REQUIREMENT", depSubject, "a same-pod dependency on the root is not supported")
            } else if dn.hasPrefix(pod.name + "/") {
                guard parts.count <= maxDepth else {
                    sink.blocker("E_NESTED_SUBSPECS", depSubject, "dependency nested deeper than \(maxDepth - 1) levels")
                    continue
                }
                if case .platform = scope {
                    sink.blocker("E_PLATFORM_OVERRIDE", depSubject,
                                 "a per-platform same-pod dependency would need per-platform files")
                    continue
                }
                node.dependencies.append(dn)
                if !(reqs.isEmpty || isExactSelfRequirement(reqs, version: pod.version)) {
                    sink.blocker("E_INTERNAL_REQUIREMENT", depSubject,
                                 "only [] or an exact requirement equal to the root version is supported")
                }
            } else {
                // Resolved later against --dependency-map, and only if this spec is selected.
                node.externalDependencies.append(.init(name: dn, requirements: reqs, platform: scope.platform))
            }
        }
    }

    static func parseAttribute(_ key: String, _ v: Any, node: inout SpecNode, scope: Scope, subject: String,
                               isRoot: Bool, pod: ParsedPod, sink: DiagnosticSink) {
        func list() -> [String]? { stringList(v, subject: subject, sink: sink) }
        switch key {
        case "source_files":
            if let l = list() { node.sourceFiles += l }
        case "exclude_files":
            if let l = list() { node.excludeFiles += l }
        case "resources":
            if let l = list() { node.resources += l }
        case "resource_bundles":
            guard let bundles = v as? [String: Any] else {
                sink.blocker("E_SPEC_INVALID", subject, "must be an object of bundle name -> patterns")
                return
            }
            for bundle in bundles.keys.sorted() {
                guard PathRules.isPodName(bundle) else {
                    sink.blocker("E_SPEC_INVALID", subject, "resource bundle names must be made of [A-Za-z0-9._+-]")
                    continue
                }
                if let l = stringList(bundles[bundle] ?? NSNull(), subject: "\(subject).\(bundle)", sink: sink) {
                    node.resourceBundles[bundle, default: []] += l
                }
            }
        case "public_header_files":
            if let l = list() { node.publicHeaderFiles += l }
        case "private_header_files", "project_header_files":
            if let l = list() { node.privateHeaderFiles += l }
        case "header_dir", "header_mappings_dir":
            guard let s = v as? String else {
                sink.blocker("E_SPEC_INVALID", subject, "must be a string")
                return
            }
            if key == "header_dir" {
                if s == "." || s == "./" {
                    node.headerDir = ""   // headers at the include root, e.g. #import <FBLPromises.h>
                    return
                }
                guard PathRules.isSafeToken(s, allowSlash: true), case .success = PathRules.parse(s, allowGlob: false) else {
                    sink.blocker("E_PATH_UNSAFE", subject, "header_dir must be a relative name such as \"Kit\"")
                    return
                }
                node.headerDir = s
            } else {
                var m = s
                if m.count > 1 && m.hasSuffix("/") { m.removeLast() }
                guard case .success = PathRules.parse(m, allowGlob: false) else {
                    sink.blocker("E_PATH_UNSAFE", subject, "header_mappings_dir must be a plain relative path")
                    return
                }
                node.headerMappingsDir = m
            }
        case "vendored_frameworks":
            if let l = list() { node.vendoredFrameworks += l.map { VendoredItem(pattern: $0, platform: scope.platform) } }
        case "frameworks", "weak_frameworks":
            guard let l = list() else { return }
            guard l.allSatisfy(PathRules.isIdentifier) else {
                sink.blocker("E_SPEC_INVALID", subject, "framework names must be identifiers such as \"UIKit\"")
                return
            }
            if key == "weak_frameworks" {
                sink.warning("W_WEAK_FRAMEWORK_LINKED", subject,
                             "SwiftPM cannot weak-link; \(l.joined(separator: ", ")) will be linked normally")
            }
            node.frameworks += l.map { LinkItem(name: $0, platform: scope.platform) }
        case "libraries":
            guard let l = list() else { return }
            guard l.allSatisfy({ PathRules.isPodName($0) }) else {
                sink.blocker("E_SPEC_INVALID", subject, "library names must be made of [A-Za-z0-9._+-], such as \"z\"")
                return
            }
            node.libraries += l.map { LinkItem(name: $0, platform: scope.platform) }
        case "dependencies":
            parseDependencies(v, node: &node, scope: scope, subject: subject, pod: pod, sink: sink)
        case "pod_target_xcconfig", "xcconfig":
            guard let dict = v as? [String: Any] else {
                sink.blocker("E_SPEC_INVALID", subject, "must be an object of build setting -> value")
                return
            }
            BuildSettings.xcconfig(dict, subject: subject, scope: scope, node: &node, pod: pod, sink: sink)
        case "compiler_flags":
            guard let l = list() else { return }
            node.hasCompilerFlags = true
            BuildSettings.compilerFlags(l, subject: subject, scope: scope, node: &node, sink: sink)
        case "swift_version", "swift_versions":
            guard let l = list() else { return }
            for s in l {
                if let mode = BuildSettings.swiftLanguageMode(s) {
                    node.swiftVersions.append(mode)
                } else {
                    sink.warning("W_SWIFT_VERSION_DROPPED", subject, "Swift \(PathRules.printableToken(s)) has no SwiftPM language mode and is dropped")
                }
            }
        case "static_framework":
            sink.warning("W_STATIC_FRAMEWORK_IGNORED", subject, "static_framework is not carried over")
        case "preserve_paths":
            sink.warning("W_PRESERVE_PATHS_IGNORED", subject, "preserve_paths only keeps files in the Pods checkout; nothing is staged for them")
        case "testspecs":
            sink.warning("W_TEST_SPECS_IGNORED", subject, "test specs are not converted; only the library module is staged")
        case "appspecs":
            sink.warning("W_APP_SPECS_IGNORED", subject, "app specs are not converted; only the library module is staged")
        case "requires_arc":
            // Only matters for Objective-C files; decided once the files are known.
            if (v as? Bool) != true { node.arcDisabledFor = subject }
        case "prefix_header_file" where (v as? Bool) == false,
             "module_map" where (v as? Bool) == false:
            return   // "none" is a no-op: SwiftPM writes its own module map
        default:
            unsupported(key, subject, sink)
        }
    }
}

struct ConsumerRequest {
    let target: String
    let subspecs: [String]
}

enum ConsumerParser {
    static let maxConsumers = 20

    static func parse(_ data: Data, sink: DiagnosticSink) -> [ConsumerRequest] {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              obj.keys.allSatisfy({ $0 == "consumers" }),
              let list = obj["consumers"] as? [Any] else {
            sink.blocker("E_CONSUMER_INVALID", "consumers", "top level must be {\"consumers\": [...]} and nothing else")
            return []
        }
        if list.count > maxConsumers {
            sink.blocker("E_CONSUMER_INVALID", "consumers", "more than \(maxConsumers) consumers")
            return []
        }
        var result: [ConsumerRequest] = []
        var names = Set<String>()
        for (i, e) in list.enumerated() {
            let subject = "consumers[\(i)]"
            guard let c = e as? [String: Any], c.keys.allSatisfy({ $0 == "target" || $0 == "subspecs" }),
                  let t = c["target"] as? String, PathRules.isSafeToken(t, max: 64) && !t.contains("."),
                  let subs = (c["subspecs"] ?? [Any]()) as? [Any] else {
                sink.blocker("E_CONSUMER_INVALID", subject, "needs 'target' ([A-Za-z0-9_-]) and optional 'subspecs' array only")
                continue
            }
            var ss: [String] = []
            var ok = true
            for s in subs {
                if let str = s as? String, PathRules.isSpecName(str) {
                    ss.append(str)
                } else { ok = false }
            }
            if !ok {
                sink.blocker("E_CONSUMER_INVALID", subject, "'subspecs' must be strings like \"UI\"")
                continue
            }
            if !names.insert(t).inserted {
                sink.blocker("E_CONSUMER_INVALID", subject, "duplicate target '\(t)'")
                continue
            }
            result.append(ConsumerRequest(target: t, subspecs: ss))
        }
        return result.sorted { $0.target < $1.target }
    }
}
