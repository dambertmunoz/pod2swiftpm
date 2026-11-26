import Foundation

public enum CLI {
    public static let version = "0.1.0"

    public static let helpText = """
    pod2swiftpm \(version) - CocoaPods to Swift Package Manager, from JSON podspecs

    USAGE
      pod2swiftpm migrate  [--project <dir>] [options] [--out <new-dir>]   whole project
      pod2swiftpm plan     --podspec <spec.json> --source-root <dir> [options]   one pod
      pod2swiftpm generate --podspec <spec.json> --source-root <dir> [options] --out <new-dir>
      pod2swiftpm help | version

    MIGRATE (reads Podfile.lock and Pods/ after `pod install`; nothing is fetched, no Ruby runs)
      --project       Folder with Podfile.lock (default: current folder).
      --out           Folder to create with one package per pod, an umbrella package, MIGRATION.md
                      and migration.json. Without --out nothing is written (dry run).
      --map           Pods that already ship a Swift package, in the --dependency-map format;
                      they are referenced, not converted, and their own dependencies are skipped.
      --pod           Migrate only this pod and what it needs (repeatable).
      --podspec-dir   Folder with <Pod>.podspec.json files to use first (repeatable).
      --spec-repos    Spec repo folder to search (repeatable; default ~/.cocoapods/repos).
      --umbrella      Name of the umbrella package (default AppDependencies).
      --allow-partial Write the pods that convert even if others are blocked.
      --no-known-packages
                      Convert popular pods too, instead of using their official Swift
                      packages (Firebase, Alamofire, Kingfisher, ...; see the README).
      --json          Print the machine-readable report (for scripts and AI agents).

    PLAN / GENERATE (one podspec)
      --podspec       JSON podspec (e.g. reviewed `pod ipc spec` output). Ruby is never evaluated.
      --source-root   Directory that all podspec paths are relative to.
      --consumers     {"consumers":[{"target":"AppA","subspecs":[]}]}; reports wiring per target.
      --subspec       Explicit subspec (repeatable); only without --consumers.
      --merge-consumers
                      With --consumers: stage the union of all selections instead of
                      refusing consumers that select different subspecs.
      --dependency-map
                      {"dependencies":{"NetLayer":{"url":"https://...","product":"NetLayer"}}};
                      maps pods this pod depends on to Swift packages.
      --out           generate only: directory to create. It must not exist; its parent must.

    ALL COMMANDS
      --max-files     Cap on source and resource files per pod (default \(Limits.maxFiles)).

    SAMPLES
      cd ios && pod2swiftpm migrate                      # what would happen
      pod2swiftpm migrate --out SwiftPackages            # write the packages
      pod2swiftpm plan --podspec Fixtures/AuroraKit/AuroraKit.podspec.json \\
        --source-root Fixtures/AuroraKit --consumers Fixtures/consumers.aurora.json

    EXIT CODES
      0  ok (warnings allowed); for migrate, every pod converts or maps (or --allow-partial
         was given and some do); with --out, the files were written
      1  blocked: a blocker diagnostic stops the run; nothing was written
      2  usage error
      3  input/output error (unreadable input, existing or nested output, input changed)

    plan and generate print the plan JSON; migrate prints a summary, or JSON with --json.
    The source tree, Podfile, Pods/ and .xcodeproj are never modified.

    """

