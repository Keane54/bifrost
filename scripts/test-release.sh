#!/bin/sh
# Self-test of the release scripts in scripts/release (docs/release.md) that need no secret.
#
# Usage: scripts/test-release.sh
#
# The cases: signing-identity.sh with fixture outputs of "security find-identity", latest-mac.sh
# with a fixture ZIP, appcast.sh with fixture notes, check-dist.sh with fixture release files,
# check-sparkle.sh with fixture apps and with the real Release settings, sparkle-sign.sh with a new
# test key, sparkle-tools.sh with fixture pins (only the checks before the resolve), bridge-check.sh
# with ad hoc apps, strip-app.sh with a small test program and its dSYM, add-host.sh with test
# programs and test apps, sign-app.sh with an ad hoc signature and a copy of Sparkle.framework (also
# the entitlements of Downloader.xpc and the module host), entitlements.sh, profile-check.sh with a
# made-up decoded profile and copies of it that each change one thing, verify-app.sh's checks of the
# entitlements, the profile and the host on ad hoc apps, with a fake security, xcrun and spctl,
# check-zip.sh with ditto's own ZIPs, ZIPs written entry by entry that try to get out of the app by
# a name, a link's target (a NUL in it too) or a mode that hides a folder, ZIPs whose central
# directory hides or bends an entry and ZIPs whose local headers disagree with it, check-unpack.sh
# on what the real ditto unpacks and on folders with something extra or something it can't see,
# host-check.sh with fake hosts and its hello against the host protocol's test, start-check.sh with
# fake apps in a home of their own, and the checks of prepare.sh before it signs (also the symbolic
# links of the app and the profile).
# The script never builds or starts the Release app, never reads the Keychain or a real profile,
# never runs the real security and uses no network.
# sparkle-sign.sh and sign-app.sh need the Sparkle tools and the Sparkle framework in .build/spm.
# A resolve of the Swift packages of the project puts them there (check.sh runs this test after
# its Debug build). The temp files go to a folder in .build, and the script removes the folder at
# the end.
#
# Exit 0: all cases passed, and the script prints PASS. Exit 1: the script prints the failed case.
set -u
here=$(cd "$(dirname "$0")" && pwd) || exit 1
root=$(dirname "$here")
release="$here/release"
fix="$here/release-fixtures/Fixtures"
artifacts="$root/.build/spm/artifacts/sparkle/Sparkle"
sparkle_bin="$artifacts/bin"
sparkle_framework="$artifacts/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
mkdir -p "$root/.build" || exit 1
tmp=$(mktemp -d "$root/.build/release-test.XXXXXX") || exit 1
# A few cases leave folders their owner can't read, so the cleanup opens them up first. chmod -R
# doesn't follow links, so it never reaches past the folder.
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
# The scripts make their temp folders in TMPDIR (lib.sh). In GitHub Actions, an error of a script
# is an annotation of the run. The cases expect errors, so the script turns the annotations off.
TMPDIR=$tmp
export TMPDIR
unset GITHUB_ACTIONS RUNNER_TEMP SPARKLE_PRIVATE_KEY SPARKLE_BIN SIGNING_IDENTITY SIGNING_KEYCHAIN \
    TEAM_ID BRIDGE_APP

fail() {
    echo "FAIL: $1"
    exit 1
}

# Runs a command. Sets out (stdout and stderr together) and code.
run() {
    out=$("$@" 2>&1)
    code=$?
}

# The command must exit 0. Arguments: the case, then the command.
expect_ok() {
    name=$1
    shift
    run "$@"
    [ "$code" -eq 0 ] || fail "$name: expected exit 0, got $code: $out"
}

# The command must exit 1 with a text in its output. Arguments: the case, the text, the command.
expect_error() {
    name=$1
    text=$2
    shift 2
    run "$@"
    [ "$code" -eq 1 ] || fail "$name: expected exit 1, got $code: $out"
    printf '%s\n' "$out" | grep -q -F -- "$text" || fail "$name: no \"$text\" in: $out"
}

# The file $2 must have the same bytes as the file $3. The first argument names the case.
expect_same() {
    cmp -s "$2" "$3" || fail "$1: $2 differs from $3: $(diff "$3" "$2" | sed -n '1,20p')"
}

