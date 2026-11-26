import Foundation

public enum Severity: String, Codable, Sendable {
    case blocker
    case warning
}

public struct Diagnostic: Codable, Equatable, Sendable {
    public let severity: Severity
    public let code: String
    public let subject: String
    public let message: String
    public let remediation: String
}

public enum Pod2SwiftPMError: Error, CustomStringConvertible {
    case input(String)
    case output(String)

    public var description: String {
        switch self {
        case .input(let m): return "input error: \(m)"
        case .output(let m): return "output error: \(m)"
        }
    }
}

final class DiagnosticSink {
    private(set) var items: [Diagnostic] = []

    func add(_ severity: Severity, _ code: String, _ subject: String, _ message: String) {
        let d = Diagnostic(severity: severity, code: code, subject: subject,
                           message: message, remediation: Remediation.text(for: code))
        if !items.contains(d) { items.append(d) }
    }

    func blocker(_ code: String, _ subject: String, _ message: String) {
        add(.blocker, code, subject, message)
    }

    func warning(_ code: String, _ subject: String, _ message: String) {
        add(.warning, code, subject, message)
    }

    var hasBlockers: Bool { items.contains { $0.severity == .blocker } }

    var sorted: [Diagnostic] {
        items.sorted { a, b in
            (a.severity == .blocker ? 0 : 1, a.code, a.subject, a.message)
                < (b.severity == .blocker ? 0 : 1, b.code, b.subject, b.message)
        }
    }
}

