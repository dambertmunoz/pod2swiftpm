import Foundation

struct HeaderInfo {
    var entry: FileEntry
    var isPublic: Bool
    /// header_dir, or the module name: public headers are `#import <Prefix/Header.h>`.
    var includePrefix: String
    /// For public headers: the path below `include/`, e.g. "Fusion/FUSBridge.h".
    var includePath: String
}

struct ResourceItem {
    var rule: String              // copy or process
    var rel: String               // file or directory, relative to the source root
    var isDirectory: Bool
    var files: [FileEntry]
    /// Where the item lands in the built bundle, for collision checks.
    var bundlePaths: [String]
    var subject: String
}

struct BinaryItem {
    var name: String
    var rel: String               // the .xcframework directory
    var platform: String?
    var files: [FileEntry]
    var symlinks: [(rel: String, target: String)]
}

struct Collection {
    var swift: [String: FileEntry] = [:]
    var clang: [String: FileEntry] = [:]
    var headers: [String: HeaderInfo] = [:]
    var resources: [ResourceItem] = []
    var binaries: [BinaryItem] = []
    var hasCxx = false
    var localizations = Set<String>()
    /// Activated specs that contributed compiled C-family files (for compiler_flags scope).
    var clangNodes = Set<String>()
}

/// Expands the selected specs' patterns against the source tree, following CocoaPods'
/// FileAccessor rules, and classifies every match.
final class Collector {
    let pod: ParsedPod
    let tree: SourceTree
    let sink: DiagnosticSink
    var out = Collection()

    static let inertResources: Set<String> = [
        "txt", "json", "csv", "md", "xml", "plist", "yaml", "yml", "html", "css", "js",
        "png", "jpg", "jpeg", "gif", "pdf", "svg", "webp", "heic",
        "ttf", "otf", "woff", "woff2",
        "mp3", "wav", "caf", "aif", "aiff", "m4a", "mp4", "mov",
        "der", "cer", "xcprivacy", "strings", "stringsdict",
    ]
    /// Directories SwiftPM compiles (`.process`): asset catalogs, Core Data models, localizations.
    static let processedDirectories: Set<String> = ["xcassets", "xcdatamodeld", "lproj"]
    static let processedFiles: Set<String> = ["xib", "storyboard", "metal"]
    /// Build-processed types in source_files that SwiftPM cannot reproduce.
    static let unmappedSourceTypes: Set<String> = ["intentdefinition", "mlmodel", "mlpackage", "rcproject", "xcmappingmodel"]

    /// `migrate` reads pods CocoaPods already installed: a pattern that matches nothing there
    /// matched nothing for CocoaPods either, so it only warns.
    var missingIsWarning = false

    init(pod: ParsedPod, tree: SourceTree, sink: DiagnosticSink, missingIsWarning: Bool = false) {
        self.pod = pod
        self.tree = tree
        self.sink = sink
        self.missingIsWarning = missingIsWarning
    }

    func missing(_ code: String, _ subject: String, _ message: String) {
        if missingIsWarning && code == "E_PATH_MISSING" {
            sink.warning("W_PATH_MISSING", subject, message)
        } else {
            sink.blocker(code, subject, message)
        }
    }

    // MARK: Exclusion

    /// exclude_files of one spec, applied to that spec's own patterns (as in CocoaPods).
    struct Exclusion {
        var files = Set<String>()
        var directories: [String] = []
        func contains(_ rel: String) -> Bool {
            let key = rel.lowercased()
            return files.contains(key) || directories.contains { key.hasPrefix($0 + "/") }
        }
    }

    func exclusion(_ patterns: [String], subject: String) -> Exclusion {
        var ex = Exclusion()
        for p in patterns {
            switch PathRules.compile(p) {
            case .failure(let pr):
                sink.blocker(pr.code, subject, pr.reason)
            case .success(let alternatives):
                let found = tree.expand(alternatives)
                ex.files.formUnion(found.files.map { $0.rel.lowercased() })
                // CocoaPods excludes a whole directory only when the pattern names it plainly.
                if PathRules.isPlainPattern(p) { ex.directories += found.directoryHits.map { $0.lowercased() } }
            }
        }
        return ex
    }

    // MARK: Matching

    struct Matches {
        var files: [FileEntry] = []
        var directories: [String] = []
    }

