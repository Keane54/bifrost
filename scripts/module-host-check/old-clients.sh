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
# line sees, the host inventory and the user's locale included, that a field edit's seq reaches the
# module, and the cap on calls in flight. "Same bundle in the real host" runs one bundle, from
# Fixtures/SameBundle, on a Bifrost with Slack and on one without, and "Runtime contract in the
# real host" runs the probe in Fixtures/RuntimeContract, which checks what JavaScriptCore has and
# lacks on this macOS against the module runtime's table. The host puts its own sandbox on
# before it reads anything, and macOS won't let a process that's already in a sandbox do that, so
# these tests can't run in the test sandbox with the rest (scripts/run-sandboxed.sh) and run here
# instead, with BIFROST_TEST_MODULE_HOST naming the host. They write no file and start nothing but
# the host, which can't read your files, write, connect or start anything, and whose self-test
# proves that before Bifrost sends it the module.
#
# It needs the host scripts/build-module-host.sh builds into .build/module-host. The tests build
# in .build/pkg with the same flags as check.sh's tests step, so after that step there's nothing
# left to build. On a runner that has only its share of the bundles, --test-product keeps swift test
# from building the rest (scripts/check-tests.sh). The run must end with each suite in the list
# below passing on its own, so a filter that missed one, or a suite that was skipped, fails too,
# and a green suite can't hide another that never ran. A new real-host suite goes in both the
# filter and the list. A test that fails outside the listed suites, such as in the old clients'
# fixture checks, fails the run too.
#
# Exit 0: every suite passed. Exit 1: the host is missing, a suite failed or didn't run, or another
# test failed.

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
    ${BIFROST_SWIFT_FLAGS:-} --test-product HeimdallTests \
    --filter 'HeimdallTests\.(OldClient|(ModuleRuntime|SameBundle|RuntimeContract)RealHostTests)' \
    >"$out" 2>&1 || code=$?
cat "$out"
# Each suite gets its own line, a failed one told apart from one that never ran. A suite that
# started and never finished, as when the test process crashed or was killed partway, failed too.
# fail runs in a subshell here, so it prints its line and the loop goes on to the next suite, and
# swift's own exit status still gets its line after them.
problems=0
for suite in "Old clients in the real host" "Module runtime in the real host" \
    "Same bundle in the real host" "Runtime contract in the real host"; do
    grep -qF "Suite \"$suite\" passed" "$out" && continue
    problems=1
    if grep -qF -e "Suite \"$suite\" failed" -e "Suite \"$suite\" started" "$out"; then
        (fail "Suite $suite failed.")
    else
        (fail "Suite $suite didn't run.")
    fi
done
[ "$code" -eq 0 ] || fail "A test failed in the real host (swift test exited $code)."
[ "$problems" -eq 0 ] || exit 1
echo "Every real-host suite passed."
