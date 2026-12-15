#!/bin/sh
# Checks the decoded provisioning profile the Release app embeds, before anything is signed.
#
# Usage: scripts/release/profile-check.sh <decoded profile plist> <team ID> <bundle ID> [<SHA-1>]
#
# The Release app's keychain group is a restricted entitlement, and macOS won't start an app whose
# restricted entitlements the embedded profile doesn't allow, so a wrong profile would only show
# once someone opened the release. This checks the profile is for the team and the app first:
# TeamIdentifier and com.apple.developer.team-identifier are the team,
# com.apple.application-identifier is exactly <team>.<bundle id>, keychain-access-groups has a
# group that covers <team>.<bundle id> (that ID itself, or a prefix ending in "*" that starts with
# "<team>."), ProvisionsAllDevices is true, as only a Developer ID profile has it, and the profile
# hasn't expired. One that expires within 30 days still passes, with a warning to make a new one.
# Given the SHA-1 of the signing certificate, as signing-identity.sh gives it, one of the profile's
# DeveloperCertificates has to be that certificate too, since macOS won't start an app signed with
# a certificate its profile doesn't name, which is what happens once the certificate's renewed and
# the profile isn't. prepare.sh passes it; verify-app.sh checks a profile that's already embedded
# and doesn't.
#
# The plist is what "security cms -D" decodes from the .provisionprofile file (the sign job of
# release.yml does that). Keys with a dot in them are read with PlistBuddy, as plutil reads a dot as
# a step into the dictionary.
#
# Exit 0: the profile fits. Exit 1: the script says what doesn't.
set -u
here=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$here/lib.sh"

[ $# -eq 3 ] || [ $# -eq 4 ] || fail "usage: scripts/release/profile-check.sh" \
    "<decoded profile plist> <team ID> <bundle ID> [<SHA-1 of the signing certificate>]"
plist=$1
team=$2
bundle=$3
certificate=""
if [ $# -eq 4 ]; then
    printf '%s\n' "$4" | grep -E -q -x '[0-9A-Fa-f]{40}' ||
        fail "The signing certificate's SHA-1 must be 40 hex characters, not \"$4\"."
    certificate=$(printf '%s' "$4" | tr 'A-F' 'a-f')
fi
printf '%s\n' "$team" | grep -E -q -x '[A-Z0-9]{10}' ||
    fail "The team ID must be 10 upper-case letters and digits, not \"$team\"."
printf '%s\n' "$bundle" | grep -E -q -x '[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+' ||
    fail "\"$bundle\" isn't a bundle ID such as com.example.app."
[ -f "$plist" ] || fail "There is no decoded profile at $plist."
plutil -lint "$plist" >/dev/null 2>&1 || fail "$plist isn't a property list."
app_id=$team.$bundle

# The value at a plutil key path, as text, or nothing when it's missing or of another type.
value() {
    plutil -extract "$1" raw -expect "$2" -o - "$plist" 2>/dev/null || true
}

# A value under Entitlements whose key has dots in it, or nothing when it's missing.
entitlement() {
    /usr/libexec/PlistBuddy -c "Print :Entitlements:$1" "$plist" 2>/dev/null || true
}

teams=$(value TeamIdentifier array)
first=$(value TeamIdentifier.0 string)
[ "$teams" = 1 ] ||
    fail "The profile's TeamIdentifier should name just $team, but it names ${teams:-no} teams."
[ "$first" = "$team" ] ||
    fail "The profile is for another team: its TeamIdentifier is \"$first\", not $team."
named=$(entitlement com.apple.developer.team-identifier)
[ "$named" = "$team" ] || fail "The profile is for another team: its" \
    "com.apple.developer.team-identifier is \"$named\", not $team."
allowed=$(entitlement com.apple.application-identifier)
[ "$allowed" = "$app_id" ] || fail "The profile is for another App ID:" \
    "its com.apple.application-identifier is \"$allowed\", not $app_id."

groups=$(value Entitlements.keychain-access-groups array)
case $groups in
    '' | 0) fail "The profile has no keychain-access-groups, so the app couldn't use its own" \
        "keychain group." ;;
esac
covered=""
index=0
while [ "$index" -lt "$groups" ]; do
    group=$(value "Entitlements.keychain-access-groups.$index" string)
    index=$((index + 1))
    case $group in
        "$app_id") covered=$group ;;
        "$team".*\*)
            prefix=${group%\*}
            case $app_id in
                "$prefix"*) covered=$group ;;
            esac
            ;;
    esac
    [ -z "$covered" ] || break
done
[ -n "$covered" ] || fail "No keychain group in the profile covers $app_id."

[ "$(value ProvisionsAllDevices bool)" = true ] || fail "The profile isn't for Developer ID," \
    "as it doesn't have ProvisionsAllDevices, so it can't go in an app outside the App Store."

expires=$(value ExpirationDate date)
[ -n "$expires" ] || fail "The profile has no ExpirationDate."
end=$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$expires" +%s 2>/dev/null) ||
    fail "Couldn't read the profile's ExpirationDate, \"$expires\"."
now=$(date -u +%s)
[ "$end" -gt "$now" ] || fail "The profile expired on $expires. Make a new one and put it in the" \
    "BIFROST_PROFILE secret (docs/release.md)."
days=$(((end - now) / 86400))
if [ "$days" -lt 30 ]; then
    message="The profile expires on $expires, in $days days. Make a new one and put it in the"
    message="$message BIFROST_PROFILE secret before then (docs/release.md)."
    if [ "${GITHUB_ACTIONS-}" = true ]; then
        printf '::warning::%s\n' "$message" >&2
    else
        printf 'warning: %s\n' "$message" >&2
    fi
fi
if [ -n "$certificate" ]; then
    count=$(value DeveloperCertificates array)
    found=""
    index=0
    while [ "$index" -lt "${count:-0}" ]; do
        sum=$(value "DeveloperCertificates.$index" data | base64 --decode | shasum -a 1)
        index=$((index + 1))
        [ "${sum%% *}" != "$certificate" ] || found=yes
    done
    [ -n "$found" ] || fail "None of the profile's ${count:-0} DeveloperCertificates is the" \
        "signing certificate $certificate, so macOS wouldn't start the app. Make a new profile" \
        "with that certificate and put it in the BIFROST_PROFILE secret (docs/release.md)."
fi
echo "The profile is for $app_id, its keychain group $covered covers the app, and it expires on" \
    "$expires."
