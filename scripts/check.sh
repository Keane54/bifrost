#!/bin/sh
# The check of the whole repo. CI runs it on each push, and you run it before each commit.
#
# Usage: scripts/check.sh [--clean] [--keep-going] [--phase <phase>]
#        scripts/check.sh --summary
#
# The script runs each step in order. It prints "ok <step>" or "FAIL <step>" for each step.
# The steps tests and smoke-debug run in the test sandbox (scripts/run-sandboxed.sh), which refuses
# the real shared state and the network. The steps resolve and modules-install fetch packages, so
# they run outside it. So does modules, as the module workspace's tests need pnpm's own store and
# cache, though none of them reaches the network. So does old-clients, as the real module host it
# runs can't put its own sandbox on inside another (scripts/module-host-check/old-clients.sh), and
# contract for the same reason.
# The full output of each step goes to .build/check/<step>.log.
# The script stops at the first failed step and exits 1.
# With --keep-going, it runs each step and reports each failure in one run, as CI does. A step
# that needs the output of an earlier step that failed prints "skip <step> (needs <steps>)". At
# the end the script lists the failed and the skipped steps and exits 1.
# After all steps pass, it prints "all checks passed" and exits 0.
# With --phase, it runs only the steps of that phase, and for the steps those need it goes by what
# the last run of the other phases found. CI runs each phase as a step of its own that way, so the
# run's page shows where it is. A new phase needs its step in .github/workflows/ci.yml too, which
# modules/test/ci-workflow.test.ts checks.
# With --summary, it runs nothing and prints the results of the last run in Markdown, for CI. It
# exits 1 unless every step passed.
# With --clean, the script removes the .build folder when the run ends.
#
# The script never starts the Release build. It only builds that app.
# After the build, it removes that app from the LaunchServices database.

set -u

clean=no
keep_going=no
only_phase=""
summarise=no
usage() {
    echo "usage: scripts/check.sh [--clean] [--keep-going] [--phase <phase>], or --summary"
    exit 1
}
while [ $# -gt 0 ]; do
    case "$1" in
        --clean) clean=yes ;;
        --keep-going) keep_going=yes ;;
        --summary) summarise=yes ;;
        --phase)
            only_phase=${2:-}
            [ -n "$only_phase" ] || usage
            shift
            ;;
        *) usage ;;
    esac
    shift
done

# Go to the root of the repo, from any current folder.
script_dir=$(cd "$(dirname "$0")" && pwd) || exit 1
root=$(dirname "$script_dir")
# Stop before the steps and before "rm -rf" when the parent folder is not the repo.
if [ ! -f "$root/Bifrost.xcodeproj/project.pbxproj" ]; then
    echo "error: $root is not the repo: it has no Bifrost.xcodeproj/project.pbxproj" >&2
    exit 1
fi
cd "$root" || exit 1

logs=".build/check"
# The Debug and Release builds each get their own DerivedData folder. In one folder they share the
# SDK stat cache and the generated module maps, so each build made the other compile every module
# again, and CI couldn't reuse its cached Release build.
debug_data=".build/xcode"
release_data=".build/xcode-release"
debug_products="$debug_data/Build/Products/Debug"
release_products="$release_data/Build/Products/Release"
mkdir -p "$logs" || exit 1

finish() {
    if [ "$clean" = yes ]; then
        rm -rf "$root/.build"
    fi
}
trap finish EXIT
trap 'exit 1' HUP INT TERM

. "$script_dir/check-steps.sh"
begin_steps

# Xcode asks a person one time to trust each build plug-in of a Swift package (SwiftTerm has one).
# A CI runner has no person to answer, so the build stops at "Validate plug-in". Thus in CI only
# (GitHub sets CI=true), the build skips that check. The CI job holds no secret, and
# Package.resolved pins each package. A local run keeps the prompt of Xcode, so a person must
# trust each new plug-in.
# Usage: xcode_build <configuration> <DerivedData folder>
xcode_build() {
    set -- -configuration "$1" -derivedDataPath "$2"
    if [ "${CI:-}" = true ]; then
        set -- "$@" -skipPackagePluginValidation
    fi
    xcodebuild -project Bifrost.xcodeproj -scheme Bifrost "$@" \
        -destination 'platform=macOS,arch=arm64' -clonedSourcePackagesDirPath .build/spm build
}

