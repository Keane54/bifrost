# Updates: behaviour

Bifrost tells you what changed in each version in three places: the Release notes dialog, a
"What's new" dialog that opens by itself after an update, and the Updates section of Settings. The
update itself, from the download to the restart, belongs to Sparkle, the updater that ships inside
the release app. This page covers what Bifrost adds around it. The rules are in
`BifrostWindows/Model/ReleaseNotes/`, the source that reads GitHub in
`BifrostWindows/Services/ReleaseNotes/`, the dialog in `BifrostWindows/UI/ReleaseNotes/`, and the
Settings section in `BifrostSettings/UI/UpdatesSection.swift`.
`docs/ports/updates/DELIBERATE-DIFFERENCES.md` lists where it deliberately differs from the Electron
app.

## Release notes

The notes come from the releases that Bifrost publishes on GitHub. They are public, so the first
request carries no token and no data about you. Bifrost reads them when you open the dialog and
before What's new opens, and it keeps the last good answer in memory for ten minutes, so opening the
dialog again straight away doesn't ask GitHub twice. Two dialogs that open at the same moment share
one load.

GitHub answers only 60 requests with no login an hour for each internet address, and every program
on your Mac, and everybody in an office behind the same address, shares them. So when that request
gives no list, for whatever reason, Bifrost asks once more through `gh`, with your own login, which
has a limit of its own. It runs `gh api --hostname github.com` for the same list, in the support
folder, and never sees the token. Without `gh`, or without a login in it, the notes just couldn't
load. Bifrost only knows where `gh` is once its start has looked for Claude Code, so a read before
that waits for it.

Why not read them from something the app already has? The update feed only holds the newest release,
so it can't show the older ones, or everything you missed when you skip a few versions. Notes built
into the app would need the release workflow to collect the older releases too, and would never show
a correction or a newer release.

The first request has hard limits. It gives up after ten seconds, it reads at most 2 MB, it refuses
every redirect, and it uses a session with no cookies and no cache. The read through `gh` gets the
same ten seconds and 2 MB, and only goes to github.com. An answer that is too large, slow,
redirected or not a list of releases counts as "could not load". The address of the Releases page
comes from the build setting `BIFROST_RELEASES_URL` (the Info.plist key `BifrostReleasesURL`), and
the address of the API follows from it. A test home reads `github-releases.json` in the home folder
instead, so a test run never reaches the network.

### What Bifrost keeps from an answer

Bifrost keeps the ten newest releases, newest version first. It drops drafts, pre-releases, a tag
that isn't a version, an entry it can't read, and any release whose page isn't below the Releases
page. Each body is split into the introduction somebody wrote, which is everything before the
heading with the version and isn't always there, and the sections made from the commits. An item
can go on over the next lines, as a breaking change often does. The release workflow writes the
section titles, and Bifrost shows only some of them, under friendlier names:

| Section in the release | Shown as | Order |
| --- | --- | --- |
| BREAKING CHANGES | Changed | 1 |
| Features | New | 2 |
| Bug Fixes | Fixed | 3 |
| Performance Improvements | Faster | 4 |
| Reverts | Reverted | 5 |

Every other section, such as Documentation, Code Refactoring and Tests, stays hidden. Each item is a
line that starts with `*` or `-`. A bold word followed by a colon at the start of the line is the
item's scope, and the commit link at the end of the line is cut off along with everything after
it. Only **bold** and `code` have a format in an item. Everything else, including a link or an
HTML tag, shows as plain text. The introduction is Markdown, drawn like the texts in the review
window, with its headings, lists and links (`Prose`).

### The dialog

The dialog is a Bifrost box in the window, like the other dialogs. It shows a version heading, the
date ("10 Nov 2026"), a "View on GitHub" button, the introduction and the sections of each release.
A release with neither says "Small internal changes." The dialog never opens an address of its own
choosing, only a link you click in an introduction: "View on GitHub" opens the page of a release
from the answer, and the other button opens the Releases page. Esc, a click outside the box and
"Close" all close it.

| State | What it shows |
| --- | --- |
| Loading | "Loading the release notes…" |
| Could not load | "Couldn't load the release notes." and "Open the Releases page on GitHub", and a "Try again" button beside "Close" that loads once more |
| Nothing to show | "There are no release notes to show yet." and the same button |
| Loaded | The releases |

From Settings, the dialog is titled "Release notes" and lists the last ten releases. After an
update, it is titled "What's new" and lists only the releases since the version you last saw. When
all ten are newer than that version there can be more of them, so the list ends with "Open the
Releases page on GitHub".

## What's new

Only the release app opens What's new by itself, and Bifrost Dev never does. The decision happens
once at the start, when the settings have opened, and follows the rule below. Bifrost waits until
the setup is done and no other dialog is showing, then loads the notes, and opens the dialog only
when there's something in it. Once it's open, the app writes the current version to
`release-notes.json` (in the support folder), so it doesn't come back for that version.

When the notes couldn't load, or GitHub's list doesn't have the version yet, nothing opens and
nothing is stored, as nobody asked for them. The next start tries again, with everything since the
version you last saw.

| Stored version | Setup done | Result |
| --- | --- | --- |
| None, or a text that isn't a version | No | A fresh install has no news: store the version, open nothing. |
| None, or a text that isn't a version | Yes | The first version with What's new: show only this version, then store it. |
| Older than the running version | Either | An update: show the releases after the stored version, up to this one, then store this one. |
| The running version, or a newer one | Either | Nothing happens, and nothing is stored. |

## Updates in Settings

The updates are a group of five rows in Settings > General, and the search finds each one:

| Row | What it does |
| --- | --- |
| Check for updates automatically | The existing setting. It turns Sparkle's scheduled checks and downloads on or off. |
| Version | The version of the running app. Under it, the update that's waiting for the quit: "2.1.0 installs on quit. Check now to install or skip." |
| Last checked | The time of the last check: the clock for today, else the weekday, date and clock. "Not yet" before the first check. Under it, "Couldn't check for updates." when that check failed. |
| Check for updates | The "Check now" button. It starts a check, and Sparkle shows the result. |
| Release notes | The "Open" button opens the Release notes dialog. |

"Check now" is off unless the updater runs, so it is always off in Bifrost Dev, and the row says
"This build doesn't update itself." While an update cycle runs, from the moment Sparkle starts a
check to the moment the cycle ends, the button is off and the row says "Checking for updates…".
Sparkle can keep its own window open for that whole time, for example while it shows an update. If
Sparkle never reports a start, the line never shows, and the end of a cycle always puts the row back
to normal and updates "Last checked". Sparkle notes that time for a check that failed too, and shows
nothing when it was a scheduled one, so the line under it says so until the next check, or until
Bifrost quits.

With the setting on, which it is to begin with, an update downloads by itself and goes in when
Bifrost quits. Sparkle's window with the notes only opens for one that's been waiting for a week, so
until then the line under "Version" is what tells you. "Check now" opens that window at once, to
install the update straight away or to skip it, which is the only way to keep it off: turning the
setting off doesn't stop one that's already downloaded. While it waits, Sparkle doesn't look for a
newer one either.

When an update doesn't download by itself, because you unticked "Automatically download and install
updates in the future" in Sparkle's window or checked by hand, that window shows it with its notes
and its download progress. Bifrost remembers the tick box: it only sets the downloads again when you
change "Check for updates automatically". There's no Update button in the side bar.
