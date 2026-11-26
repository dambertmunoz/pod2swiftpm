import Foundation

public enum CLI {
    public static let version = "0.1.0"

    public static let helpText = """
    pod2swiftpm \(version) - dry-run plan / staged Package.swift for a Swift-only JSON podspec

    USAGE
      pod2swiftpm plan     --podspec <spec.json> --source-root <dir> [options]
      pod2swiftpm generate --podspec <spec.json> --source-root <dir> [options] --out <new-dir>
      pod2swiftpm help | version

    OPTIONS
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

    SAMPLE
      pod2swiftpm plan --podspec Fixtures/AuroraKit/AuroraKit.podspec.json \\
        --source-root Fixtures/AuroraKit --consumers Fixtures/consumers.aurora.json

    EXIT CODES
      0  plan ok (warnings allowed); for generate, files were staged
      1  plan is blocked by one or more blocker diagnostics; nothing was written
      2  usage error
      3  input/output error (unreadable input, existing or nested output, input changed)

    The plan JSON is written to stdout. The source tree, Podfile and .pbxproj are never modified.

    """

    public static func run(arguments: [String], out: (String) -> Void, err: (String) -> Void) -> Int32 {
        guard let cmd = arguments.first else { err(helpText); return 2 }
        if ["help", "--help", "-h"].contains(cmd) { out(helpText); return 0 }
        if ["version", "--version"].contains(cmd) { out("pod2swiftpm \(version)\n"); return 0 }
        guard cmd == "plan" || cmd == "generate" else {
            err("unknown command '\(cmd)'\n\(helpText)")
            return 2
        }
        var podspec: String?, root: String?, consumers: String?, outDir: String?, dependencyMap: String?
        var subspecs: [String] = []
        var mergeConsumers = false
        var i = 1
        func value(_ flag: String) -> String? {
            i += 1
            return i < arguments.count ? arguments[i] : nil
        }
        while i < arguments.count {
            let a = arguments[i]
            var v: String?
            switch a {
            case "--podspec", "--source-root", "--consumers", "--subspec", "--out", "--dependency-map":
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
                               dependencyMapPath: dependencyMap, mergeConsumers: mergeConsumers)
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
}
