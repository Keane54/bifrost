#!/bin/sh
# How scripts/check.sh runs its steps, keeps their results and sums them up. check.sh sources this
# file, and modules/test/ci-workflow.test.ts tries it with fake steps.
#
# check.sh names a phase, then the steps in it, in the order they run. A run on its own does every
# phase. CI gives each phase an Actions step of its own (check.sh --phase), so the results go in a
# file, .build/check/results.tsv, where a later phase finds whether what it needs passed. Each line
# has the step, its phase, ok, failed or skipped, the seconds it took, and how many tests it ran
# when it says.
#
# The script that sources it sets these first:
#   logs        the folder of the logs and the results
#   keep_going  yes to go on after a failed step
#   only_phase  the one phase to run, or nothing for all of them
#   summarise   yes to run nothing and print the summary of the results
#
# CI's jobs each have some of the phases, and name theirs in CHECK_PHASES, with spaces, so the
# summary only goes by those. It lists the test targets of each phase
# tests-<number>, which test_share in check-tests.sh names.

results="$logs/results.tsv"
# The names of the failed and the skipped steps of this run.
failed=""
# The phases named so far, and the one the next steps are in.
phases=""
phase_id=""
phase_title=""

# Starts the results: a whole run starts them again, and a run of one phase only replaces its own.
begin_steps() {
    [ "$summarise" = no ] || return 0
    if [ -n "$only_phase" ] && [ -f "$results" ]; then
        kept=$(awk -F '\t' -v phase="$only_phase" '$2 != phase' "$results") || exit 1
        printf '%s' "$kept${kept:+
}" >"$results" || exit 1
    else
        : >"$results" || exit 1
    fi
}

# Starts a phase. The title is the name of its step in ci.yml and of its row in the summary.
# Usage: phase <id> <title>
phase() {
    [ "$summarise" = no ] || summarise_phase
    phase_id=$1
    phase_title=$2
    phases="$phases $1"
}

# Whether the steps of the current phase run.
in_phase() {
    [ "$summarise" = no ] && { [ -z "$only_phase" ] || [ "$only_phase" = "$phase_id" ]; }
}

# One field of a step's line in the results, or nothing when it has no line.
# Usage: result_of <step> <field>
result_of() {
    [ -f "$results" ] || return 0
    awk -F '\t' -v step="$1" -v field="$2" '$1 == step { print $field }' "$results"
}

# Usage: record <step> <ok, failed or skipped> <seconds> [<tests> [<seconds of building>]]
record() {
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$1" "$phase_id" "$2" "$3" "${4:-}" "${5:-}" >>"$results"
}

# Runs one step. The first argument is the step name. A step that needs the output of earlier
# steps names them after --after, in one argument with commas. The other arguments are the
# command. A step only runs when each step it needs has passed. A command that's a function of
# check.sh can set step_tests to how many tests it ran, and step_built to how many of its seconds
# went on building them, for the summary.
run_step() {
    name=$1
    shift
    if [ "$summarise" = yes ]; then
        phase_counts && summarise_step "$name"
        return
    fi
    in_phase || return 0
    if [ "${1:-}" = --after ]; then
        unmet=""
        for need in $(printf '%s' "$2" | tr ',' ' '); do
            [ "$(result_of "$need" 3)" = ok ] || unmet="$unmet${unmet:+, }$need"
        done
        shift 2
        if [ -n "$unmet" ]; then
            echo "skip $name (needs $unmet)"
            record "$name" skipped 0
            failed="$failed $name"
            return
        fi
    fi
    # A run of one phase is one that somebody watches on GitHub, so it also says which step has
    # started and how long each one took.
    took=""
    [ -z "$only_phase" ] || echo "start $name"
    step_tests=""
    step_built=""
    step_started=$(date +%s)
    "$@" >"$logs/$name.log" 2>&1
    step_status=$?
    step_seconds=$(($(date +%s) - step_started))
    [ -z "$only_phase" ] || took=" in $(duration "$step_seconds")"
    if [ "$step_status" -eq 0 ]; then
        record "$name" ok "$step_seconds" "$step_tests" "$step_built"
        echo "ok $name$took"
    else
        record "$name" failed "$step_seconds" "" "$step_built"
        echo "FAIL $name$took (log: $logs/$name.log)"
        show_failure "$name"
        if [ "$keep_going" = no ]; then
            exit 1
        fi
        failed="$failed $name"
    fi
}

# On GitHub, prints the lines of a failed step's log that say what failed (Swift Testing's, a
# compiler's and Vitest's), as they can be thousands of lines before the end, then the end of the
# log, and names the step in an annotation, so most failures can be read without downloading the
# logs. A test can print a line that reads as a workflow command, so GitHub takes no commands until
# it sees the token. The empty line is for a log whose last line doesn't end.
show_failure() {
    [ "${GITHUB_ACTIONS:-}" = true ] || return 0
    token="resume-$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
    echo "::stop-commands::$token"
    echo "What failed in $1.log, up to 40 lines:"
    LC_ALL=C grep -aE '✘|error: |(^|[^A-Za-z])FAIL ' "$logs/$1.log" | head -n 40 | cut -c 1-500
    echo "The last 40 lines of $1.log:"
    tail -n 40 "$logs/$1.log"
    echo
    echo "::$token::"
    echo "::error title=$phase_title::The $1 check failed. Its log is in this job's check-logs."
}