# Writes the Info.plist of a test app. Arguments: the app, then pairs of a key and a text value.
info_plist() {
    plist_app=$1
    shift
    mkdir -p "$plist_app/Contents/MacOS" || fail "cannot make $plist_app"
    {
        printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
            '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"' \
            '	"http://www.apple.com/DTDs/PropertyList-1.0.dtd">' '<plist version="1.0">' '<dict>'
        while [ $# -ge 2 ]; do
            printf '\t<key>%s</key>\n\t<string>%s</string>\n' "$1" "$2"
            shift 2
        done
        printf '%s\n' '</dict>' '</plist>'
    } >"$plist_app/Contents/Info.plist" || fail "cannot write the Info.plist of $plist_app"
}

# --- signing-identity.sh ------------------------------------------------------------------------

identity() {
    "$release/signing-identity.sh" <"$1"
}
"$release/signing-identity.sh" <"$fix/identities-one.txt" >"$tmp/identity.out" 2>/dev/null ||
    fail "signing identity: one Developer ID identity failed"
printf 'SIGNING_IDENTITY=ABCDEF0123456789ABCDEF0123456789ABCDEF01\nTEAM_ID=ABCDE12345\n' \
    >"$tmp/identity.expected"
expect_same "signing identity: the hash and the team" "$tmp/identity.out" "$tmp/identity.expected"
expect_error "signing identity: none" "No Developer ID Application identity" identity \
    "$fix/identities-none.txt"
expect_error "signing identity: no input" "No Developer ID Application identity" identity \
    /dev/null
expect_error "signing identity: two" "holds 2 Developer ID" identity "$fix/identities-two.txt"
expect_error "signing identity: no team" "must end with the team ID" identity \
    "$fix/identities-no-team.txt"

# --- latest-mac.sh ------------------------------------------------------------------------------

zip="$fix/Bifrost-1.2.3-arm64-mac.zip"
"$release/latest-mac.sh" 1.2.3 "$zip" 2026-11-18T12:00:00.000Z >"$tmp/latest-mac.yml" ||
    fail "latest-mac: the fixture failed"
expect_same "latest-mac: the fixture" "$tmp/latest-mac.yml" "$fix/latest-mac.yml"
# The SHA-512 and the size of another implementation (Python) must be in the file.
python3 -I - "$zip" "$tmp/latest-mac.yml" <<'EOF' || fail "latest-mac: the hash or the size"
import base64, hashlib, sys
data = open(sys.argv[1], "rb").read()
lines = open(sys.argv[2]).read().split("\n")
sha = base64.b64encode(hashlib.sha512(data).digest()).decode()
assert lines.count(f"    sha512: {sha}") == 1, "files: sha512"
assert lines.count(f"sha512: {sha}") == 1, "top: sha512"
assert lines.count(f"    size: {len(data)}") == 1, "size"
assert "minimumSystemVersion: 25.0.0" in lines, "minimumSystemVersion"
EOF
expect_ok "latest-mac: the date of now" "$release/latest-mac.sh" 1.2.3 "$zip"
printf '%s\n' "$out" | grep -E -q -x "releaseDate: '[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}\.000Z'" ||
    fail "latest-mac: the date of now: $out"
expect_error "latest-mac: a bad version" "is not a version" "$release/latest-mac.sh" 1.2 "$zip"
expect_error "latest-mac: no ZIP" "There is no ZIP" "$release/latest-mac.sh" 1.2.3 "$tmp/no.zip"
cp "$zip" "$tmp/my update.zip" || fail "cannot copy the ZIP"
expect_error "latest-mac: a space in the name" "The name of the ZIP" "$release/latest-mac.sh" \
    1.2.3 "$tmp/my update.zip"

# --- appcast.sh ---------------------------------------------------------------------------------

address=https://github.com/example/bifrost/releases/download/v1.2.3/Bifrost-1.2.3-arm64-mac.zip
signature=$(python3 -I -c 'print("A" * 86 + "==")')
date='Wed, 18 Nov 2026 12:00:00 +0000'
appcast() {
    "$release/appcast.sh" "$@"
}
appcast 1.2.3 "$address" 1517 "$signature" "$fix/notes.md" "$date" >"$tmp/appcast.xml" ||
    fail "appcast: the fixture failed"
expect_same "appcast: the fixture" "$tmp/appcast.xml" "$fix/appcast.xml"
xmllint --noout "$tmp/appcast.xml" || fail "appcast: the XML is not well formed"
python3 -I - "$tmp/appcast.xml" "$fix/notes.md" "$address" "$signature" <<'EOF' ||
import sys
import xml.etree.ElementTree as ET
sparkle = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
item = ET.parse(sys.argv[1]).find("./channel/item")
notes = open(sys.argv[2]).read()
assert item.find("description").text == notes, "the description is not the notes"
assert item.find("description").get(sparkle + "format") == "markdown", "format"
assert item.find(sparkle + "version").text == "1.2.3", "sparkle:version"
assert item.find(sparkle + "shortVersionString").text == "1.2.3", "shortVersionString"
assert item.find(sparkle + "minimumSystemVersion").text == "26.0", "minimumSystemVersion"
enclosure = item.find("enclosure")
assert enclosure.get("url") == sys.argv[3], "url"
assert enclosure.get("length") == "1517", "length"
assert enclosure.get(sparkle + "edSignature") == sys.argv[4], "edSignature"
EOF
    fail "appcast: a value of the item"
# XML doesn't allow a control character, and one pasted into a commit title would stop the updates
# of every copy. The tab, the ends of the lines and the letters past ASCII stay.
printf 'Caf\303\251\001 \033[1mbold\010\tand]]>\037 more\r\n' >"$tmp/control-notes.md"
appcast 1.2.3 "$address" 1517 "$signature" "$tmp/control-notes.md" "$date" >"$tmp/control.xml" ||
    fail "appcast: notes with control characters"
xmllint --noout "$tmp/control.xml" || fail "appcast: control characters break the XML"
printf 'Caf\303\251 [1mbold\tand]]]]><![CDATA[> more\r\n' >"$tmp/control.expected"
sed -n 's/^.*<!\[CDATA\[Caf/Caf/p' "$tmp/control.xml" >"$tmp/control.out"
expect_same "appcast: control characters" "$tmp/control.out" "$tmp/control.expected"
expect_ok "appcast: the date of now" appcast 1.2.3 "$address" 1517 "$signature" "$fix/notes.md"
expect_error "appcast: http" "https address" appcast 1.2.3 "http://example.com/a.zip" 1517 \
    "$signature" "$fix/notes.md"
expect_error "appcast: a quote in the address" "https address" appcast 1.2.3 \
    'https://example.com/a".zip' 1517 "$signature" "$fix/notes.md"
expect_error "appcast: a bad length" "length must be" appcast 1.2.3 "$address" 0x10 \
    "$signature" "$fix/notes.md"
expect_error "appcast: a short signature" "64-byte" appcast 1.2.3 "$address" 1517 "AAAA" \
    "$fix/notes.md"
expect_error "appcast: no notes" "no notes file" appcast 1.2.3 "$address" 1517 "$signature" \
    "$tmp/none.md"
expect_error "appcast: a bad date" "RFC 822" appcast 1.2.3 "$address" 1517 "$signature" \
    "$fix/notes.md" 2026-11-18

# --- check-dist.sh ------------------------------------------------------------------------------

# Makes the release files of version 1.2.3 in the folder $1, from the fixtures.
make_dist() {
    rm -rf "$1"
    mkdir -p "$1" || fail "cannot make $1"
    printf 'dmg\n' >"$1/Bifrost-arm64.dmg"
    cp "$zip" "$fix/latest-mac.yml" "$fix/appcast.xml" "$1/" || fail "cannot copy the fixtures"
}
dist="$tmp/dist"
check_dist() {
    "$release/check-dist.sh" "$1" "$dist"
}
make_dist "$dist"
expect_ok "dist: the files of 1.2.3" check_dist 1.2.3
expect_error "dist: another version" "exactly one update ZIP, Bifrost-1.2.4-arm64-mac.zip" \
    check_dist 1.2.4
expect_error "dist: a bad version" "is not a version" check_dist 1.2
expect_error "dist: no folder" "There is no folder" "$release/check-dist.sh" 1.2.3 "$tmp/none"
cp "$zip" "$dist/Bifrost-1.2.2-arm64-mac.zip" || fail "cannot copy the ZIP"
expect_error "dist: two ZIPs" "exactly one update ZIP" check_dist 1.2.3
make_dist "$dist"
rm "$dist/Bifrost-arm64.dmg"
expect_error "dist: no DMG" "no Bifrost-arm64.dmg" check_dist 1.2.3
make_dist "$dist"
sed 's/^version: 1.2.3$/version: 1.2.4/' "$fix/latest-mac.yml" >"$dist/latest-mac.yml"
expect_error "dist: latest-mac.yml of another version" 'no line "version: 1.2.3"' check_dist 1.2.3
make_dist "$dist"
sed 's|/v1.2.3/|/v1.2.4/|' "$fix/appcast.xml" >"$dist/appcast.xml"
expect_error "dist: appcast.xml of another tag" "appcast.xml has no" check_dist 1.2.3
make_dist "$dist"
sed 's|<sparkle:version>1.2.3<|<sparkle:version>1.2.4<|' "$fix/appcast.xml" >"$dist/appcast.xml"
expect_error "dist: appcast.xml of another version" "<sparkle:version>1.2.3" check_dist 1.2.3

# --- check-sparkle.sh ---------------------------------------------------------------------------

feed=https://github.com/example/bifrost/releases/latest/download/appcast.xml
# A key with "//" in it, as base64 text of 32 bytes.
key='ab//cdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNO='
other_key='AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA='
sparkle_check() {
    printf '// A test file.\nSPARKLE_PUBLIC_KEY = %s\n' "$1" >"$tmp/Release.xcconfig"
    info_plist "$tmp/Key.app" SUFeedURL "$2" SUPublicEDKey "$3"
    "$release/check-sparkle.sh" "$tmp/Key.app" "$tmp/Release.xcconfig"
}
expect_ok "sparkle: a key" sparkle_check "$other_key" "$feed" "$other_key"
written_key='ab/$()/cdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNO='
expect_ok "sparkle: a key with /\$()/" sparkle_check "$written_key" "$feed" "$key"
expect_error "sparkle: a key cut at //" "start of a comment" sparkle_check "$key" "$feed" ab
expect_error "sparkle: an empty key" "is empty" sparkle_check "" "$feed" ""
expect_error "sparkle: another key" "start of a comment" sparkle_check "$other_key" "$feed" "$key"
expect_error "sparkle: a short key" "not the base64 text" sparkle_check AAAA= "$feed" AAAA=
expect_error "sparkle: an http feed" "SUFeedURL" sparkle_check "$other_key" \
    http://example.com/releases/latest/download/appcast.xml "$other_key"
expect_error "sparkle: another feed file" "SUFeedURL" sparkle_check "$other_key" \
    https://example.com/releases/latest/download/feed.xml "$other_key"
expect_error "sparkle: no Info.plist" "no Info.plist" "$release/check-sparkle.sh" \
    "$tmp/None.app" "$tmp/Release.xcconfig"

# The real Release settings: the resolved values of Config/Release.xcconfig. Xcode puts these
# values into the Info.plist of the Release app. The command only reads the build settings. It
# builds nothing.
settings=$(cd "$root" && xcodebuild -project Bifrost.xcodeproj -target Bifrost \
    -configuration Release -showBuildSettings 2>/dev/null) || fail "sparkle: no build settings"
real_feed=$(printf '%s\n' "$settings" | sed -n 's/^ *SPARKLE_FEED_URL = //p')
real_key=$(printf '%s\n' "$settings" | sed -n 's/^ *SPARKLE_PUBLIC_KEY = //p')
# Updates download by themselves until somebody unticks that in Sparkle's window. The app doesn't
# set it at its start (Updates.startAutomatic), so the Info.plist has to.
[ "$(plutil -extract SUAutomaticallyUpdate raw -o - "$root/Config/Release-Info.plist")" = true ] ||
    fail "sparkle: SUAutomaticallyUpdate isn't on in Config/Release-Info.plist"
info_plist "$tmp/Real.app" SUFeedURL "$real_feed" SUPublicEDKey "$real_key"
expect_ok "sparkle: the real Release settings" "$release/check-sparkle.sh" "$tmp/Real.app" \
    "$root/Config/Release.xcconfig"

# --- sparkle-sign.sh and verify-ed-signature.swift ----------------------------------------------

[ -x "$sparkle_bin/sign_update" ] ||
    fail "no Sparkle tools in $sparkle_bin. Resolve the Swift packages of the project first."
public_key() {
    xcrun swift "$here/release-fixtures/ed25519-public-key.swift" "$1"
}
seed=$(openssl rand -base64 32) || fail "openssl cannot make a test key"
other_seed=$(openssl rand -base64 32) || fail "openssl cannot make a test key"
public=$(public_key "$seed") || fail "sparkle sign: no public key of the test key"
other_public=$(public_key "$other_seed") || fail "sparkle sign: no public key of the test key"
info_plist "$tmp/Signed.app" SUPublicEDKey "$public"
info_plist "$tmp/Other.app" SUPublicEDKey "$other_public"
info_plist "$tmp/NoKey.app" CFBundleName NoKey
sparkle_sign() {
    SPARKLE_PRIVATE_KEY=$1 "$release/sparkle-sign.sh" "$2" "$3"
}
signed=$(sparkle_sign "$seed" "$zip" "$tmp/Signed.app" 2>"$tmp/sign.err") ||
    fail "sparkle sign: the test key failed: $(cat "$tmp/sign.err")"
printf '%s\n' "$signed" | grep -E -q -x '[A-Za-z0-9+/]{86}==' ||
    fail "sparkle sign: the output is not one signature: $signed"
expect_ok "sparkle sign: the signature with the public key" xcrun swift \
    "$release/verify-ed-signature.swift" "$public" "$signed" "$zip"
expect_error "sparkle sign: another file" "does not match" xcrun swift \
    "$release/verify-ed-signature.swift" "$public" "$signed" "$fix/notes.md"
expect_error "sparkle sign: another key pair" "does not match SUPublicEDKey" sparkle_sign "$seed" \
    "$zip" "$tmp/Other.app"
expect_error "sparkle sign: no private key" "SPARKLE_PRIVATE_KEY is empty" sparkle_sign "" "$zip" \
    "$tmp/Signed.app"
expect_error "sparkle sign: no public key" "has no SUPublicEDKey" sparkle_sign "$seed" "$zip" \
    "$tmp/NoKey.app"

# --- sparkle-tools.sh ---------------------------------------------------------------------------

# Only the checks of the pins: each case fails before the resolve, so no case uses the network.
# Writes a Package.resolved file with one pin. Arguments: the file, the identity, the address,
# the version and the revision.
pin_file() {
    printf '{"pins":[{"identity":"%s","kind":"remoteSourceControl","location":"%s",%s}],%s}\n' \
        "$2" "$3" "\"state\":{\"revision\":\"$5\",\"version\":\"$4\"}" '"version":3' >"$1" ||
        fail "cannot write $1"
}
tools() {
    "$release/sparkle-tools.sh" "$tmp/tools" "$1"
}
sparkle_url=https://github.com/sparkle-project/Sparkle
revision=ab7d71291238df6e0492143b120c9b696a35f603
pin_file "$tmp/other.resolved" swiftterm https://github.com/migueldeicaza/SwiftTerm 1.99.3 \
    "$revision"
expect_error "sparkle tools: no pin of Sparkle" "has no pin of Sparkle" tools "$tmp/other.resolved"
expect_error "sparkle tools: no file" "There is no Package.resolved" tools "$tmp/none.resolved"
printf '{"version":3}\n' >"$tmp/empty.resolved"
expect_error "sparkle tools: no pins" "has no list of pins" tools "$tmp/empty.resolved"
# The JSON text \" is a quote in the address.
pin_file "$tmp/quote.resolved" sparkle 'https://github.com/a/b\", exact: \"1.0.0\")' 2.10.1 \
    "$revision"
expect_error "sparkle tools: a quote in the address" "not a GitHub address" tools \
    "$tmp/quote.resolved"
pin_file "$tmp/branch.resolved" sparkle "$sparkle_url" "" "$revision"
expect_error "sparkle tools: no version" "no version of the form" tools "$tmp/branch.resolved"
pin_file "$tmp/short.resolved" sparkle "$sparkle_url" 2.10.1 abc
expect_error "sparkle tools: a short revision" "no revision of 40 hex" tools "$tmp/short.resolved"
[ ! -e "$tmp/tools" ] || fail "sparkle tools: a failed check made $tmp/tools"

# --- bridge-check.sh ----------------------------------------------------------------------------

printf 'int main(void) { return 0; }\n' >"$tmp/tiny.c"
cc -o "$tmp/tiny" "$tmp/tiny.c" || fail "cc cannot build the test program"
# Makes an unsigned test app. Arguments: the app and its bundle ID.
make_app() {
    info_plist "$1" CFBundleIdentifier "$2" CFBundleExecutable Tiny CFBundlePackageType APPL
    cp "$tmp/tiny" "$1/Contents/MacOS/Tiny" || fail "cannot copy the test program"
}
# Makes an update ZIP with the app $1 in it, as prepare.sh does. The second argument is the ZIP.
make_zip() {
    ditto -c -k --sequesterRsrc --keepParent "$1" "$2" || fail "ditto cannot make $2"
}
adhoc() {
    codesign --force --sign - "$@" >/dev/null 2>&1 || fail "codesign cannot sign the test app"
}
bridge=com.example.bridge
mkdir -p "$tmp/old" "$tmp/good" "$tmp/other-id" "$tmp/other-bundle" "$tmp/unsigned" \
    "$tmp/broken" || fail "cannot make the folders of the test apps"
# The old app has a designated requirement on its identifier only, as a stand-in for the
# requirement of a Developer ID app.
make_app "$tmp/old/Bifrost.app" "$bridge"
adhoc --requirements="=designated => identifier \"$bridge\"" "$tmp/old/Bifrost.app"
# This old app has the implicit requirement of an ad hoc signature: its cdhash. One more file
# makes its cdhash different from the cdhash of the good app.
make_app "$tmp/cdhash/Bifrost.app" "$bridge"
mkdir -p "$tmp/cdhash/Bifrost.app/Contents/Resources" || fail "cannot make a Resources folder"
printf 'old\n' >"$tmp/cdhash/Bifrost.app/Contents/Resources/old.txt"
adhoc "$tmp/cdhash/Bifrost.app"
make_app "$tmp/good/Bifrost.app" "$bridge"
adhoc "$tmp/good/Bifrost.app"
make_app "$tmp/other-id/Bifrost.app" "$bridge"
adhoc --identifier com.example.other "$tmp/other-id/Bifrost.app"
make_app "$tmp/other-bundle/Bifrost.app" com.example.other
adhoc "$tmp/other-bundle/Bifrost.app"
make_app "$tmp/unsigned/Bifrost.app" "$bridge"
codesign --remove-signature "$tmp/unsigned/Bifrost.app/Contents/MacOS/Tiny" ||
    fail "codesign cannot remove the signature of the linker"
make_app "$tmp/broken/Bifrost.app" "$bridge"
adhoc "$tmp/broken/Bifrost.app"
printf 'changed\n' >>"$tmp/broken/Bifrost.app/Contents/Info.plist"
for name in good other-id other-bundle unsigned broken; do
    make_zip "$tmp/$name/Bifrost.app" "$tmp/$name.zip"
done
bridge_check() {
    "$release/bridge-check.sh" "$1" "$2"
}
expect_ok "bridge: the same identifier" bridge_check "$tmp/old/Bifrost.app" "$tmp/good.zip"
printf '%s\n' "$out" | grep -q -F "identifier \"$bridge\"" ||
    fail "bridge: no requirement in the output: $out"
expect_error "bridge: another identifier" "does not meet" bridge_check "$tmp/old/Bifrost.app" \
    "$tmp/other-id.zip"
expect_error "bridge: another bundle ID" "no app with the bundle ID" bridge_check \
    "$tmp/old/Bifrost.app" "$tmp/other-bundle.zip"
expect_error "bridge: an unsigned app" "does not meet" bridge_check "$tmp/old/Bifrost.app" \
    "$tmp/unsigned.zip"
expect_error "bridge: a changed app" "does not meet" bridge_check "$tmp/old/Bifrost.app" \
    "$tmp/broken.zip"
# The requirement of the old app is implicit here, so codesign shows it with "# " before it.
expect_error "bridge: an old app with a cdhash requirement" "does not meet" bridge_check \
    "$tmp/cdhash/Bifrost.app" "$tmp/good.zip"
printf '%s\n' "$out" | grep -q -F 'requirement of the old app: cdhash H"' ||
    fail "bridge: the implicit requirement: $out"
expect_error "bridge: an unsigned old app" "old app is not valid" bridge_check \
    "$tmp/unsigned/Bifrost.app" "$tmp/good.zip"
expect_error "bridge: no ZIP" "There is no ZIP" bridge_check "$tmp/old/Bifrost.app" \
    "$tmp/none.zip"

# --- strip-app.sh -------------------------------------------------------------------------------

# A program with a local function, its dSYM, and the dSYM of another program.
printf 'static int __attribute__((noinline)) secret(int a) { return a * 3; }\n%s\n' \
    'int main(int n, char **v) { return secret(n) == 3 ? 0 : 1; }' >"$tmp/strip.c" ||
    fail "cannot write the source of the test program"
strip_app="$tmp/strip/Bifrost.app"
mkdir -p "$strip_app/Contents/MacOS" || fail "cannot make the app of the strip test"
# With -g and a source file, cc writes the dSYM beside the program.
cc -g -arch arm64 -o "$tmp/strip/Bifrost" "$tmp/strip.c" &&
    cc -g -arch arm64 -O2 -o "$tmp/strip/other" "$tmp/strip.c" ||
    fail "cannot build the programs of the strip test"
mv "$tmp/strip/Bifrost" "$strip_app/Contents/MacOS/Bifrost" &&
    mv "$tmp/strip/Bifrost.dSYM" "$strip_app.dSYM" ||
    fail "cannot make the app of the strip test"
strip_app() {
    "$release/strip-app.sh" "$@"
}
stripped="$strip_app/Contents/MacOS/Bifrost"
# Prints the UUID of an executable.
uuid() {
    dwarfdump --uuid "$1" | awk '{ print $2 }'
}
cp "$stripped" "$tmp/strip/before" || fail "cannot copy the program of the strip test"
expect_error "strip: one argument" "usage" strip_app "$strip_app"
expect_error "strip: no app" "no executable" strip_app "$tmp/none.app" "$strip_app.dSYM"
expect_error "strip: no dSYM" "There is no dSYM" strip_app "$strip_app" "$tmp/none.dSYM"
expect_error "strip: the dSYM of another build" "is of another build" strip_app "$strip_app" \
    "$tmp/strip/other.dSYM"
expect_same "strip: a refused app is as it was" "$stripped" "$tmp/strip/before"
expect_ok "strip: the app with its dSYM" strip_app "$strip_app" "$strip_app.dSYM"
[ "$(stat -f '%z' "$stripped")" -lt "$(stat -f '%z' "$tmp/strip/before")" ] ||
    fail "strip: the executable is no smaller"
if nm "$stripped" | grep -q secret; then fail "strip: a local function is still named"; fi
[ "$(uuid "$stripped")" = "$(uuid "$tmp/strip/before")" ] || fail "strip: another UUID"
"$stripped" || fail "strip: the program doesn't run any more"
expect_ok "strip: a second run" strip_app "$strip_app" "$strip_app.dSYM"

# --- add-host.sh --------------------------------------------------------------------------------

# The host is a test program built for arm64, made unreadable to others first so the case shows
# the script sets the mode itself. The x86_64 build, the script and the link must stay out.
cc -arch arm64 -o "$tmp/host" "$tmp/tiny.c" || fail "cc cannot build the arm64 test program"
cc -arch x86_64 -o "$tmp/host-x86" "$tmp/tiny.c" || fail "cc cannot build the x86_64 test program"
chmod 0600 "$tmp/host" || fail "cannot change the mode of the test program"
printf '#!/bin/sh\necho host\n' >"$tmp/host.sh" && chmod 0755 "$tmp/host.sh" ||
    fail "cannot write the test script"
ln -s "$tmp/host" "$tmp/host-link" || fail "cannot make the link to the test program"
add_host() {
    "$release/add-host.sh" "$@"
}
# Prints the mode of a file in octal, as 755.
mode() {
    stat -f '%Lp' "$1"
}
helper=Contents/Helpers/bifrost-module-host
make_app "$tmp/host-good/Bifrost.app" "$bridge"
expect_ok "add host: an arm64 Mach-O" add_host "$tmp/host-good/Bifrost.app" "$tmp/host"
expect_same "add host: the same bytes" "$tmp/host-good/Bifrost.app/$helper" "$tmp/host"
[ "$(mode "$tmp/host-good/Bifrost.app/$helper")" = 755 ] ||
    fail "add host: the host has mode $(mode "$tmp/host-good/Bifrost.app/$helper"), not 755"
[ "$(mode "$tmp/host-good/Bifrost.app/Contents/Helpers")" = 755 ] ||
    fail "add host: Helpers has mode $(mode "$tmp/host-good/Bifrost.app/Contents/Helpers")"
expect_ok "add host: a second run replaces the host" add_host "$tmp/host-good/Bifrost.app" \
    "$tmp/host"
[ "$(ls -A "$tmp/host-good/Bifrost.app/Contents/Helpers")" = bifrost-module-host ] ||
    fail "add host: Helpers holds $(ls -A "$tmp/host-good/Bifrost.app/Contents/Helpers")"

make_app "$tmp/host-bad/Bifrost.app" "$bridge"
expect_error "add host: one argument" "usage" add_host "$tmp/host-bad/Bifrost.app"
expect_error "add host: no app" "is not an app bundle" add_host "$tmp/none/Bifrost.app" "$tmp/host"
expect_error "add host: a link" "is a symbolic link" add_host "$tmp/host-bad/Bifrost.app" \
    "$tmp/host-link"
expect_error "add host: a script" "is not a 64-bit arm64 Mach-O executable" add_host \
    "$tmp/host-bad/Bifrost.app" "$tmp/host.sh"
expect_error "add host: an x86_64 Mach-O" "is not a 64-bit arm64 Mach-O executable" add_host \
    "$tmp/host-bad/Bifrost.app" "$tmp/host-x86"
expect_error "add host: no file" "There is no host at" add_host "$tmp/host-bad/Bifrost.app" \
    "$tmp/none-host"
[ ! -e "$tmp/host-bad/Bifrost.app/Contents/Helpers" ] ||
    fail "add host: a refused host made Contents/Helpers"
make_app "$tmp/host-other/Bifrost.app" "$bridge"
mkdir -p "$tmp/host-other/Bifrost.app/Contents/Helpers" || fail "cannot make a Helpers folder"
printf 'text\n' >"$tmp/host-other/Bifrost.app/Contents/Helpers/notes.txt"
expect_error "add host: Helpers holds something else" "holds more than the host: notes.txt" \
    add_host "$tmp/host-other/Bifrost.app" "$tmp/host"
[ ! -e "$tmp/host-other/Bifrost.app/$helper" ] || fail "add host: the host went in beside notes.txt"
# A name made of two lines that each read like the host's is still something else.
newline_name=$(printf 'bifrost-module-host\nbifrost-module-host')
make_app "$tmp/host-newline/Bifrost.app" "$bridge"
mkdir -p "$tmp/host-newline/Bifrost.app/Contents/Helpers" || fail "cannot make a Helpers folder"
printf 'text\n' >"$tmp/host-newline/Bifrost.app/Contents/Helpers/$newline_name" ||
    fail "cannot write a file with a newline in its name"
expect_error "add host: a name with a newline" "holds more than the host: bifrost-module-host" \
    add_host "$tmp/host-newline/Bifrost.app" "$tmp/host"
[ ! -e "$tmp/host-newline/Bifrost.app/$helper" ] ||
    fail "add host: the host went in beside a name with a newline"
make_app "$tmp/host-linked/Bifrost.app" "$bridge"
mkdir -p "$tmp/host-elsewhere" || fail "cannot make a folder for the linked Helpers"
ln -s "$tmp/host-elsewhere" "$tmp/host-linked/Bifrost.app/Contents/Helpers" ||
    fail "cannot make the Helpers link"
expect_error "add host: Helpers is a link" \
    "Contents/Helpers of $tmp/host-linked/Bifrost.app is a symbolic link" add_host \
    "$tmp/host-linked/Bifrost.app" "$tmp/host"
[ -z "$(ls -A "$tmp/host-elsewhere")" ] || fail "add host: the host went through the Helpers link"
# A copy that fails halfway leaves nothing behind, so the next run can add the host. The fake cp
# writes half a file and fails, as a full disk would.
mkdir -p "$tmp/half-bin" || fail "cannot make the folder of the fake cp"
printf '%s\n' '#!/bin/sh' 'for last; do :; done' 'printf half >"$last"' 'exit 1' \
    >"$tmp/half-bin/cp" && chmod 0755 "$tmp/half-bin/cp" || fail "cannot write the fake cp"
make_app "$tmp/host-half/Bifrost.app" "$bridge"
expect_error "add host: a copy that fails" "Couldn't copy the host" env PATH="$tmp/half-bin:$PATH" \
    "$release/add-host.sh" "$tmp/host-half/Bifrost.app" "$tmp/host"
[ -z "$(ls -A "$tmp/host-half/Bifrost.app/Contents/Helpers")" ] ||
    fail "add host: a failed copy left $(ls -A "$tmp/host-half/Bifrost.app/Contents/Helpers")"
expect_ok "add host: the run after a failed copy" add_host "$tmp/host-half/Bifrost.app" \
    "$tmp/host"
expect_same "add host: the run after a failed copy" "$tmp/host-half/Bifrost.app/$helper" "$tmp/host"

# --- sign-app.sh --------------------------------------------------------------------------------

[ -d "$sparkle_framework" ] ||
    fail "no Sparkle framework at $sparkle_framework. Resolve the Swift packages first."
entitlements="$root/App/Bifrost/Bifrost.entitlements"
# Makes an unsigned app with Sparkle.framework, a second program in Contents/MacOS and the module
# host in Contents/Helpers. The second argument is the bundle ID, com.example.bridge if left out.
make_sparkle_app() {
    make_app "$1" "${2:-$bridge}"
    mkdir -p "$1/Contents/Frameworks" || fail "cannot make the Frameworks folder"
    ditto "$sparkle_framework" "$1/Contents/Frameworks/Sparkle.framework" ||
        fail "ditto cannot copy Sparkle.framework"
    cp "$tmp/tiny" "$1/Contents/MacOS/helper" || fail "cannot copy the test program"
    "$release/add-host.sh" "$1" "$tmp/host" >/dev/null || fail "add-host.sh cannot add the host"
}
# Prints the entitlement keys of the code at $1, one on each line.
signed_keys() {
    codesign --display --entitlements - --xml "$1" 2>/dev/null | grep -o '<key>[^<]*</key>'
}
app="$tmp/sign/Bifrost.app"
make_sparkle_app "$app"
current="$app/Contents/Frameworks/Sparkle.framework/Versions/B"
host="$app/$helper"
downloader_before=$(codesign --display --entitlements - --xml \
    "$current/XPCServices/Downloader.xpc" 2>/dev/null)
[ -n "$downloader_before" ] || fail "sign: Downloader.xpc of Sparkle has no entitlements"
expect_ok "sign: an ad hoc signature" "$release/sign-app.sh" "$app" "$entitlements" -
codesign --verify --deep --strict "$app" 2>/dev/null || fail "sign: the signature is not valid"
for item in "$app" "$app/Contents/MacOS/helper" "$app/Contents/Frameworks/Sparkle.framework" \
    "$current/Autoupdate" "$current/Updater.app" "$current/XPCServices/Downloader.xpc" \
    "$current/XPCServices/Installer.xpc" "$host"; do
    codesign --display --verbose=4 "$item" 2>&1 |
        grep -E -q '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime' ||
        fail "sign: no hardened runtime on ${item#"$tmp/"}"
done
# The host signs as <bundle id>.module-host with no entitlements, and before the app, whose
# signature seals the host's.
codesign --display --verbose=2 "$host" 2>&1 | grep -q -x "Identifier=$bridge.module-host" ||
    fail "sign: the host's identifier: $(codesign --display --verbose=2 "$host" 2>&1)"
[ -z "$(signed_keys "$host")" ] || fail "sign: the host has entitlements: $(signed_keys "$host")"
host_line=$(printf '%s\n' "$out" | grep -n -x "sign $helper" | cut -d : -f 1)
app_line=$(printf '%s\n' "$out" | grep -n -x -F "sign $app" | cut -d : -f 1)
[ -n "$host_line" ] && [ -n "$app_line" ] && [ "$host_line" -lt "$app_line" ] ||
    fail "sign: the host isn't signed before the app: $out"
downloader_after=$(codesign --display --entitlements - --xml \
    "$current/XPCServices/Downloader.xpc" 2>/dev/null)
[ "$downloader_after" = "$downloader_before" ] ||
    fail "sign: Downloader.xpc lost its entitlements: $downloader_after"
keys=$(signed_keys "$app")
[ "$keys" = '<key>com.apple.security.device.audio-input</key>' ] ||
    fail "sign: the entitlements of the app: $keys"

# Helpers can hold only the host, and a refusal comes before anything is signed.
make_sparkle_app "$tmp/sign-other/Bifrost.app"
printf 'text\n' >"$tmp/sign-other/Bifrost.app/Contents/Helpers/notes.txt"
expect_error "sign: something else in Helpers" "holds more than the module host: notes.txt" \
    "$release/sign-app.sh" "$tmp/sign-other/Bifrost.app" "$entitlements" -
printf '%s\n' "$out" | grep -q '^sign ' && fail "sign: something was signed before the refusal"
make_sparkle_app "$tmp/sign-newline/Bifrost.app"
printf 'text\n' >"$tmp/sign-newline/Bifrost.app/Contents/Helpers/$newline_name" ||
    fail "cannot write a file with a newline in its name"
expect_error "sign: a name with a newline in Helpers" \
    "holds more than the module host: bifrost-module-host" "$release/sign-app.sh" \
    "$tmp/sign-newline/Bifrost.app" "$entitlements" -
printf '%s\n' "$out" | grep -q '^sign ' && fail "sign: something was signed beside a newline name"
make_sparkle_app "$tmp/sign-nohost/Bifrost.app"
rm -rf "$tmp/sign-nohost/Bifrost.app/Contents/Helpers"
expect_error "sign: no Helpers" "has no Contents/Helpers folder" "$release/sign-app.sh" \
    "$tmp/sign-nohost/Bifrost.app" "$entitlements" -
make_sparkle_app "$tmp/sign-hostlink/Bifrost.app"
rm "$tmp/sign-hostlink/Bifrost.app/$helper"
ln -s "$tmp/host" "$tmp/sign-hostlink/Bifrost.app/$helper" || fail "cannot make the host link"
expect_error "sign: the host is a link" "bifrost-module-host of $tmp/sign-hostlink/Bifrost.app" \
    "$release/sign-app.sh" "$tmp/sign-hostlink/Bifrost.app" "$entitlements" -
printf '%s\n' "$out" | grep -q -F "isn't a file" || fail "sign: the host is a link: $out"

make_sparkle_app "$tmp/unknown/Bifrost.app"
printf 'text\n' >"$tmp/unknown/Bifrost.app/Contents/Frameworks/notes.txt"
expect_error "sign: an unknown item in Frameworks" "unknown item: notes.txt" \
    "$release/sign-app.sh" "$tmp/unknown/Bifrost.app" "$entitlements" -
make_app "$tmp/nosparkle/Bifrost.app" "$bridge"
expect_error "sign: no Sparkle" "no Sparkle framework" "$release/sign-app.sh" \
    "$tmp/nosparkle/Bifrost.app" "$entitlements" -
# The signature keeps the entitlements of Downloader.xpc. Here the build gave it one more.
make_sparkle_app "$tmp/entitled/Bifrost.app"
downloader="$tmp/entitled/Bifrost.app/Contents/Frameworks/Sparkle.framework/Versions/B"
downloader="$downloader/XPCServices/Downloader.xpc"
printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' '<plist version="1.0">' '<dict>' \
    '<key>com.apple.security.cs.disable-library-validation</key>' '<true/>' '</dict>' \
    '</plist>' >"$tmp/extra.entitlements"
codesign --force --sign - --entitlements "$tmp/extra.entitlements" "$downloader" 2>/dev/null ||
    fail "codesign cannot give Downloader.xpc the test entitlement"
expect_error "sign: other entitlements of Downloader.xpc" \
    "other entitlements than Sparkle gives it: com.apple.security.cs.disable-library-validation" \
    "$release/sign-app.sh" "$tmp/entitled/Bifrost.app" "$entitlements" -

# --- entitlements.sh ----------------------------------------------------------------------------

team=ABCDE12345
bundle=com.example.bifrost
release_entitlements() {
    "$release/entitlements.sh" "$@"
}
release_entitlements "$entitlements" "$team" "$bundle" >"$tmp/release.entitlements" ||
    fail "entitlements: the base failed"
expect_same "entitlements: the four keys" "$tmp/release.entitlements" \
    "$fix/release-entitlements.plist"
plutil -lint "$tmp/release.entitlements" >/dev/null || fail "entitlements: not a property list"
keys=$(plutil -convert xml1 -o - "$tmp/release.entitlements" | grep -o '<key>[^<]*</key>' |
    sed -e 's/<key>//' -e 's/<\/key>//' | tr '\n' ' ')
[ "$keys" = "com.apple.application-identifier com.apple.developer.team-identifier \
com.apple.security.device.audio-input keychain-access-groups " ] ||
    fail "entitlements: the keys are $keys"
for key in com.apple.application-identifier keychain-access-groups:0; do
    found=$(/usr/libexec/PlistBuddy -c "Print :$key" "$tmp/release.entitlements")
    [ "$found" = "$team.$bundle" ] || fail "entitlements: $key is $found"
done
found=$(/usr/libexec/PlistBuddy -c "Print :com.apple.developer.team-identifier" \
    "$tmp/release.entitlements")
[ "$found" = "$team" ] || fail "entitlements: the team identifier is $found"
[ "$(plutil -extract keychain-access-groups raw "$tmp/release.entitlements")" = 1 ] ||
    fail "entitlements: more than one keychain group"
expect_error "entitlements: a short team ID" "10 upper-case letters" release_entitlements \
    "$entitlements" ABCDE "$bundle"
expect_error "entitlements: a bundle ID with a space" "isn't a bundle ID" release_entitlements \
    "$entitlements" "$team" "com.example.my app"
expect_error "entitlements: no base" "no base entitlements" release_entitlements \
    "$tmp/none.entitlements" "$team" "$bundle"
cp "$entitlements" "$tmp/extra.base" || fail "cannot copy the base entitlements"
/usr/libexec/PlistBuddy -c "Add :com.apple.security.get-task-allow bool true" "$tmp/extra.base" ||
    fail "cannot add a key to the base"
expect_error "entitlements: another key in the base" "must hold only" release_entitlements \
    "$tmp/extra.base" "$team" "$bundle"
cp "$entitlements" "$tmp/off.base" || fail "cannot copy the base entitlements"
/usr/libexec/PlistBuddy -c "Set :com.apple.security.device.audio-input false" "$tmp/off.base" ||
    fail "cannot turn the microphone off in the base"
expect_error "entitlements: the microphone off" "must be true" release_entitlements \
    "$tmp/off.base" "$team" "$bundle"

# --- profile-check.sh ---------------------------------------------------------------------------

# The fixture is a made-up decoded Developer ID profile for ABCDE12345.com.example.bifrost, with
# the keychain group ABCDE12345.*. Each case changes one thing in a copy of it.
profile="$fix/profile.plist"
mkdir -p "$tmp/profiles" || fail "cannot make the profiles folder"
# Copies the fixture to $tmp/profiles/<name>.plist, runs the command with the copy as its last
# argument and prints the copy's path.
variant() {
    copy="$tmp/profiles/$1.plist"
    shift
    cp "$profile" "$copy" || fail "cannot copy the profile"
    "$@" "$copy" || fail "cannot change the profile: $*"
    printf '%s\n' "$copy"
}
buddy() {
    /usr/libexec/PlistBuddy -c "$1" "$2"
}
profile_check() {
    "$release/profile-check.sh" "$1" "$team" "$bundle"
}
# The date and time that many days from now, as a property list writes it.
day() {
    date -u -v"$1"d +%Y-%m-%dT%H:%M:%SZ
}
expect_ok "profile: the fixture" profile_check "$profile"
printf '%s\n' "$out" | grep -q -F "keychain group ABCDE12345.* covers the app" ||
    fail "profile: the fixture: $out"
printf '%s\n' "$out" | grep -q 'warning' && fail "profile: a warning for the fixture: $out"
other_team=$(variant other-team plutil -replace TeamIdentifier -json '["ZZZZZ99999"]')
expect_error "profile: another team" "is for another team" profile_check "$other_team"
two_teams=$(variant two-teams plutil -replace TeamIdentifier -json '["ABCDE12345","ZZZZZ99999"]')
expect_error "profile: two teams" "names 2 teams" profile_check "$two_teams"
named_team=$(variant named-team buddy \
    "Set :Entitlements:com.apple.developer.team-identifier ZZZZZ99999")
expect_error "profile: another team in the entitlements" "is for another team" profile_check \
    "$named_team"
other_id=$(variant other-id buddy \
    "Set :Entitlements:com.apple.application-identifier ABCDE12345.com.example.other")
expect_error "profile: another App ID" "is for another App ID" profile_check "$other_id"
wildcard_id=$(variant wildcard-id buddy \
    "Set :Entitlements:com.apple.application-identifier ABCDE12345.*")
expect_error "profile: a wildcard App ID" "is for another App ID" profile_check "$wildcard_id"
no_group=$(variant no-group plutil -remove Entitlements.keychain-access-groups)
expect_error "profile: no keychain group" "has no keychain-access-groups" profile_check "$no_group"
empty_group=$(variant empty-group plutil -replace Entitlements.keychain-access-groups -json '[]')
expect_error "profile: an empty keychain group list" "has no keychain-access-groups" \
    profile_check "$empty_group"
for groups in '["ABCDE12345.com.example.other"]' '["ZZZZZ99999.*"]' '["*"]' \
    '["ABCDE12345.com.example.bifrost.dev"]' '["ABCDE12345.com.other.*"]'; do
    narrow=$(variant narrow plutil -replace Entitlements.keychain-access-groups -json "$groups")
    expect_error "profile: the keychain groups $groups" "No keychain group in the profile covers" \
        profile_check "$narrow"
done
for groups in '["ABCDE12345.com.example.bifrost"]' '["ABCDE12345.com.example.*"]' \
    '["ABCDE12345.com.example.other","ABCDE12345.*"]'; do
    wide=$(variant wide plutil -replace Entitlements.keychain-access-groups -json "$groups")
    expect_ok "profile: the keychain groups $groups" profile_check "$wide"
done
expired=$(variant expired plutil -replace ExpirationDate -date 2020-01-01T00:00:00Z)
expect_error "profile: expired" "The profile expired on 2020-01-01T00:00:00Z" profile_check \
    "$expired"
yesterday=$(variant yesterday plutil -replace ExpirationDate -date "$(day -1)")
expect_error "profile: expired yesterday" "The profile expired on" profile_check "$yesterday"
soon=$(variant soon plutil -replace ExpirationDate -date "$(day +10)")
expect_ok "profile: expires within 30 days" profile_check "$soon"
printf '%s\n' "$out" | grep -q '^warning: The profile expires on .*, in [0-9]* days' ||
    fail "profile: no warning for a profile that expires soon: $out"
later=$(variant later plutil -replace ExpirationDate -date "$(day +40)")
expect_ok "profile: expires in 40 days" profile_check "$later"
printf '%s\n' "$out" | grep -q 'warning' && fail "profile: a warning 40 days out: $out"
GITHUB_ACTIONS=true "$release/profile-check.sh" "$soon" "$team" "$bundle" >/dev/null \
    2>"$tmp/annotation.txt" || fail "profile: expires soon failed in GitHub Actions"
grep -q '^::warning::The profile expires on' "$tmp/annotation.txt" ||
    fail "profile: no warning annotation: $(cat "$tmp/annotation.txt")"
no_date=$(variant no-date plutil -remove ExpirationDate)
expect_error "profile: no ExpirationDate" "has no ExpirationDate" profile_check "$no_date"
all_devices=$(variant all-devices plutil -remove ProvisionsAllDevices)
expect_error "profile: not Developer ID" "isn't for Developer ID" profile_check "$all_devices"
some_devices=$(variant some-devices plutil -replace ProvisionsAllDevices -bool false)
expect_error "profile: ProvisionsAllDevices false" "isn't for Developer ID" profile_check \
    "$some_devices"
expect_error "profile: not a plist" "isn't a property list" profile_check "$fix/notes.md"
expect_error "profile: no file" "There is no decoded profile" profile_check "$tmp/none.plist"
expect_error "profile: a bad team ID" "10 upper-case letters" "$release/profile-check.sh" \
    "$profile" abcde12345 "$bundle"
# Given the signing certificate's SHA-1, one of DeveloperCertificates has to be it. Any bytes do
# for a certificate here, as only their SHA-1 counts.
printf 'first certificate' >"$tmp/first.cer" || fail "cannot write a certificate"
printf 'second certificate' >"$tmp/second.cer" || fail "cannot write a certificate"
sha1() {
    shasum -a 1 <"$1" | cut -d ' ' -f 1
}
with_certificates() {
    plutil -insert DeveloperCertificates -array "$1" &&
        plutil -insert DeveloperCertificates.0 -data "$(base64 <"$tmp/first.cer")" "$1" &&
        plutil -insert DeveloperCertificates.1 -data "$(base64 <"$tmp/second.cer")" "$1"
}
certified=$(variant certified with_certificates)
second=$(sha1 "$tmp/second.cer")
expect_ok "profile: the signing certificate" "$release/profile-check.sh" "$certified" "$team" \
    "$bundle" "$second"
expect_ok "profile: the certificate in upper case" "$release/profile-check.sh" "$certified" \
    "$team" "$bundle" "$(printf '%s' "$second" | tr 'a-f' 'A-F')"
printf 'renewed certificate' >"$tmp/renewed.cer" || fail "cannot write a certificate"
expect_error "profile: another certificate" \
    "None of the profile's 2 DeveloperCertificates is the signing certificate $(sha1 \
    "$tmp/renewed.cer")" "$release/profile-check.sh" "$certified" "$team" "$bundle" \
    "$(sha1 "$tmp/renewed.cer")"
expect_error "profile: no certificates" "None of the profile's 0 DeveloperCertificates" \
    "$release/profile-check.sh" "$profile" "$team" "$bundle" "$second"
expect_error "profile: a SHA-1 that isn't one" "must be 40 hex characters" \
    "$release/profile-check.sh" "$certified" "$team" "$bundle" -

# --- verify-app.sh ------------------------------------------------------------------------------

# Only its checks of the entitlements, the embedded profile and the module host (T4e), on ad hoc
# apps, so the checks of the Developer ID, the ticket and Gatekeeper fail as they should. A fake
# security prints the profile, which here is the decoded plist itself, so the real security never
# runs, and fake xcrun and spctl answer as they would for an app that isn't notarised, so nothing
# reaches the network.
fakes="$tmp/verify-bin"
mkdir -p "$fakes" || fail "cannot make the folder of the fakes"
printf '%s\n' '#!/bin/sh' '[ "$1 $2 $3" = "cms -D -i" ] && [ $# -eq 4 ] || exit 64' \
    'cat "$4"' >"$fakes/security"
printf '%s\n' '#!/bin/sh' 'echo "fake: no ticket" >&2' 'exit 65' >"$fakes/xcrun"
printf '%s\n' '#!/bin/sh' 'echo "fake: rejected" >&2' 'exit 3' >"$fakes/spctl"
chmod 0755 "$fakes/security" "$fakes/xcrun" "$fakes/spctl" || fail "cannot make the fakes run"
# Makes an ad hoc signed app in $tmp/<name>/Bifrost.app, with the profile given embedded ("-" for
# none) and signed with the entitlements file given.
verify_app() {
    target="$tmp/$1/Bifrost.app"
    make_sparkle_app "$target" "$bundle"
    if [ "$2" != - ]; then
        cp "$2" "$target/Contents/embedded.provisionprofile" || fail "cannot embed the profile"
    fi
    "$release/sign-app.sh" "$target" "$3" - >/dev/null 2>&1 || fail "cannot sign $target"
}
verify() {
    PATH="$fakes:$PATH" "$release/verify-app.sh" "$tmp/$1/Bifrost.app" "$team" 1.2.3
}
# The output of the last run must hold each line given.
expect_lines() {
    name=$1
    shift
    for line in "$@"; do
        printf '%s\n' "$out" | grep -q -x -F -- "$line" || fail "$name: no \"$line\" in: $out"
    done
}
host_team="FAIL: /$helper has the Developer ID of the team and the hardened runtime"
verify_app verify-good "$profile" "$tmp/release.entitlements"
expect_error "verify: an ad hoc app" "check(s) of the app failed" verify verify-good
expect_lines "verify: an ad hoc app" \
    "PASS: the signature of the app and of its nested code is valid" \
    "PASS: the app has exactly the four Release entitlements" \
    "PASS: the embedded profile allows the app's entitlements" \
    "PASS: the module host signs as $bundle.module-host" \
    "PASS: the module host has no entitlements" \
    "PASS: Contents/Helpers holds only the module host" \
    "$host_team" "FAIL: the notarisation ticket is stapled"
verify_app verify-base - "$entitlements"
expect_error "verify: only the microphone" "check(s) of the app failed" verify verify-base
expect_lines "verify: only the microphone" \
    "FAIL: the app has exactly the four Release entitlements" \
    "FAIL: the embedded profile allows the app's entitlements" \
    "There is no Contents/embedded.provisionprofile file."
verify_app verify-other "$other_id" "$tmp/release.entitlements"
expect_error "verify: a profile for another App ID" "check(s) of the app failed" verify \
    verify-other
expect_lines "verify: a profile for another App ID" \
    "FAIL: the embedded profile allows the app's entitlements"
printf '%s\n' "$out" | grep -q -F "is for another App ID" || fail "verify: the profile's reason"
# The host signed again with an entitlement and its own identifier, and a file beside it.
verify_app verify-host "$profile" "$tmp/release.entitlements"
codesign --force --sign - --identifier com.example.other --entitlements "$tmp/extra.entitlements" \
    "$tmp/verify-host/Bifrost.app/$helper" 2>/dev/null || fail "cannot sign the host again"
printf 'text\n' >"$tmp/verify-host/Bifrost.app/Contents/Helpers/notes.txt"
expect_error "verify: a host with entitlements" "check(s) of the app failed" verify verify-host
expect_lines "verify: a host with entitlements" \
    "FAIL: the module host signs as $bundle.module-host" \
    "FAIL: the module host has no entitlements" \
    "FAIL: Contents/Helpers holds only the module host"

# --- check-zip.sh -------------------------------------------------------------------------------

check_zip() {
    "$release/check-zip.sh" "$1" "${2:-Bifrost.app}"
}
# The update ZIP fixture, made with --sequesterRsrc, holds __MACOSX/Bifrost.app/... entries.
expect_ok "zip: the fixture" check_zip "$zip"
# A real ditto ZIP of an app with Sparkle's links, as the build job and prepare.sh make them.
# --sequesterRsrc keeps the extended attributes of a file, a folder or a link as __MACOSX entries.
# On a Mac in use, files pick up com.apple.provenance as they're written, but a fresh runner's
# checkout and package cache have no attributes at all, so the test gives one to a file, a folder
# and a link of Sparkle's, and the ZIP has each kind of entry wherever it runs.
versions="Contents/Frameworks/Sparkle.framework/Versions"
xattr -w com.example.note yes "$current/Resources/Info.plist" &&
    xattr -w com.example.note yes "$current/Resources" &&
    xattr -s -w com.example.note yes "$app/$versions/Current" ||
    fail "cannot give Sparkle's files extended attributes"
make_zip "$app" "$tmp/signed-app.zip"
for entry in B/Resources/._Info.plist B/._Resources ._Current; do
    zipinfo -1 "$tmp/signed-app.zip" | grep -q -x -F "__MACOSX/Bifrost.app/$versions/$entry" ||
        fail "zip: ditto made no __MACOSX entry $versions/$entry"
done
expect_ok "zip: an app with Sparkle's links" check_zip "$tmp/signed-app.zip"
# The host check's ZIP has no --sequesterRsrc, and its app's name has spaces.
make_app "$tmp/check-app/Bifrost Module Host Check.app" com.example.check
ditto -c -k --keepParent "$tmp/check-app/Bifrost Module Host Check.app" "$tmp/check-app.zip" ||
    fail "ditto cannot make the check app's ZIP"
expect_ok "zip: the host check's app" check_zip "$tmp/check-app.zip" \
    "Bifrost Module Host Check.app"
# A real ditto ZIP of everything the checks have to let through: a framework with Sparkle's
# Versions/Current links, a link beside a file, a 5 MB file that's deflated and read in pieces, an
# empty file, and an extended attribute, so __MACOSX entries.
real="$tmp/real/Bifrost.app"
make_app "$real" com.example.real
framework="$real/Contents/Frameworks/Demo.framework"
mkdir -p "$framework/Versions/A/Resources" "$real/Contents/Resources" || fail "cannot make $real"
cp "$tmp/tiny" "$framework/Versions/A/Demo" && ln -s A "$framework/Versions/Current" &&
    ln -s Versions/Current/Demo "$framework/Demo" &&
    ln -s Versions/Current/Resources "$framework/Resources" ||
    fail "cannot make the framework of $real"
head -c 5242880 /dev/urandom >"$real/Contents/Resources/big" &&
    ln -s big "$real/Contents/Resources/big-link" && : >"$real/Contents/Resources/empty" &&
    xattr -w com.example.note yes "$real/Contents/Resources/empty" ||
    fail "cannot make the resources of $real"
make_zip "$real" "$tmp/real.zip"
zipinfo -1 "$tmp/real.zip" | grep -q -x '__MACOSX/Bifrost.app/Contents/Resources/._empty' ||
    fail "zip: ditto kept no extended attribute of the real app"
expect_ok "zip: a real app with links, a big file and an empty one" check_zip "$tmp/real.zip"
expect_error "zip: another top folder" "is outside Other.app" check_zip "$zip" Other.app
# Writes a ZIP that ditto itself would never make, entry by entry. The first argument is the ZIP,
# and each other one an entry: f:<name> (a file), d:<name> (a folder), l:<name>:<target> (a link)
# or n:<name> (a file made on another system). A link's target can hold Python's escapes, such as
# \0 for a NUL, which no shell argument can carry, and an octal mode after the kind, as in
# d@0300:<name>, replaces the 644 or 755 the entry would have.
make_bad_zip() {
    python3 -I - "$@" <<'EOF' || fail "python3 cannot write the ZIP $1"
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as archive:
    for spec in sys.argv[2:]:
        kind, rest = spec.split(":", 1)
        kind, _, given = kind.partition("@")
        name, data, mode, system = rest, b"x", 0o100644, 3
        if kind == "d":
            mode, data = 0o40755, b""
        elif kind == "l":
            name, target = rest.split(":", 1)
            data = target.encode().decode("unicode_escape").encode("latin-1")
            mode = 0o120755
        elif kind == "n":
            system = 0
        if given:
            mode = mode & ~0o7777 | int(given, 8)
        entry = zipfile.ZipInfo(name)
        entry.create_system = system
        entry.external_attr = mode << 16
        archive.writestr(entry, data)
EOF
}
bad=0
# A ZIP of an app's first folders plus the entries given must fail with the reason given first.
bad_zip() {
    bad=$((bad + 1))
    reason=$1
    shift
    make_bad_zip "$tmp/bad-$bad.zip" d:Bifrost.app/ d:Bifrost.app/Contents/ \
        f:Bifrost.app/Contents/Info.plist "$@"
    expect_error "zip: $*" "$reason" check_zip "$tmp/bad-$bad.zip"
}
bad_zip "../x has an empty" f:../x
bad_zip "/abs starts with /" f:/abs
bad_zip "Other.app/x is outside Bifrost.app" f:Other.app/x
bad_zip "x is outside Bifrost.app" f:x
bad_zip "has an empty" f:Bifrost.app/Contents/../../x
bad_zip "has an empty" f:Bifrost.app//x
bad_zip "has an empty" f:./Bifrost.app/x
bad_zip "holds a backslash" 'f:Bifrost.app/..\x'
bad_zip "holds a control character" "$(printf 'f:Bifrost.app/a\tb')"
bad_zip "isn't a file, a folder or a link made on Unix" n:Bifrost.app/x
bad_zip "is in __MACOSX but not under Bifrost.app" d:__MACOSX/ f:__MACOSX/Other.app/x
bad_zip "is in __MACOSX but not under Bifrost.app" f:__MACOSX/._x
bad_zip "__MACOSX isn't a folder" f:__MACOSX
bad_zip "is a link in __MACOSX" d:__MACOSX/ d:__MACOSX/Bifrost.app/ l:__MACOSX/Bifrost.app/x:y
bad_zip "goes to /etc, an absolute path" l:Bifrost.app/Contents/x:/etc
bad_zip "goes to ../../.., which goes up a folder" l:Bifrost.app/Contents/x:../../..
bad_zip "goes to Frameworks/../Resources, which goes up" \
    l:Bifrost.app/Contents/x:Frameworks/../Resources
bad_zip "has an empty target" l:Bifrost.app/Contents/x:
# ditto ends a link's target at its first NUL, and the shell's $(...) drops NULs, so a target of
# "..", NUL and "x" made a link up a folder while a check that read it through the shell saw "..x",
# and each link of a chain went up one more. The target's read as bytes now, and can't hold a
# control character of any kind.
bad_zip 'the link Bifrost.app/Contents/up has a control character in its target: ..\x00x' \
    'l:Bifrost.app/Contents/up:..\0x'
bad_zip 'the link Bifrost.app/Contents/up2 has a control character in its target: up/..\x00x' \
    'l:Bifrost.app/Contents/up2:up/..\0x'
bad_zip "the link Bifrost.app/Contents/up has a control character" \
    'l:Bifrost.app/Contents/up:..\0x' 'l:Bifrost.app/Contents/up2:up/..\0x' \
    'l:Bifrost.app/Contents/up3:up2/..\0x'
bad_zip 'has a control character in its target: a\nb' 'l:Bifrost.app/Contents/x:a\nb'
bad_zip 'has a control character in its target: a\tb' 'l:Bifrost.app/Contents/x:a\tb'
bad_zip 'has a control character in its target: Resources\x7f' \
    'l:Bifrost.app/Contents/x:Resources\x7f'
bad_zip "has a target longer than 1024 bytes" "l:Bifrost.app/Contents/x:$(printf '%01025d' 0)"
# ditto gives each entry its listed mode, and sets a folder's only once it has made what's inside,
# so a folder its owner can't read, write and search would hide its links from check-unpack.sh. A
# file or a link its owner can't read, and the setuid, setgid and sticky bits, make no sense in an
# app either.
for mode in 300 500 600 000; do
    bad_zip "Bifrost.app/Contents/Resources/ is a folder its owner can't read, write and search \
(mode $mode)" "d@0$mode:Bifrost.app/Contents/Resources/"
done
bad_zip "Bifrost.app/Contents/x can't be read by its owner (mode 200)" f@0200:Bifrost.app/Contents/x
bad_zip "Bifrost.app/Contents/x can't be read by its owner (mode 055)" \
    l@0055:Bifrost.app/Contents/x:Resources
for mode in 4755 2755; do
    bad_zip "Bifrost.app/Contents/x has the setuid, setgid or sticky bit" \
        "f@$mode:Bifrost.app/Contents/x"
done
bad_zip "Bifrost.app/Contents/Resources/ has the setuid, setgid or sticky bit" \
    d@1755:Bifrost.app/Contents/Resources/
# The modes ditto writes pass, and so does a file that's only read-only, as it hides nothing.
make_bad_zip "$tmp/modes.zip" d:Bifrost.app/ d@0775:Bifrost.app/Contents/ \
    f@0444:Bifrost.app/Contents/a f@0755:Bifrost.app/Contents/b d@0700:Bifrost.app/Contents/c/
expect_ok "zip: the modes ditto writes, and a read-only file" check_zip "$tmp/modes.zip"
# The review's ZIP: Contents at 0300 with the chain of links in it. check-unpack.sh's cases below
# unpack it with the real ditto as well.
make_bad_zip "$tmp/hidden-links.zip" d:Bifrost.app/ d@0300:Bifrost.app/Contents/ \
    'l:Bifrost.app/Contents/up:..\0x' 'l:Bifrost.app/Contents/up2:up/..\0x' \
    'l:Bifrost.app/Contents/up3:up2/..\0x'
expect_error "zip: the review's ZIP of links in a folder no one can list" \
    "Bifrost.app/Contents/ is a folder its owner can't read, write and search (mode 300)" \
    check_zip "$tmp/hidden-links.zip"
bad_zip "is a link in place of the folder" l:Bifrost.app:Contents
bad_zip "sits under Bifrost.app/Contents/x, not a folder" l:Bifrost.app/Contents/x:Resources \
    f:Bifrost.app/Contents/x/y
bad_zip "sits under Bifrost.app/Contents/x, not a folder" f:Bifrost.app/Contents/X/y \
    l:Bifrost.app/Contents/x:Resources
bad_zip "sits under Bifrost.app/Contents/Info.plist, not a folder" \
    f:Bifrost.app/Contents/Info.plist/x
bad_zip "Bifrost.app/Contents/INFO.plist is in the ZIP twice" f:Bifrost.app/Contents/INFO.plist
make_bad_zip "$tmp/empty-name.zip" f: d:Bifrost.app/
expect_error "zip: an empty name" "has an empty name" check_zip "$tmp/empty-name.zip"
make_bad_zip "$tmp/empty.zip"
expect_error "zip: empty" "is empty" check_zip "$tmp/empty.zip"
expect_error "zip: not a ZIP" "zipinfo can't read" check_zip "$fix/notes.md"
expect_error "zip: no file" "There is no ZIP" check_zip "$tmp/none.zip"
expect_error "zip: a path as the top folder" "isn't the name of a folder" check_zip "$zip" a/b
expect_error "zip: __MACOSX as the top folder" "isn't the name of a folder" check_zip "$zip" \
    __MACOSX
# ditto unpacks the local entries whatever the central directory lists, so a ZIP whose listing
# leaves an entry out, or points two listings at one entry, fails even though every listed name is
# fine. Each ZIP holds the app's folder and three files, then has the listing of one changed:
# "end" leaves out the last file, "middle" the second, "overlap" points the second at the first
# one's local header, and "rename" gives the third another name than its local header has.
make_hidden_zip() {
    python3 -I - "$@" <<'EOF' || fail "python3 cannot write the ZIP $1"
import struct, sys, zipfile
path, mode = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(path, "w") as archive:
    for name in ("Bifrost.app/", "Bifrost.app/a", "Bifrost.app/b", "Bifrost.app/c"):
        entry = zipfile.ZipInfo(name)
        entry.create_system = 3
        entry.external_attr = (0o40755 if name.endswith("/") else 0o100644) << 16
        archive.writestr(entry, b"" if name.endswith("/") else b"x" * 10)
data = open(path, "rb").read()
end = data.rindex(b"PK\x05\x06")
_, _, _, _, total, _, offset, _ = struct.unpack("<4s4H2IH", data[end:end + 22])
records, at = [], offset
for _ in range(total):
    names, extras, notes = struct.unpack("<HHH", data[at + 28:at + 34])
    records.append(bytearray(data[at:at + 46 + names + extras + notes]))
    at += 46 + names + extras + notes
if mode == "end":
    records.pop()
elif mode == "middle":
    records.pop(2)
elif mode == "overlap":
    records[2][42:46] = records[1][42:46]
elif mode == "rename":
    records[3][46:59] = b"Bifrost.app/d"
central = b"".join(bytes(record) for record in records)
tail = struct.pack("<4s4H2IH", b"PK\x05\x06", 0, 0, len(records), len(records), len(central),
                   offset, 0)
open(path, "wb").write(data[:offset] + central + tail)
EOF
}
make_hidden_zip "$tmp/hidden-none.zip" none
expect_ok "zip: a ZIP the helper leaves alone" check_zip "$tmp/hidden-none.zip"
for mode in end middle; do
    make_hidden_zip "$tmp/hidden-$mode.zip" "$mode"
    expect_error "zip: an unlisted entry at the $mode" \
        "hold something its central directory doesn't list" check_zip "$tmp/hidden-$mode.zip"
done
make_hidden_zip "$tmp/hidden-overlap.zip" overlap
expect_error "zip: two listings of one entry" "Bifrost.app/b overlaps the entry before it" \
    check_zip "$tmp/hidden-overlap.zip"
make_hidden_zip "$tmp/hidden-rename.zip" rename
expect_error "zip: a listing with another name" "Bifrost.app/d has another name in its local" \
    check_zip "$tmp/hidden-rename.zip"
# ditto takes where an entry's data ends from its local header, so a ZIP whose listing is whole
# but whose local headers say something else can still hide an entry inside another one's data.
# Each of these ZIPs is written byte by byte with the app's folder, a file "a" and a file "b":
# "short" stores a with a local header that gives only its first 10 bytes, so the rest, a whole
# local entry Outside/x, reads as the next entry, which is the route the review found. "early"
# deflates a with a data descriptor and a stream that ends before its listed size, followed by a
# fake descriptor and a local entry Outside/y. "stored" gives a stored entry a data descriptor,
# "method" uses a compression method ditto doesn't, and "descriptor" has a data descriptor that
# gives another size than the listing. "streamed" is a deflated entry with a true descriptor, as
# ditto writes them, which passes.
make_local_zip() {
    python3 -I - "$@" <<'EOF' || fail "python3 cannot write the ZIP $1"
import struct, sys, zlib
path, mode = sys.argv[1], sys.argv[2]


def local(name, method, flags, crc, compressed, size):
    raw = name.encode()
    return struct.pack("<4sHHHHHIIIHH", b"PK\x03\x04", 20, flags, method, 0, 0x21, crc,
                       compressed, size, len(raw), 0) + raw


def central(name, method, flags, crc, compressed, size, mode, offset):
    raw = name.encode()
    return struct.pack("<4sHHHHHHIIIHHHHHII", b"PK\x01\x02", (3 << 8) | 20, 20, flags, method,
                       0, 0x21, crc, compressed, size, len(raw), 0, 0, 0, 0, mode << 16,
                       offset) + raw


def deflated(data):
    packer = zlib.compressobj(9, zlib.DEFLATED, -15)
    return packer.compress(data) + packer.flush()


def descriptor(crc, compressed, size):
    return struct.pack("<4sIII", b"PK\x07\x08", crc, compressed, size)


text = b"x" * 10
crc = zlib.crc32(text)
# Each entry: the name, the method, the flags, the listed CRC and sizes, the mode, and the bytes
# from its local header to the end of its data or descriptor.
entries = [("Bifrost.app/", 0, 0, 0, 0, 0, 0o40755, local("Bifrost.app/", 0, 0, 0, 0, 0))]
if mode == "short":
    inner = local("Outside/x", 0, 0, zlib.crc32(b"y"), 1, 1) + b"y"
    data = text + inner
    entries.append(("Bifrost.app/a", 0, 0, zlib.crc32(data), len(data), len(data), 0o100644,
                    local("Bifrost.app/a", 0, 0, crc, 10, 10) + data))
elif mode in ("early", "streamed", "descriptor"):
    data = deflated(text)
    if mode == "early":
        inner = local("Outside/y", 0, 0, zlib.crc32(b"y"), 1, 1) + b"y"
        data += descriptor(crc, len(data), 10) + inner
    given = 11 if mode == "descriptor" else 10
    entries.append(("Bifrost.app/a", 8, 8, crc, len(data), 10, 0o100644,
                    local("Bifrost.app/a", 8, 8, 0, 0, 0) + data
                    + descriptor(crc, len(data), given)))
elif mode == "stored":
    entries.append(("Bifrost.app/a", 0, 8, crc, 10, 10, 0o100644,
                    local("Bifrost.app/a", 0, 8, 0, 0, 0) + text + descriptor(crc, 10, 10)))
elif mode == "method":
    entries.append(("Bifrost.app/a", 12, 0, crc, 10, 10, 0o100644,
                    local("Bifrost.app/a", 12, 0, crc, 10, 10) + text))
entries.append(("Bifrost.app/b", 0, 0, zlib.crc32(b"z"), 1, 1, 0o100644,
                local("Bifrost.app/b", 0, 0, zlib.crc32(b"z"), 1, 1) + b"z"))
body, records = b"", b""
for name, method, flags, crc, compressed, size, mode, raw in entries:
    records += central(name, method, flags, crc, compressed, size, mode, len(body))
    body += raw
tail = struct.pack("<4s4H2IH", b"PK\x05\x06", 0, 0, len(entries), len(entries), len(records),
                   len(body), 0)
open(path, "wb").write(body + records + tail)
EOF
}
make_local_zip "$tmp/local-streamed.zip" streamed
expect_ok "zip: a deflated entry with its data descriptor" check_zip "$tmp/local-streamed.zip"
make_local_zip "$tmp/local-short.zip" short
expect_error "zip: a local header shorter than its listing" \
    "Bifrost.app/a's local header gives another CRC or size than its listing" \
    check_zip "$tmp/local-short.zip"
make_local_zip "$tmp/local-early.zip" early
expect_error "zip: a deflate stream that ends early" \
    "Bifrost.app/a's compressed data doesn't end where its listing says it does" \
    check_zip "$tmp/local-early.zip"
make_local_zip "$tmp/local-stored.zip" stored
expect_error "zip: a stored entry with a data descriptor" \
    "Bifrost.app/a is stored with a data descriptor" check_zip "$tmp/local-stored.zip"
make_local_zip "$tmp/local-method.zip" method
expect_error "zip: another compression method" \
    "Bifrost.app/a is compressed with method 12, which ditto never uses" \
    check_zip "$tmp/local-method.zip"
make_local_zip "$tmp/local-descriptor.zip" descriptor
expect_error "zip: a data descriptor that disagrees" \
    "Bifrost.app/a's data descriptor gives another CRC or size than its listing" \
    check_zip "$tmp/local-descriptor.zip"
# A link that goes down, as Sparkle's do, passes.
make_bad_zip "$tmp/link-down.zip" d:Bifrost.app/ d:Bifrost.app/Contents/ \
    d:Bifrost.app/Contents/Resources/ l:Bifrost.app/Contents/x:Resources
expect_ok "zip: a link down to a folder" check_zip "$tmp/link-down.zip"

# --- check-unpack.sh ----------------------------------------------------------------------------

check_unpack() {
    "$release/check-unpack.sh" "$1" "${2:-Bifrost.app}"
}
# Unpacks the ZIP with the real ditto into a new folder of that name.
unpack() {
    mkdir "$tmp/$2" || fail "cannot make the folder $2"
    ditto -x -k "$1" "$tmp/$2" || fail "ditto cannot unpack $1"
}
# What ditto really unpacks from the fixture, the app with Sparkle's links and __MACOSX, and the
# host check's app passes.
unpack "$zip" unpacked-fixture
expect_ok "unpack: the fixture" check_unpack "$tmp/unpacked-fixture"
unpack "$tmp/signed-app.zip" unpacked-app
expect_ok "unpack: an app with Sparkle's links" check_unpack "$tmp/unpacked-app"
expect_lines "unpack: an app with Sparkle's links" "$tmp/unpacked-app holds only Bifrost.app."
unpack "$tmp/check-app.zip" unpacked-check
expect_ok "unpack: the host check's app" check_unpack "$tmp/unpacked-check" \
    "Bifrost Module Host Check.app"
unpack "$tmp/real.zip" unpacked-real
expect_ok "unpack: a real app with links, a big file and an empty one" check_unpack \
    "$tmp/unpacked-real"
expect_error "unpack: another top folder" "holds Bifrost.app beside Other.app" check_unpack \
    "$tmp/unpacked-app" Other.app
# Each of these is the app's folder with one more thing beside or inside it.
odd=0
odd_unpack() {
    odd=$((odd + 1))
    folder="$tmp/odd-$odd"
    mkdir -p "$folder/Bifrost.app/Contents" || fail "cannot make $folder"
    (cd "$folder" && eval "$2") || fail "cannot set up $folder"
    expect_error "unpack: $2" "$1" check_unpack "$folder"
}
odd_unpack "holds Outside beside Bifrost.app" "mkdir -p Outside && : >Outside/x"
odd_unpack "holds ._x beside Bifrost.app" ": >._x"
odd_unpack "holds __MACOSX beside Bifrost.app" "mkdir __MACOSX"
odd_unpack "The link Bifrost.app/Contents/x leads to ../.., outside" \
    "ln -s ../.. Bifrost.app/Contents/x"
odd_unpack "The link Bifrost.app/Contents/x leads to /etc, outside" \
    "ln -s /etc Bifrost.app/Contents/x"
# A link whose own target reads as inside but leads out through another link.
odd_unpack "The link Bifrost.app/Contents/out leads to ../up/.., outside" \
    "ln -s Contents/.. Bifrost.app/up && ln -s ../up/.. Bifrost.app/Contents/out"
# Anything the check can't see is refused rather than skipped, as os.walk passed over a folder it
# couldn't list without a word and os.path.islink took an entry it couldn't look at for no link.
# A folder that can't be listed, one that can be listed but not searched, the app's own folder,
# and a link its owner can't read, which macOS still follows. The cleanup opens them up again.
odd_unpack "Bifrost.app/Contents is a folder the check can't read and search" \
    "ln -s ../.. Bifrost.app/Contents/x && chmod 300 Bifrost.app/Contents"
odd_unpack "Bifrost.app/Contents is a folder the check can't read and search" \
    "ln -s ../.. Bifrost.app/Contents/x && chmod 600 Bifrost.app/Contents"
odd_unpack "Bifrost.app is a folder the check can't read and search" "chmod 300 Bifrost.app"
odd_unpack "The link Bifrost.app/Contents/x can't be read" \
    "ln -s ../.. Bifrost.app/Contents/x && chmod -h 000 Bifrost.app/Contents/x"
# The review's ZIP from check-zip.sh's cases, unpacked by the real ditto, which on macOS 26 makes
# the links up out of the folder, then sets Contents to 0300 and exits 0. check-zip.sh refuses the
# ZIP first, and should one ever get past it, the unpack check refuses what came out. A later
# ditto that leaves Contents open hides nothing, which the cases above cover.
mkdir "$tmp/unpacked-hidden-links" || fail "cannot make unpacked-hidden-links"
ditto -x -k "$tmp/hidden-links.zip" "$tmp/unpacked-hidden-links" >/dev/null 2>&1
hidden="$tmp/unpacked-hidden-links/Bifrost.app/Contents"
if [ -d "$hidden" ] && [ ! -r "$hidden" ]; then
    expect_error "unpack: the review's links in a folder no one can list" \
        "Bifrost.app/Contents is a folder the check can't read and search" \
        check_unpack "$tmp/unpacked-hidden-links"
fi
mkdir "$tmp/odd-app-link" && ln -s /Applications "$tmp/odd-app-link/Bifrost.app" ||
    fail "cannot make odd-app-link"
expect_error "unpack: the app is a link" "Bifrost.app isn't a folder" check_unpack \
    "$tmp/odd-app-link"
mkdir -p "$tmp/odd-empty" || fail "cannot make odd-empty"
expect_error "unpack: nothing unpacked" "doesn't hold Bifrost.app" check_unpack "$tmp/odd-empty"
expect_error "unpack: no folder" "There is no folder" check_unpack "$tmp/none"
expect_error "unpack: one argument" "usage" "$release/check-unpack.sh" "$tmp/odd-empty"
# The route the review found, unpacked by the real ditto, which on macOS 26 writes Outside/x
# beside the app and exits 0. check-zip.sh refuses the ZIP first, and should one ever get past it,
# the unpack check refuses what came out. A later ditto that leaves the entry out has nothing for
# the check to find, which the cases above cover anyway.
mkdir "$tmp/unpacked-short" || fail "cannot make unpacked-short"
ditto -x -k "$tmp/local-short.zip" "$tmp/unpacked-short" >/dev/null 2>&1
if [ -e "$tmp/unpacked-short/Outside" ]; then
    expect_error "unpack: the hidden entry ditto wrote" "holds Outside beside Bifrost.app" \
        check_unpack "$tmp/unpacked-short"
fi

# --- host-check.sh ------------------------------------------------------------------------------

# The fake hosts are shell scripts. Each one first checks that it has nothing open past
# descriptor 2 (the test opens 7 and 12 around host-check.sh), that stdin is /dev/null and that the
# environment doesn't hold what the test set, and exits 66, 67 or 68 if not, so a host-check.sh
# that let one through fails. The good one then says the hello of a host that passed its self-test
# and ends at the end of its input.
hello='{"protocol":3,"selfTest":{"fds":"closed","lookup":"denied","read":"denied",'
hello="$hello"'"socket":"denied","spawn":"denied","write":"denied"},"type":"hello"}'
hosts="$tmp/hosts"
mkdir -p "$hosts" || fail "cannot make the folder of the fake hosts"
# Writes the fake host $1 with the lines given after the checks every fake makes.
fake_host() {
    host_name=$1
    shift
    {
        printf '%s\n' '#!/bin/sh' 'for fd in 7 12; do [ ! -e /dev/fd/$fd ] || exit 66; done' \
            '[ /dev/fd/0 -ef /dev/null ] || exit 67' '[ -z "${HOST_CHECK_MARK+set}" ] || exit 68'
        printf '%s\n' "$@"
    } >"$hosts/$host_name" || fail "cannot write the fake host $host_name"
    chmod 0755 "$hosts/$host_name" || fail "cannot make the fake host $host_name run"
}
say_hello="printf '%s\\n' '$hello'"
fake_host good "$say_hello" 'while read -r line; do :; done' 'exit 0'
fake_host noisy "$say_hello" 'echo "a note" >&2' 'exit 0'
fake_host exit70 "$say_hello" 'exit 70'
fake_host sandbox 'exit 71'
read_allowed=$(printf '%s' "$hello" | sed 's/"read":"denied"/"read":"allowed"/')
protocol_two=$(printf '%s' "$hello" | sed 's/"protocol":3/"protocol":2/')
old_probes=$(printf '%s' "$hello" | sed 's/"lookup":"denied",//; s/,"write":"denied"//')
fake_host selftest "printf '%s\\n' '$read_allowed'" 'exit 72'
fake_host silent 'exit 0'
fake_host protocol2 "printf '%s\\n' '$protocol_two'" 'exit 0'
fake_host oldprobes "printf '%s\\n' '$old_probes'" 'exit 0'
fake_host twice "$say_hello" "$say_hello" 'exit 0'
fake_host hangs "echo \$\$ >'$hosts/hangs.pid'" "$say_hello" 'exec /bin/sleep 30'
host_check() {
    HOST_CHECK_MARK=leaked "$release/host-check.sh" "$@" 7<"$fix/notes.md" 12<"$fix/notes.md"
}
# host-check.sh's hello, the fakes' and the line HostProtocolTests.theHelloLineIsExact holds the
# host's own encoder to are all the same, so a change to the protocol that updates that test can't
# leave the release check behind, to fail only at a release.
protocol_test=$root/Packages/Bifrost/Tests/BifrostModuleHostCoreTests/Model
run python3 -I - "$protocol_test/HostProtocolTests.swift" "$release/host-check.sh" "$hello" <<'EOF'
import re, sys
test, script, fakes = open(sys.argv[1]).read(), open(sys.argv[2]).read(), sys.argv[3]
body = test.split("func theHelloLineIsExact", 1)[1].split("#expect", 1)[0]
protocol = "".join(re.findall(r'#"(.*?)"#', body))
checked = "".join(
    part for line in script.splitlines() if line.startswith("hello=")
    for part in re.findall(r"'([^']*)'", line))
if not protocol or checked != protocol or fakes != protocol:
    print(f"the protocol's is {protocol!r}, host-check.sh's {checked!r}, the fakes' {fakes!r}")
    sys.exit(1)
EOF
[ "$code" -eq 0 ] || fail "host: the hellos differ: $out"
# Each check the fakes make works, so a pass below means host-check.sh met it, one descriptor at a
# time, as 12 is two digits.
for fd in 7 12; do
    code=0
    eval 'HOST_CHECK_MARK=leaked "$hosts/good" '"$fd"'<"$fix/notes.md" </dev/null >/dev/null' ||
        code=$?
    [ "$code" -eq 66 ] || fail "host: the fake host missed descriptor $fd (exit $code)"
done
code=0
"$hosts/good" <"$fix/notes.md" >/dev/null || code=$?
[ "$code" -eq 67 ] || fail "host: the fake host missed stdin (exit $code)"
code=0
HOST_CHECK_MARK=leaked "$hosts/good" </dev/null >/dev/null || code=$?
[ "$code" -eq 68 ] || fail "host: the fake host missed the environment (exit $code)"

expect_ok "host: a host that passed its self-test" host_check "$hosts/good"
expect_lines "host: a host that passed its self-test" "The host turned its sandbox on, passed its \
self-test, said hello with protocol 3 and ended at the end of its input."
expect_ok "host: a note on stderr" host_check "$hosts/noisy"
expect_lines "host: a note on stderr" "The host wrote this to stderr:" "a note"
expect_error "host: exit 70" "The host exited 70, and it should end with 0" host_check \
    "$hosts/exit70"
expect_error "host: no sandbox" "couldn't turn its sandbox on" host_check "$hosts/sandbox"
expect_error "host: a failed self-test" "its self-test found the sandbox let something through" \
    host_check "$hosts/selftest"
expect_error "host: no hello" "didn't say the hello of a host that passed its self-test" \
    host_check "$hosts/silent"
# A host from before the inventory says protocol 2, which is no longer the hello.
expect_error "host: protocol 2" "didn't say the hello" host_check "$hosts/protocol2"
# A host without the write and lookup probes says the right protocol here, so only its hello's
# missing outcomes give it away.
expect_error "host: no write or lookup probe" "didn't say the hello" host_check \
    "$hosts/oldprobes"
expect_error "host: two lines" "didn't say the hello" host_check "$hosts/twice"
started=$(date +%s)
expect_error "host: a host that hangs" "was still running 10 s after it started" host_check \
    "$hosts/hangs"
took=$(($(date +%s) - started))
[ "$took" -ge 9 ] && [ "$took" -le 20 ] || fail "host: the hanging host was stopped after $took s"
! kill -0 "$(cat "$hosts/hangs.pid")" 2>/dev/null || fail "host: the hanging host still runs"
expect_error "host: no host" "There is no host that can run" host_check "$hosts/none"
chmod 0644 "$hosts/silent" || fail "cannot change the mode of a fake host"
expect_error "host: a host that can't run" "There is no host that can run" host_check \
    "$hosts/silent"
expect_error "host: two arguments" "usage" host_check "$hosts/good" extra

# --- start-check.sh -----------------------------------------------------------------------------

# The fake apps are shell scripts, in a home of their own, so their crash reports go there too. The
# script only runs on a GitHub runner, so the cases say they're one.
starts="$tmp/starts"
crash_reports="$starts/home/Library/Logs/DiagnosticReports"
mkdir -p "$crash_reports" || fail "cannot make the home of the fake apps"
# Writes the fake app $1 with the lines given.
fake_app() {
    app_name=$1
    shift
    info_plist "$starts/$app_name.app" CFBundleExecutable Bifrost
    printf '%s\n' '#!/bin/sh' "$@" >"$starts/$app_name.app/Contents/MacOS/Bifrost" ||
        fail "cannot write the fake app $app_name"
    chmod 0755 "$starts/$app_name.app/Contents/MacOS/Bifrost" ||
        fail "cannot make the fake app $app_name run"
}
report="\$HOME/Library/Logs/DiagnosticReports"
fake_app runs "echo \$\$ >'$starts/runs.pid'" 'exec /bin/sleep 30'
fake_app crashes 'echo "a last word"' "echo 'the reason' >\"$report/Bifrost-1.ips\"" \
    'exit 134'
fake_app host-crashes "echo 'the host' >\"$report/bifrost-module-host-1.ips\"" \
    'exec /bin/sleep 30'
fake_app quits 'exit 0'
start_check() {
    env GITHUB_ACTIONS=true HOME="$starts/home" "$release/start-check.sh" "$@"
}
# Reports from before the start, and other programs', say nothing about this app.
echo "an old one" >"$crash_reports/Bifrost-0.ips"
touch -t 202601010000 "$crash_reports/Bifrost-0.ips"
echo "another program" >"$crash_reports/Other-1.ips"
expect_ok "start: an app that keeps running" start_check "$starts/runs.app" 1
expect_lines "start: an app that keeps running" \
    "The app was still running 1 s after it started, with no crash report."
! kill -0 "$(cat "$starts/runs.pid")" 2>/dev/null || fail "start: the fake app still runs"
expect_error "start: a crash" "The app was gone within 5 s of its start, and it exited 134." \
    start_check "$starts/crashes.app" 5
expect_lines "start: a crash" "a last word" "Bifrost-1.ips:" "the reason"
rm -f "$crash_reports/Bifrost-1.ips"
expect_error "start: a crash of the module host" "The app left a crash report within 1 s" \
    start_check "$starts/host-crashes.app" 1
expect_lines "start: a crash of the module host" "bifrost-module-host-1.ips:" "the host"
expect_error "start: not on a runner" "only runs on a GitHub runner" \
    "$release/start-check.sh" "$starts/runs.app" 1
expect_error "start: no app" "has no CFBundleExecutable" start_check "$starts/none.app"
expect_error "start: no argument" "usage" start_check
rm -f "$crash_reports/bifrost-module-host-1.ips"
expect_error "start: an app that quits" "and it exited 0." start_check "$starts/quits.app" 5

# --- prepare.sh ---------------------------------------------------------------------------------

# Only the checks before the first change: each case fails before prepare.sh removes dist/, signs
# or sends a file. The environment has no secret.
prep="$tmp/prep/Bifrost.app"
info_plist "$prep" CFBundleShortVersionString 1.2.3 CFBundleVersion 1.2.3 \
    CFBundleIdentifier "$bundle"
info_plist "$tmp/prep-name/Other.app" CFBundleShortVersionString 1.2.3 CFBundleVersion 1.2.3
info_plist "$tmp/prep-build/Bifrost.app" CFBundleShortVersionString 1.2.3 CFBundleVersion 1.2.2
: >"$tmp/empty-notes.md"
prepare() {
    "$release/prepare.sh" "$@"
}
expect_error "prepare: two arguments" "usage" prepare "$prep" 1.2.3
expect_error "prepare: no app" "is not an app bundle" prepare "$tmp/none/Bifrost.app" 1.2.3 \
    "$fix/notes.md"
expect_error "prepare: another name" "must have the name Bifrost.app" prepare \
    "$tmp/prep-name/Other.app" 1.2.3 "$fix/notes.md"
expect_error "prepare: a bad version" "is not a version" prepare "$prep" 1.2 "$fix/notes.md"
expect_error "prepare: no notes" "is not there or is empty" prepare "$prep" 1.2.3 "$tmp/none.md"
expect_error "prepare: empty notes" "is not there or is empty" prepare "$prep" 1.2.3 \
    "$tmp/empty-notes.md"
expect_error "prepare: the app of another version" \
    'CFBundleShortVersionString of the app is "1.2.3", not 1.2.4' prepare "$prep" 1.2.4 \
    "$fix/notes.md"
expect_error "prepare: another build number" 'CFBundleVersion of the app is "1.2.2"' prepare \
    "$tmp/prep-build/Bifrost.app" 1.2.3 "$fix/notes.md"
expect_error "prepare: no signing identity" "SIGNING_IDENTITY is not set" prepare "$prep" 1.2.3 \
    "$fix/notes.md"
expect_error "prepare: no Sparkle tools" "SPARKLE_BIN is not set" env SIGNING_IDENTITY=- \
    SIGNING_KEYCHAIN="$tmp/none.keychain-db" TEAM_ID=ABCDE12345 "$release/prepare.sh" "$prep" \
    1.2.3 "$fix/notes.md"

# The profile. Every case has a decoded profile that fails profile-check.sh, so even a check that
# went missing couldn't let prepare.sh go on to remove dist/ or sign.
mkdir -p "$tmp/prep-profile-folder" || fail "cannot make a folder"
ln -s "$profile" "$tmp/profile-link.provisionprofile" || fail "cannot make the profile link"
# Runs prepare.sh with every other variable set. The first two arguments are the profile and its
# decoded plist ("" leaves the variable out), then the app. The signing identity is a made-up SHA-1.
prep_identity=$second
prepare_with() {
    set -- "$@" 1.2.3 "$fix/notes.md"
    profile_path=$1
    profile_plist=$2
    shift 2
    set -- SIGNING_IDENTITY="$prep_identity" SIGNING_KEYCHAIN="$tmp/none.keychain-db" \
        TEAM_ID="$team" SPARKLE_BIN="$tmp/none-bin" BRIDGE_APP="$tmp/none.app" \
        GITHUB_REPOSITORY=example/bifrost "$release/prepare.sh" "$@"
    [ -z "$profile_plist" ] || set -- BIFROST_PROFILE_PLIST="$profile_plist" "$@"
    [ -z "$profile_path" ] || set -- BIFROST_PROFILE_PATH="$profile_path" "$@"
    env "$@"
}
expect_error "prepare: no profile" "BIFROST_PROFILE_PATH is not set" prepare_with "" \
    "$other_team" "$prep"
expect_error "prepare: no decoded profile" "BIFROST_PROFILE_PLIST is not set" prepare_with \
    "$profile" "" "$prep"
for path in "$tmp/none.provisionprofile" "$tmp/prep-profile-folder" \
    "$tmp/profile-link.provisionprofile"; do
    expect_error "prepare: the profile $path" "BIFROST_PROFILE_PATH is $path, which isn't a file" \
        prepare_with "$path" "$other_team" "$prep"
done
expect_error "prepare: a missing decoded profile" "BIFROST_PROFILE_PLIST is $tmp/none.plist" \
    prepare_with "$profile" "$tmp/none.plist" "$prep"
expect_error "prepare: a profile for another team" "The profile is for another team" \
    prepare_with "$profile" "$other_team" "$prep"
expect_error "prepare: an expired profile" "The profile expired on" prepare_with "$profile" \
    "$expired" "$prep"
expect_error "prepare: a profile that isn't Developer ID" "isn't for Developer ID" prepare_with \
    "$profile" "$all_devices" "$prep"
# prepare.sh hands profile-check.sh the signing identity, which checks it before anything else.
prep_identity=not-a-sha-1
expect_error "prepare: the signing identity reaches the profile check" \
    "must be 40 hex characters, not \"not-a-sha-1\"" prepare_with "$profile" "$expired" "$prep"
prep_identity=$second
info_plist "$tmp/prep-noid/Bifrost.app" CFBundleShortVersionString 1.2.3 CFBundleVersion 1.2.3
expect_error "prepare: no bundle ID" "has no CFBundleIdentifier" prepare_with "$profile" \
    "$other_team" "$tmp/prep-noid/Bifrost.app"
mkdir -p "$tmp/prep-embedded" || fail "cannot make $tmp/prep-embedded"
ditto "$prep" "$tmp/prep-embedded/Bifrost.app" || fail "ditto cannot copy the test app"
cp "$profile" "$tmp/prep-embedded/Bifrost.app/Contents/embedded.provisionprofile" ||
    fail "cannot embed a profile"
expect_error "prepare: a profile in the app already" \
    "already has Contents/embedded.provisionprofile" prepare_with "$profile" "$other_team" \
    "$tmp/prep-embedded/Bifrost.app"

# The symbolic links. The links of Sparkle.framework stay in the app, so that app gets to the
# check of the environment.
links="$tmp/prep-links/Bifrost.app"
info_plist "$links" CFBundleShortVersionString 1.2.3 CFBundleVersion 1.2.3
mkdir -p "$links/Contents/Frameworks" || fail "cannot make the Frameworks folder"
ditto "$sparkle_framework" "$links/Contents/Frameworks/Sparkle.framework" ||
    fail "ditto cannot copy Sparkle.framework"
expect_error "prepare: the links of Sparkle" "SIGNING_IDENTITY is not set" prepare "$links" \
    1.2.3 "$fix/notes.md"
# Makes a copy of the test app with one more link. Arguments: the case folder, the name of the
# link in Contents, and its target.
link_app() {
    mkdir -p "$tmp/$1" || fail "cannot make $tmp/$1"
    ditto "$prep" "$tmp/$1/Bifrost.app" || fail "ditto cannot copy the test app"
    ln -s "$3" "$tmp/$1/Bifrost.app/Contents/$2" || fail "cannot make the link $2"
}
link_app prep-out hosts /etc/hosts
link_app prep-up up ../..
link_app prep-none none missing-file
for case in prep-out:hosts prep-up:up prep-none:none; do
    expect_error "prepare: the link $case" "These do not: $tmp/${case%%:*}/Bifrost.app/Contents" \
        prepare "$tmp/${case%%:*}/Bifrost.app" 1.2.3 "$fix/notes.md"
    printf '%s\n' "$out" | grep -q -F "Contents/${case#*:}" || fail "prepare: $case: $out"
done
mkdir -p "$tmp/prep-linked" || fail "cannot make $tmp/prep-linked"
ln -s "$prep" "$tmp/prep-linked/Bifrost.app" || fail "cannot make the link to the app"
expect_error "prepare: the app is a link" "is a symbolic link" prepare \
    "$tmp/prep-linked/Bifrost.app" 1.2.3 "$fix/notes.md"

echo PASS
