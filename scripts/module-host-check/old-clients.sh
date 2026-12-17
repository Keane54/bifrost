#!/bin/sh
# Runs HeimdallTests' real-host suites, the old clients among them, through the real module host.
#
# Usage: scripts/module-host-check/old-clients.sh
#
# The old clients are modules built with older SDKs and kept compiled in
# Packages/Bifrost/Tests/HeimdallTests/Fixtures/OldClients, each with a README saying where it came
# from. HeimdallTests' "Old clients in the real host" suite runs each one in the real
# bifrost-module-host, with its calls answered by Heimdall's router over the sample services, and
# checks what the old client saw. "Module runtime in the real host" checks what a module's first
# line sees, the host inventory included, and "Same bundle in the real host" runs one bundle, from
# Fixtures/SameBundle, on a Bifrost with Slack and on one without. The host puts its own sandbox on
# before it reads anything, and macOS won't let a process that's already in a sandbox do that, so
# these tests can't run in the test sandbox with the rest (scripts/run-sandboxed.sh) and run here
# instead, with BIFROST_TEST_MODULE_HOST naming the host. They write no file and start nothing but
# the host, which can't read your files, write, connect or start anything, and whose self-test
# proves that before Bifrost sends it the module.
#
# It needs the host scripts/build-module-host.sh builds into .build/module-host. The tests build
# in .build/pkg with the same flags as check.sh's tests step, so after that step there's nothing
# left to build. The run must end with each suite in the list below passing on its own, so a
# filter that missed one, or a suite that was skipped, fails too, and a green suite can't hide
# another that never ran. A new real-host suite goes in both the filter and the list.
#
# Exit 0: every suite passed. Exit 1: the host is missing, a test failed or a suite didn't run.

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
    echo "usage: scripts/module-host-check/old-clients.sh" >&2
    exit 2
fi

host=$root/.build/module-host/bifrost-module-host
[ -x "$host" ] || fail "There's no host at $host, so run scripts/build-module-host.sh first."

mkdir -p .build/check || fail "Couldn't make .build/check."
out=.build/check/old-clients-swift-test.log
code=0
BIFROST_TEST_MODULE_HOST=$host swift test --package-path Packages/Bifrost \
    --scratch-path .build/pkg --disable-sandbox -Xswiftc -warnings-as-errors \
    --filter 'HeimdallTests\.(OldClient|ModuleRuntimeRealHostTests|SameBundleRealHostTests)' \
    >"$out" 2>&1 || code=$?
cat "$out"
[ "$code" -eq 0 ] || fail "A test failed in the real host (swift test exited $code)."
for suite in "Old clients in the real host" "Module runtime in the real host" \
    "Same bundle in the real host"; do
    grep -qF "Suite \"$suite\" passed" "$out" ||
        fail "The suite \"$suite\" didn't run, so nothing in it was checked."
done
echo "The old clients, the module runtime and the same bundle passed in the real host."
