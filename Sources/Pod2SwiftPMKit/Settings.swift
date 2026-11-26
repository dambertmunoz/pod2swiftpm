import Foundation

/// Maps the build-setting attributes CocoaPods accepts (pod_target_xcconfig, xcconfig,
/// compiler_flags, swift_versions) onto what a SwiftPM manifest can express. Anything that
/// cannot be expressed faithfully is a blocker that names the exact setting or flag.
enum BuildSettings {
    /// Settings that the consuming project or SwiftPM itself decides; dropping them changes
    /// optimisation, warnings or packaging, never what the module contains.
    static let ignorableKeys: Set<String> = [
        "DEFINES_MODULE", "CLANG_ENABLE_MODULES", "APPLICATION_EXTENSION_API_ONLY", "ENABLE_BITCODE",
        "SWIFT_OPTIMIZATION_LEVEL", "SWIFT_COMPILATION_MODE", "GCC_OPTIMIZATION_LEVEL",
        "SWIFT_INSTALL_OBJC_HEADER", "BUILD_LIBRARY_FOR_DISTRIBUTION", "SKIP_INSTALL", "ENABLE_TESTABILITY",
        "WARNING_CFLAGS", "SWIFT_SUPPRESS_WARNINGS", "GCC_TREAT_WARNINGS_AS_ERRORS",
        "SWIFT_TREAT_WARNINGS_AS_ERRORS", "ONLY_ACTIVE_ARCH", "DEBUG_INFORMATION_FORMAT",
        "IPHONEOS_DEPLOYMENT_TARGET", "MACOSX_DEPLOYMENT_TARGET", "TVOS_DEPLOYMENT_TARGET",
        "WATCHOS_DEPLOYMENT_TARGET", "XROS_DEPLOYMENT_TARGET", "VALID_ARCHS", "EXCLUDED_ARCHS",
        "CODE_SIGNING_ALLOWED", "CODE_SIGN_IDENTITY", "CODE_SIGNING_REQUIRED",
        // Packaging, runtime search paths and app-level choices that never change the module.
        "LD_RUNPATH_SEARCH_PATHS", "COMBINE_HIDPI_IMAGES", "ALWAYS_SEARCH_USER_PATHS", "USE_HEADERMAP",
        "STRIP_INSTALLED_PRODUCT", "COPY_PHASE_STRIP", "STRIP_STYLE", "DEAD_CODE_STRIPPING",
        "GCC_GENERATE_DEBUGGING_SYMBOLS", "ENABLE_STRICT_OBJC_MSGSEND", "GCC_NO_COMMON_BLOCKS",
        "MTL_ENABLE_DEBUG_INFO", "VALIDATE_PRODUCT", "SUPPORTS_MACCATALYST", "TARGETED_DEVICE_FAMILY",
        "SWIFT_STRICT_CONCURRENCY", "CLANG_ENABLE_OBJC_WEAK", "INFOPLIST_FILE", "PRODUCT_BUNDLE_IDENTIFIER",
        "ENABLE_USER_SCRIPT_SANDBOXING", "CLANG_MODULES_AUTOLINK", "SWIFT_EMIT_LOC_STRINGS",
    ]
    static let ignorablePrefixes = ["CLANG_WARN_", "GCC_WARN_", "CLANG_ANALYZER_"]

    /// SDK families per platform. SwiftPM conditions name platforms, not SDKs, so an [sdk=...]
    /// qualifier converts only when it covers every SDK of its platform (device and simulator).
    static let sdkFamilies: [(sdk: String, platform: String)] = [
        ("iphoneos", "ios"), ("iphonesimulator", "ios"), ("macosx", "osx"), ("appletvos", "tvos"),
        ("appletvsimulator", "tvos"), ("watchos", "watchos"), ("watchsimulator", "watchos"),
        ("xros", "visionos"), ("xrsimulator", "visionos"),
    ]

    /// `.partial(p)`: only the device or only the simulator SDK of platform `p`.
    enum SDKMatch: Equatable { case platform(String), partial(String), unknown }

