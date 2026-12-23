#!/bin/sh
# Builds the module host for Bifrost Dev and signs it ad hoc.
#
# Usage: scripts/build-module-host.sh
#
# The module host runs a module's JavaScript in its own sandboxed process. Bifrost Dev finds it at
# .build/module-host/bifrost-module-host, through the BifrostModuleHost key of
# Config/Debug-Info.plist, and with no host there Settings > Modules says to run this script. The
# script builds the host in debug with SwiftPM, copies it there and signs it ad hoc with the
# hardened runtime and no entitlements, as <id>.native-dev.module-host, where <id> is
# BIFROST_RELEASE_BUNDLE_ID in Config/Base.xcconfig. The Release app carries its own host, which
# scripts/release/build-app.sh builds.
#
# The script only builds and signs the host. It never runs it.
#
# Exit 0: the host is built and its signature verifies. Exit 1: a step failed, and the script says
# which.

# -f: no file name expansion. -u: an unset variable is an error.
set -fu

here=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$here/release/lib.sh"
root=$(dirname "$here")
# Stop before any build or rm when the parent folder isn't the repo.
if [ ! -f "$root/Bifrost.xcodeproj/project.pbxproj" ]; then
    fail "$root is not the repo: it has no Bifrost.xcodeproj/project.pbxproj"
fi
cd "$root" || exit 1

base_id=$(sed -n 's/^[[:space:]]*BIFROST_RELEASE_BUNDLE_ID[[:space:]]*=[[:space:]]*//p' \
    Config/Base.xcconfig | sed 's/[[:space:]]*$//')
case $base_id in
    '' | *[!A-Za-z0-9.-]*) fail "Config/Base.xcconfig has no single BIFROST_RELEASE_BUNDLE_ID." ;;
esac
host_id=$base_id.native-dev.module-host

out=.build/module-host
host=$out/bifrost-module-host

echo "build the host"
# CI's flags, as in check.sh's package_swift, so this shares the build of the tests.
# shellcheck disable=SC2086
set -- -c debug --package-path Packages/Bifrost --scratch-path .build/pkg \
    ${BIFROST_SWIFT_FLAGS:-}
swift build "$@" --product bifrost-module-host -Xswiftc -warnings-as-errors ||
    fail "The host build failed."
bin=$(swift build "$@" --show-bin-path) || fail "SwiftPM gave no build folder for the host."
[ -f "$bin/bifrost-module-host" ] || fail "The build made no $bin/bifrost-module-host."

# The copy goes to a new file that then replaces the old host, so a Bifrost Dev that's starting a
# module never sees half a file.
echo "copy the host to $host"
mkdir -p "$out" || fail "Couldn't make $out."
rm -f "$host.new"
cp "$bin/bifrost-module-host" "$host.new" || fail "Couldn't copy the host to $out."

echo "sign the host as $host_id"
codesign --force --sign - --options runtime --timestamp=none --identifier "$host_id" \
    "$host.new" || fail "codesign couldn't sign the host."
codesign --verify --strict --verbose=2 "$host.new" || fail "The host's signature isn't valid."
mv -f "$host.new" "$host" || fail "Couldn't put the host at $host."

echo "Built $host."
