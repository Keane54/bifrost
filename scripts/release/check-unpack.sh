#!/bin/sh
# Checks what "ditto -x" unpacked, behind check-zip.sh, which only reads the ZIP. ditto writes
# whatever its stream of local entries holds, so if a ZIP ever fooled the check of its layout, the
# extra entry would land here, and this refuses it before any later step uses the folder.
#
# Usage: scripts/release/check-unpack.sh <folder> <top folder>
#
# The workflows unpack each ZIP into a folder of its own, so that folder has to hold exactly
# <top folder> and nothing beside it. ditto turns __MACOSX's entries back into extended
# attributes, so not even that is there. <top folder> has to be a real folder rather than a link,
# and every symbolic link inside it has to lead somewhere inside it too, as Sparkle's do. The check
# has to see everything to say that, so a folder it can't read and search, or an entry or a link
# it can't look at, is refused rather than skipped.
#
# Exit 0: the folder holds only <top folder>. Exit 1: the script says what else it found.
set -u
here=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$here/lib.sh"

[ $# -eq 2 ] || fail "usage: scripts/release/check-unpack.sh <folder> <top folder>"
[ -d "$1" ] && [ ! -L "$1" ] || fail "There is no folder at $1."

found=$(python3 -I - "$1" "$2" <<'EOF'
import os, stat, sys

folder, top = sys.argv[1], sys.argv[2]


def refuse(reason):
    print(reason)
    sys.exit(1)


def shown(path):
    return os.path.relpath(path, folder)


# A folder the check can't read and search could hide anything ditto put in it, such as a link
# that leads out, and ditto sets a folder's mode only once it has made what's inside.
def open_to_the_check(path):
    if not os.access(path, os.R_OK | os.X_OK):
        refuse(f"{shown(path)} is a folder the check can't read and search, so it can't see "
               "what's inside.")


# os.walk calls this when it can't list a folder, which it would otherwise skip without a word.
def unlisted(error):
    where = shown(error.filename) if error.filename else top
    refuse(f"{where} can't be listed ({error.strerror}), so the check can't see what's inside.")


try:
    names = sorted(os.listdir(folder))
except OSError as error:
    refuse(f"{folder} can't be listed ({error.strerror}).")
others = [name for name in names if name != top]
if others:
    refuse(f"{folder} holds {', '.join(others)} beside {top}.")
if not names:
    refuse(f"{folder} doesn't hold {top}.")
root = os.path.join(folder, top)
if os.path.islink(root) or not os.path.isdir(root):
    refuse(f"{top} isn't a folder.")
open_to_the_check(root)
inside = os.path.realpath(root)
# os.walk doesn't follow links, so each one is only looked at, never gone into. Each entry is
# looked at with lstat, as os.path.islink calls an entry it can't look at no link at all.
for place, folders, files in os.walk(root, onerror=unlisted):
    for name in folders + files:
        path = os.path.join(place, name)
        try:
            mode = os.lstat(path).st_mode
        except OSError as error:
            refuse(f"{shown(path)} can't be looked at ({error.strerror}), so the check can't "
                   "tell what it is.")
        if stat.S_ISDIR(mode):
            open_to_the_check(path)
        if not stat.S_ISLNK(mode):
            continue
        # macOS still follows a link its owner can't read, but realpath can take it for a plain
        # name, so the check has to read every link itself.
        try:
            given = os.readlink(path)
            target = os.path.realpath(path)
        except OSError as error:
            refuse(f"The link {shown(path)} can't be read ({error.strerror}).")
        if target != inside and not target.startswith(inside + os.sep):
            refuse(f"The link {shown(path)} leads to {given}, outside {top}.")
EOF
) || fail "ditto unpacked more than it should have: ${found:-the check of $1 failed.}"
echo "$1 holds only $2."