    static func platform(forSDK pattern: String) -> SDKMatch {
        // A versioned SDK name ("iphoneos17.0") cannot be a condition, but still names a platform.
        let prefix = (pattern.hasSuffix("*") ? String(pattern.dropLast()) : pattern).lowercased()
        let matched = sdkFamilies.filter { pattern.hasSuffix("*") ? $0.sdk.hasPrefix(prefix) : prefix.hasPrefix($0.sdk) }
        let platforms = Set(matched.map { $0.platform })
        guard platforms.count == 1, let p = platforms.first else { return .unknown }
        guard pattern.hasSuffix("*") else { return .partial(p) }
        let all = sdkFamilies.filter { $0.platform == p }
        return matched.count == all.count ? .platform(p) : .partial(p)
    }

    /// The platform named by a key's [sdk=...] qualifier, whether or not it is expressible.
    static func sdkPlatform(ofKey raw: String) -> String? {
        guard let r = raw.range(of: "[sdk=") else { return nil }
        let rest = raw[r.upperBound...]
        guard let close = rest.firstIndex(of: "]") else { return nil }
        switch platform(forSDK: String(rest[..<close])) {
        case .platform(let p), .partial(let p): return p
        case .unknown: return nil
        }
    }

    static func isIgnorable(_ key: String) -> Bool {
        ignorableKeys.contains(key) || ignorablePrefixes.contains { key.hasPrefix($0) }
    }

    /// Splits a build-setting value into words, honoring double and single quotes.
    static func words(_ value: String) -> [String]? {
        var out: [String] = []
        var current = ""
        var quote: Character?
        var inWord = false
        for c in value {
            if let q = quote {
                if c == q { quote = nil } else { current.append(c) }
            } else if c == "\"" || c == "'" {
                quote = c
                inWord = true
            } else if c == " " || c == "\t" {
                if inWord { out.append(current); current = ""; inWord = false }
            } else {
                current.append(c)
                inWord = true
            }
        }
        guard quote == nil else { return nil }
        if inWord { out.append(current) }
        return out
    }

    /// `$(PODS_TARGET_SRCROOT)/Sources` -> "Sources"; the pod root itself -> "". Nil for
    /// anything else (other variables, absolute paths, escapes outside the pod).
    static func podRelativeSearchPath(_ word: String) -> (path: String, recursive: Bool)? {
        var w = word
        var recursive = false
        if w.hasSuffix("/**") { w.removeLast(3); recursive = true }
        for variable in ["$(PODS_TARGET_SRCROOT)", "${PODS_TARGET_SRCROOT}"] where w.hasPrefix(variable) {
            var rest = String(w.dropFirst(variable.count))
            if rest.isEmpty { return ("", recursive) }
            guard rest.hasPrefix("/") else { return nil }
            rest.removeFirst()
            while rest.hasSuffix("/") { rest.removeLast() }
            if rest.isEmpty || rest == "." { return ("", recursive) }
            guard case .success(let segs) = PathRules.parse(rest, allowGlob: false),
                  segs.allSatisfy({ if case .literal = $0 { return true } else { return false } }) else { return nil }
            return (rest, recursive)
        }
        return nil
    }

    static let cxxStandards: [String: String] = [
        "c++98": "cxx98", "gnu++98": "gnucxx98", "c++0x": "cxx11", "gnu++0x": "gnucxx11",
        "c++11": "cxx11", "gnu++11": "gnucxx11", "c++14": "cxx14", "gnu++14": "gnucxx14",
        "c++17": "cxx17", "gnu++17": "gnucxx17", "c++20": "cxx20", "gnu++20": "gnucxx20",
    ]
    static let cStandards: [String: String] = [
        "c89": "c89", "gnu89": "gnu89", "c99": "c99", "gnu99": "gnu99", "c11": "c11", "gnu11": "gnu11",
    ]

    /// "5.0" -> "5", "4.2" -> "4.2", "6" -> "6". Older or unknown versions return nil.
    static func swiftLanguageMode(_ s: String) -> String? {
        let parts = s.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.count <= 3, parts.allSatisfy({ !$0.isEmpty && Int($0) != nil }),
              let major = Int(parts[0]) else { return nil }
        switch major {
        case 4: return parts.count > 1 && parts[1] == "2" ? "4.2" : "4"
        case 5: return "5"
        case 6: return "6"
        default: return nil
        }
    }

