#!/bin/sh
# Runs the checked-in synthetic fixtures in a fresh scratch directory.
set -eu
ios=0
legacy=0
for arg; do
    case "$arg" in
        --ios) ios=1 ;;
        --compare-cocoapods) ios=1; legacy=1 ;;
        *) printf 'Usage: %s [--ios] [--compare-cocoapods]\n' "$0" >&2; exit 2 ;;
    esac
done
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
# The checks below copy the working tree; a fixture file that git ignores would pass here and
# be missing on CI, so refuse that first.
if command -v git >/dev/null 2>&1 && git -C "$root" rev-parse --git-dir >/dev/null 2>&1; then
    ignored=$(git -C "$root" ls-files --others --ignored --exclude-standard -- Fixtures | grep -v '^Fixtures/Consumer/Staged/' || true)
    if [ -n "$ignored" ]; then
        printf 'These fixture files are ignored by git and would be missing on CI:\n%s\n' "$ignored" >&2
        exit 1
    fi
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/pod2swiftpm-check.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/Fixtures/Consumer"
cp -R "$root/Package.swift" "$root/Sources" "$root/Tests" "$work"
cp -R "$root/Fixtures/AuroraKit" "$root/Fixtures/TinyKit" "$root/Fixtures/Conversions" "$root/Fixtures/Migrations" \
    "$root/Fixtures/consumers.aurora.json" "$work/Fixtures"
cp -R "$root/Fixtures/Consumer/AppA" "$root/Fixtures/Consumer/AppB" "$root/Fixtures/Consumer/project.yml" "$work/Fixtures/Consumer"
mkdir -p "$work/Fixtures/PackageSmokeTests"
cp -R "$root/Fixtures/PackageSmokeTests/Package.swift" "$root/Fixtures/PackageSmokeTests/Tests" "$work/Fixtures/PackageSmokeTests"
cd "$work"

swift package dump-package > cli-manifest.json
swift test
cli="$(swift build --show-bin-path)/pod2swiftpm"
spec=Fixtures/AuroraKit/AuroraKit.podspec.json
sources=Fixtures/AuroraKit
cons=Fixtures/consumers.aurora.json
"$cli" --help >/dev/null
"$cli" plan --podspec "$spec" --source-root "$sources" --consumers "$cons" > plan-a.json
"$cli" plan --podspec "$spec" --source-root "$sources" --consumers "$cons" > plan-b.json
cmp plan-a.json plan-b.json
cat > mixed.json <<'JSON'
{"consumers":[{"target":"AppA","subspecs":[]},{"target":"AppB","subspecs":["UI"]}]}
JSON
code=0
"$cli" generate --podspec "$spec" --source-root "$sources" --consumers mixed.json --out Mixed > mixed-plan.json || code=$?
test "$code" -eq 1
test ! -e Mixed
grep -q '"E_EXPLICIT_ROOT_CONTENT"' mixed-plan.json
mkdir Fixtures/Consumer/Staged
staged=Fixtures/Consumer/Staged/AuroraKit
"$cli" generate --podspec "$spec" --source-root "$sources" --consumers "$cons" --out "$staged" > staged.json
code=0
"$cli" generate --podspec "$spec" --source-root "$sources" --consumers "$cons" --out "$staged" >/dev/null 2> overwrite.err || code=$?
test "$code" -eq 3
"$cli" generate --podspec Fixtures/TinyKit/TinyKit.podspec.json --source-root Fixtures/TinyKit --out TinyKit > tiny.json
swift package --package-path "$staged" dump-package > aurora-manifest.json
swift package --package-path TinyKit dump-package > tiny-manifest.json
swift test --package-path Fixtures/PackageSmokeTests

