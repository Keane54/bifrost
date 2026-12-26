#!/bin/sh
# Starts the signed app as a whole and checks it's still running after 20 s.
#
# Usage: scripts/release/start-check.sh <app> [<seconds>]
#
# The Release workflow's check-app job runs this on the app of the update ZIP, before anything's
# published. Nothing else starts the Release build with its windows and its updater, and a copy that
# crashes as it starts can't update itself out of it. The app starts from its main executable, so
# the script knows which process it is and what it exits with.
#
# The app passes when it's still running after the wait and macOS wrote no crash report for it or
# for its module host in that time. Then it's stopped with SIGKILL. When it doesn't pass, the script
# shows what it printed and the start of each report.
#
# It only runs on a GitHub runner, as on your Mac it'd be a second Bifrost on your own data.
#
# Exit 0: the app passed. Exit 1: the script says what went wrong.
set -u
here=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$here/lib.sh"

[ $# -eq 1 ] || [ $# -eq 2 ] || fail "usage: scripts/release/start-check.sh <app> [<seconds>]"
app=$1
wait_seconds=${2:-20}
[ "${GITHUB_ACTIONS-}" = true ] ||
    fail "This starts Bifrost itself, so it only runs on a GitHub runner."
main=$(plutil -extract CFBundleExecutable raw -o - "$app/Contents/Info.plist" 2>/dev/null) ||
    fail "The Info.plist of $app has no CFBundleExecutable."
program="$app/Contents/MacOS/$main"
[ -f "$program" ] && [ -x "$program" ] || fail "There is no app that can run at $program."

temp=$(temp_folder) || fail "Couldn't make a temporary folder."
trap 'rm -rf "$temp"' EXIT
said=$temp/said
mark=$temp/started
: >"$mark"
reports() {
    find "$HOME/Library/Logs/DiagnosticReports" -name '*ifrost*.ips' -newer "$mark" 2>/dev/null
}

"$program" </dev/null >"$said" 2>&1 &
pid=$!
started=$(date +%s)
while kill -0 "$pid" 2>/dev/null && [ $(($(date +%s) - started)) -lt "$wait_seconds" ]; do
    sleep 0.2
done
problem=""
if kill -0 "$pid" 2>/dev/null; then
    [ -z "$(reports)" ] ||
        problem="The app left a crash report within $wait_seconds s of its start."
    kill -KILL "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
else
    code=0
    wait "$pid" 2>/dev/null || code=$?
    problem="The app was gone within $wait_seconds s of its start, and it exited $code."
    # macOS writes the report a moment after the crash.
    started=$(date +%s)
    while [ -z "$(reports)" ] && [ $(($(date +%s) - started)) -lt 10 ]; do sleep 0.5; done
fi
if [ -n "$problem" ]; then
    echo "The app printed:"
    head -c 4000 "$said"
    reports | while read -r report; do
        printf '\n%s:\n' "${report##*/}"
        head -c 4000 "$report"
    done
    echo
    fail "$problem"
fi
echo "The app was still running $wait_seconds s after it started, with no crash report."
