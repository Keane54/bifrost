#!/bin/sh
# Puts the module host into the Release app, at Contents/Helpers/bifrost-module-host.
#
# Usage: scripts/release/add-host.sh <app> <host>
#
# build-app.sh runs this once it has built the app and the host. The app runs the host it finds
# there and nowhere else (ModuleHostPath), and the sign job signs it with the app (sign-app.sh).
# The host has to be a 64-bit arm64 Mach-O executable and a real file, not a link or a script, and
# Helpers may hold nothing but the host, so nothing else gets into the app this way. A host that's
# already there is replaced, which lets the script run twice on the same app.
#
# Exit 0: the host is in the app with mode 0755. Exit 1: the script says why it isn't.
set -u
here=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$here/lib.sh"

[ $# -eq 2 ] || fail "usage: scripts/release/add-host.sh <app> <host>"
app=$1
host=$2
name=bifrost-module-host
[ ! -L "$app" ] && [ -d "$app/Contents" ] || fail "$app is not an app bundle."
[ ! -L "$app/Contents" ] || fail "Contents of $app is a symbolic link."
[ ! -L "$host" ] || fail "The host $host is a symbolic link, not the host itself."
[ -f "$host" ] || fail "There is no host at $host."
kind=$(file -b "$host") || fail "file couldn't read $host."
[ "$kind" = "Mach-O 64-bit executable arm64" ] ||
    fail "The host $host is not a 64-bit arm64 Mach-O executable (it is: $kind)."

helpers=$app/Contents/Helpers
[ ! -L "$helpers" ] || fail "Contents/Helpers of $app is a symbolic link."
if [ -e "$helpers" ]; then
    [ -d "$helpers" ] || fail "Contents/Helpers of $app is not a folder."
    # find lists every other entry, so a name with a newline in it can't pass for the host's.
    others=$(find "$helpers" -mindepth 1 -maxdepth 1 ! -name "$name") ||
        fail "find couldn't read $helpers."
    [ -z "$others" ] || fail "Contents/Helpers of $app holds more than the host:" \
        "$(printf '%s\n' "$others" | sed 's|^.*/||' | tr '\n' ' ')"
    if [ -L "$helpers/$name" ] || { [ -e "$helpers/$name" ] && [ ! -f "$helpers/$name" ]; }; then
        fail "Contents/Helpers/$name of $app is not a file."
    fi
fi

# The copy goes to a new file that then replaces any old one, so the app never holds half a host.
# It leaves out extended attributes, which codesign refuses in a bundle. A copy that fails takes
# its half-written file with it, or a second run would find Helpers holding more than the host.
mkdir -p "$helpers" && chmod 0755 "$helpers" || fail "Couldn't make $helpers."
rm -f "$helpers/$name.new"
if ! cp -X "$host" "$helpers/$name.new" || ! chmod 0755 "$helpers/$name.new"; then
    rm -f "$helpers/$name.new"
    fail "Couldn't copy the host to $helpers."
fi
mv -f "$helpers/$name.new" "$helpers/$name" || fail "Couldn't put the host at $helpers/$name."
echo "Added the host to $helpers/$name."
