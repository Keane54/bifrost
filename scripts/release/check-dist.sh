#!/bin/sh
# Checks that dist/ holds the files of a release of one version, before semantic-release publishes
# them (docs/release.md).
#
# Usage: scripts/release/check-dist.sh <version> [<folder>]
#
# semantic-release runs this script in the publish job of the Release workflow, as the prepareCmd
# of the exec plugin (.releaserc.json), with the version of the tag that it is about to make. The
# sign job made the files before, with prepare.sh, for the version that the dry run of the check
# job found. So when semantic-release finds another version now, the release stops before the
# tag. The folder is dist/ of the repo when the argument is not there.
# The checks: the folder holds the DMG Bifrost-arm64.dmg, the update ZIP
# Bifrost-<version>-arm64-mac.zip, appcast.xml and notes.md, and nothing else; the DMG and the ZIP
# aren't empty; appcast.xml has the version and the address of that ZIP in the release of the tag
# v<version>.
# The script is POSIX sh, and it needs no macOS tool.
#
# Exit 0: the files are correct. Exit 1: the script prints the reason.
set -u
here=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$here/lib.sh"
root=$(cd "$here/../.." && pwd) || exit 1

if [ $# -ne 1 ] && [ $# -ne 2 ]; then
    fail "usage: scripts/release/check-dist.sh <version> [<folder>]"
fi
version=$1
dist=${2:-$root/dist}
is_version "$version" || fail "\"$version\" is not a version of the form 1.2.3."
[ -d "$dist" ] || fail "There is no folder $dist. The sign job makes the files (prepare.sh)."

zip_name="Bifrost-$version-arm64-mac.zip"
wanted=$(printf '%s\n' Bifrost-arm64.dmg "$zip_name" appcast.xml notes.md | LC_ALL=C sort)
found=$(ls -A "$dist" | LC_ALL=C sort) || fail "Cannot list $dist."
[ "$found" = "$wanted" ] || fail "$dist must hold exactly the files" \
    "$(printf '%s' "$wanted" | tr '\n' ' '), but it holds: $(printf '%s' "$found" | tr '\n' ' ')"
for name in Bifrost-arm64.dmg "$zip_name"; do
    [ -s "$dist/$name" ] || fail "$name in $dist is empty."
done

appcast="$dist/appcast.xml"
for text in "<sparkle:version>$version</sparkle:version>" \
    "/releases/download/v$version/$zip_name\""; do
    grep -F -q -- "$text" "$appcast" || fail "appcast.xml has no \"$text\"."
done
echo "The files in $dist are the files of version $version."
