import Foundation

struct SpecNode {
    var name: String
    var parent: String?
    var sourceFiles: [String] = []
    var excludeFiles: [String] = []
    var resources: [String] = []
    var resourceBundles: [String: [String]] = [:]
    var frameworks: [String] = []
    var libraries: [String] = []
    var dependencies: [String] = []   // normalized same-pod full names

    /// Content that only compiles into the module when this spec itself is selected.
    var hasOwnContent: Bool {
        !sourceFiles.isEmpty || !resources.isEmpty || !resourceBundles.isEmpty || !dependencies.isEmpty
    }
}

struct ParsedPod {
    var name: String
    var version: String
    var module: String
    var platforms: [String: String] = [:]   // canonical podspec key ("ios", "osx", ...) -> version
    var defaultSubspecs: [String]?    // nil = attribute absent; [] = explicit :none
    var nodes: [String: SpecNode] = [:]
    var topLevel: [String] = []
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
}

enum SpecParser {
    static let metadataKeys: Set<String> = [
        "summary", "description", "homepage", "license", "authors", "author", "source",
        "social_media_url", "documentation_url", "screenshots", "readme", "changelog",
        "cocoapods_version", "deprecated", "deprecated_in_favor_of",
    ]
    static let maxSubspecs = 100
    static let platformKeys: Set<String> = ["ios", "osx", "macos", "tvos", "watchos", "visionos"]

