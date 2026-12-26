#!/bin/sh
# Takes the symbol table of its own code out of the Release app, which is about half of its size.
#
# Usage: scripts/release/strip-app.sh <app> <dSYM>
#
# build-app.sh runs this straight after the Xcode build. A crash report of a stripped app has
# addresses in place of the names of functions, and only the dSYM of the same build turns them
# back, so this checks that it's there and belongs to this executable before it takes anything out.
# The build job keeps it with the run (docs/release.md).
#
# Only the app's own executable is stripped, not Sparkle and not the module host. strip breaks the
# signature that the build gave the executable and gives it an ad hoc one, which is fine here, as
# the sign job signs the app later.
#
# Exit 0: the executable has no local symbols. Exit 1: the script says why, and changed nothing.
set -u
here=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$here/lib.sh"

[ $# -eq 2 ] || fail "usage: scripts/release/strip-app.sh <app> <dSYM>"
binary=$1/Contents/MacOS/Bifrost
symbols=$2
[ ! -L "$binary" ] && [ -f "$binary" ] || fail "There is no executable at $binary."
[ -d "$symbols" ] || fail "There is no dSYM at $symbols."

# Prints the UUID and the architecture of each part of an executable or a dSYM.
uuids() {
    xcrun dwarfdump --uuid "$1" 2>/dev/null | awk '$1 == "UUID:" { print $2, $3 }' | sort
}
own=$(uuids "$binary")
[ -n "$own" ] || fail "$binary has no UUID."
[ "$own" = "$(uuids "$symbols")" ] || fail "The dSYM $symbols is of another build than $binary."

before=$(stat -f '%z' "$binary") || fail "stat couldn't read $binary."
new=$binary.new
if ! xcrun strip -x -o "$new" "$binary" || [ "$(uuids "$new")" != "$own" ] ||
    ! chmod 0755 "$new"; then
    rm -f "$new"
    fail "Couldn't strip $binary."
fi
mv -f "$new" "$binary" || fail "Couldn't put the stripped executable at $binary."
echo "Stripped $binary from $before to $(stat -f '%z' "$binary") bytes."
