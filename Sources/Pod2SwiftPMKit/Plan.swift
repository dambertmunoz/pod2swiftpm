import Foundation

public struct PlanOptions {
    public var podspecPath: String
    public var sourceRoot: String
    public var consumersPath: String?
    public var subspecs: [String]
    public var dependencyMapPath: String?
    /// Stage the union of every consumer's selection instead of refusing different selections.
    public var mergeConsumers: Bool
    public var maxFiles: Int
    public var maxVisited: Int
    /// Raise the package's deployment targets to at least these (podspec platform keys); used
    /// by `migrate` so a package is never older than the app or the packages it depends on.
    public var minimumPlatforms: [String: String] = [:]
    /// The deployment targets of packages this one depends on (`migrate`). Unlike
    /// `minimumPlatforms` they are added even for platforms the podspec omits: SwiftPM refuses
    /// a package older than its dependencies on any platform.
    public var dependencyPlatforms: [String: String] = [:]
    /// Platforms to assume when the podspec declares none, or declares one without a version
    /// (CocoaPods then means "the app's"); `migrate` passes the project's deployment targets.
    public var fallbackPlatforms: [String: String] = [:]
    /// Dependency map entries given in memory (by `migrate`), used instead of `dependencyMapPath`.
    var dependencyMapEntries: [String: DependencyMapEntry]?
    /// The platforms the app builds for (`migrate`): a pod that declares more is narrowed to
    /// these, so other platforms' blocks, files and settings no longer matter.
    public var projectPlatforms: Set<String> = []
    /// `migrate`: a pattern that matches nothing in an installed pod only warns.
    public var lenientMissingPaths = false
    /// `migrate`: `user_target_xcconfig` becomes advice for the app target instead of a blocker.
    public var userTargetSettingsAsAdvice = false
    public var maxBinaryFiles = Limits.maxBinaryFiles

    public init(podspecPath: String, sourceRoot: String, consumersPath: String? = nil,
                subspecs: [String] = [], dependencyMapPath: String? = nil, mergeConsumers: Bool = false,
                maxFiles: Int = Limits.maxFiles, maxVisited: Int = Limits.maxVisited) {
        self.podspecPath = podspecPath
        self.sourceRoot = sourceRoot
        self.consumersPath = consumersPath
        self.subspecs = subspecs
        self.dependencyMapPath = dependencyMapPath
        self.mergeConsumers = mergeConsumers
        self.maxFiles = maxFiles
        self.maxVisited = maxVisited
    }
}

public enum Limits {
    public static let maxFiles = 1000
    public static let maxFileBytes: UInt64 = 5_000_000
    public static let maxTotalBytes: UInt64 = 50_000_000
    public static let maxSpecBytes = 1_000_000
    public static let maxVisited = 20_000
    public static let maxBinaryFiles = 5_000
    public static let maxBinaryFileBytes: UInt64 = 1_000_000_000
    public static let maxBinaryTotalBytes: UInt64 = 2_000_000_000
}