# Replay every recorded conversion with the built binary: plan output and exit code must
# match the golden files, and each generated manifest must evaluate in SwiftPM.
mkdir "$work/conversions"
for case_dir in "$work"/Fixtures/Conversions/*/; do
    case_dir=${case_dir%/}
    name=$(basename "$case_dir")
    for spec_file in "$case_dir"/pod/*.podspec.json; do spec_name=$(basename "$spec_file"); done
    extra=""
    if [ -f "$case_dir/args.txt" ]; then extra=$(tr '\n' ' ' < "$case_dir/args.txt"); fi
    code=0
    # $extra is unquoted on purpose: args.txt holds CLI words without spaces.
    (cd "$case_dir" && "$cli" plan --podspec "pod/$spec_name" --source-root pod $extra) \
        > "$work/conversions/$name.plan.json" || code=$?
    cmp "$work/conversions/$name.plan.json" "$case_dir/expected/plan.json"
    if [ -f "$case_dir/expected/Package.swift" ]; then
        test "$code" -eq 0
        (cd "$case_dir" && "$cli" generate --podspec "pod/$spec_name" --source-root pod $extra \
            --out "$work/conversions/$name") > /dev/null
        cmp "$work/conversions/$name/Package.swift" "$case_dir/expected/Package.swift"
        swift package --package-path "$work/conversions/$name" dump-package > /dev/null
        # The Objective-C layouts (header folders, search paths, the Swift re-export) are
        # only proven by compiling; these two fixtures build on the macOS host.
        case "$name" in
            18-mixed-swift-objc-split|19-objc-only-pod)
                swift build --package-path "$work/conversions/$name" > "$work/conversions/$name.build.log" 2>&1 \
                    || { tail -40 "$work/conversions/$name.build.log" >&2; exit 1; }
                printf 'conversion %s: compiled\n' "$name" ;;
        esac
    else
        test "$code" -eq 1
    fi
    printf 'conversion %s: ok\n' "$name"
done

# Replay every recorded whole-project migration: the dry-run report and summary must match,
# the written files and manifests too, every manifest must evaluate, and case 01 (local
# packages only, Swift and Objective-C) must compile.
mkdir "$work/migrations"
for case_dir in "$work"/Fixtures/Migrations/*/; do
    case_dir=${case_dir%/}
    name=$(basename "$case_dir")
    set -- migrate --project project
    if [ -d "$case_dir/repos" ]; then set -- "$@" --spec-repos repos; fi
    if [ -f "$case_dir/args.txt" ]; then
        while IFS= read -r word; do [ -n "$word" ] && set -- "$@" "$word"; done < "$case_dir/args.txt"
    fi
    code=0
    (cd "$case_dir" && "$cli" "$@" --json) > "$work/migrations/$name.json" || code=$?
    cmp "$work/migrations/$name.json" "$case_dir/expected/report.json"
    (cd "$case_dir" && "$cli" "$@") > "$work/migrations/$name.txt" || true
    cmp "$work/migrations/$name.txt" "$case_dir/expected/summary.txt"
    if [ -f "$case_dir/expected/written.txt" ]; then
        test "$code" -eq 0
        out="$work/migrations/$name"
        (cd "$case_dir" && "$cli" "$@" --out "$out") > /dev/null
        (cd "$out" && find . -type f | sed 's|^\./||' | LC_ALL=C sort) > "$work/migrations/$name.written"
        LC_ALL=C sort "$case_dir/expected/written.txt" | cmp - "$work/migrations/$name.written"
        for manifest in "$out"/*/Package.swift; do
            pkg=$(basename "$(dirname "$manifest")")
            cmp "$manifest" "$case_dir/expected/packages/$pkg/Package.swift"
            swift package --package-path "$out/$pkg" dump-package > /dev/null
        done
        if [ "$name" = 01-app-with-every-pod-source ]; then
            swift build --package-path "$out/AppDependencies" > "$work/migrations/$name.build.log" 2>&1 \
                || { tail -40 "$work/migrations/$name.build.log" >&2; exit 1; }
            printf 'migration %s: compiled\n' "$name"
        fi
    else
        test "$code" -eq 1
    fi
    printf 'migration %s: ok\n' "$name"
done

if [ "$ios" -eq 1 ]; then
    command -v xcodegen >/dev/null
    command -v xcodebuild >/dev/null
    cd "$work/Fixtures/Consumer"
    xcodegen generate
    pbx=ConsumerDemo.xcodeproj/project.pbxproj
    grep -q 'XCLocalSwiftPackageReference' "$pbx"
    grep -q 'relativePath = Staged/AuroraKit' "$pbx"
    if grep -Eq 'PBXShellScriptBuildPhase|XCRemoteSwiftPackageReference|\[CP\]|Pods/' "$pbx"; then
        echo 'Unexpected script, CocoaPods, or remote package in SwiftPM consumer' >&2
        exit 1
    fi
    for app in AppA AppB; do
        xcodebuild -project ConsumerDemo.xcodeproj -scheme "$app" -sdk iphonesimulator \
            -destination 'generic/platform=iOS Simulator' -derivedDataPath "$work/DerivedSwiftPM" \
            -disableAutomaticPackageResolution CODE_SIGNING_ALLOWED=NO build > "$work/$app.swiftpm.log" 2>&1 \
            || { tail -80 "$work/$app.swiftpm.log" >&2; exit 1; }
        printf 'SwiftPM %s: ' "$app"
        grep 'BUILD SUCCEEDED' "$work/$app.swiftpm.log"
        resource=$(find "$work/DerivedSwiftPM/Build/Products/Debug-iphonesimulator/$app.app" -type f -name greeting.txt)
        test -f "$resource"
        cmp "$resource" "$work/Fixtures/AuroraKit/AuroraKit/Assets/greeting.txt"
    done
fi

if [ "$legacy" -eq 1 ]; then
    pod=$(command -v pod)
    command -v sandbox-exec >/dev/null
    cd "$work"
    mkdir -p Legacy/SpecRepo Legacy/PodHome Legacy/PodCache
    # Keep legacy inputs separate; only this checked-in synthetic pod is integrated.
    cd Legacy
    cp -R "$work/Fixtures/AuroraKit" LegacyPod
    cp -R "$work/Fixtures/Consumer/AppA" "$work/Fixtures/Consumer/AppB" .
    awk '
        /^name: ConsumerDemo$/ { print "name: LegacyConsumer"; next }
        /^packages:/ { packages=1; next }
        /^targets:/ { packages=0 }
        packages { next }
        /^    dependencies:/ { deps=2; next }
        deps>0 { deps--; next }
        { print }
    ' "$work/Fixtures/Consumer/project.yml" > project.yml
    if grep -Eq 'package:|^packages:' project.yml; then exit 1; fi
    xcodegen generate
    git -c init.templateDir= init -q SpecRepo
    git -C SpecRepo -c core.hooksPath=/dev/null -c user.name=Fixture -c user.email=fixture@example.invalid \
        commit --allow-empty -qm 'Empty local fixture source'
    cat > Podfile <<'RUBY'
source "file://#{File.join(__dir__, 'SpecRepo')}"
platform :ios, '15.0'
project 'LegacyConsumer.xcodeproj'
use_frameworks! :linkage => :static
target('AppA') { pod 'AuroraKit', :path => 'LegacyPod' }
target('AppB') { pod 'AuroraKit', :path => 'LegacyPod' }
RUBY
    env -i HOME="$PWD/PodHome" PATH="$PATH" TMPDIR="${TMPDIR:-/tmp}" USER="${USER:-fixture}" \
        LOGNAME="${LOGNAME:-fixture}" LANG=en_US.UTF-8 CP_HOME_DIR="$PWD/PodHome" CP_CACHE_DIR="$PWD/PodCache" \
        COCOAPODS_DISABLE_STATS=true GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 \
        sandbox-exec -p '(version 1) (allow default) (deny network*)' "$pod" install
    grep -q 'AuroraKit/Core' Podfile.lock
    grep -q 'AuroraKit/UI' Podfile.lock
    if grep -q 'AuroraKit/Extras' Podfile.lock; then exit 1; fi
    for app in AppA AppB; do
        generated="Pods/Target Support Files/Pods-$app/Pods-$app-resources.sh"
        grep -Fq 'install_resource "${PODS_ROOT}/../LegacyPod/AuroraKit/Assets/greeting.txt"' "$generated"
        xcodebuild -workspace LegacyConsumer.xcworkspace -scheme "$app" -sdk iphonesimulator \
            -destination 'generic/platform=iOS Simulator' -derivedDataPath "$work/DerivedCocoaPods" \
            -disableAutomaticPackageResolution CODE_SIGNING_ALLOWED=NO build > "$work/$app.pods.log" 2>&1 \
            || { tail -80 "$work/$app.pods.log" >&2; exit 1; }
        printf 'CocoaPods %s: ' "$app"
        grep 'BUILD SUCCEEDED' "$work/$app.pods.log"
        resource=$(find "$work/DerivedCocoaPods/Build/Products/Debug-iphonesimulator/$app.app" -type f -name greeting.txt)
        test -f "$resource"
        cmp "$resource" "$work/Fixtures/AuroraKit/AuroraKit/Assets/greeting.txt"
    done
fi
