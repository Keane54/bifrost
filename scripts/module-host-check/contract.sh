#!/bin/sh
# Runs the renderer contract: the host check app, built ad hoc from this checkout, runs the test
# module in the real module host, so the renderer's output meets what Heimdall accepts. The
# contract job of the host check workflow runs it on each pull request and push to main that
# changes React, the renderer, the host or the check app, and it runs the same way on a Mac.
#
# Usage: scripts/module-host-check/contract.sh
#
# The report goes to .build/module-host-check/contract-report.json, and the script prints it too.
# It exits with the check app's own code, so 0 when every check passed and 1 when one failed. It
# also exits 1 when the build failed, and 2 for a bad argument.

# -f: no file name expansion. -u: an unset variable is an error.
set -fu

here=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$here/../release/lib.sh"
root=$(cd "$here/../.." && pwd) || exit 1
if [ ! -f "$root/Bifrost.xcodeproj/project.pbxproj" ]; then
    fail "$root is not the repo: it has no Bifrost.xcodeproj/project.pbxproj"
fi
cd "$root" || exit 1

if [ $# -gt 0 ]; then
    echo "usage: scripts/module-host-check/contract.sh" >&2
    exit 2
fi

out=.build/module-host-check
report=$out/contract-report.json
# A report from an earlier run must never stand in for this one, so it goes before the build.
rm -f "$report"

# With no identity, build.sh signs ad hoc, which is all the check app needs to run here.
"$here/build.sh" || fail "The check app build failed, so the contract didn't run."

code=0
"$out/Bifrost Module Host Check.app/Contents/MacOS/module-host-check" --ci >"$report" || code=$?
cat "$report"
exit "$code"
