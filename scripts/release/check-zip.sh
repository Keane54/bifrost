#!/bin/sh
# Checks a ZIP before "ditto -x" unpacks it, so the unpack can't write anywhere outside the folder
# it's unpacking into. The sign jobs unpack an artifact another job made before anything else has
# looked at it, so this runs first (M3 of the module host check's review).
#
# Usage: scripts/release/check-zip.sh <zip> <top folder>
#
# Every entry has to sit inside <top folder>, as "ditto -c -k --keepParent" writes it, or inside
# __MACOSX/<top folder>, where --sequesterRsrc keeps the extended attributes. A name can't be
# empty, start with "/", hold a backslash or a control character, or have an empty, "." or ".."
# part. Each entry is a plain file, a folder or a symbolic link made on a Unix system, as ditto
# makes them, and no name comes twice. Sparkle.framework holds links, so they're allowed, but not
# under __MACOSX. Nothing can sit under a link or a file, since ditto would write it through the
# link. Names are compared without case, as the runner's disk ignores it.
#
# A link's target is the entry's data, which ditto ends at the first NUL, so the target is read as
# bytes, where a NUL can't hide, and can't hold any control character at all. It can only go down
# from the link's own folder, so it can't leave the top folder: it can't be empty, absolute or hold
# a ".." part. ditto gives each entry the mode its listing has, and it sets a folder's mode once
# it has made the links inside, so a folder that its owner can't read, write and search would hide
# them from check-unpack.sh. So a folder needs all three, a file or a link needs its owner to read
# it, and nothing can have the setuid, setgid or sticky bit, which nothing in an app needs. ditto
# writes 755 or 775 for a folder and 644 or 755 for the rest, so no real ZIP is refused.
#
# All of that reads the central directory, but ditto unpacks the entries from their local headers
# one after another, as a stream, so an entry the central directory leaves out would get past
# every check above and still be unpacked. So every byte before the central directory has to
# belong to an entry it lists: taken in offset order, the entries start at 0, each one ends where
# the next one starts (its local header, name, extra field, data and any data descriptor), the
# last one ends where the central directory starts, and each local header names the same entry as
# its listing. ditto finds where an entry's data ends from the local header too, so that has to
# agree with the listing as well. Each entry is stored or deflated, the two ways ditto writes, a
# stored entry has no data descriptor, as ditto needs its size up front, and the local header's
# CRC and sizes are the listing's, or 0 when it leaves them to a data descriptor, which then gives
# the listing's. A deflated entry's stream ends exactly where its listed size says, so nothing can
# ride along after it. Last, "unzip -t" has to read every entry cleanly. The workflows check what
# ditto unpacked as well (check-unpack.sh), so a trick this misses still can't leave anything
# behind.
#
# Exit 0: ditto can unpack the ZIP safely. Exit 1: the script says which entry it refused and why.
set -u
here=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$here/lib.sh"

