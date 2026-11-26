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
    static let texts: [String: String] = [
        "E_SPEC_INVALID": "Fix the podspec JSON so the field has the documented type, then re-run.",
        "E_MODULE_NAME": "Set module_name to a valid Swift identifier ([A-Za-z_][A-Za-z0-9_]*), or rename the pod so one can be derived.",
        "E_SPEC_UNSUPPORTED_ATTRIBUTE": "Remove the attribute if it is irrelevant, or migrate this part by hand; the README lists what is converted.",
        "E_PREPARE_COMMAND": "prepare_command runs arbitrary shell and is never executed. For trusted code only, run an independently reviewed preparation step and convert the produced files.",
        "E_SCRIPT_PHASE": "Script phases are never executed or translated. Replace them with an explicit, reviewed build step (or a SwiftPM plugin) outside this tool.",
        "E_VENDORED_BINARY": "Only .xcframework directories become binary targets. Wrap a .framework or .a with `xcodebuild -create-xcframework` and point vendored_frameworks at the result.",
        "E_CUSTOM_XCCONFIG": "Only -D definitions, compilation conditions, -framework/-l links, language standards and Swift versions map to SwiftPM. Remove other settings, or apply them in the consuming project.",
        "E_OBJC_HEADERS": "Custom module maps and prefix headers have no SwiftPM equivalent. Import what the prefix header provided in each file, or keep the custom module map by hand.",
        "E_PLATFORM_OVERRIDE": "SwiftPM compiles one set of files for every platform. Move per-platform files into separate pods or subspecs, or guard the code with #if os(...).",
        "E_PLATFORM_UNSUPPORTED": "Declare platforms with deployment targets on the root spec, e.g. {\"ios\": \"15.0\", \"osx\": \"12.0\"}. Supported keys: ios, osx (macos), tvos, watchos, visionos.",
        "E_EXTERNAL_DEPENDENCY": "Add the pod to a --dependency-map file with its Swift package url (or local path) and product, then re-run.",
        "E_DEPENDENCY_MAP_INVALID": "Use {\"dependencies\":{\"Pod\":{\"url\":\"https://...\",\"product\":\"Name\",\"from\":\"1.0.0\"}}}; see the README.",
        "E_DEPENDENCY_REQUIREMENT": "Give the map entry an explicit from, exact, upToNextMinor, range, branch or revision.",
        "E_DEPENDENCY_CONFLICT": "Map every pod that resolves to the same package with one version rule.",
        "E_EXPLICIT_ROOT_CONTENT": "Select the spec itself (e.g. the root) as well, use matching selections for all consumers, or inspect CocoaPods' actual file lists and migrate these variants separately.",
        "E_NESTED_SUBSPECS": "Flatten subspecs deeper than three levels, or migrate them by hand.",
        "E_INTERNAL_REQUIREMENT": "Use an unpinned same-pod subspec dependency or its exact root version after review.",
        "E_DEPENDENCY_CYCLE": "Remove same-pod dependency cycles before generation.",
        "E_UNKNOWN_SUBSPEC": "Check the subspec name against the podspec's subspecs (e.g. \"UI\", \"AuroraKit/UI\" or \"AuroraKit/UI/Charts\").",
        "E_MIXED_LANGUAGE": "SwiftPM can split a mixed pod only when Objective-C does not import the generated Swift header. Move that Objective-C code to Swift, or keep the pod on CocoaPods.",
        "E_SOURCE_NOT_SWIFT": "This build-processed file type has no SwiftPM rule; remove it from the pod or migrate it by hand.",
        "E_PATH_UNSAFE": "Use relative paths inside the source root made of [A-Za-z0-9._+@-] with no '..', hidden segments, absolute paths, spaces or backslashes.",
        "E_GLOB_UNSUPPORTED": "Supported globs: '*' inside a segment (e.g. '*.swift', '*Tests.swift'), '**/' and non-nested braces such as '*.{swift,txt}'. Replace '?', '[...]' and nested braces with explicit patterns.",
        "E_PATH_MISSING": "Create the file, fix the pattern, or remove it from the podspec.",
        "E_SYMLINK": "Symlinks are rejected (except relative links inside an .xcframework). Replace them with real files inside the source root.",
        "E_RESOURCE_TYPE": "List only resource types SwiftPM can copy or process; Info.plist can never be a package resource.",
        "E_RESOURCE_COLLISION": "Two resources would land on the same name in Bundle.module. Rename one, or move it into a distinct folder that is copied as a whole.",
        "E_RESOURCE_OVERLAP": "A file is selected both on its own and inside a selected folder. Select one or the other.",
        "E_HEADER_COLLISION": "Two public headers would have the same include path. Rename one or use header_mappings_dir to keep folders.",
        "E_TARGET_NAME_COLLISION": "Rename the xcframework or set module_name so every SwiftPM target has a distinct name.",
        "E_PATH_CASE_COLLISION": "List each file once, spelled exactly as it is on disk; names that differ only in case cannot both be staged.",
        "E_FILE_CAP": "Narrow the patterns or split the pod; the caps protect against accidental mass copies.",
        "E_FILE_TOO_LARGE": "Reduce file sizes or handle large files outside this tool.",
        "E_SUBSPEC_MISMATCH": "Pass --merge-consumers to stage the union of the selections (each consumer gets the extra specs), or make all consumers request the same subspecs.",
        "E_CONSUMER_INVALID": "Use {\"consumers\":[{\"target\":\"Name\",\"subspecs\":[\"UI\"]}]} with unique target names.",
        "E_NO_SOURCES": "Select at least one spec whose patterns match Swift or C-family sources, or an .xcframework.",
        "W_SWIFT_VERSION_DROPPED": "SwiftPM supports language modes 4, 4.2, 5 and 6; older versions are dropped.",
        "W_STATIC_FRAMEWORK_IGNORED": "Linkage is chosen by the consuming project; SwiftPM's automatic library type is used.",
        "W_DEFAULT_ALL_SUBSPECS": "No default_subspecs: CocoaPods installs all subspecs. Add default_subspecs or request subspecs explicitly to narrow.",
        "W_SOURCE_DIRECTORY_EXPANDED": "A directory in source_files means its own top-level source files (CocoaPods' rule). Add 'Dir/**/*.swift' if subdirectories must be included.",
        "W_SOURCE_FILE_IGNORED": "Xcode skips these files in Compile Sources, so nothing changes; remove them from source_files to silence this.",
        "W_SOURCE_FILE_PROCESSED": "The file becomes a processed resource of the target; check that code loads it from Bundle.module.",
        "W_RESOURCE_BUNDLE_MERGED": "SwiftPM gives a target one resource bundle. Replace lookups of the named .bundle with Bundle.module (#if SWIFT_PACKAGE) after review.",
        "W_LOCALIZED_FILE_PROCESSED": "Localized lookups keep working through Bundle.module; CocoaPods' flat copy would have lost the locale folder.",
        "W_DEFAULT_LOCALIZATION": "SwiftPM needs a default localization for .lproj resources. Change defaultLocalization in Package.swift if another language is the development language.",
        "W_EMPTY_RESOURCE_DIRECTORY": "Empty folders are not staged; remove the pattern or add the files.",
        "W_TEST_SPECS_IGNORED": "Port test specs to a SwiftPM testTarget by hand if you need them.",
        "W_APP_SPECS_IGNORED": "App specs have no SwiftPM equivalent; keep the demo app in an Xcode project.",
        "W_PRESERVE_PATHS_IGNORED": "Copy any preserved files that the build really needs into the staged package by hand.",
        "W_NO_CONSUMERS": "Pass --consumers to report per-target wiring; no consumer mapping was provided.",
        "W_PLATFORM_BLOCK_UNUSED": "Remove the block, or declare that platform in the root `platforms`.",
        "W_PLATFORM_RAISED": "The whole package now requires the subspec's deployment target; check that every consumer supports it.",
        "W_PLATFORM_NARROWED": "Guard the subspec's code with #if os(...) if it must not build on the other platforms.",
        "W_WEAK_FRAMEWORK_LINKED": "Check that the framework exists on every deployment target, or load it at runtime.",
        "W_XCCONFIG_IGNORED": "Set the build setting in the consuming project if it still matters.",
        "W_COMPILER_FLAG_IGNORED": "Warning flags are not carried over; add them in the consuming project if needed.",
        "W_COMPILER_FLAGS_WIDENED": "CocoaPods applied compiler_flags per file; in SwiftPM the definitions apply to the whole C-family target. Check for clashes.",
        "W_UNSELECTED_SUBSPEC_SKIPPED": "Nothing to do unless you select this subspec; its unsupported declarations would then block.",
        "W_CONSUMER_SUPERSET": "The consumer now links code it did not ask for. Check for conflicts, or give the consumers matching selections.",
        "W_MIXED_LANGUAGE_SPLIT": "Swift files see the Objective-C API through a generated re-export. Objective-C code that used `@import <Module>;` must import the ObjC target instead.",
        "W_SETTING_UNUSED": "The settings only apply to a language the package does not compile; nothing is lost.",
        "W_DEPENDENCY_RULE_FROM_MAP": "Check that the map's version rule satisfies the podspec requirement.",
        "W_BINARY_WRAPPER": "Consumers link the product as usual; the wrapper only carries links, resources or dependencies for the xcframework.",
        "W_PLATFORM_FROM_PROJECT": "Check that the pod really supports the app's deployment target on that platform.",
        "W_RESOURCE_DEDUPED": "Nothing to do: the files are byte-for-byte identical, so one copy in Bundle.module serves every lookup.",
        "W_HEADERS_DROPPED": "Nothing to do for Swift callers. Objective-C code that imported the pod's umbrella header should `@import` the module instead.",
        "W_REQUIRES_ARC_IGNORED": "Nothing to do: ARC only applies to Objective-C files.",
        "W_DEPENDENCY_WRAPPER": "Consumers link the product as usual; the wrapper re-exports the pod's dependencies.",
        "W_HEADER_SEARCH_NOT_RECURSIVE": "If a header in a subfolder is not found, add that subfolder with .headerSearchPath in Package.swift.",
        "W_PATH_MISSING": "Nothing to do unless code is missing: CocoaPods installed the pod with this pattern matching nothing too.",
        "W_PLATFORMS_NARROWED": "Nothing to do for this app; convert the pod on its own with `pod2swiftpm generate` if another app needs the other platforms.",
        "W_APP_TARGET_SETTINGS": "Add these build settings to the app target in Xcode; a Swift package cannot change its consumer's settings.",
        // migrate
        "E_PODS_NOT_INSTALLED": "Run `pod install` in the project folder first: the pods' files are read from Pods/, and nothing is downloaded.",
        "E_PODS_OUT_OF_SYNC": "Run `pod install` so Pods/ matches Podfile.lock, then re-run.",
        "E_PODSPEC_NOT_FOUND": "Run `pod install` (or `pod repo update`) so CocoaPods has the podspec locally, or put <Pod>.podspec.json in a folder passed with --podspec-dir.",
        "E_PODSPEC_RUBY": "Review the Ruby podspec, export it once with `pod ipc spec <file> > podspecs/<Pod>.podspec.json`, and pass --podspec-dir podspecs. The tool never runs Ruby.",
        "E_PODSPEC_MISMATCH": "The podspec found is not the version in Podfile.lock. Run `pod install`, or provide the right JSON with --podspec-dir.",
        "E_SOURCE_MISSING": "Run `pod install` so the pod's files are in Pods/, or fix the pod's :path in the Podfile.",
        "E_POD_UNREADABLE": "Fix the reported input problem (an unreadable podspec or source folder), then re-run.",
        "E_DEPENDENCY_BLOCKED": "Fix the pod it needs first, map that pod to an existing Swift package with --map, or keep both on CocoaPods for now.",
        "E_POD_CYCLE": "CocoaPods does not allow pods that need each other in a cycle; check Podfile.lock.",
        "E_UNKNOWN_POD": "Use pod names exactly as Podfile.lock lists them under PODS.",
        "E_UMBRELLA_NAME": "Pass --umbrella with a Swift identifier no pod uses, e.g. --umbrella AppPackages.",
        "W_SPEC_CHECKSUM_MISMATCH": "The podspec on disk differs from the one CocoaPods installed: run `pod repo update` and `pod install`, or pass the right JSON with --podspec-dir.",
        "W_SHARED_WITH_MAPPED": "If the mapped package already contains this library, map this pod to the same package too; otherwise check for duplicate symbols.",
        "W_LOCKFILE_SELECTION_DIFFERS": "Compare the plan's selected subspecs with the PODS section of Podfile.lock before using the package.",
        "W_FLUTTER_PROJECT": "Prefer Flutter's own Swift Package Manager support (`flutter config --enable-swift-package-manager`); use --pod to convert only pods you own.",
        "W_REACT_NATIVE_PROJECT": "React Native builds its pods with its own scripts; convert only your own pods with --pod.",
        "W_MAP_ENTRY_UNUSED": "Remove the entry, or check the pod name against Podfile.lock.",
        "W_PROJECT_PLATFORMS_UNKNOWN": "If Xcode reports a platform mismatch, raise `platforms:` in the generated Package.swift files to the app's deployment target.",
    ]

    static func text(for code: String) -> String {
        texts[code] ?? "See README limitations."
    }
}