    /// Expands patterns, reporting unsafe patterns, symlinks and patterns that match nothing.
    /// `sourceDirectories`: a plain directory in source_files selects its own top-level
    /// source files; directories reached through wildcards never match source_files.
    func match(_ patterns: [String], subject: String, sourceDirectories: Bool, excluded: Exclusion,
               reportMissing: Bool = true) -> Matches {
        var m = Matches()
        for p in patterns {
            switch PathRules.compile(p) {
            case .failure(let pr):
                sink.blocker(pr.code, subject, pr.reason)
            case .success(let alternatives):
                let found = tree.expand(alternatives)
                let plain = PathRules.isPlainPattern(p)
                for i in found.issues { sink.blocker(i.code, subject, "'\(p)': \(i.reason)") }
                var files = found.files
                var reported = false
                for dh in found.directoryHits {
                    if !sourceDirectories {
                        m.directories.append(dh)
                        reported = true
                    } else if plain {
                        reported = true
                        let ext = URL(fileURLWithPath: dh).pathExtension.lowercased()
                        if ext == "xcdatamodeld" {
                            m.directories.append(dh)
                            continue
                        }
                        sink.warning("W_SOURCE_DIRECTORY_EXPANDED", subject,
                                     "'\(dh)' selects only its own top-level source files, as in CocoaPods; list subdirectories separately")
                        let all = PathRules.headerExtensions.union(PathRules.compiledForeignExtensions).union(["swift"])
                        let top = tree.topLevelSourceFiles(of: dh, extensions: all)
                        for i in top.issues { sink.blocker(i.code, subject, "'\(p)': \(i.reason)") }
                        if top.files.isEmpty && top.issues.isEmpty {
                            missing("E_PATH_MISSING", subject, "directory '\(dh)' has no top-level source files")
                        }
                        files += top.files
                    }
                }
                if reportMissing && files.isEmpty && !reported && found.issues.isEmpty {
                    if plain, let first = found.missing.first {
                        let ownPath = first.reason == "'\(p.hasSuffix("/") ? String(p.dropLast()) : p)' does not exist"
                        missing(first.code, subject, ownPath ? first.reason : "'\(p)': \(first.reason)")
                    } else {
                        missing("E_PATH_MISSING", subject, "'\(p)': matched no files")
                    }
                }
                for f in files where !excluded.contains(f.rel) {
                    guard case .success = PathRules.parse(f.rel, allowGlob: false) else {
                        sink.blocker("E_PATH_UNSAFE", subject, "a glob matched a name outside the safe literal path grammar")
                        continue
                    }
                    m.files.append(f)
                }
                m.directories = m.directories.filter { dir in
                    guard !excluded.contains(dir) && !excluded.directories.contains(dir.lowercased()) else { return false }
                    // A directory path ends up in the manifest, so it must pass the strict grammar.
                    guard case .success = PathRules.parse(dir, allowGlob: false) else {
                        sink.blocker("E_PATH_UNSAFE", subject, "a glob matched a directory name outside the safe literal path grammar")
                        return false
                    }
                    return true
                }
            }
        }
        return m
    }

    // MARK: Collection

    func effectiveHeaderDir(_ node: SpecNode) -> String? {
        var current: SpecNode? = node
        while let n = current {
            if let d = n.headerDir { return d }
            current = n.parent.flatMap { pod.nodes[$0] }
        }
        return nil
    }

    func effectiveMappingsDir(_ node: SpecNode) -> String? {
        var current: SpecNode? = node
        while let n = current {
            if let d = n.headerMappingsDir { return d }
            current = n.parent.flatMap { pod.nodes[$0] }
        }
        return nil
    }

    func collect(_ activated: [String]) -> Collection {
        for name in activated {
            guard let node = pod.nodes[name] else { continue }
            let excluded = exclusion(node.excludeFiles, subject: "\(name).exclude_files")
            collectSources(node, excluded: excluded)
            let resourceMatches = match(node.resources, subject: "\(name).resources", sourceDirectories: false, excluded: excluded)
            addResources(resourceMatches, subject: "\(name).resources")
            for bundle in node.resourceBundles.keys.sorted() {
                let subject = "\(name).resource_bundles.\(bundle)"
                let found = match(node.resourceBundles[bundle] ?? [], subject: subject, sourceDirectories: false, excluded: excluded)
                // A bundle holding only the privacy manifest is never opened by code.
                let privacyOnly = found.directories.isEmpty && !found.files.isEmpty
                    && found.files.allSatisfy { URL(fileURLWithPath: $0.rel).lastPathComponent == "PrivacyInfo.xcprivacy" }
                if !privacyOnly {
                    sink.warning("W_RESOURCE_BUNDLE_MERGED", subject,
                                 "files are merged into the module's single SwiftPM bundle (Bundle.module); code that opens '\(bundle).bundle' must change")
                }
                addResources(found, subject: subject)
            }
            collectBinaries(node, excluded: excluded)
        }
        return out
    }