# The Release app has the bundle ID of the Electron app. After the build, the LaunchServices
# database has the Release app. Then macOS can open the Release app in place of the Electron app.
ls_frameworks=/System/Library/Frameworks/CoreServices.framework/Frameworks
lsregister=$ls_frameworks/LaunchServices.framework/Support/lsregister

# The names of the code that only a Debug build has (#if DEBUG). scripts/debug_only_names.py
# gives the types of each file that #if DEBUG wraps: the debug test port, the US key map that
# the test port types with, the fake speech engine, and the debug bench with its plan and its
# frame counter. So a new type of such a file is in the check at once. This list adds the
# Debug-only members of other files: the key focus of a test home and of the tests, the parts of
# the shell that only the test port reads or calls, the form of the Service status panel that its
# tests read, the local remotes of the review clones of a test home (RepoGit), and the count of
# a channel's messages Slack's reader holds and whether Heimdall's channel picker has its list,
# which the test port reads, and the shell's ops for the screenshot copy with the picker's ticks
# behind them. Each name must match only symbols of the Debug-only code. One name on each line.
debug_only_members='actAsKeyForTestHome
actsAsKey
overviewsState
importState
sortOverview
OverviewSortRefusal
settingsState
changeSettings
liveDetailsState
skillsPluginState
runPluginAction
sessionsState
resumeSession
backgroundPhase
eventsState
usageState
watchlistState
showInfoState
reviewsState
releaseNotesState
dailyUpdateState
performanceState
testPortState
testPortOp
shownForm
runDailyTest
runReviewsTest
actionsState
runTestAction
sendTestText
localRemotesForTestHome
localRemotesConfig
cachedCount
channelsLoaded
pickerForTest
openTestSection
sizeTestWindow
setTestFrame
installTestModule
TestInstallEnd
runHeimdallTest
tickTestChannels
runSlackTest
testHomeState
testPanelItem
testSlackStatus'

# The floor of the Debug-only types: the main type of each Debug-only file. debug_only_names.py
# fails when one of these names is not in its list. So a change that removes the #if DEBUG of
# such a file, or that moves its #endif up, does not remove the names of the file from the check
# with no error. Add the main type of each new Debug-only file here. ProcessMetrics is the main
# type of Metrics.swift.
debug_type_floor=BenchPlan,BenchRunner,FakeSpeechEngine,ProcessMetrics,SettingsPatch,\
TestActionDriver,TestPortHandler,TestPortMessage,TestPortServer,USKeyboard

# Prints the symbols of each Mach-O file in the executable folder and the frameworks of an app.
# The script only reads the files. It never starts the app.
app_symbols() {
    find "$1/Contents/MacOS" "$1/Contents/Frameworks" -type f 2>/dev/null | while read -r file; do
        if file -b "$file" | grep -q 'Mach-O'; then
            nm "$file" 2>/dev/null
        fi
    done
}

# The names of code that each build has: the app delegate of the app target and the services of
# the app module. One name on each line.
always_names='AppDelegate
AppServices'

# Returns 0 when the symbols in $1 have each name of the list in $2. Else prints the first missing
# name and returns 1. grep -c reads all its input (grep -q can stop early, and then printf writes
# to a closed pipe).
has_each_name() {
    for symbol in $2; do
        if ! printf '%s\n' "$1" | grep -c -F "$symbol" >/dev/null; then
            echo "$symbol"
            return 1
        fi
    done
}

# The Release app must not have the Debug-only code. Two controls make sure that the search can
# read the symbols: the Release app must have the names of each build, and the Debug app must
# have each Debug-only name. So a missing, moved or stripped binary does not pass.
check_release_symbols() {
    release_app=$1
    debug_app="$root/$debug_products/Bifrost Dev.app"
    if ! debug_types=$(python3 -I scripts/debug_only_names.py --require "$debug_type_floor" \
        Packages/Bifrost/Sources App); then
        echo "debug_only_names.py: no complete list of the Debug-only types"
        return 1
    fi
    debug_only_names="$debug_types
$debug_only_members"
    release_symbols=$(app_symbols "$release_app")
    if ! missing=$(has_each_name "$release_symbols" "$always_names"); then
        echo "nm: the control failed: the Release app has no symbol with $missing"
        return 1
    fi
    found=$(printf '%s\n' "$release_symbols" | grep -F -c "$debug_only_names")
    if [ "$found" -ne 0 ]; then
        echo "nm: the Release app has $found symbols of the Debug-only code:"
        printf '%s\n' "$release_symbols" | grep -F "$debug_only_names" | sed -n '1,20p'
        return 1
    fi
    if ! missing=$(has_each_name "$(app_symbols "$debug_app")" "$debug_only_names"); then
        echo "nm: the control failed: the Debug app has no symbol with $missing"
        return 1
    fi
    echo "nm: the Release app has no symbol of the Debug-only code"
}

