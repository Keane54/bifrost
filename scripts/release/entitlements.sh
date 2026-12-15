#!/bin/sh
# Prints the entitlements the Release app is signed with.
#
# Usage: scripts/release/entitlements.sh <base entitlements> <team ID> <bundle ID>
#
# The base is App/Bifrost/Bifrost.entitlements, which holds only the microphone entitlement, as
# that's all a Debug build needs. The Release app also keeps Slack's sign-in in the data
# protection keychain, under its own keychain group, which macOS only allows when the app holds
# keychain-access-groups with <team>.<bundle id>, and that's a restricted entitlement, so it also
# needs com.apple.application-identifier and com.apple.developer.team-identifier to match the
# embedded provisioning profile (profile-check.sh checks the profile allows all three). prepare.sh
# signs with what this prints, and verify-app.sh checks the signed app has exactly these four.
#
# Exit 0: the entitlements are on stdout as an XML property list. Exit 1: the script says why not.
set -u
here=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$here/lib.sh"

[ $# -eq 3 ] ||
    fail "usage: scripts/release/entitlements.sh <base entitlements> <team ID> <bundle ID>"
base=$1
team=$2
bundle=$3
audio=com.apple.security.device.audio-input
printf '%s\n' "$team" | grep -E -q -x '[A-Z0-9]{10}' ||
    fail "The team ID must be 10 upper-case letters and digits, not \"$team\"."
printf '%s\n' "$bundle" | grep -E -q -x '[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+' ||
    fail "\"$bundle\" isn't a bundle ID such as com.example.app."
[ -f "$base" ] || fail "There are no base entitlements at $base."

# The base has to be the microphone entitlement and nothing else, so nothing new slips into the
# Release app's signature without this script and verify-app.sh knowing about it.
keys=$(plutil -convert xml1 -o - "$base" 2>/dev/null | grep -o '<key>[^<]*</key>' |
    sed -e 's/<key>//' -e 's/<\/key>//') || keys=""
[ "$keys" = "$audio" ] ||
    fail "$base must hold only $audio, but it holds: $(printf '%s' "$keys" | tr '\n' ' ')"
value=$(/usr/libexec/PlistBuddy -c "Print :$audio" "$base" 2>/dev/null) || value=""
[ "$value" = true ] || fail "$audio in $base must be true."

cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
	"http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.application-identifier</key>
	<string>$team.$bundle</string>
	<key>com.apple.developer.team-identifier</key>
	<string>$team</string>
	<key>$audio</key>
	<true/>
	<key>keychain-access-groups</key>
	<array>
		<string>$team.$bundle</string>
	</array>
</dict>
</plist>
EOF
