import Foundation

struct SpecNode {
    var name: String
    var parent: String?
    var sourceFiles: [String] = []
    var resources: [String] = []
    var dependencies: [String] = []   // normalized same-pod full names
}

struct ParsedPod {
    var name: String
    var version: String
    var ios: String?
    var defaultSubspecs: [String]?    // nil = attribute absent; [] = explicit :none
    var nodes: [String: SpecNode] = [:]
    var topLevel: [String] = []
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
        guard let name = d["name"] as? String, PathRules.isIdentifier(name) else {
            sink.blocker("E_MODULE_NAME", "name", "root 'name' is missing or is not a valid Swift identifier")
            return nil
        }
        guard let version = d["version"] as? String, PathRules.isSafeToken(version, max: 40) else {
            sink.blocker("E_SPEC_INVALID", "version", "root 'version' must be a string of [A-Za-z0-9._+-]")
            return nil
        }
        var pod = ParsedPod(name: name, version: version)
        parseNode(d, full: name, parent: nil, pod: &pod, sink: sink)
        if pod.ios == nil {
            sink.blocker("E_PLATFORM_UNSUPPORTED", "platforms", "root spec must declare platforms.ios")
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

    static func unsupported(_ key: String, _ subject: String, _ sink: DiagnosticSink) {
        let code: String
        switch key {
        case "prepare_command": code = "E_PREPARE_COMMAND"
        case "script_phase", "script_phases": code = "E_SCRIPT_PHASE"
        case "vendored_frameworks", "vendored_libraries": code = "E_VENDORED_BINARY"
        case "xcconfig", "pod_target_xcconfig", "user_target_xcconfig": code = "E_CUSTOM_XCCONFIG"
        case "public_header_files", "private_header_files", "project_header_files",
             "header_dir", "header_mappings_dir", "module_map":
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

    static func parseNode(_ d: [String: Any], full: String, parent: String?,
                          pod: inout ParsedPod, sink: DiagnosticSink) {
        var node = SpecNode(name: full, parent: parent)
        let isRoot = parent == nil
        var seenChildren = Set<String>()

        for key in d.keys.sorted() {
            guard let v = d[key] else { continue }
            let subject = "\(full).\(key)"
            if key == "name" || key == "version" || metadataKeys.contains(key) { continue }
            switch key {
            case "source_files":
                if let l = stringList(v, subject: subject, sink: sink) { node.sourceFiles = l }
            case "resources":
                if let l = stringList(v, subject: subject, sink: sink) { node.resources = l }
            case "dependencies":
                guard let deps = v as? [String: Any] else {
                    sink.blocker("E_SPEC_INVALID", subject, "must be an object of name -> requirements")
                    continue
                }
                for dn in deps.keys.sorted() {
                    guard PathRules.isSpecName(dn) else {
                        sink.blocker("E_EXTERNAL_DEPENDENCY", subject, "unsupported dependency name")
                        continue
                    }
                    if dn == pod.name {
                        sink.blocker("E_INTERNAL_REQUIREMENT", "\(full).dependencies.\(dn)",
                                     "a same-pod dependency on the root is not supported")
                    } else if dn.hasPrefix(pod.name + "/") {
                        node.dependencies.append(dn)
                        guard let reqs = deps[dn] as? [String],
                              reqs.isEmpty || reqs == ["= \(pod.version)"] else {
                            sink.blocker("E_INTERNAL_REQUIREMENT", "\(full).dependencies.\(dn)",
                                         "only [] or an exact requirement equal to the root version is supported")
                            continue
                        }
                    } else {
                        sink.blocker("E_EXTERNAL_DEPENDENCY", "\(full).dependencies.\(dn)",
                                     "dependency '\(dn)' is outside this pod and no mapping is implemented")
                    }
                }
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
                    guard let sd = e as? [String: Any], let sn = sd["name"] as? String, PathRules.isIdentifier(sn) else {
                        sink.blocker("E_SPEC_INVALID", subject, "each subspec needs an identifier 'name'")
                        continue
                    }
                    let child = full + "/" + sn
                    if !seenChildren.insert(child).inserted {
                        sink.blocker("E_SPEC_INVALID", child, "duplicate subspec name")
                        continue
                    }
                    if isRoot { pod.topLevel.append(child) }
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
                for pk in p.keys.sorted() where pk != "ios" {
                    sink.blocker("E_PLATFORM_UNSUPPORTED", "platforms.\(pk)", "only platforms.ios is supported")
                }
                if let iv = p["ios"] {
                    if let s = iv as? String, PathRules.isDeploymentVersion(s) {
                        pod.ios = s
                    } else {
                        sink.blocker("E_SPEC_INVALID", "platforms.ios", "must be a version string like \"15.0\"")
                    }
                }
            case "swift_version", "swift_versions":
                sink.warning("W_SWIFT_VERSION_NOT_ENFORCED", subject, "swift version declaration is not enforced in the manifest")
            case "static_framework":
                sink.warning("W_STATIC_FRAMEWORK_IGNORED", subject, "static_framework is not carried over")
            case "requires_arc":
                if (v as? Bool) != true {
                    sink.blocker("E_SPEC_UNSUPPORTED_ATTRIBUTE", subject, "only requires_arc: true is supported")
                }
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