# Builds the Release app, then removes it from the LaunchServices database. Then it reads the
# symbols of the Release app (it never starts the app).
# The result is the result of the build and of the symbol check. A failure of lsregister does
# not change it. The step log records the result of lsregister.
build_release() {
    xcode_build Release "$release_data"
    build_status=$?
    release_app="$root/$release_products/Bifrost.app"
    if [ -d "$release_app" ]; then
        "$lsregister" -u "$release_app"
        ls_status=$?
        if [ "$ls_status" -eq 0 ]; then
            echo "lsregister: removed $release_app from the LaunchServices database"
        else
            echo "lsregister: FAILED with exit $ls_status to remove $release_app"
        fi
    fi
    [ "$build_status" -eq 0 ] || return "$build_status"
    check_release_symbols "$release_app"
}

# The compiled code of the copy of a fork must not call the Swift or the Objective-C runtime:
# after a fork, a lock that another thread held stays locked, and the copy can wait on it for
# ever. The step reads the PTYProcess object files of the Debug and the Release build with nm and
# objdump. It changes no file.
fork_child() {
    scripts/check-fork-child.sh 'PTYProcessC11forkAndExec' \
        "$(pty_object "$debug_data" Debug)" "$(pty_object "$release_data" Release)"
}

# Prints the PTYProcess object file of a build. Xcode 27 calls a package target's folder
# BifrostSessions-t.build, and older versions BifrostSessions.build. With neither there, it prints
# the new name, so the check fails on the missing file. With both there (an old build in the same
# folder), it prints the newer file.
# Usage: pty_object <DerivedData folder> <configuration>
pty_object() {
    objects="$1/Build/Intermediates.noindex/Bifrost.build/$2"
    file=Objects-normal/arm64/PTYProcess.o
    new="$objects/BifrostSessions-t.build/$file"
    old="$objects/BifrostSessions.build/$file"
    if [ -f "$old" ] && { [ ! -f "$new" ] || [ "$old" -nt "$new" ]; }; then
        echo "$old"
    else
        echo "$new"
    fi
}

# Expects exit 2 from smoke.sh: it must refuse the Release app and not start it.
refuse_release() {
    scripts/smoke.sh "$release_products/Bifrost.app"
    [ "$?" -eq 2 ]
}

# Installs the module workspace in modules/ from its lockfile, then fills pnpm's metadata cache and
# store with what a scaffolded module installs, because the scaffold's clean-machine test installs a
# module offline and pnpm resolves it from that cache (modules/scripts/seed-offline.ts). Both need
# the network, so the step runs outside the test sandbox, as resolve does.
modules_install() {
    pnpm --dir modules install --frozen-lockfile --ignore-scripts &&
        pnpm --dir modules seed-offline
}

# The module workspace's build, type check and tests. On GitHub, Vitest also writes its results as
# JSON for the total in the summary, and it doesn't write a summary of its own, as each Vitest that
# a test starts would add another. The total is only for show: the exit status says what passed.
# It's "run test", as pnpm takes --reporter for itself after a plain "test".
modules_test() {
    if [ "${GITHUB_ACTIONS:-}" != true ]; then
        pnpm --dir modules test
        return
    fi
    json="$root/$logs/modules-tests.json"
    env -u GITHUB_STEP_SUMMARY pnpm --dir modules run test --reporter=default --reporter=json \
        --outputFile.json="$json" || return 1
    step_tests=$(node -p 'JSON.parse(fs.readFileSync(process.argv[1], "utf8")).numPassedTests' \
        "$json") || step_tests=""
}

# Resolves the dependencies of the package, outside the test sandbox. The sandbox refuses the
# network, so the test step needs the resolved package. The step uses the scratch folder of the
# test step.
resolve_package() {
    swift package resolve --package-path Packages/Bifrost --scratch-path .build/pkg
}