    public static func run(arguments: [String], out: (String) -> Void, err: (String) -> Void) -> Int32 {
        guard let cmd = arguments.first else { err(helpText); return 2 }
        if ["help", "--help", "-h"].contains(cmd) { out(helpText); return 0 }
        if ["version", "--version"].contains(cmd) { out("pod2swiftpm \(version)\n"); return 0 }
        if cmd == "migrate" { return migrate(Array(arguments.dropFirst()), out: out, err: err) }
        guard cmd == "plan" || cmd == "generate" else {
            err("unknown command '\(cmd)'\n\(helpText)")
            return 2
        }
        var podspec: String?, root: String?, consumers: String?, outDir: String?, dependencyMap: String?
        var subspecs: [String] = []
        var mergeConsumers = false
        var maxFiles = Limits.maxFiles
        var i = 1
        func value(_ flag: String) -> String? {
            i += 1
            return i < arguments.count ? arguments[i] : nil
        }
        while i < arguments.count {
            let a = arguments[i]
            var v: String?
            switch a {
            case "--podspec", "--source-root", "--consumers", "--subspec", "--out", "--dependency-map", "--max-files":
                v = value(a)
                guard v != nil else { err("missing value for \(a)"); return 2 }
            case "--merge-consumers":
                mergeConsumers = true
                i += 1
                continue
            case "--help", "-h":
                out(helpText); return 0
            default:
                err("unknown option '\(a)'"); return 2
            }
            switch a {
            case "--podspec": podspec = v
            case "--source-root": root = v
            case "--consumers": consumers = v
            case "--subspec": subspecs.append(v!)
            case "--dependency-map": dependencyMap = v
            case "--max-files":
                guard let n = parseMaxFiles(v!) else { err("--max-files must be a number from 1 to 100000"); return 2 }
                maxFiles = n
            default: outDir = v
            }
            i += 1
        }
        guard let ps = podspec, let sr = root else { err("--podspec and --source-root are required"); return 2 }
        if consumers != nil && !subspecs.isEmpty { err("--subspec cannot be combined with --consumers"); return 2 }
        if mergeConsumers && consumers == nil { err("--merge-consumers needs --consumers"); return 2 }
        if cmd == "plan" && outDir != nil { err("--out is only valid with generate"); return 2 }
        if cmd == "generate" && outDir == nil { err("generate requires --out"); return 2 }

        let opts = PlanOptions(podspecPath: ps, sourceRoot: sr, consumersPath: consumers, subspecs: subspecs,
                               dependencyMapPath: dependencyMap, mergeConsumers: mergeConsumers, maxFiles: maxFiles)
        do {
            let plan: Plan
            if let o = outDir {
                plan = try Generator.stage(opts, outPath: o)
            } else {
                plan = try Planner.plan(opts)
            }
            out(try PlanEncoder.encode(plan) + "\n")
            return plan.status == "ok" ? 0 : 1
        } catch {
            err("\(error)\n")
            return 3
        }
    }

    static func parseMaxFiles(_ s: String) -> Int? {
        guard let n = Int(s), (1...100_000).contains(n) else { return nil }
        return n
    }

    static func migrate(_ args: [String], out: (String) -> Void, err: (String) -> Void) -> Int32 {
        var o = MigrationOptions()
        var json = false
        var specRepos: [String] = []
        var i = 0
        while i < args.count {
            let a = args[i]
            switch a {
            case "--json": json = true; i += 1; continue
            case "--allow-partial": o.allowPartial = true; i += 1; continue
            case "--no-known-packages": o.useKnownPackages = false; i += 1; continue
            case "--help", "-h": out(helpText); return 0
            case "--project", "--out", "--map", "--dependency-map", "--pod", "--podspec-dir", "--spec-repos", "--umbrella", "--max-files":
                guard i + 1 < args.count else { err("missing value for \(a)"); return 2 }
                let v = args[i + 1]
                switch a {
                case "--project": o.projectPath = v
                case "--out": o.outPath = v
                case "--map", "--dependency-map": o.mapPath = v
                case "--pod": o.pods.append(v)
                case "--podspec-dir": o.podspecDirs.append(v)
                case "--spec-repos": specRepos.append(v)
                case "--umbrella": o.umbrellaName = v
                default:
                    guard let n = parseMaxFiles(v) else { err("--max-files must be a number from 1 to 100000"); return 2 }
                    o.maxFiles = n
                }
                i += 2
            default:
                err("unknown option '\(a)' for migrate (see pod2swiftpm help)"); return 2
            }
        }
        if !specRepos.isEmpty { o.specRepoDirs = specRepos }
        do {
            let report = try Migrator.run(o)
            out(json ? try MigrationEncoder.encode(report) + "\n" : MigrationText.summary(report))
            let ok = report.status == "ok" || (report.status == "partial" && o.allowPartial)
            return ok ? 0 : 1
        } catch {
            err("\(error)\n")
            return 3
        }
    }
}
