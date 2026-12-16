#!/bin/sh
# Starts the module host of a signed app on its own and checks it sandboxes itself (T4a).
#
# Usage: scripts/release/host-check.sh <host binary>
#
# The Release workflow's check-app job runs this on Contents/Helpers/bifrost-module-host of the app
# the sign job made, before anything's published. The host starts here with an empty environment
# (env -i), stdin from /dev/null and nothing open past descriptors 0 to 2, the way Bifrost starts
# it, so it turns its sandbox on, runs its self-test and says hello, then ends at the end of its
# input. Its hello comes before it makes its JavaScript engine, so this proves the sandbox and the
# self-test under the release signature but not JavaScriptCore, which the signed run of
# module-host-check.yml covers.
#
# The host passes when it prints exactly the hello below, the one a host that passed its
# self-test sends, and exits 0 within 10 s. Anything it writes to stderr is shown but doesn't fail
# the check. A host still running after 10 s is stopped with SIGKILL.
#
# Exit 0: the host passed. Exit 1: the script says what went wrong.
set -u
here=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$here/lib.sh"

[ $# -eq 1 ] || fail "usage: scripts/release/host-check.sh <host binary>"
host=$1
[ -f "$host" ] && [ -x "$host" ] || fail "There is no host that can run at $host."

# HostReply.hello with protocol 2 and every probe refused, as the host writes it, keys sorted.
hello='{"protocol":2,"selfTest":{"fds":"closed","lookup":"denied","read":"denied",'
hello="$hello"'"socket":"denied","spawn":"denied","write":"denied"},"type":"hello"}'
wait_seconds=10

temp=$(temp_folder) || fail "Couldn't make a temporary folder."
trap 'rm -rf "$temp"' EXIT
out=$temp/stdout
err=$temp/stderr

# The subshell closes every descriptor it holds past 2, then becomes env and then the host, so the
# host has only 0 to 2 and $! is the host itself. /dev/fd also lists the one ls opens for itself,
# which isn't open here, and closing a descriptor that isn't open does nothing.
(
    for fd in $(ls /dev/fd); do
        case $fd in
            0 | 1 | 2) ;;
            *) eval "exec $fd>&-" ;;
        esac
    done
    exec env -i "$host" </dev/null >"$out" 2>"$err"
) &
pid=$!

# The wait is measured on the clock rather than by counting sleeps, as each sleep can take much
# longer to start on a busy machine. date only gives whole seconds, so the host gets between 10
# and 11 s.
started=$(date +%s)
while kill -0 "$pid" 2>/dev/null && [ $(($(date +%s) - started)) -le "$wait_seconds" ]; do
    sleep 0.1
done
stopped=""
if kill -0 "$pid" 2>/dev/null; then
    kill -KILL "$pid" 2>/dev/null
    stopped=yes
fi
code=0
wait "$pid" || code=$?

if [ -s "$err" ]; then
    echo "The host wrote this to stderr:"
    cat "$err"
fi
[ -z "$stopped" ] || fail "The host was still running 10 s after it started, with nothing to" \
    "read, so it was stopped."
case $code in
    0) ;;
    71) fail "The host exited 71, as it couldn't turn its sandbox on." ;;
    72) fail "The host exited 72, as its self-test found the sandbox let something through:" \
        "$(cat "$out")" ;;
    *) fail "The host exited $code, and it should end with 0 at the end of its input." ;;
esac
[ "$(cat "$out")" = "$hello" ] && [ "$(wc -l <"$out")" -eq 1 ] ||
    fail "The host didn't say the hello of a host that passed its self-test. It printed:" \
        "$(head -c 2000 "$out")"
echo "The host turned its sandbox on, passed its self-test, said hello with protocol 2 and" \
    "ended at the end of its input."