    /// `1.2.0`, or a string literal such as `"1.2.0"` or `@"1.2.0"` (an Objective-C string).
    static func isDefineValue(_ s: String) -> Bool {
        func plain(_ v: Substring) -> Bool {
            !v.isEmpty && v.count <= 64 && v.unicodeScalars.allSatisfy {
                PathRules.isAlnum($0.value) || $0 == "_" || $0 == "." || $0 == "-" || $0 == "+"
            }
        }
        if plain(s[...]) { return true }
        var inner = s[...]
        if inner.hasPrefix("@") { inner = inner.dropFirst() }
        guard inner.count >= 3, inner.hasPrefix("\""), inner.hasSuffix("\"") else { return false }
        return plain(inner.dropFirst().dropLast())
    }

    /// `KEY`, `KEY[config=Debug]`, `KEY[sdk=iphoneos*]` or both qualifiers.
    static func splitKey(_ raw: String) -> (key: String, configuration: String?, platform: String?)? {
        guard let open = raw.firstIndex(of: "[") else {
            return PathRules.isSafeToken(raw) ? (raw, nil, nil) : nil
        }
        let key = String(raw[..<open])
        guard PathRules.isSafeToken(key), raw.hasSuffix("]") else { return nil }
        var configuration: String?, platform: String?
        let qualifiers = raw[open...].dropFirst().dropLast().components(separatedBy: "][")
        for q in qualifiers {
            let kv = q.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { return nil }
            switch kv[0] {
            case "config":
                switch kv[1].lowercased() {
                case "debug": configuration = "debug"
                case "release": configuration = "release"
                default: return nil   // custom configurations have no SwiftPM condition
                }
            case "sdk":
                guard case .platform(let p) = BuildSettings.platform(forSDK: kv[1]) else { return nil }
                platform = p
            default:
                return nil
            }
        }
        return (key, configuration, platform)
    }

