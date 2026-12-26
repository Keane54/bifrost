#!/bin/sh
# Bifrost Inside: a build to try on your real pull requests next to the Bifrost you use.
#
# Usage: scripts/inside.sh build | open | remove
#        scripts/inside.sh trial build OWNER/REPO NUMBER | open | remove
#
# It reads GitHub with your own sign-in and can't write there, starts no agent, and keeps all it has
# in ~/.bifrost-inside (docs/behaviour/shell.md, "Bifrost Inside"). With trial it's another app, in
# ~/.bifrost-trial, that may also write to that one pull request and to nothing else ("The trial
# build" there). Before it's built you see the title, the author and the state GitHub has for it.
#
# build makes the app in .build/inside or .build/trial. open opens it. remove takes away the app,
# its build folder, its data and what macOS keeps for its bundle ID, and nothing else: each path is
# written out below, and one that turns out to be a link is left alone. It wants the app quit
# first.
set -u
root=$(cd "$(dirname "$0")/.." && pwd -P) || exit 1
kind=inside name="Bifrost Inside" config=Inside
if [ "${1:-}" = trial ]; then
    kind=trial name="Bifrost Trial" config=Trial
    shift
fi
build="$root/.build/$kind"
app="$build/Build/Products/Debug/$name.app"

fail() {
    echo "inside.sh: $1" >&2
    exit 1
}

# The release app's bundle ID is only in Base.xcconfig, so this one comes from there too.
release=$(sed -n 's/^BIFROST_RELEASE_BUNDLE_ID = //p' "$root/Config/Base.xcconfig")
case "$release" in
    '' | *[!A-Za-z0-9.-]*) fail "Config/Base.xcconfig has no bundle ID that I can use." ;;
esac
id="$release.$kind.native-dev"

in_plist() {
    plutil -extract "$1" raw -o - "$app/Contents/Info.plist" 2>/dev/null
}

# Only this ID makes the app read-only, so one with another mustn't stay around or open.
is_inside() {
    [ "$(in_plist CFBundleIdentifier)" = "$id" ]
}

# Whether $1 and $2 are one OWNER/REPO and one number, by the rules of RepoName and PRKey.
is_one_pr() (
    LC_ALL=C
    case "$1" in
        */*/* | -* | */-* | ./* | ../* | */. | */.. | *[!A-Za-z0-9._/-]*) exit 1 ;;
        ?*/?*) ;;
        *) exit 1 ;;
    esac
    case "$2" in '' | 0* | *[!0-9]*) exit 1 ;; esac
)

# What GitHub has for the pull request, so a wrong number shows. It only reads. Without the
# characters you can't see, as a terminal obeys some of them and others turn the text around.
show_pr() {
    said=$(gh api --hostname github.com "repos/$1/pulls/$2" --jq '
        def plain: gsub("\\p{C}"; "");
        "\(.base.repo.full_name)#\(.number): \(.title | plain)",
        "By \(.user.login | plain), " + (if .merged then "merged" elif .state == "open" and .draft
            then "open, a draft" else .state end)') || return 1
    printf '%s\n' "$said"
}

build_app() {
    # An open app goes on running the build it started with, and open only brings that to the front.
    is_running && fail "$name is still running. Quit it first."
    pr=
    if [ "$kind" = trial ]; then
        [ $# = 2 ] && is_one_pr "$1" "$2" ||
            fail "Which pull request? Run scripts/inside.sh trial build OWNER/REPO NUMBER."
        # One for another pull request mustn't be left if this one doesn't build.
        take_away "$app" "$name.app"
        show_pr "$1" "$2" || fail "I couldn't read that pull request, so I haven't built anything."
        pr="$1#$2"
    fi
    echo "Building $name. It takes a few minutes and says nothing until it's done."
    xcodebuild -project "$root/Bifrost.xcodeproj" -scheme Bifrost -configuration Debug \
        -destination 'platform=macOS,arch=arm64' -derivedDataPath "$build" \
        -xcconfig "$root/Config/$config.xcconfig" -quiet build BIFROST_TRIAL_PR="$pr" ||
        fail "The build failed."
    if ! is_inside; then
        take_away "$app" "$name.app"
        fail "The app came out with another bundle ID than $id, so I removed it."
    fi
    if [ "$(in_plist BifrostTrialPR)" != "$pr" ]; then
        take_away "$app" "$name.app"
        fail "The app came out for another pull request than '$pr', so I removed it."
    fi
    echo "Built $app"
    open="scripts/inside.sh open"
    [ "$kind" = inside ] || open="scripts/inside.sh trial open"
    echo "Open it with $root/$open"
    [ -z "$pr" ] || echo "It may write to $pr, and to nothing else."
}

open_app() {
    [ -d "$app" ] || fail "There's no app yet. Build it first."
    is_inside || fail "That app has another bundle ID than $id, so I won't open it. Build it again."
    [ "$kind" = inside ] || echo "It may write to $(in_plist BifrostTrialPR), and to nothing else."
    open "$app"
}

# Removes one file or folder. $2 is what its name has to be.
take_away() {
    if [ -L "$1" ]; then
        echo "Left $1 alone, as it's a link."
        return
    fi
    [ -e "$1" ] || return 0
    [ "$(basename "$1")" = "$2" ] || fail "$1 isn't what I expected, so I stopped."
    # The folder it's in can be a link too, and then this would be somewhere else.
    parent=$(dirname "$1")
    [ "$(cd "$parent" && pwd -P)" = "$parent" ] || fail "$parent is behind a link, so I stopped."
    rm -rf -- "$1" || fail "I couldn't remove $1."
    echo "Removed $1"
}

is_running() {
    pgrep -f "/$name.app/Contents/MacOS/" >/dev/null
}

remove_app() {
    case "${HOME:-}" in
        /?*) ;;
        *) fail "HOME isn't set to a folder." ;;
    esac
    home=$(cd "$HOME" && pwd -P) || fail "I can't read your home folder."
    is_running && fail "$name is still running. Quit it first."
    library="$home/Library"
    if [ -d "$app" ]; then
        frameworks=/System/Library/Frameworks/CoreServices.framework/Frameworks
        "$frameworks/LaunchServices.framework/Support/lsregister" -u "$app" 2>/dev/null
    fi
    # The preferences go through macOS first, which would otherwise write them back from memory.
    defaults delete "$id" >/dev/null 2>&1
    take_away "$home/.bifrost-$kind" ".bifrost-$kind"
    take_away "$library/Preferences/$id.plist" "$id.plist"
    take_away "$library/Caches/$id" "$id"
    take_away "$library/HTTPStorages/$id" "$id"
    take_away "$library/Saved Application State/$id.savedState" "$id.savedState"
    take_away "$build" "$kind"
    echo "$name is gone."
}

case "${1:-}" in
    build)
        shift
        build_app "$@"
        ;;
    open) open_app ;;
    remove) remove_app ;;
    *) fail "usage: scripts/inside.sh build | open | remove, or trial build OWNER/REPO NUMBER, trial
open and trial remove" ;;
esac