    func collectSources(_ node: SpecNode, excluded: Exclusion) {
        let subject = "\(node.name).source_files"
        let found = match(node.sourceFiles, subject: subject, sourceDirectories: true, excluded: excluded)
        var ignored: [String] = []
        var nodeHeaders: [FileEntry] = []
        for f in found.files {
            let ext = URL(fileURLWithPath: f.rel).pathExtension.lowercased()
            if ext == "swift" {
                out.swift[f.rel] = f
            } else if PathRules.compiledForeignExtensions.contains(ext) {
                out.clang[f.rel] = f
                out.clangNodes.insert(node.name)
                if PathRules.cxxExtensions.contains(ext) { out.hasCxx = true }
            } else if PathRules.headerExtensions.contains(ext) {
                nodeHeaders.append(f)
            } else if Self.processedFiles.contains(ext) && ext == "metal" {
                sink.warning("W_SOURCE_FILE_PROCESSED", subject, "'\(f.rel)' is compiled by Xcode from Compile Sources; SwiftPM processes it as a resource")
                addResource(f.rel, entry: f, subject: subject)
            } else if Self.unmappedSourceTypes.contains(ext) {
                sink.blocker("E_SOURCE_NOT_SWIFT", subject, "'\(f.rel)' is a build-processed file with no SwiftPM equivalent")
            } else {
                ignored.append(f.rel)
            }
        }
        for dir in found.directories {   // a plain .xcdatamodeld directory in source_files
            sink.warning("W_SOURCE_FILE_PROCESSED", subject, "'\(dir)' is compiled by Xcode from Compile Sources; SwiftPM processes it as a resource")
            addResourceDirectory(dir, subject: subject)
        }
        if !ignored.isEmpty {
            let shown = ignored.sorted().prefix(5).joined(separator: ", ")
            sink.warning("W_SOURCE_FILE_IGNORED", subject,
                         "\(ignored.count) file(s) without a source extension are not compiled, as in CocoaPods: \(shown)\(ignored.count > 5 ? ", ..." : "")")
        }
        guard !nodeHeaders.isEmpty else { return }
        let publicSet = Set(match(node.publicHeaderFiles, subject: "\(node.name).public_header_files",
                                  sourceDirectories: false, excluded: excluded, reportMissing: false).files.map { $0.rel })
        let privateSet = Set(match(node.privateHeaderFiles, subject: "\(node.name).private_header_files",
                                   sourceDirectories: false, excluded: excluded, reportMissing: false).files.map { $0.rel })
        let prefix = effectiveHeaderDir(node) ?? pod.module
        let mappings = effectiveMappingsDir(node)
        for h in nodeHeaders {
            let isPublic = (node.publicHeaderFiles.isEmpty || publicSet.contains(h.rel)) && !privateSet.contains(h.rel)
            var mapped = URL(fileURLWithPath: h.rel).lastPathComponent
            if let m = mappings, h.rel.hasPrefix(m + "/") { mapped = String(h.rel.dropFirst(m.count + 1)) }
            out.headers[h.rel] = HeaderInfo(entry: h, isPublic: isPublic, includePrefix: prefix,
                                            includePath: prefix.isEmpty ? mapped : prefix + "/" + mapped)
        }
    }

    // MARK: Resources

    func addResources(_ m: Matches, subject: String) {
        for f in m.files { addResource(f.rel, entry: f, subject: subject) }
        for d in m.directories { addResourceDirectory(d, subject: subject) }
    }

    static func locale(of rel: String) -> String? {
        rel.split(separator: "/").map(String.init).last { $0.lowercased().hasSuffix(".lproj") }
            .map { String($0.dropLast(6)) }
    }