public struct Plan: Codable, Equatable {
    public struct PodInfo: Codable, Equatable {
        public var name: String
        public var version: String
        public var module: String
        /// Podspec platform key ("ios", "osx", "tvos", "watchos", "visionos") -> deployment target.
        public var platforms: [String: String]
    }
    public struct GraphNode: Codable, Equatable {
        public var name: String
        public var parent: String?
        public var subspecs: [String]
        public var dependencies: [String]
        public var externalDependencies: [String]
        public var selected: Bool
        public var sourcePatterns: [String]
        public var excludePatterns: [String]
        public var resourcePatterns: [String]
        public var resourceBundlePatterns: [String: [String]]
        public var vendoredFrameworkPatterns: [String]
        public var frameworks: [String]
        public var libraries: [String]
    }
    public struct Consumer: Codable, Equatable {
        public var target: String
        public var requestedSubspecs: [String]
        public var effectiveSubspecs: [String]
        /// Specs the staged package contains beyond this consumer's own selection (--merge-consumers).
        public var extraSubspecs: [String]
        public var matchesStagedPackage: Bool
        public var product: String
        public var projectChanges: [String]
    }
    public struct Requirement: Codable, Equatable {
        public var kind: String       // from, exact, upToNextMinor, range, branch, revision
        public var value: String
        public var upper: String?     // range only
    }
    public struct Dependency: Codable, Equatable {
        public var pods: [String]
        public var package: String
        public var url: String?
        public var path: String?
        public var requirement: Requirement?
    }
    public struct Setting: Codable, Equatable {
        public var kind: String       // define, headerSearchPath, linkedFramework, linkedLibrary
        public var name: String
        public var value: String?
        public var platforms: [String]?
        public var configuration: String?
    }
    public struct TargetDependency: Codable, Equatable {
        public var target: String?
        public var product: String?
        public var package: String?
        public var platforms: [String]?
    }
    public struct ResourceRule: Codable, Equatable {
        public var rule: String       // copy or process
        public var path: String       // relative to the target directory
    }
    public struct Target: Codable, Equatable {
        public var name: String
        public var kind: String       // swift, clang or binary
        public var path: String
        public var dependencies: [TargetDependency]
        public var resources: [ResourceRule]
        public var publicHeadersPath: String?
        /// Modules re-exported by a generated `_Pod2SwiftPMExports.swift` (mixed or binary pods).
        public var exportedModules: [String]
        public var cSettings: [Setting]
        public var cxxSettings: [Setting]
        public var swiftSettings: [Setting]
        public var linkerSettings: [Setting]
    }
    public struct PackageInfo: Codable, Equatable {
        /// The pod name; SwiftPM package names may contain "-" or ".".
        public var name: String
        /// The library product consumers link; named after the module they `import`.
        public var product: String
        public var productTargets: [String]
        public var platforms: [String: String]
        public var defaultLocalization: String?
        public var swiftLanguageVersions: [String]
        public var cLanguageStandard: String?
        public var cxxLanguageStandard: String?
        public var dependencies: [Dependency]
        public var targets: [Target]
    }
    /// One file the generate step writes: copied from the source tree, recreated as a
    /// symlink (inside an xcframework), or generated by the tool.
    public struct StagedEntry: Codable, Equatable {
        public var kind: String       // file, symlink or generated
        public var from: String?
        public var to: String
        public var link: String?
    }
    public struct LimitInfo: Codable, Equatable {
        public var maxFiles: Int
        public var maxFileBytes: UInt64
        public var maxTotalBytes: UInt64
        public var maxBinaryFiles: Int
        public var maxBinaryTotalBytes: UInt64
    }

    public var schema: String
    public var mode: String
    public var status: String
    public var podspecFile: String
    public var pod: PodInfo?
    public var graph: [GraphNode]
    public var selectedSubspecs: [String]
    public var sources: [String]
    public var resources: [String]
    public var binaries: [String]
    public var consumers: [Consumer]
    public var swiftPackage: PackageInfo?
    public var layout: [StagedEntry]
    public var limits: LimitInfo
    public var diagnostics: [Diagnostic]
    public var stagedFiles: [String]?
}

public enum PlanEncoder {
    public static func encode(_ plan: Plan) throws -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try e.encode(plan), as: UTF8.self)
    }
}

/// Which specs a request compiles. `activated` specs contribute their files; ancestors of an
/// activated spec are `members` too, for the attributes CocoaPods lets subspecs inherit
/// (frameworks, libraries, dependencies, build settings), but not for their files.
struct Closure: Equatable {
    var activated: Set<String> = []
    var members: Set<String> = []
    var defaultAllNodes: [String] = []

    func ancestorsWithContent(_ pod: ParsedPod) -> [String] {
        members.subtracting(activated).filter { pod.nodes[$0]?.hasOwnContent == true }.sorted()
    }
}

enum Selector {
    /// "UI" -> "Pod/UI"; full names stay. A bare pod name means the root, unless the pod has a
    /// subspec with its own name (CocoaPods always reads subspec names relative to the pod).
    static func fullName(_ s: String, pod: ParsedPod) -> String {
        if s == pod.name { return pod.nodes[pod.name + "/" + pod.name] != nil ? pod.name + "/" + pod.name : s }
        return s.hasPrefix(pod.name + "/") ? s : pod.name + "/" + s
    }

    /// CocoaPods' rules: requesting a spec also requests its dependencies (its own and its
    /// ancestors'), and a spec with subspecs brings its default_subspecs, or all of them.
    static func closure(of requested: [String], pod: ParsedPod) -> Closure {
        var c = Closure()
        var queue = requested.reversed().map { $0 }
        while let n = queue.popLast() {
            guard !c.activated.contains(n), let node = pod.nodes[n] else { continue }
            c.activated.insert(n)
            c.members.insert(n)
            var parent = node.parent
            while let p = parent, let pnode = pod.nodes[p] {
                c.members.insert(p)
                queue.append(contentsOf: pnode.dependencies.reversed())
                parent = pnode.parent
            }
            queue.append(contentsOf: node.dependencies.reversed())
            if !node.children.isEmpty {
                if let defaults = node.defaultSubspecs {
                    queue.append(contentsOf: defaults.reversed())
                } else {
                    queue.append(contentsOf: node.children.reversed())
                    c.defaultAllNodes.append(n)
                }
            }
        }
        c.defaultAllNodes.sort()
        return c
    }
}