enum Remediation {
    static func text(for code: String) -> String {
        switch code {
        case "E_SPEC_INVALID":
            return "Fix the podspec JSON so the field has the documented type, then re-run."
        case "E_MODULE_NAME":
            return "Set module_name to a valid Swift identifier ([A-Za-z_][A-Za-z0-9_]*), or rename the pod so one can be derived."
        case "E_SPEC_UNSUPPORTED_ATTRIBUTE":
            return "Remove the attribute if it is irrelevant, or migrate this pod by hand; pod2swiftpm only models a Swift-only subset."
        case "E_PREPARE_COMMAND":
            return "prepare_command runs arbitrary shell and is never executed. For trusted code only, arrange an independently reviewed preparation step and migrate the produced files explicitly."
        case "E_SCRIPT_PHASE":
            return "Script phases are never executed or translated. Replace them with an explicit, reviewed build step outside this tool."
        case "E_VENDORED_BINARY":
            return "Vendored binaries are out of scope. Package them yourself as a binaryTarget after review."
        case "E_CUSTOM_XCCONFIG":
            return "Custom xcconfig has no faithful SwiftPM equivalent here. Move the settings into the consuming project or use unsafeFlags manually after review."
        case "E_OBJC_HEADERS":
            return "Header/module-map attributes imply ObjC/C/C++ content. This tool is Swift-only; migrate this pod by hand."
        case "E_PLATFORM_OVERRIDE":
            return "Declare platforms once on the root spec and remove per-subspec platforms and platform-scoped blocks (ios/osx/tvos/watchos/visionos), or migrate those variants by hand."
        case "E_PLATFORM_UNSUPPORTED":
            return "Declare platforms with deployment targets on the root spec, e.g. {\"ios\": \"15.0\", \"osx\": \"12.0\"}. Supported keys: ios, osx (macos), tvos, watchos, visionos."
        case "E_EXTERNAL_DEPENDENCY":
            return "Cross-pod dependencies are never fetched and no mapping is implemented. Add the package dependency to the generated manifest by hand after review, or inline the code."
        case "E_EXPLICIT_ROOT_CONTENT":
            return "Use matching root/default selections for all consumers, or inspect CocoaPods’ actual source and resource lists and migrate these variants separately."
        case "E_NESTED_SUBSPECS":
            return "Migrate nested subspecs manually; this MVP only supports one level."
        case "E_INTERNAL_REQUIREMENT":
            return "Use an unpinned same-pod subspec dependency or its exact root version after review."
        case "E_DEPENDENCY_CYCLE":
            return "Remove same-pod dependency cycles before generation."
        case "E_UNKNOWN_SUBSPEC":
            return "Check the subspec name against the podspec's subspecs (e.g. \"UI\" or \"AuroraKit/UI\")."
        case "E_MIXED_LANGUAGE":
            return "Only .swift files are accepted. Remove ObjC/C/C++ files from source_files or keep this pod on CocoaPods."
        case "E_SOURCE_NOT_SWIFT":
            return "Restrict source_files to .swift files, e.g. \"Sources/**/*.swift\"."
        case "E_PATH_UNSAFE":
            return "Use relative paths inside the source root made of [A-Za-z0-9._+@-] with no '..', hidden segments, absolute paths, spaces or backslashes."
        case "E_GLOB_UNSUPPORTED":
            return "Supported globs: '*' inside a segment (e.g. '*.swift', '*Tests.swift'), '**/' and non-nested braces such as '*.{swift,txt}'. Replace '?', '[...]' and nested braces with explicit patterns."
        case "E_PATH_MISSING":
            return "Create the file, fix the pattern, or remove it from the podspec."
        case "E_SYMLINK":
            return "Symlinks are rejected. Replace them with real files inside the source root."
        case "E_RESOURCE_DIRECTORY":
            return "Resource directories (including .xcassets) are not modelled. List individual files, e.g. \"Assets/*.txt\"."
        case "E_RESOURCE_TYPE":
            return "List only simple inert files, or migrate build-processed resources manually."
        case "E_RESOURCE_COLLISION":
            return "Use distinct resource basenames, or implement a reviewed custom bundle strategy."
        case "E_PATH_CASE_COLLISION":
            return "List each file once, spelled exactly as it is on disk; names that differ only in case cannot both be staged."
        case "E_FILE_CAP":
            return "Narrow the patterns or split the pod; the file count cap protects against accidental mass copies."
        case "E_FILE_TOO_LARGE":
            return "Reduce file sizes or handle large resources outside this tool."
        case "E_SUBSPEC_MISMATCH":
            return "CocoaPods builds one module per pod; make all consumers request the same effective subspec set, or stage separate packages."
        case "E_CONSUMER_INVALID":
            return "Use {\"consumers\":[{\"target\":\"Name\",\"subspecs\":[\"UI\"]}]} with unique target names."
        case "E_NO_SOURCES":
            return "Select at least one subspec/root pattern that matches a .swift file."
        case "W_SWIFT_VERSION_NOT_ENFORCED":
            return "The manifest does not set swiftLanguageVersions; verify the language mode manually."
        case "W_STATIC_FRAMEWORK_IGNORED":
            return "Linkage is chosen by the consuming project; SwiftPM's automatic library type is used."
        case "W_DEFAULT_ALL_SUBSPECS":
            return "No default_subspecs: CocoaPods installs all subspecs. Add default_subspecs or request subspecs explicitly to narrow."
        case "W_SOURCE_DIRECTORY_EXPANDED":
            return "A directory in source_files means its own top-level source files (CocoaPods' rule). Add 'Dir/**/*.swift' if subdirectories must be included."
        case "W_RESOURCE_BUNDLE_MERGED":
            return "SwiftPM gives a target one resource bundle. Replace lookups of the named .bundle with Bundle.module (#if SWIFT_PACKAGE) after review."
        case "W_TEST_SPECS_IGNORED":
            return "Port test specs to a SwiftPM testTarget by hand if you need them."
        case "W_APP_SPECS_IGNORED":
            return "App specs have no SwiftPM equivalent; keep the demo app in an Xcode project."
        case "W_PRESERVE_PATHS_IGNORED":
            return "Copy any preserved files that the build really needs into the staged package by hand."
        case "W_NO_CONSUMERS":
            return "Pass --consumers to report per-target wiring; no consumer mapping was provided."
        default:
            return "See README limitations."
        }
    }
}