    static func xcconfig(_ dict: [String: Any], subject: String, scope: Scope, node: inout SpecNode,
                         pod: ParsedPod, sink: DiagnosticSink) {
        for rawKey in dict.keys.sorted() {
            let s = "\(subject).\(PathRules.printableToken(rawKey))"
            guard let value = dict[rawKey] as? String else {
                sink.blocker("E_SPEC_INVALID", s, "build setting values must be strings")
                continue
            }
            // Settings SwiftPM or the app decide are dropped whatever their qualifiers say.
            let baseKey = String(rawKey.prefix { $0 != "[" })
            if isIgnorable(baseKey) {
                sink.warning("W_XCCONFIG_IGNORED", s, "'\(PathRules.printableToken(baseKey))' is decided by the consuming project or SwiftPM and is not carried over")
                continue
            }
            // A qualifier for a platform the package does not build for never applies.
            if let p = sdkPlatform(ofKey: rawKey), pod.platforms[p] == nil {
                sink.warning("W_XCCONFIG_IGNORED", s, "the pod does not declare that platform; it never applies")
                continue
            }
            guard let (key, configuration, sdkPlatform) = splitKey(rawKey) else {
                sink.blocker("E_CUSTOM_XCCONFIG", s,
                             "only [config=Debug|Release] and [sdk=...*] covering a whole platform (device and simulator) can be expressed in SwiftPM")
                continue
            }
            // Combine the platform block (if any) with an [sdk=...] qualifier.
            var platform = scope.platform
            if let sdkPlatform {
                if let p = platform, p != sdkPlatform {
                    sink.warning("W_XCCONFIG_IGNORED", s, "the [sdk=...] qualifier contradicts its platform block; it never applies")
                    continue
                }
                guard pod.platforms[sdkPlatform] != nil else {
                    sink.warning("W_XCCONFIG_IGNORED", s, "the pod does not declare that platform; it never applies")
                    continue
                }
                platform = pod.platforms.count == 1 ? nil : sdkPlatform
            }
            if key == "HEADER_SEARCH_PATHS" || key == "USER_HEADER_SEARCH_PATHS" {
                // Paths inside the pod keep working: files are staged with their relative paths.
                guard let ws = words(value) else { refuse(s, value, sink); continue }
                for w in ws where w != "$(inherited)" && w != "${inherited}" {
                    guard let (path, recursive) = podRelativeSearchPath(w) else {
                        sink.blocker("E_CUSTOM_XCCONFIG", s,
                                     "only search paths under $(PODS_TARGET_SRCROOT) can be expressed in SwiftPM; this one uses another build variable or leaves the pod")
                        continue
                    }
                    if recursive {
                        sink.warning("W_HEADER_SEARCH_NOT_RECURSIVE", s,
                                     "SwiftPM search paths are not recursive; '\(path.isEmpty ? "." : path)' is added without its subfolders")
                    }
                    node.headerSearchPaths.append(LinkItem(name: path, platform: platform, configuration: configuration))
                }
                continue
            }
            var tokens = value.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                .filter { $0 != "$(inherited)" && $0 != "${inherited}" }
            var quotedValues = false
            if key == "GCC_PREPROCESSOR_DEFINITIONS" {
                // NAME=\@\"1.0\" is an escaped Objective-C string literal: NAME=@"1.0". Each value
                // is still checked by isDefineValue below.
                tokens = tokens.map { $0.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\@", with: "@") }
                quotedValues = !tokens.contains { $0.contains("\\") }
            }
            if key == "LIBRARY_SEARCH_PATHS", !tokens.isEmpty, tokens.allSatisfy({ $0.contains("/usr/lib/swift") }) {
                sink.warning("W_XCCONFIG_IGNORED", s, "Swift runtime library paths are added by Xcode for Swift packages")
                continue
            }
            if tokens.contains(where: { $0.contains("$(") || $0.contains("${") || (!quotedValues && $0.contains("\"")) || $0.contains("'") }) {
                sink.blocker("E_CUSTOM_XCCONFIG", s, "values that reference build variables or use quoting cannot be expressed in SwiftPM")
                continue
            }
            func define(_ name: String, _ value: String?, swift: Bool) -> Bool {
                guard PathRules.isIdentifier(name), value.map(isDefineValue) ?? true, !(swift && value != nil) else { return false }
                let item = DefineItem(name: name, value: value, platform: platform, configuration: configuration)
                if swift { node.swiftDefines.append(item) } else { node.cDefines.append(item) }
                return true
            }
            switch key {
            case "OTHER_SWIFT_FLAGS", "OTHER_CFLAGS", "OTHER_CPLUSPLUSFLAGS":
                let swift = key == "OTHER_SWIFT_FLAGS"
                var i = 0
                while i < tokens.count {
                    let t = tokens[i]
                    if t == "-D", i + 1 < tokens.count {
                        let (n, val) = splitDefine(tokens[i + 1])
                        if !define(n, val, swift: swift) { refuse(s, tokens[i + 1], sink) }
                        i += 2
                        continue
                    }
                    if t.hasPrefix("-D") && t.count > 2 {
                        let (n, val) = splitDefine(String(t.dropFirst(2)))
                        if !define(n, val, swift: swift) { refuse(s, t, sink) }
                    } else if !swift && (t == "-w" || t.hasPrefix("-W")) {
                        sink.warning("W_XCCONFIG_IGNORED", s, "warning flag '\(PathRules.printableToken(t))' is not carried over")
                    } else {
                        refuse(s, t, sink)
                    }
                    i += 1
                }
            case "SWIFT_ACTIVE_COMPILATION_CONDITIONS":
                for t in tokens where !define(t, nil, swift: true) { refuse(s, t, sink) }
            case "GCC_PREPROCESSOR_DEFINITIONS":
                for t in tokens {
                    let (n, val) = splitDefine(t)
                    if !define(n, val, swift: false) { refuse(s, t, sink) }
                }
            case "OTHER_LDFLAGS":
                var i = 0
                while i < tokens.count {
                    let t = tokens[i]
                    if (t == "-framework" || t == "-weak_framework"), i + 1 < tokens.count, PathRules.isIdentifier(tokens[i + 1]) {
                        if t == "-weak_framework" {
                            sink.warning("W_WEAK_FRAMEWORK_LINKED", s, "SwiftPM cannot weak-link; \(tokens[i + 1]) will be linked normally")
                        }
                        node.frameworks.append(LinkItem(name: tokens[i + 1], platform: platform, configuration: configuration))
                        i += 2
                        continue
                    }
                    if t == "-l", i + 1 < tokens.count, PathRules.isPodName(tokens[i + 1]) {
                        node.libraries.append(LinkItem(name: tokens[i + 1], platform: platform, configuration: configuration))
                        i += 2
                        continue
                    }
                    if t.hasPrefix("-l") && t.count > 2 && PathRules.isPodName(String(t.dropFirst(2))) {
                        node.libraries.append(LinkItem(name: String(t.dropFirst(2)), platform: platform, configuration: configuration))
                    } else if t == "-ObjC" || t == "-all_load" {
                        sink.warning("W_XCCONFIG_IGNORED", s, "'\(t)' is not needed: SwiftPM links package code as object files")
                    } else {
                        refuse(s, t, sink)
                    }
                    i += 1
                }
            case "SWIFT_VERSION":
                for t in tokens {
                    if let mode = swiftLanguageMode(t) { node.swiftVersions.append(mode) } else { refuse(s, t, sink) }
                }
            case "CLANG_CXX_LANGUAGE_STANDARD", "GCC_C_LANGUAGE_STANDARD":
                let table = key == "CLANG_CXX_LANGUAGE_STANDARD" ? cxxStandards : cStandards
                guard tokens.count == 1 else { refuse(s, value, sink); continue }
                if tokens[0] == "compiler-default" { continue }
                guard let standard = table[tokens[0].lowercased()], platform == nil, configuration == nil else {
                    refuse(s, tokens[0], sink)
                    continue
                }
                if key == "CLANG_CXX_LANGUAGE_STANDARD" { node.cxxLanguageStandard = standard } else { node.cLanguageStandard = standard }
            case "CLANG_CXX_LIBRARY":
                if tokens == ["libc++"] || tokens == ["compiler-default"] {
                    sink.warning("W_XCCONFIG_IGNORED", s, "SwiftPM always uses libc++")
                } else {
                    refuse(s, value, sink)
                }
            case "CLANG_ENABLE_OBJC_ARC":
                if tokens != ["YES"] {
                    sink.blocker("E_CUSTOM_XCCONFIG", s, "SwiftPM always compiles Objective-C with ARC")
                }
            default:
                sink.blocker("E_CUSTOM_XCCONFIG", s, "build setting '\(key)' has no SwiftPM mapping")
            }
        }
    }

    /// compiler_flags apply to a spec's non-Swift files in CocoaPods.
    static func compilerFlags(_ flags: [String], subject: String, scope: Scope, node: inout SpecNode,
                              sink: DiagnosticSink) {
        let tokens = flags.flatMap { $0.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init) }
        var i = 0
        while i < tokens.count {
            let t = tokens[i]
            var raw: String?
            if t == "-D", i + 1 < tokens.count {
                raw = tokens[i + 1]
                i += 1
            } else if t.hasPrefix("-D") && t.count > 2 {
                raw = String(t.dropFirst(2))
            }
            if let raw {
                let (n, v) = splitDefine(raw)
                if PathRules.isIdentifier(n) && (v.map(isDefineValue) ?? true) {
                    node.cDefines.append(DefineItem(name: n, value: v, platform: scope.platform, configuration: nil))
                } else {
                    refuse(subject, raw, sink)
                }
            } else if t == "-fobjc-arc" || t == "-fmodules" {
                // Already SwiftPM's behaviour.
            } else if t == "-w" || t.hasPrefix("-W") {
                sink.warning("W_COMPILER_FLAG_IGNORED", subject, "warning flag '\(PathRules.printableToken(t))' is not carried over")
            } else if t == "-fno-objc-arc" {
                sink.blocker("E_SPEC_UNSUPPORTED_ATTRIBUTE", subject, "SwiftPM compiles every Objective-C file with ARC; '-fno-objc-arc' cannot be expressed")
            } else {
                sink.blocker("E_SPEC_UNSUPPORTED_ATTRIBUTE", subject,
                             "compiler flag '\(PathRules.printable(t))' has no SwiftPM mapping (only -DNAME[=VALUE] and warning flags)")
            }
            i += 1
        }
    }

    static func splitDefine(_ s: String) -> (String, String?) {
        let kv = s.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        return (kv[0], kv.count == 2 ? kv[1] : nil)
    }

    private static func refuse(_ subject: String, _ token: String, _ sink: DiagnosticSink) {
        sink.blocker("E_CUSTOM_XCCONFIG", subject, "'\(PathRules.printable(token))' cannot be expressed in SwiftPM")
    }
}
