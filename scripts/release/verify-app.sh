#!/bin/sh
# Checks the signed and notarised Release app before the release publishes it.
#
# Usage: scripts/release/verify-app.sh <app> <team ID> <version>
#
# The checks: the signature of the app and of all nested code is valid; the app, each part of
# Sparkle and the module host have the Developer ID signature of the team and the hardened
# runtime; the app has exactly the four entitlements entitlements.sh gives it (no debugger
# entitlement); the embedded provisioning profile, decoded with "security cms -D", passes
# profile-check.sh for the team and the app's bundle ID; the module host signs as
# <bundle id>.module-host with no entitlements at all, since it runs third-party JavaScript, and
# it's the only thing in Contents/Helpers (T4e of the module host check's review); the Info.plist
# has the version, the minimum macOS version 26.0 and the microphone usage text; the notarisation
# ticket is stapled; and Gatekeeper accepts the app as notarised. When Gatekeeper is off on the
# Mac, spctl accepts each app, so the script skips that check. The stapled ticket then covers the
# notarisation. Each check prints PASS or FAIL. All commands only read the app.
#
# Exit 0: all checks passed. Exit 1: one or more checks failed.
set -u
here=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$here/lib.sh"
root=$(cd "$here/../.." && pwd) || exit 1

[ $# -eq 3 ] || fail "usage: scripts/release/verify-app.sh <app> <team ID> <version>"
app=$1
team=$2
version=$3
[ -d "$app/Contents" ] || fail "$app is not an app bundle."
printf '%s\n' "$team" | grep -E -q -x '[A-Z0-9]{10}' ||
    fail "The team ID must be 10 upper-case letters and digits."
plist="$app/Contents/Info.plist"
host="$app/Contents/Helpers/bifrost-module-host"
failed=0
temp=$(temp_folder) || fail "Couldn't make a temporary folder."
trap 'rm -rf "$temp"' EXIT

# Records the result of one check. The arguments: the name of the check, the text to show for a
# failure, and the command of the check.
check() {
    name=$1
    text=$2
    shift 2
    if "$@"; then
        echo "PASS: $name"
    else
        echo "FAIL: $name"
        printf '%s\n' "$text"
        failed=$((failed + 1))
    fi
}

# Returns 0 when the signature of $1 is the Developer ID of the team, with the hardened runtime.
team_signed() {
    details=$(codesign --display --verbose=4 "$1" 2>&1) || return 1
    printf '%s\n' "$details" | grep -q -x "TeamIdentifier=$team" || return 1
    printf '%s\n' "$details" | grep -q '^Authority=Developer ID Application: ' || return 1
    printf '%s\n' "$details" | grep -E -q '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime'
}

value() {
    plutil -extract "$1" raw -o - "$plist" 2>/dev/null || true
}

text=$(codesign --verify --deep --strict --verbose=2 "$app" 2>&1)
code=$?
check "the signature of the app and of its nested code is valid" "$text" test "$code" -eq 0

sparkle="$app/Contents/Frameworks/Sparkle.framework"
current="$sparkle/Versions/B"
for item in "$app" "$sparkle" "$current/Autoupdate" "$current/Updater.app" \
    "$current"/XPCServices/*.xpc "$host"; do
    [ -e "$item" ] || continue
    check "${item#"$app"} has the Developer ID of the team and the hardened runtime" \
        "$(codesign --display --verbose=4 "$item" 2>&1)" team_signed "$item"
done

# The entitlements as plutil writes them, with the keys in order, so two lists of the same keys
# and values compare equal as text.
codesign --display --entitlements - --xml "$app" >"$temp/signed.plist" 2>/dev/null
signed=$(plutil -convert xml1 -o - "$temp/signed.plist" 2>/dev/null)
bundle=$(value CFBundleIdentifier)
if "$here/entitlements.sh" "$root/App/Bifrost/Bifrost.entitlements" "$team" "$bundle" \
    >"$temp/wanted.plist" 2>&1; then
    wanted=$(plutil -convert xml1 -o - "$temp/wanted.plist" 2>&1)
else
    wanted="nothing, as $(cat "$temp/wanted.plist")"
fi
entitled() {
    [ -n "$signed" ] && [ "$signed" = "$wanted" ]
}
check "the app has exactly the four Release entitlements" \
    "It has: $(cat "$temp/signed.plist") It should have: $wanted" entitled

profile="$app/Contents/embedded.provisionprofile"
if [ ! -L "$profile" ] && [ -f "$profile" ]; then
    if security cms -D -i "$profile" >"$temp/profile.plist" 2>"$temp/cms.txt"; then
        text=$("$here/profile-check.sh" "$temp/profile.plist" "$team" "$bundle" 2>&1)
        code=$?
    else
        text="security cms couldn't decode it: $(cat "$temp/cms.txt")"
        code=1
    fi
else
    text="There is no Contents/embedded.provisionprofile file."
    code=1
fi
check "the embedded profile allows the app's entitlements" "$text" test "$code" -eq 0

details=$(codesign --display --verbose=2 "$host" 2>&1)
check "the module host signs as $bundle.module-host" "$details" \
    test "$(printf '%s\n' "$details" | sed -n 's/^Identifier=//p')" = "$bundle.module-host"
# codesign prints the entitlements on stdout, so an empty stdout means none.
text=$(codesign --display --entitlements - --xml "$host" 2>&1 >"$temp/host.plist")
code=$?
unentitled() {
    [ "$code" -eq 0 ] && [ ! -s "$temp/host.plist" ]
}
check "the module host has no entitlements" "$(cat "$temp/host.plist") $text" unentitled
others=$(ls -A "$app/Contents/Helpers" 2>&1)
check "Contents/Helpers holds only the module host" "It holds: $others" \
    test "$others" = bifrost-module-host

short=$(value CFBundleShortVersionString)
build=$(value CFBundleVersion)
check "CFBundleShortVersionString is $version" "It is \"$short\"." test "$short" = "$version"
check "CFBundleVersion is $version" "It is \"$build\"." test "$build" = "$version"
minimum=$(value LSMinimumSystemVersion)
check "the minimum macOS version is 26.0" "It is \"$minimum\"." test "$minimum" = 26.0
usage=$(value NSMicrophoneUsageDescription)
check "the app has the microphone usage text" "The text is empty." test -n "$usage"

text=$(xcrun stapler validate "$app" 2>&1)
code=$?
check "the notarisation ticket is stapled" "$text" test "$code" -eq 0

text=$(spctl --assess --type execute --verbose=4 "$app" 2>&1)
code=$?
case $text in
    *"override=security disabled"*)
        echo "SKIP: Gatekeeper is off on this Mac, so spctl cannot check the app."
        ;;
    *"Notarized Developer ID"*)
        check "Gatekeeper accepts the app as notarised" "$text" test "$code" -eq 0
        ;;
    *) check "Gatekeeper accepts the app as notarised" "$text" false ;;
esac

[ "$failed" -eq 0 ] || fail "$failed check(s) of the app failed. The release stops."
echo "All checks of the app passed."