    func addResource(_ rel: String, entry: FileEntry, subject: String) {
        let url = URL(fileURLWithPath: rel)
        let ext = url.pathExtension.lowercased()
        let base = url.lastPathComponent
        let stem = url.deletingPathExtension().lastPathComponent
        if base.lowercased() == "info.plist" {
            sink.blocker("E_RESOURCE_TYPE", subject, "'\(rel)' cannot be a SwiftPM resource")
            return
        }
        if let locale = Self.locale(of: rel) {
            out.localizations.insert(locale)
            sink.warning("W_LOCALIZED_FILE_PROCESSED", subject,
                         "'\(rel)' keeps its \(locale).lproj folder in the SwiftPM bundle (CocoaPods would copy it flat)")
            out.resources.append(.init(rule: "process", rel: rel, isDirectory: false, files: [entry],
                                       bundlePaths: ["\(locale).lproj/\(base)"], subject: subject))
            return
        }
        switch ext {
        case "xib":
            out.resources.append(.init(rule: "process", rel: rel, isDirectory: false, files: [entry], bundlePaths: ["\(stem).nib"], subject: subject))
        case "storyboard":
            out.resources.append(.init(rule: "process", rel: rel, isDirectory: false, files: [entry], bundlePaths: ["\(stem).storyboardc"], subject: subject))
        case "metal":
            out.resources.append(.init(rule: "process", rel: rel, isDirectory: false, files: [entry], bundlePaths: [], subject: subject))
        default:
            guard Self.inertResources.contains(ext) else {
                sink.blocker("E_RESOURCE_TYPE", subject, "'\(rel)' is not a supported resource type")
                return
            }
            out.resources.append(.init(rule: "copy", rel: rel, isDirectory: false, files: [entry], bundlePaths: [base], subject: subject))
        }
    }

    func addResourceDirectory(_ rel: String, subject: String) {
        let url = URL(fileURLWithPath: rel)
        let ext = url.pathExtension.lowercased()
        let name = url.lastPathComponent
        let listing = tree.listTree(rel, keepLinks: false)
        for i in listing.issues { sink.blocker(i.code, subject, i.reason) }
        guard !listing.files.isEmpty else {
            sink.warning("W_EMPTY_RESOURCE_DIRECTORY", subject, "'\(PathRules.printable(rel))' has no files and is skipped")
            return
        }
        func inner(_ f: FileEntry) -> String { String(f.rel.dropFirst(rel.count + 1)) }
        if Self.processedDirectories.contains(ext) {
            var paths: [String] = []
            switch ext {
            case "lproj":
                let locale = String(name.dropLast(6))
                out.localizations.insert(locale)
                paths = listing.files.map { "\(name)/\(inner($0))" }
            case "xcdatamodeld":
                paths = [url.deletingPathExtension().lastPathComponent + ".momd"]
            default:
                paths = []   // asset catalogs merge into one Assets.car
            }
            out.resources.append(.init(rule: "process", rel: rel, isDirectory: true, files: listing.files,
                                       bundlePaths: paths, subject: subject))
        } else {
            out.resources.append(.init(rule: "copy", rel: rel, isDirectory: true, files: listing.files,
                                       bundlePaths: [name] + listing.files.map { "\(name)/\(inner($0))" }, subject: subject))
        }
    }

    // MARK: Binaries

    func collectBinaries(_ node: SpecNode, excluded: Exclusion) {
        let subject = "\(node.name).vendored_frameworks"
        for item in node.vendoredFrameworks {
            let found = match([item.pattern], subject: subject, sourceDirectories: false, excluded: excluded)
            for f in found.files {
                sink.blocker("E_VENDORED_BINARY", subject, "'\(f.rel)' is not an .xcframework directory")
            }
            for dir in found.directories {
                let url = URL(fileURLWithPath: dir)
                let name = url.deletingPathExtension().lastPathComponent
                guard url.pathExtension.lowercased() == "xcframework" else {
                    sink.blocker("E_VENDORED_BINARY", subject,
                                 "'\(PathRules.printable(dir))' is not an .xcframework; SwiftPM binary targets need one")
                    continue
                }
                guard PathRules.isIdentifier(name) else {
                    sink.blocker("E_VENDORED_BINARY", subject, "'\(PathRules.printable(dir))' needs a name that is a valid target identifier")
                    continue
                }
                if out.binaries.contains(where: { $0.rel == dir }) { continue }
                let listing = tree.listTree(dir, keepLinks: true)
                for i in listing.issues { sink.blocker(i.code, subject, i.reason) }
                out.binaries.append(.init(name: name, rel: dir, platform: item.platform,
                                          files: listing.files, symlinks: listing.symlinks))
            }
        }
    }
}
