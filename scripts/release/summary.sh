#!/bin/sh
# Prints what somebody wrote about a release, for the top of its notes (docs/release.md, "Release
# notes").
#
# Usage: scripts/release/summary.sh <version>
#
# That's docs/releases/<version>.md, in Markdown. semantic-release runs this as the generateNotesCmd
# of the exec plugin (.releaserc.json) and puts the notes of the commits under it. Most releases
# have no such file. Then this prints nothing, and the notes of the commits are all there is.
set -u
here=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$here/lib.sh"

[ $# -eq 1 ] || fail "usage: scripts/release/summary.sh <version>"
is_version "$1" || fail "\"$1\" is not a version of the form 1.2.3."
file="$here/../../docs/releases/$1.md"
[ ! -f "$file" ] || cat "$file"