# Runs the tests of all modules of the package in the test sandbox, in three groups that share one
# build. The first group opens no window: Foundation, Layout, Sessions, Live, Settings and
# Dictation. The second is HeimdallTests, and the third is the rest, most of which open windows.
# Some tests of the first group run timers on the real clock (the tag timing), and the others load
# the main actor, so no two groups run at the same time. Every test of a group starts at once and
# its time limit runs while it waits for the main actor, so in one group with the window tests
# Heimdall's tests spent most of theirs in that queue. Warnings are errors. The tests open no window
# in front and never activate the test process.
#
# With --keep-going every group runs, as one test that fails in the first says nothing about the
# others, and the step still fails at the end. The build comes first by itself, so when it fails no
# group runs against an older one.
no_window_tests='^Bifrost(Foundation|Layout|Sessions|Live|Settings|Dictation)Tests\.'
heimdall_tests='^HeimdallTests\.'
package_tests() {
    failed_groups=""
    package_swift build --build-tests || return 1
    test_group no-window --filter "$no_window_tests" &&
        test_group heimdall --filter "$heimdall_tests" &&
        test_group rest --skip "$no_window_tests" --skip "$heimdall_tests"
    if [ -n "$failed_groups" ]; then
        echo "failed test groups:$failed_groups"
        return 1
    fi
    # How many tests ran, from the line each good run ends with, which test_group has counted.
    step_tests=$(LC_ALL=C sed -n 's/.*Test run with \([0-9]*\) tests* .*passed after.*/\1/p' \
        "$logs"/tests-no-window.log "$logs"/tests-heimdall.log "$logs"/tests-rest.log |
        awk '{ sum += $1 } END { print sum }')
}

# Runs one group of the package's tests on the build that's there. The first argument is the
# group's name and the rest choose its tests. It fails only when the groups after it shouldn't run.
# Since Xcode 27 each test target in a group is a run of its own, and a group only passes when
# every run that started has the line Swift Testing ends a good one with, as a test process can
# leave part way with exit 0, which happened once with 207 tests still going.
test_group() {
    group=$1
    shift
    echo "test group $group"
    group_log="$logs/tests-$group.log"
    package_swift test --skip-build "$@" >"$group_log" 2>&1
    group_status=$?
    cat "$group_log"
    if [ "$group_status" -eq 0 ]; then
        runs=$(LC_ALL=C grep -c 'Test run started' "$group_log")
        passed=$(LC_ALL=C grep -c 'Test run with [0-9]* tests* .*passed after' "$group_log")
        [ "$runs" -gt 0 ] && [ "$runs" -eq "$passed" ] && return
        echo "test group $group: only $passed of its $runs runs got to the end"
    fi
    failed_groups="$failed_groups $group"
    [ "$keep_going" = yes ]
}

# Runs swift build or swift test on the package in the test sandbox, with the flags both need to
# share one build. The first argument is the command and the rest are its own.
package_swift() {
    swift_command=$1
    shift
    scripts/run-sandboxed.sh swift "$swift_command" --package-path Packages/Bifrost \
        --scratch-path .build/pkg --disable-sandbox -Xswiftc -warnings-as-errors "$@"
}

# Builds the modules of the app in the release configuration with SwiftPM, with warnings as
# errors. Xcode builds the targets of the package with -suppress-warnings, so no Xcode build shows
# a warning of the package. This build finds a warning in the code of a Release build, for example
# a value that only a #if DEBUG branch reads. The target BifrostApp needs each module of the app.
# The test support module is not in it: it uses Debug-only code.
package_release() {
    swift build --package-path Packages/Bifrost --scratch-path .build/pkg -c release \
        --target BifrostApp -Xswiftc -warnings-as-errors
}

# The generator's check, against wire.lock.json as the commit in BIFROST_PROTOCOL_BASE has it
# when that's set, as CI sets it to the PR's base or the commit before the push. Without it a
# local run compares with origin/main where this branch left it, but CI fails, as a base the
# check picked for itself there could be the change's own lock.
capabilities_check() {
    if [ -n "${BIFROST_PROTOCOL_BASE:-}" ]; then
        node modules/protocol/generate.ts --check --base "$BIFROST_PROTOCOL_BASE"
    elif [ "${CI:-}" = true ]; then
        echo "error: CI didn't set BIFROST_PROTOCOL_BASE, the commit whose wire.lock.json the" \
            "specs are checked against" >&2
        return 1
    else
        node modules/protocol/generate.ts --check
    fi
}