[ $# -eq 2 ] || fail "usage: scripts/release/check-zip.sh <zip> <top folder>"
zip=$1
top=$2
case $top in
    '' | . | .. | __MACOSX | */* | *\\* | *^*)
        fail "\"$top\" isn't the name of a folder a ZIP can hold." ;;
esac
[ -f "$zip" ] || fail "There is no ZIP at $zip."
# zipinfo would read a name that starts with "-" as an option.
case $zip in
    -*) zip=./$zip ;;
esac

listing=$(zipinfo -s "$zip" 2>/dev/null)
code=$?
count=$(printf '%s\n' "$listing" | sed -n '2s/.*number of entries: \([0-9][0-9]*\)$/\1/p')
[ -n "$count" ] || fail "zipinfo can't read $zip, so it isn't a ZIP ditto should unpack."
[ "$count" -gt 0 ] || fail "$zip is empty."
[ "$code" -eq 0 ] || fail "zipinfo found a problem in $zip (exit $code)."
# zipinfo writes a control character in a name as "^" and a letter, so a name stays on one line.
names=$(zipinfo -1 "$zip" 2>/dev/null) || fail "zipinfo can't list the names in $zip."

temp=$(temp_folder) || fail "Couldn't make a temporary folder."
trap 'rm -rf "$temp"' EXIT
# The listing's line for each entry, in the same order as the names, without the two header lines
# or anything after the last entry.
printf '%s\n' "$listing" | sed -n "3,$((count + 2))p" >"$temp/kinds"
printf '%s\n' "$names" >"$temp/names"
[ "$(wc -l <"$temp/names" | tr -d ' ')" -eq "$count" ] ||
    fail "zipinfo lists a different number of names than $zip says it holds."

# Prints nothing, or one "fail:<reason>" line and exits 1.
verdicts=$(awk -v top="$top" '
    function refuse(reason) {
        print "fail:" reason
        failed = 1
        exit 1
    }
    NR == FNR {
        kind[FNR] = "?"
        if ($0 ~ /^[-dl][-rwxsStT]{9} +[0-9]+\.[0-9]+ unx /) kind[FNR] = substr($0, 1, 1)
        next
    }
    {
        name = $0
        entry = FNR
        type = kind[entry]
        if (name == "") refuse("Entry " entry " has an empty name.")
        if (type == "?") refuse(name " isn'\''t a file, a folder or a link made on Unix.")
        if (index(name, "\\")) refuse(name " holds a backslash.")
        if (index(name, "^")) refuse(name " holds a control character.")
        if (substr(name, 1, 1) == "/") refuse(name " starts with /.")
        path = name
        slash = substr(path, length(path), 1) == "/"
        if (type == "d" && !slash) refuse(name " is a folder with no / at the end.")
        if (type != "d" && slash) refuse(name " ends with / but isn'\''t a folder.")
        if (slash) path = substr(path, 1, length(path) - 1)
        parts = split(path, part, "/")
        for (i = 1; i <= parts; i++) {
            if (part[i] == "" || part[i] == "." || part[i] == "..") {
                refuse(name " has an empty, \".\" or \"..\" part.")
            }
        }
        if (part[1] == "__MACOSX") {
            if (parts > 1 && part[2] != top) refuse(name " is in __MACOSX but not under " top ".")
            if (parts == 1 && type != "d") refuse(name " isn'\''t a folder.")
            if (type == "l") refuse(name " is a link in __MACOSX.")
        } else if (part[1] != top) {
            refuse(name " is outside " top ".")
        }
        if (type == "l" && parts == 1) refuse(name " is a link in place of the folder.")
        low = tolower(path)
        if (low in seen) refuse(name " is in the ZIP twice.")
        seen[low] = entry
        order[entry] = low
        shown[entry] = name
        if (type != "d") plain[low] = name
    }
    END {
        if (failed) exit 1
        # Nothing can sit under a file or a link, whichever comes first in the ZIP.
        for (entry = 1; entry <= FNR; entry++) {
            parts = split(order[entry], part, "/")
            above = part[1]
            for (i = 2; i <= parts; i++) {
                if (above in plain) {
                    print "fail:" shown[entry] " sits under " plain[above] ", not a folder."
                    exit 1
                }
                above = above "/" part[i]
            }
        }
    }
' "$temp/kinds" "$temp/names")
code=$?
if [ "$code" -ne 0 ]; then
    reason=$(printf '%s\n' "$verdicts" | sed -n 's/^fail://p' | tail -n 1)
    fail "$zip can't be unpacked safely: ${reason:-the check of its names failed.}"
fi

# Nothing before the central directory that it doesn't list, then each entry's mode and each
# link's target, as above. Prints the reason and exits 1 when something's refused.
layout=$(python3 -I - "$zip" <<'EOF'
import stat, struct, sys, zipfile, zlib

STORED, DEFLATED, DESCRIPTOR = 0, 8, 0x08
WIDE = 0xFFFFFFFF
UNIX = 3
# The longest target a link can have, as macOS's PATH_MAX allows, so a huge entry that calls
# itself a link is never read into memory.
LONGEST_TARGET = 1024


def refuse(reason):
    print(reason)
    sys.exit(1)


def unlisted(start, end):
    refuse(f"bytes {start} to {end} hold something its central directory doesn't list.")


# The zip64 sizes a local header's extra field gives, in order: the uncompressed size, then the
# compressed one, each only when the header's own field is 0xFFFFFFFF. None when there's no zip64
# field.
def wide_sizes(extra, size, compressed):
    while len(extra) >= 4:
        kind, length = struct.unpack("<HH", extra[:4])
        if kind == 1:
            field = extra[4:4 + length]
            values = []
            for wanted in (size == WIDE, compressed == WIDE):
                if wanted:
                    if len(field) < 8:
                        return None
                    values.append(struct.unpack("<Q", field[:8])[0])
                    field = field[8:]
            if size == WIDE:
                size = values.pop(0)
            if compressed == WIDE:
                compressed = values.pop(0)
            return size, compressed
        extra = extra[4 + length:]
    return None


# Whether the raw deflate stream ends exactly at the end of the bytes given, with nothing after.
# It's read in pieces, so a big entry never sits in memory whole.
def ends_exactly(raw):
    inflater = zlib.decompressobj(-15)
    piece = 1 << 20
    for at in range(0, len(raw), piece):
        if inflater.eof:
            return False
        inflater.decompress(raw[at:at + piece], piece)
        while inflater.unconsumed_tail and not inflater.eof:
            inflater.decompress(inflater.unconsumed_tail, piece)
        if inflater.unconsumed_tail:
            return False
    return inflater.eof and not inflater.unused_data


# The mode the listing gives an entry, which ditto applies, as above. Returns its kind.
def check_mode(info):
    name = info.orig_filename
    mode = info.external_attr >> 16
    kind = stat.S_IFMT(mode)
    if info.create_system != UNIX or kind not in (stat.S_IFREG, stat.S_IFDIR, stat.S_IFLNK):
        refuse(f"{name} isn't a file, a folder or a link made on Unix.")
    if mode & 0o7000:
        refuse(f"{name} has the setuid, setgid or sticky bit, which nothing in an app needs.")
    if kind == stat.S_IFDIR and (mode & 0o700) != 0o700:
        refuse(f"{name} is a folder its owner can't read, write and search "
               f"(mode {mode & 0o777:03o}).")
    if kind != stat.S_IFDIR and not mode & 0o400:
        refuse(f"{name} can't be read by its owner (mode {mode & 0o777:03o}).")
    return kind


# A link's target, read as bytes from the entry's data, as above. It's shown as Python writes
# bytes, so a control character in it never reaches the log as itself.
def check_link(archive, info):
    name = info.orig_filename
    if info.file_size > LONGEST_TARGET:
        refuse(f"the link {name} has a target longer than {LONGEST_TARGET} bytes.")
    try:
        target = archive.read(info)
    except (OSError, EOFError, RuntimeError, zipfile.BadZipFile, zlib.error) as error:
        refuse(f"the target of the link {name} can't be read ({error}).")
    shown = repr(target)[2:-1]
    if not target:
        refuse(f"the link {name} has an empty target.")
    if any(byte < 0x20 or byte == 0x7F for byte in target):
        refuse(f"the link {name} has a control character in its target: {shown}.")
    if target.startswith(b"/"):
        refuse(f"the link {name} goes to {shown}, an absolute path.")
    if b".." in target.split(b"/"):
        refuse(f"the link {name} goes to {shown}, which goes up a folder.")


try:
    archive = zipfile.ZipFile(sys.argv[1])
except (OSError, zipfile.BadZipFile) as error:
    refuse(f"Python's zipfile can't read it ({error}).")
with archive, open(sys.argv[1], "rb") as stream:
    data = stream.read()
    position = 0
    for info in sorted(archive.infolist(), key=lambda entry: entry.header_offset):
        name = info.orig_filename
        start = info.header_offset
        if start < position:
            refuse(f"{name} overlaps the entry before it.")
        if start > position:
            unlisted(position, start)
        header = data[start:start + 30]
        if len(header) < 30 or header[:4] != b"PK\x03\x04":
            refuse(f"{name} has no local header where its listing says it starts.")
        flags, method, crc, compressed, size, name_length, extra_length = struct.unpack(
            "<6xHH4xIIIHH", header)
        local = data[start + 30:start + 30 + name_length]
        if local.decode("utf-8" if flags & 0x800 else "cp437") != name:
            refuse(f"{name} has another name in its local header.")
        if method not in (STORED, DEFLATED):
            refuse(f"{name} is compressed with method {method}, which ditto never uses.")
        if method != info.compress_type or (flags ^ info.flag_bits) & DESCRIPTOR:
            refuse(f"{name}'s local header doesn't say how it's stored as its listing does.")
        if method == STORED and flags & DESCRIPTOR:
            refuse(f"{name} is stored with a data descriptor, which ditto can't size.")
        extra = data[start + 30 + name_length:start + 30 + name_length + extra_length]
        wide = wide_sizes(extra, size, compressed)
        if wide is not None:
            size, compressed = wide
        listed = (info.CRC, info.compress_size, info.file_size)
        # A header that leaves them to the data descriptor gives 0 for its CRC and sizes, or the
        # listing's when the writer knew them, and any other header gives the listing's.
        allowed = [listed, (0, 0, 0)] if flags & DESCRIPTOR else [listed]
        if (crc, compressed, size) not in allowed:
            refuse(f"{name}'s local header gives another CRC or size than its listing.")
        begin = start + 30 + name_length + extra_length
        end = begin + info.compress_size
        if flags & DESCRIPTOR:
            # The data descriptor: an optional signature, the CRC and the two sizes, eight bytes
            # each when the entry is zip64.
            if data[end:end + 4] == b"PK\x07\x08":
                end += 4
            form = "<IQQ" if wide is not None else "<III"
            given = data[end:end + struct.calcsize(form)]
            if len(given) < struct.calcsize(form) or struct.unpack(form, given) != listed:
                refuse(f"{name}'s data descriptor gives another CRC or size than its listing.")
            end += struct.calcsize(form)
        if method == DEFLATED and not ends_exactly(data[begin:begin + info.compress_size]):
            refuse(f"{name}'s compressed data doesn't end where its listing says it does.")
        position = end
    if position < archive.start_dir:
        unlisted(position, archive.start_dir)
    if position > archive.start_dir:
        refuse("its last entry runs into its central directory.")
    for info in archive.infolist():
        if check_mode(info) == stat.S_IFLNK:
            check_link(archive, info)
EOF
) || fail "$zip can't be unpacked safely: ${layout:-the check of its layout failed.}"

unzip -tqq "$zip" >/dev/null 2>&1 || fail "unzip -t couldn't read every entry of $zip cleanly."
echo "$zip holds only $top."