# Ends the run with its result.
finish_steps() {
    if [ "$summarise" = yes ]; then
        summarise_phase
        for expected in ${CHECK_PHASES:-}; do
            case " $phases " in
                *" $expected "*) ;;
                *)
                    echo "error: CHECK_PHASES has $expected, which is no phase of check.sh" >&2
                    summary_failed=yes
                    ;;
            esac
        done
        print_summary
        [ "$summary_failed" = no ]
        exit
    fi
    if [ -n "$only_phase" ]; then
        case " $phases " in
            *" $only_phase "*) ;;
            *)
                echo "error: check.sh has no phase $only_phase, only these:$phases" >&2
                exit 1
                ;;
        esac
    fi
    if [ -n "$failed" ]; then
        echo "failed or skipped:$failed"
        exit 1
    fi
    if [ -n "$only_phase" ]; then
        echo "all checks of $only_phase passed"
    else
        echo "all checks passed"
    fi
}

# Usage: duration <seconds>
duration() {
    if [ "$1" -ge 60 ]; then
        echo "$(($1 / 60))m $(($1 % 60))s"
    else
        echo "${1}s"
    fi
}

# --- The summary --------------------------------------------------------------------------------
#
# check.sh --summary goes through the same phases and steps as a run, so a step that never ran
# shows as "Not run" rather than going missing, and it exits 1 unless every step passed. It only
# prints names from check.sh, numbers and the address GitHub gave for the logs, never a test's
# output, so nothing in it needs escaping.

rows=""
failures=""
targets=""
summary_failed=no
phase_result=Passed
phase_seconds=0
phase_tests=""
phase_built=""

# Whether the current phase is one the summary goes by.
phase_counts() {
    case " ${CHECK_PHASES:-$phases} " in
        *" ${phase_id:-none} "*) ;;
        *) return 1 ;;
    esac
}

# Adds a step to its phase's row, which takes the worst result of its steps.
summarise_step() {
    case "$(result_of "$1" 3)" in
        ok) ;;
        failed)
            phase_result=Failed
            failures="$failures
- $phase_title: \`$1\` failed (\`$1.log\`)"
            ;;
        skipped) [ "$phase_result" = Failed ] || phase_result=Skipped ;;
        *) [ "$phase_result" != Passed ] || phase_result="Not run" ;;
    esac
    seconds=$(result_of "$1" 4)
    tests=$(result_of "$1" 5)
    built=$(result_of "$1" 6)
    case "$seconds" in "" | *[!0-9]*) ;; *) phase_seconds=$((phase_seconds + seconds)) ;; esac
    case "$tests" in "" | *[!0-9]*) ;; *) phase_tests=$((${phase_tests:-0} + tests)) ;; esac
    case "$built" in "" | *[!0-9]*) ;; *) phase_built=$((${phase_built:-0} + built)) ;; esac
}

# Turns the phase that just ended into a row of the table, unless it's another job's.
summarise_phase() {
    phase_counts || return 0
    time=$(duration "$phase_seconds")
    case "$phase_result" in
        Passed) ;;
        Failed) summary_failed=yes ;;
        *)
            summary_failed=yes
            [ "$phase_seconds" -gt 0 ] || time=""
            ;;
    esac
    rows="$rows
| $phase_title | $phase_result | $time | $phase_tests |"
    case "$phase_id" in
        tests-*)
            targets="$targets
- $phase_title: $(test_share "${phase_id#tests-}" | sed -e 's/[A-Za-z]\{1,\}/`&`/g' -e 's/ /, /g')"
            if [ -n "$phase_built" ]; then
                ran=$(duration $((phase_seconds - phase_built)))
                targets="$targets ($(duration "$phase_built") to build, $ran to run)"
            fi
            ;;
    esac
    phase_result=Passed
    phase_seconds=0
    phase_tests=""
    phase_built=""
}

# Prints the summary in Markdown. JOB_STATUS is the job's own result, as a step outside check.sh
# can fail too, and LOGS_URL is where the logs went, when they did.
print_summary() {
    if [ "$summary_failed" = no ] && [ "${JOB_STATUS:-success}" = success ]; then
        echo "### Checks passed"
    else
        echo "### Checks failed"
        if [ -n "$failures" ]; then
            printf '%s\n\nA skipped check needs one that failed.\n' "$failures"
        elif [ "$summary_failed" = yes ]; then
            printf '\nThe job stopped before it had run every check.\n'
        else
            printf '\nEvery check below passed, but another step of the job failed.\n'
        fi
    fi
    [ -z "${LOGS_URL:-}" ] || printf '\n[Download the logs](%s)\n' "$LOGS_URL"
    printf '\n| Check | Result | Duration | Tests |\n| --- | --- | ---: | ---: |%s\n' "$rows"
    [ -z "$targets" ] || printf '\nThe test targets of each Swift step:\n%s\n' "$targets"
}