# The capabilities step's "Needs review" lines, which run_step only puts in the step's log, so
# they show in the output too, and on GitHub as warnings that the run's page lists. The generator
# also puts them in GitHub's step summary.
show_review() {
    in_phase && [ -f "$1" ] || return 0
    review=$(awk '/^Needs review/ { on = 1; print; next } on && /^  / { print; next } { on = 0 }' \
        "$1")
    [ -n "$review" ] || return 0
    printf '%s\n' "$review"
    if [ "${GITHUB_ACTIONS:-}" = true ]; then
        printf '%s\n' "$review" | sed -n -e 's/%/%25/g' \
            -e 's/^  \(.*\)$/::warning title=Wire lock needs review::\1/p'
    fi
}

phase repository "Validate repository"
run_step forbidden-selftest scripts/test-check-forbidden.sh
run_step rules-selftest scripts/test-check-rules.sh
run_step debug-names-selftest scripts/test-debug-only-names.sh
run_step rules python3 -I scripts/check_rules.py .
run_step forbidden python3 -I scripts/check_forbidden.py Packages App
# Node strips the types of the mod's TypeScript and runs it as it is, so the test of the Live
# details mod needs no build and no packages.
run_step live-mod node --test scripts/test-live-mod.ts

phase protocol "Verify protocol compatibility"
# The capability specs in modules/protocol against what's generated from them: it fails when a
# generated Swift or TypeScript file, or wire.lock.json, isn't what the specs make, and when a spec
# change would break a module that's already installed. It writes nothing, and Node runs the
# generator as it is, so it needs nothing installed.
run_step capabilities capabilities_check
show_review "$logs/capabilities.log"

phase modules-install "Install module dependencies"
run_step modules-install modules_install

# The module workspace: the framework, the scaffold, the host check's test module and the
# workspace's own tests of the workflows.
phase modules "Lint and test TypeScript"
# Biome's lint of the module workspace's TypeScript, with the rules in modules/biome.json. biome ci
# only reads, and the log lists only the errors, which are what fail the step, so the warnings
# can't push them past the 20 diagnostics Biome shows. Biome colours its output whenever the
# terminal type allows it, even into a file, so the colours are off for a log that reads plainly.
run_step modules-lint --after modules-install \
    pnpm --dir modules exec biome ci --colors=off --diagnostic-level=error
run_step modules --after modules-install modules_test

phase resolve "Resolve Swift packages"
run_step resolve resolve_package

phase tests "Run Swift tests"
run_step sandbox-selftest scripts/test-run-sandboxed.sh
run_step tests --after resolve package_tests

phase package-release "Check Release build warnings"
run_step package-release --after resolve package_release

phase module-host "Build module host"
# The module host that Bifrost Dev's Settings > Modules runs a module in, built and signed ad hoc
# into .build/module-host. It reuses the test step's build folder.
run_step module-host --after resolve scripts/build-module-host.sh

phase old-clients "Verify backwards compatibility"
# The modules built with older SDKs in the real module host, with Heimdall's router answering their
# calls, so a router change that breaks a module someone already built fails here. It runs the host
# from the step above. It reuses the test step's build but doesn't need that step to pass, as it
# builds the tests itself when they aren't there.
run_step old-clients --after resolve,module-host scripts/module-host-check/old-clients.sh

phase contract "Verify renderer contract"
# The renderer's output in the real module host, through the host check app, so a React or
# react-reconciler bump that breaks how modules draw fails here.
run_step contract --after modules-install,resolve,module-host scripts/module-host-check/contract.sh

phase build-debug "Build Debug app"
run_step build-debug xcode_build Debug "$debug_data"

phase release-scripts "Test release scripts"
# The self-test of the release scripts. It needs the Sparkle tools that the Debug build resolves
# into .build/spm. The test of the semantic-release config needs the pnpm packages, so CI runs it
# (ci.yml).
run_step release-selftest --after build-debug scripts/test-release.sh

phase bundle "Verify app bundle"
run_step bundled-selftest --after build-debug \
    scripts/test-check-bundled.sh "$debug_products/Bifrost Dev.app"
run_step bundled --after build-debug scripts/check-bundled.sh "$debug_products/Bifrost Dev.app"

phase build-release "Build Release app"
run_step build-release build_release

phase smoke "Run smoke tests"
run_step fork-child --after build-debug,build-release fork_child
run_step smoke-debug --after build-debug \
    scripts/run-sandboxed.sh scripts/smoke.sh "$debug_products/Bifrost Dev.app"
run_step refuse-release --after build-release refuse_release

finish_steps
