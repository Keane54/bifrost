#!/bin/sh
# Builds the Release app of a release.
#
# Usage: scripts/release/build-app.sh <version>
#
# Only the build job of the Release workflow runs this script. That job holds no secret, because
# the build runs the code of the Swift packages, also their build plug-ins. The sign job then signs
# the app with prepare.sh (docs/release.md). Do not run this script on a Mac: the app has the
# bundle ID of the Bifrost people have installed.
#
# The version is the version of semantic-release. The build sets it as MARKETING_VERSION and as
# CURRENT_PROJECT_VERSION, so the app has it as CFBundleShortVersionString and as CFBundleVersion.
# Sparkle compares CFBundleVersion, and its standard comparator orders dotted versions. So each
# release has a higher build number, and no second number is necessary.
#
# The build adds the condition BIFROST_CUTOVER on the command line only, so the released app may
# start (StartGuard). No build configuration sets the condition. Thus a Release build of the
# build configuration alone still refuses to start, and the cutover-condition rule of
# scripts/check_rules.py stays valid. A setting on the command line applies to each target. The
# package targets get the condition too, but only the app target reads it.
#
# The build job restores no cache, so .build/spm starts empty and Xcode fetches every package
# afresh, rather than reusing checkouts another job saved, at the revision the project's
# Package.resolved pins as long as the project and that file are in step, as Xcode resolves again
# rather than failing when they disagree. The module host's SwiftPM build below does the same in
# .build/pkg-release, from Packages/Bifrost/Package.resolved.
#
# Xcode asks a person one time to trust each build plug-in of a Swift package (SwiftTerm has one).
# A runner cannot answer, so in CI (GitHub sets CI=true) the build skips that check, as
# scripts/check.sh does.
#
# The app goes to .build/xcode/Build/Products/Release/Bifrost.app, as in scripts/check.sh, with its
# dSYM beside it. strip-app.sh then takes the symbols out of the app, and the build job keeps the
# dSYM. Then the script builds the module host, which runs a module's JavaScript in its own
# sandboxed process, and add-host.sh puts it into the app's Contents/Helpers, where the app looks
# for it (ModuleHostPath).
# The host gets the same release build as the module host check does
# (scripts/module-host-check/build.sh), and the sign job signs it with the rest of the app.
set -u
here=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$here/lib.sh"
root=$(cd "$here/../.." && pwd) || exit 1
cd "$root" || exit 1

[ $# -eq 1 ] || fail "usage: scripts/release/build-app.sh <version>"
version=$1
is_version "$version" || fail "\"$version\" is not a version of the form 1.2.3."

conditions='SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) BIFROST_CUTOVER'

# The last value is the value of the app target. A line above it repeats the setting of the
# command line, with "$(inherited)" not resolved.
resolved=$(xcodebuild -project Bifrost.xcodeproj -target Bifrost -configuration Release \
    -showBuildSettings "$conditions" 2>/dev/null |
    sed -n 's/^ *SWIFT_ACTIVE_COMPILATION_CONDITIONS = //p' | tail -n 1)
case " $resolved " in
    *" BIFROST_CUTOVER "*) echo "The app target gets the conditions: $resolved" ;;
    *) fail "The app target does not get BIFROST_CUTOVER (it gets \"$resolved\")." ;;
esac

set -- MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$version" "$conditions"
if [ "${CI:-}" = true ]; then
    set -- "$@" -skipPackagePluginValidation
fi
xcodebuild -project Bifrost.xcodeproj -scheme Bifrost -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/xcode \
    -clonedSourcePackagesDirPath .build/spm "$@" build || fail "The Release build failed."

app=.build/xcode/Build/Products/Release/Bifrost.app
plist="$app/Contents/Info.plist"
for key in CFBundleShortVersionString CFBundleVersion; do
    value=$(plutil -extract "$key" raw -o - "$plist" 2>/dev/null) || value=""
    [ "$value" = "$version" ] || fail "$key of the app is \"$value\", not $version."
done

"$here/strip-app.sh" "$app" "$app.dSYM" || exit 1

echo "build the module host"
swift build -c release --product bifrost-module-host --package-path Packages/Bifrost \
    --scratch-path .build/pkg-release -Xswiftc -warnings-as-errors ||
    fail "The module host build failed."
bin=$(swift build -c release --package-path Packages/Bifrost --scratch-path .build/pkg-release \
    --show-bin-path) || fail "SwiftPM gave no build folder for the module host."
"$here/add-host.sh" "$app" "$bin/bifrost-module-host" || exit 1
echo "Built $app with version $version and its module host."
