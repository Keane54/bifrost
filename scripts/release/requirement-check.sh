#!/bin/sh
# Checks that macOS will take a release's app for the same app as the releases before it.
#
# Usage: scripts/release/requirement-check.sh <app> [<SHA-256>]
#
# macOS goes by an app's designated requirement, which names its bundle ID and the Developer ID
# team that signed it. An update with another one would lose the permissions people gave the copy
# they have, and the keychain items it saved. Everything else the release checks takes the team
# from the certificate and the bundle ID from the app, so it would pass if either of them changed.
#
# So the requirement every release has had is fixed here, as the SHA-256 of its binary form, since
# only Config/Base.xcconfig can hold the bundle ID. Never change it to get a release through: find
# out what changed in the app instead. "codesign --display --requirements -" on an installed copy
# shows what it should be. A test gives a value of its own.
#
# This only reads what the app says of itself. "codesign --verify", which check-app runs first,
# makes sure the signature lives up to it.
#
# Exit 0: it's the same. Exit 1: the script says what the app has.
set -u
here=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$here/lib.sh"

[ $# -eq 1 ] || [ $# -eq 2 ] ||
    fail "usage: scripts/release/requirement-check.sh <app> [<SHA-256>]"
app=$1
wanted=${2:-02696ae5953760342b0afbc77635442607072110f2ed014ab830074fe2ece16b}

# codesign puts "# " in front of a requirement nobody wrote out when they signed, as in a release.
requirement=$(codesign --display --requirements - "$app" 2>/dev/null |
    sed -n 's/^\(# \)\{0,1\}designated => //p')
[ -n "$requirement" ] || fail "codesign shows no designated requirement of $app."
temp=$(temp_folder) || fail "Couldn't make a temporary folder."
trap 'rm -rf "$temp"' EXIT
csreq -r "=$requirement" -b "$temp/requirement" || fail "csreq can't read \"$requirement\"."
found=$(openssl dgst -sha256 -r "$temp/requirement" | cut -d ' ' -f 1)
[ "$found" = "$wanted" ] || fail "The app's designated requirement isn't the one the releases" \
    "before it have, so macOS wouldn't take it for the same app. It's: $requirement"
echo "The app has the designated requirement of the releases before it."
