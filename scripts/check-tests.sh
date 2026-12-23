#!/bin/sh
# How scripts/check.sh runs the package's tests, all of them or one share. check.sh sources this
# file, and modules/test/ci-workflow.test.ts tries it with a fake swift.
#
# The script that sources it sets logs, keep_going and share, and has package_swift, which runs
# swift build or swift test on the package.

# The bundles of one of CI's shares, or nothing when there's no such share. Building a bundle takes
# most of the time and goes by its lines, but Reviews' tests also run far longer than any other's,
# and the third share's runner has the module host's checks too, which need HeimdallTests. Every
# share builds the app's modules first, so more shares than this would mostly repeat that. A new
# test target goes in whichever share is quickest by then, and a new share in ci.yml's matrix too.
# Usage: test_share <number>
test_share() {
    case $1 in
        1) echo BifrostReviewsTests BifrostLayoutTests ;;
        2)
            echo BifrostWindowsTests BifrostSessionsTests BifrostFoundationTests \
                BifrostDailyUpdateTests BifrostChatTests BifrostLiveTests BifrostDictationTests \
                BifrostHealthTests BifrostKeyboardTests BifrostLookTests \
                BifrostModuleHostCoreTests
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

# Runs the package's tests in the test sandbox, all of them or one share. Warnings are errors. The
# tests open no window in front and never activate the test process.
#
# With --keep-going every group runs, as one test that fails in the first says nothing about the
# others, and the step still fails at the end. The build comes first by itself, so when it fails no
# group runs against an older one.
package_tests() {
    failed_groups=""
    passed_tests=0
    if [ -n "$share" ]; then
        share_tests || return 1
    else
        all_tests || return 1
    fi
    if [ -n "$failed_groups" ]; then
        echo "failed test groups:$failed_groups"
        return 1
    fi
    step_tests=$passed_tests
}

# Every test, in three groups that share one build. The first group opens no window: Foundation,
# Layout, Sessions, Live, Settings and Dictation. The second is HeimdallTests, and the third is the
# rest, most of which open windows. Some tests of the first group run timers on the real clock (the
# tag timing), and the others load the main actor, so no two groups run at the same time. Every
# test of a group starts at once and its time limit runs while it waits for the main actor, so in
# one group with the window tests Heimdall's tests spent most of theirs in that queue.
no_window_tests='^Bifrost(Foundation|Layout|Sessions|Live|Settings|Dictation)Tests\.'
heimdall_tests='^HeimdallTests\.'
all_tests() {
    package_swift build --build-tests || return 1
    test_group no-window --filter "$no_window_tests" &&
        test_group heimdall --filter "$heimdall_tests" &&
        test_group rest --skip "$no_window_tests" --skip "$heimdall_tests"
    return 0
}

# The bundles of the share, and only those get built. Each one is a group of its own, so the three
# groups above stay apart here too. swift test --skip-build wants every bundle of the package to be
# there, whatever its filter, unless --test-product names one. swift test --help leaves that option
# out, and it takes one bundle a run.
share_tests() {
    bundles=$(test_share "$share")
    if [ -z "$bundles" ]; then
        echo "error: there's no share $share (test_share in scripts/check-tests.sh)"
        return 1
    fi
    for bundle in $bundles; do
        package_swift build --product "$bundle" || return 1
    done
    for bundle in $bundles; do
        test_group "$bundle" --test-product "$bundle" || break
    done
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