    static func parse(_ d: [String: Any], sink: DiagnosticSink) -> ParsedPod? {
        guard let name = d["name"] as? String, PathRules.isPodName(name) else {
            sink.blocker("E_SPEC_INVALID", "name", "root 'name' is missing or is not made of [A-Za-z0-9._+-]")
            return nil
        }
        guard let version = d["version"] as? String, PathRules.isSafeToken(version, max: 40) else {
            sink.blocker("E_SPEC_INVALID", "version", "root 'version' must be a string of [A-Za-z0-9._+-]")
            return nil
        }
        let module: String
        if let declared = d["module_name"] {
            guard let s = declared as? String, PathRules.isIdentifier(s) else {
                sink.blocker("E_MODULE_NAME", "module_name", "module_name must be a valid Swift identifier")
                return nil
            }
            module = s
        } else {
            module = PathRules.c99Identifier(name)
            guard PathRules.isIdentifier(module) else {
                sink.blocker("E_MODULE_NAME", "name", "no valid Swift module name can be derived from '\(name)'")
                return nil
            }
        }
        var pod = ParsedPod(name: name, version: version, module: module)
        parseNode(d, full: name, parent: nil, pod: &pod, sink: sink)
        if pod.platforms.isEmpty {
            sink.blocker("E_PLATFORM_UNSUPPORTED", "platforms",
                         "root spec must declare at least one platform with a deployment target")
        }
        return pod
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
        case "vendored_frameworks", "vendored_libraries": code = "E_VENDORED_BINARY"
        case "xcconfig", "pod_target_xcconfig", "user_target_xcconfig": code = "E_CUSTOM_XCCONFIG"
        case "public_header_files", "private_header_files", "project_header_files",
             "header_dir", "header_mappings_dir", "module_map", "prefix_header_file", "prefix_header_contents":
            code = "E_OBJC_HEADERS"
        default:
            if platformKeys.contains(key) {
                sink.blocker("E_PLATFORM_OVERRIDE", subject, "platform-scoped attribute block '\(key)' is not supported")
                return
            }
            code = "E_SPEC_UNSUPPORTED_ATTRIBUTE"
        }
        sink.blocker(code, subject, "attribute '\(key)' is not supported")
    }

    static func parseDependencies(_ v: Any, node: inout SpecNode, subject: String,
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
            if dn == pod.name {
                sink.blocker("E_INTERNAL_REQUIREMENT", depSubject, "a same-pod dependency on the root is not supported")
            } else if dn.hasPrefix(pod.name + "/") {
                guard parts.count == 2 else {
                    sink.blocker("E_NESTED_SUBSPECS", depSubject, "dependency on a nested subspec is not modeled")
                    continue
                }
                node.dependencies.append(dn)
                guard let reqs = deps[dn] as? [String],
                      reqs.isEmpty || isExactSelfRequirement(reqs, version: pod.version) else {
                    sink.blocker("E_INTERNAL_REQUIREMENT", depSubject,
                                 "only [] or an exact requirement equal to the root version is supported")
                    continue
                }
            } else {
                sink.blocker("E_EXTERNAL_DEPENDENCY", depSubject,
                             "dependency '\(dn)' is outside this pod and no mapping is implemented")
            }
        }
    }

    static func parseNode(_ d: [String: Any], full: String, parent: String?,
                          pod: inout ParsedPod, sink: DiagnosticSink) {
        var node = SpecNode(name: full, parent: parent)
        let isRoot = parent == nil
        var seenChildren = Set<String>()

        for key in d.keys.sorted() {
            guard let v = d[key] else { continue }
            let subject = "\(full).\(key)"
            if key == "name" || key == "version" || metadataKeys.contains(key) { continue }
            if isRoot && key == "module_name" { continue }   // read by parse(_:sink:)
            switch key {
            case "source_files":
                if let l = stringList(v, subject: subject, sink: sink) { node.sourceFiles = l }
            case "exclude_files":
                if let l = stringList(v, subject: subject, sink: sink) { node.excludeFiles = l }
            case "resources":
                if let l = stringList(v, subject: subject, sink: sink) { node.resources = l }
            case "resource_bundles":
                guard let bundles = v as? [String: Any] else {
                    sink.blocker("E_SPEC_INVALID", subject, "must be an object of bundle name -> patterns")
                    continue
                }
                for bundle in bundles.keys.sorted() {
                    guard PathRules.isPodName(bundle) else {
                        sink.blocker("E_SPEC_INVALID", subject, "resource bundle names must be made of [A-Za-z0-9._+-]")
                        continue
                    }
                    if let l = stringList(bundles[bundle] ?? NSNull(), subject: "\(subject).\(bundle)", sink: sink) {
                        node.resourceBundles[bundle] = l
                    }
                }
            case "frameworks":
                guard let l = stringList(v, subject: subject, sink: sink) else { continue }
                guard l.allSatisfy(PathRules.isIdentifier) else {
                    sink.blocker("E_SPEC_INVALID", subject, "framework names must be identifiers such as \"UIKit\"")
                    continue
                }
                node.frameworks = l
            case "libraries":
                guard let l = stringList(v, subject: subject, sink: sink) else { continue }
                guard l.allSatisfy({ PathRules.isPodName($0) }) else {
                    sink.blocker("E_SPEC_INVALID", subject, "library names must be made of [A-Za-z0-9._+-], such as \"z\"")
                    continue
                }
                node.libraries = l
            case "dependencies":
                parseDependencies(v, node: &node, subject: subject, pod: pod, sink: sink)
            case "subspecs":
                guard isRoot else {
                    sink.blocker("E_NESTED_SUBSPECS", subject, "nested implicit subspec selections are not modeled")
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
                    pod.topLevel.append(child)
                    parseNode(sd, full: child, parent: full, pod: &pod, sink: sink)
                }
            case "default_subspecs":
                guard isRoot else { unsupported(key, subject, sink); continue }
                if let l = stringList(v, subject: subject, sink: sink) {
                    let pn = pod.name
                    guard l.allSatisfy({ PathRules.isSpecName($0) }) else {
                        sink.blocker("E_UNKNOWN_SUBSPEC", subject, "invalid default subspec name")
                        continue
                    }
                    pod.defaultSubspecs = (l == ["none"]) ? [] : l.map {
                        ($0 == pn || $0.hasPrefix(pn + "/")) ? $0 : pn + "/" + $0
                    }
                }
            case "platforms":
                guard let p = v as? [String: Any] else {
                    sink.blocker("E_SPEC_INVALID", subject, "must be an object")
                    continue
                }
                if !isRoot {
                    sink.blocker("E_PLATFORM_OVERRIDE", subject, "subspecs must not override platforms")
                    continue
                }
                for pk in p.keys.sorted() {
                    guard let canonical = PlatformMap.canonical(pk) else {
                        sink.blocker("E_PLATFORM_UNSUPPORTED", "platforms.\(pk)", "platform '\(pk)' has no SwiftPM mapping")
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
            case "swift_version", "swift_versions":
                sink.warning("W_SWIFT_VERSION_NOT_ENFORCED", subject, "swift version declaration is not enforced in the manifest")
            case "static_framework":
                sink.warning("W_STATIC_FRAMEWORK_IGNORED", subject, "static_framework is not carried over")
            case "preserve_paths":
                sink.warning("W_PRESERVE_PATHS_IGNORED", subject, "preserve_paths only keeps files in the Pods checkout; nothing is staged for them")
            case "testspecs":
                sink.warning("W_TEST_SPECS_IGNORED", subject, "test specs are not converted; only the library module is staged")
            case "appspecs":
                sink.warning("W_APP_SPECS_IGNORED", subject, "app specs are not converted; only the library module is staged")
            case "requires_arc":
                if (v as? Bool) != true {
                    sink.blocker("E_SPEC_UNSUPPORTED_ATTRIBUTE", subject, "only requires_arc: true is supported")
                }
            case "prefix_header_file" where (v as? Bool) == false:
                continue   // "no prefix header" is a no-op for a Swift module
            default:
                unsupported(key, subject, sink)
            }
        }
        pod.nodes[full] = node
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
