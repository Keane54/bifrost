#!/bin/sh
# How scripts/check.sh runs the package's tests, in three shares. check.sh sources this file, and
# modules/test/ci-workflow.test.ts tries it with a fake swift.
#
# The script that sources it sets logs and keep_going, and has package_swift, which runs swift build
# or swift test on the package.

# The test bundles of a share, or nothing when there's no such share. Building a bundle takes most
# of the time and goes by its lines, but Reviews' tests also run far longer than any other's, and
# HeimdallTests' share goes with the module host's checks, which need that bundle. So they'd still
# be about even if each had a Mac of its own. A new test target goes in one of them.
# Usage: test_share <number>
test_share() {
    case $1 in
        1) echo BifrostReviewsTests BifrostLayoutTests ;;
        2)
            echo BifrostWindowsTests BifrostReviewsUITests BifrostSessionsTests \
                BifrostFoundationTests BifrostDailyUpdateTests BifrostChatTests \
                BifrostLiveTests BifrostDictationTests BifrostHealthTests BifrostKeyboardTests \
                BifrostLookTests BifrostModuleHostCoreTests
            ;;
        3) echo HeimdallTests BifrostAppTests BifrostSettingsTests ;;
    esac
}

# Fails unless each test target, which is a folder in the one it's given, is in exactly one share.
# Usage: check_shares <folder of the test targets>
check_shares() {
    number=1
    shared=""
    while bundles=$(test_share "$number") && [ -n "$bundles" ]; do
        shared="$shared $bundles"
        number=$((number + 1))
    done
    wrong=no
    for target in $(ls "$1") $shared; do
        times=0
        for bundle in $shared; do
            [ "$bundle" != "$target" ] || times=$((times + 1))
        done
        if [ ! -d "$1/$target" ] || [ "$times" -ne 1 ]; then
            echo "error: $target has to be a test target in one share, and it's in $times" \
                "(test_share in scripts/check-tests.sh)"
            wrong=yes
        fi
    done
    [ "$wrong" = no ]
}

# The module workspace's tests that need a Mac: the dev command's watcher is made for kqueue and
# FSEvents, and the two workflow tests run steps of the signing workflows, which call plutil and the
# like. No other test file can have the same name as one of these.
mac_module_tests() {
    echo framework/test/dev.test.ts framework/test/dev-watch.test.ts \
        test/host-check-workflow.test.ts test/release-workflow.test.ts
}

# Builds and runs one share of the package's tests in the test sandbox. Warnings are errors. The
# tests open no window in front and never activate the test process.
#
# Each bundle is a group of its own, one after another. Some of the tests that open no window run
# timers on the real clock (the tag timing), and others load the main actor. A test's time limit
# runs while it waits for the main actor, so in one group with the window tests Heimdall's tests
# spent most of theirs in that queue. run-sandboxed.sh limits how many run at once.
#
# With --keep-going every group runs, as one test that fails in the first says nothing about the
# others, and the step still fails at the end.
#
# Every share's bundles build in one go, as a build of each on its own plans it all again and leaves
# cores idle. check.sh has done that in a step before the shares, so they find nothing left to
# build, and it's here too for a share that runs by itself after an edit. When that build fails, a
# share tries its own bundles, so a mistake in one doesn't hide what the others' tests say, and when
# one of its own doesn't build no group runs against an older one. swift test --skip-build wants
# every bundle of the package to be there, whatever its filter, unless --test-product names one.
# swift test --help leaves that option out, and it takes one bundle a run.
# Usage: package_tests <share>
package_tests() {
    failed_groups=""
    passed_tests=0
    bundles=$(test_share "$1")
    if [ -z "$bundles" ]; then
        echo "error: there's no share $1 (test_share in scripts/check-tests.sh)"
        return 1
    fi
    build_started=$(date +%s)
    unbuilt=""
    if ! package_swift build --build-tests; then
        for bundle in $bundles; do
            package_swift build --product "$bundle" || { unbuilt=$bundle && break; }
        done
    fi
    step_built=$(($(date +%s) - build_started))
    [ -z "$unbuilt" ] || return 1
    for bundle in $bundles; do
        test_bundle "$bundle" || break
    done
    if [ -n "$failed_groups" ]; then
        echo "failed test groups:$failed_groups"
        return 1
    fi
    step_tests=$passed_tests
}

# Runs the tests of one bundle. The tests of finished copies in BifrostReviewsTests go first, by
# themselves: each copies whole folders and starts git dozens of times, and next to the other 1,900
# on a runner's three cores one took over its three minutes. The filter and the skip are the same
# pattern, so every test is in exactly one of the two.
# Usage: test_bundle <bundle>
heavy_tests='SavedCopiesTests'
test_bundle() {
    if [ "$1" = BifrostReviewsTests ]; then
        test_group "$1-copies" --test-product "$1" --filter "$heavy_tests" &&
            test_group "$1" --test-product "$1" --skip "$heavy_tests"
    else
        test_group "$1" --test-product "$1"
    fi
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
        if [ "$runs" -gt 0 ] && [ "$runs" -eq "$passed" ]; then
            # How many tests ran, for the summary, from the line each good run ends with.
            count=$(LC_ALL=C sed -n 's/.*Test run with \([0-9]*\) tests* .*passed after.*/\1/p' \
                "$group_log" | awk '{ sum += $1 } END { print sum }')
            passed_tests=$((passed_tests + count))
            return
        fi
        echo "test group $group: only $passed of its $runs runs got to the end"
    fi
    failed_groups="$failed_groups $group"
    [ "$keep_going" = yes ]
}
