# Settings: behaviour

Settings is the panel where you change how Bifrost works. This page covers how the panel is laid
out, how its search finds a setting, how your changes are saved, and how the list of slash
commands is edited. The Electron app is a reference for behaviour only (user rule, 2026-11-16), and
the places where the native app differs from it on purpose are listed in
`docs/ports/settings/DELIBERATE-DIFFERENCES.md`. What the settings file holds, and the checks each
value has to pass before it's written, are in the settings.json part of `docs/behaviour/stores.md`.

The rules on this page live in `BifrostSettings/Model`: the sections (`SettingsSection`), the row
labels (`SettingsRows.swift`), the search (`SettingsSearch`), the save tracker and the draft rule
(`SaveTracker.swift`), the slash list edits (`SlashList`) and the effects of a change
(`SettingsEffects`). The panel that uses them is in `BifrostSettings/UI`, where `SettingsModel`
holds the current tab, the search and the saves, `SettingsPanel` draws the panel with the shared
rows of `SettingsRowViews.swift`, `GeneralSection`, `SlashSection`, `KeysSection`, `LiveSection`,
`SkillsSection` and `ModulesSection` draw their sections, with `SlackGroup` at the top of Modules,
`LiveModel` holds the state of Live details and the skills, and `SettingsPanels` gives the canvas
its body. The shell makes the panel's model once the settings store opens, and hands it its links to
the window and the services at that point (`SettingsLinks`, built by `Shell.settingsLinks`). The
login item behind Start at login is in `BifrostSettings/Services` (`LoginItem.swift`). The rules of
the key editor belong with the other key rules, in `BifrostKeyboard/Model` (`KeyEditor.swift` and
`KeyRecording.swift`).

## The panel

You open Settings with the gear button at the bottom of the side bar, with Cmd+, or with Esc,
which opens Settings when it isn't the front panel and closes it when it is (the Esc rule in
`docs/behaviour/keys.md`). If Settings is already open behind another frame, or minimised, each of
these brings it to the front instead of opening a second one. The panel keeps the tab you last
used, even after you close it.

From top to bottom the panel has the search field, a row of tabs, the current section in a
scrolling area, and a footer with the Save button.

Clicking a part of the panel that has no control gives the focus to the panel itself, so Cmd+F
still reaches the search. A change can also take away the field you're typing in, for example when
a search or a switch to another tab hides its row. The focus then doesn't drop to the window: it
moves to the search field while a search is on, and to the panel otherwise (`SettingsHost`). Tab
never stops on the panel itself.

While the panel itself has the focus, it counts as a control for the shortcuts (the Control zone in
`docs/behaviour/keys.md`). Enter, Space, Tab, the arrows, Home, End and the hold keys don't act
there, while the other single-key shortcuts, such as a single letter, still do, and so do the Cmd
shortcuts, Cmd+F included.

## The sections

Settings has nine sections, shown as tabs in this order:

| Tab | What it holds |
| --- | --- |
| General | The settings that apply to the whole app, listed below |
| Slash commands | Your favourite slash commands, which show in the Slash commands menu of a session |
| Keys | The key editor, with a row for every shortcut |
| Reviews | Watching the code host for review requests and fixing review comments |
| Daily update | The daily update reminder and the drafts Claude writes for each channel |
| Live details | The Claude Code plugin that sends Bifrost its live session details |
| Skills | The Bifrost skills plugin |
| Modules | Connecting Slack, installing and updating modules, the daily cap on every module's jobs, and Developer mode, which loads one from a folder while you build it |
| Updates | Automatic updates of Bifrost |

Modules only has something to show in a build with a module host, which Bifrost Dev has once it's
been built and the Release app carries inside it. A Bifrost Dev without the host says how to build
it, and a Release app whose host has gone missing says to download Bifrost again. This page covers
General, Slash commands, Keys and Modules in full, and the other sections have their own pages:
Reviews in `docs/behaviour/reviews.md` ("Settings > Reviews"), the Daily update in
`docs/behaviour/daily-update.md` ("Settings > Daily update"), Live details and Skills in
`docs/behaviour/live.md` and `docs/behaviour/skills.md` ("Settings > Live details" and "Settings >
Skills"), and Updates in `docs/behaviour/updates.md` ("Settings > Updates"). While Live details or
Claude Code needs your attention, the Live details tab shows a small white square after its title,
the same dot as the Settings gear of the side bar ("The warning dot" in `live.md`).

The General section has these rows, in this order. The label is the one thing that names a row:
it's what the row shows and what the search looks for, and `GeneralRow` holds each one exactly as
it appears.

| Row | Label | Control |
| --- | --- | --- |
| 1 | Terminal app | A menu: "Automatic (first installed: Warp, Ghostty, iTerm2, Terminal)", then each installed terminal app |
| 2 | Default app for "Open project" | A menu: "Automatic (VS Code, else Zed, else your terminal app)", then each installed app except Finder |
| 3 | Escalation time | Minutes from 0 to 120, where 0 turns escalation off |
| 4 | Row flash | A check box |
| 5 | macOS notification | A check box |
| 6 | Sound for a red box | A check box |
| 7 | Start at login | A check box |
| 8 | Account usage from Anthropic | A check box, with the hint "Shows usage from all your devices. Bifrost reads your Claude Code login from the Keychain. macOS may ask you to allow this." It's off until you turn it on, here or in the Setup dialog. When it can't read your login, the reason shows under the row (`AccountUsageProblem`, in [usage.md](usage.md), "What each answer does") |
| 9 | Account that pays | It says who pays for what Bifrost runs: "Your plan", "The API key in your shell", "The key, token, gateway or cloud provider you set up", "Nobody yet" or "Not known", with a hint on what that means for a key in your shell ("Which account pays" in [process.md](process.md)). It's read each time Settings opens, and "Nobody yet" and "Not known" have a Check again button |
| 10 | Poll interval | A menu: 1, 2, 3, 5 or 10 seconds |
| 11 | Snap distance | Pixels from 0 to 32 |
| 12 | Panel transparency | A menu from "0% (solid)" to 50%, in steps of 5 |
| 13 | Animated background | A check box, with the hint "Slowly shifting colours behind the panels. Turn it off to save battery." |
| 14 | Interface scale | A menu from 80% to 150%, in steps of 10 |
| 15 | Terminal font | The family as a text field with a menu of common families beside it, and the size in points from 9 to 24 |
| 16 | Display mode | Window, Borderless or Fullscreen, as three choice buttons |
| 17 | Layout | Panels or Fixed, as two choice buttons, with a hint |
| 18 | Introduction | A "Show introduction" button that opens the Setup dialog again ("The Setup dialog" in `docs/behaviour/live.md`) |

A few rows need more than their control to explain them:

- The two app menus only list apps that are installed on this Mac. Bifrost looks for them when
  General opens, and again whenever you change the Terminal app, because the list for "Open
  project" ends with the chosen terminal app. A saved app that isn't installed any more stays in
  its menu with "(not installed)" after its name, such as "Ghostty (not installed)".
- Finder is never a choice for "Open project". A settings file that still names Finder, from an
  older version, shows Automatic.
- The font menu offers SF Mono, Menlo, Monaco and Courier New, and a family you pick there saves
  straight away. A typed family is trimmed and checked first, and a bad one gets "Use 1 to 64
  characters, without quotes or ; { } < >."
- Display mode isn't a setting, because the window keeps its own mode in window-state.json. The row
  shows the window's mode and follows a change from the View menu, the Fullscreen key or the green
  button. Picking a mode in the row changes the window the same way the View menu does.
- Layout picks the view mode of the main window, and unlike Display mode it is a setting of the
  app, saved in ui-state.json. The hint under it says "Fixed puts your sessions, the chat and
  Reviews in three set columns. Your panels, saved layouts and modules stay as they are." The
  change applies at once ("The fixed layout" in `docs/behaviour/windows.md`).
- When a change of the login item fails, the reason stays under the Start at login row until a
  later change works (see "Start at login" below). If macOS is waiting for your approval, the row
  also has an "Open System Settings" button, which opens Login Items & Extensions.

Below the last row, General shows the version of the app, such as "Bifrost 0.0.1"
(`SettingsModel.appVersion`, from the app's bundle). Above the first row, a notice shows when Claude
Code is older than the version Bifrost needs, or when Bifrost can't find it or read its version
(`SettingsModel.versionNotice`, which the shell takes from the version check of the live model).
Neither shows while a search is on.

## The search

The search field sits above the tabs. While it's empty, or holds only spaces, you see the tabs and
the current section. As soon as you type a word, the results replace the tabs: every section with
a match, in the order of the tabs, each under its title and showing only the rows that matched.

### What the search looks at

Each section offers the search a set of rows, and each row has a text:

- A General row is found by its label only. The hint under a row and the choices of a menu aren't
  searched, so "Automatic" doesn't find the Terminal app row.
- A slash command is found by the command itself, such as `/compact`.
- A Keys row is found by the name of its action, such as "Take control", or by its key.
- Live details and Skills are each one row made of their words: the title, the state line, the
  button labels and, for Skills, the name of each skill. So "hand-over" finds the Skills section.
- Modules has four rows, Slack, Installed modules, Daily jobs for all modules and Developer mode,
  each found by its label, and only in a build with the module host. The buttons and the lists of
  modules under them aren't searched, but they come with their row, the dev modules only while
  Developer mode is on.

A section with no rows isn't searched at all. That's how a section that still shows the later-build
text stays out of the results, even when you type its title, and it's also true of Live details
or Skills before they have any words. The one exception is Slash commands with an empty list: its
title still finds it, because that's where you'd go to add your first command.

### How a word matches

The query is split into words at white space, and each word has to appear somewhere in the text,
ignoring case and in any order. A word can be part of a longer word, so "open proj" finds
`Default app for "Open project"`, while "flash sound" finds nothing, because "Row flash" has no
"sound" in it.

When the query matches a section's title, as "slash" matches "Slash commands", the whole section
shows with all its rows.

### Finding a key

In Keys you can also search by the key itself, the way the list shows it (`⇧ ⌘ T`, or `⌘⇧T` with
no spaces) or the way you'd type it (`cmd shift t`, `cmd+shift+t`, `Command + Shift + T`). Each part
of the query must name a part of the key, in any order. These are the names the search knows:

| Part | Names |
| --- | --- |
| Cmd | ⌘, cmd, command, mod, meta |
| Control | ⌃, ^, ctrl, control |
| Option | ⌥, alt, opt, option |
| Shift | ⇧, shift |
| ↑ ↓ ← → | the arrow symbol, up, down, left, right, arrowup, arrowdown, arrowleft, arrowright |
| Backspace | ⌫, backspace, delete |
| Delete | ⌦, delete, del, forwarddelete |
| Enter | ↵, ↩, enter, return |
| Escape | ⎋, esc, escape |
| Tab | ⇥, tab |
| Space | ␣, space |
| Home and End | ↖, home and ↘, end |
| Page Up and Page Down | ⇞, pageup, pgup and ⇟, pagedown, pgdn |
| Any other key | its own name in lower case, such as t, 1, `,` or f5 |

The caret `^` counts as Control, because the list's ⌃ looks just like it. The symbols can be
written with no space between them, and `+` works as a space.

A part of one character must be a whole name, so "t" only means the key T and "cmd shift t" doesn't
find Cmd+Shift+Tab. A longer part only needs to be the start of a name, so "sh" means Shift and
"cmd shift ta" does find Cmd+Shift+Tab. A row whose key is Off is never found by a key.

You can mix the kinds of words too. Each part of the query can match the section's title, the row's
label or a part of its key, so "keys take" and "take cmd" both find Take control. In a mixed query
a one-character part still has to be a key name, which keeps "cmd shift t" an exact key search.

### Counts, Esc and Cmd+F

- For a screen reader, a hidden line announces the number of matching rows: "1 setting matches."
  or "3 settings match.". With no match it reads the same line the panel shows, such as
  `No settings match "xyz".`, with the query trimmed. With no search the line is empty.
- Esc in the search field clears the query. Esc in an empty field closes Settings, just as Esc does
  outside a text field. While an input method is composing text, Esc only cancels the composition
  and does neither.
- Cmd+F moves the focus to the search field while the focus is in Settings, or while nothing has
  the focus and Settings is the front panel. The caret goes to the end of the search text, and a
  search field you're already typing in keeps its selection. Only Cmd+F with no other modifier
  counts, and it matches the way every Bifrost shortcut does (`docs/behaviour/keys.md`): on a
  Russian or Greek layout the F key still works, while on Dvorak it's the key that types F. A key
  pressed while an input method is composing text isn't Cmd+F. If you've given Cmd+F to one of
  Bifrost's own shortcuts, that shortcut wins and the search field doesn't take the focus.

## Saving

Every change in Settings saves straight away through the settings store. If a change is refused
or can't be written, its row shows the reason, and the error stays until you close it or a later
save of that row works.

The Save button at the bottom first ends the edit of the field you're typing in, so that text saves
just as if you'd clicked away. Then it waits until every save has finished, and only then closes
Settings. If any row still has a failed save, Settings stays open so you can see the error. Only one
Save runs at a time: while it waits, the button, the tabs, the search field and the other text
fields are off, so nothing you type can slip in after Save has looked at the fields, and no row can
disappear before its save comes back. The rules behind it (`SaveTracker`, driven by
`SettingsModel`):

- The last save a row started decides the state of that row, whatever order the results come back
  in. A good save of one row never clears the error of another.
- Save waits for every save that's running, including one that starts while it waits.
- Closing a row's error clears its failure, but a save of that row that's still running still
  counts when it ends.
- When a row goes away, because the search hides it, you switch to another tab or you close
  Settings, its failure and its error go with it, and the results of its saves that are still
  running no longer count. Save still waits for them to finish.

Some fields hold a draft: text you've typed that only saves on demand, such as a new slash command.
Before Save waits, it saves each draft that has text in it, in the order the drafts were added. A
draft that saves empties its field before its save counts as finished, so a second Save never adds
the same command twice. A draft that you've just sent with Enter is still saving, so Save waits for
that save instead of starting another, and if it fails the draft goes back to Save. A draft with
nothing but spaces has nothing to save. If a draft is refused, Settings stays open while that text
is still there. Typing in the field clears the reason, and clearing the field is enough to let Save
close Settings. A draft lives only while its field shows: switching to another tab, or a search that
hides the field, throws the text away.

Other text fields save when you leave them or press Enter, such as the terminal font family, and
Esc puts back the saved value. The text is trimmed first. If the trimmed text is the value that's
already saved, nothing is saved and the field shows the saved value again. An empty field still
tries to save, so that you see why it's refused (`DraftRule`). A number field refuses text that
isn't a whole number in the range of its row before anything saves, with "Enter a whole number
from 0 to 32." or the range of that row.

## When a setting changes

Most settings need nothing more than the save to take effect. The window applies its look, the
Interface scale, the snap distance, the panel transparency, the animated background and the
terminal font of the chats included, every time the settings change, and the Overviews take Row
flash at the same time. The registry follows the escalation time and the poll interval on its
own. A few settings reach further, into macOS or into a part of the app that has to start, stop or
rebuild something, and that work is the effect of the change (`SettingsEffects`). Bifrost compares
the settings before and after each change and runs one effect for each of these settings that
changed, always in this order:

| Order | Setting | Effect |
| --- | --- | --- |
| 1 | Start at login | The login item is registered or removed, as described below |
| 2 | The key of Close Panel or Fullscreen | The menu is built again, so it shows the new key |
| 3 | Interface scale | Nothing more: the window already applies the new scale with the rest of its look |
| 4 | Account usage from Anthropic | The account usage poll starts or stops |
| 5 | Watch GitHub | The Reviews watcher starts or stops |
| 6 | Show team requests, or Repositories to ignore | The Reviews rows are built again |
| 7 | GitHub poll interval | The next Reviews poll is planned with the new interval |
| 8 | Handle comments on my PRs automatically | The automatic handling turns on or off |
| 9 | Check for updates automatically | The updater's automatic checks and downloads turn on or off |

Only the keys of Close Panel and Fullscreen rebuild the menu, because they're the only keys the
menu shows. Every other key change goes straight to the key handling of the window. A key that's
stored but reads the same as before, such as a slot set to its own default, changes nothing.

Opening the settings when Bifrost starts runs no effects, since nothing has changed yet. Instead,
the menu takes the stored keys and the updater takes Check for updates automatically as the
settings open. A development build never starts the updater, so there the updates effect does
nothing.

If one effect fails, the ones after it still run, and the setting itself stays saved. Only the
login item effect can fail, and what happens then is described below.

## Start at login

Start at login asks macOS to open Bifrost when you log in, through the app's login item
(`SystemLoginItem`, which uses `SMAppService.mainApp`). Only the release app, running on your real
home, ever has a login item (`LoginItemRule`). In Bifrost Dev, and in any app started with a test
home, the switch saves your choice and registers nothing, so a development build never opens at
login.

You can also add or remove the login item in System Settings while Bifrost isn't running, which
leaves the settings file out of date. So each time the release app starts, it reads the real state
of its login item, and if the file disagrees, the real state wins and is saved
(`SettingsEffects.loginItemFix`).

A login item that you haven't allowed in System Settings yet counts as off, because macOS won't
open the app. Turning the switch on again in that state doesn't register anything new and gives
the reason instead, while turning it off removes the waiting login item.

When macOS can't change the login item, the switch keeps your choice and the reason goes to the
log. The services also hold on to it (`AppServices.loginItemProblem`), and Settings > General shows
its text under the Start at login row. It goes when a later change of the login item works, or
when the login item's real state agrees with the switch again: Bifrost reads that state each time
you open Settings and each time the app becomes active (`AppServices.readLoginItemAgain`), so
allowing the login item in System Settings clears the note without another click. That read only
clears the note: while Bifrost runs it never changes the switch or the settings file, and the next
start brings the file in line with the real state. The reason is one of these (`LoginItemError`):

| Reason | Text |
| --- | --- |
| The login item waits for your approval in System Settings | To open Bifrost at login, allow it in System Settings > General > Login Items & Extensions. |
| macOS can't find the app | macOS can't find this copy of Bifrost, so it can't open it at login. Move Bifrost to your Applications folder, open it from there, and try again. |
| Any other failure | Bifrost couldn't change its login item. Try again, or set it in System Settings > General > Login Items & Extensions. |

## The slash list

Slash commands is a short list that you can add to, reorder and remove from (`SlashList`), and it
holds the commands that show in the Slash commands menu of a session. The section opens with a
line that says so, then lists the commands in order, with "No commands yet." when the list is
empty, and ends with a field for a new command (`SlashSection`).

- You type a new command into the "New slash command" field and press Enter or click Add. It's
  trimmed and goes to the end of the list. Bifrost checks the command first (the rules are in
  `docs/behaviour/stores.md`), then whether it's already in the list, then whether the list is
  full, and shows the first reason that applies under the field. The field keeps your text so you
  can fix it, and typing clears the reason. Enter or Add with an empty field does nothing, and Add
  is off once the list has 12 commands.
- The field is a draft, so Save adds a command you've typed but not added yet, as described in
  "Saving" above.
- Each command has Move up, Move down and Remove. Moving the first command up, or the last one down,
  leaves the list as it is. If one of these saves fails, its reason shows under the list, apart
  from the reason under the field, so a good move never hides why a new command was refused.
- During a search the section only shows the commands that match. The line at the top, the empty
  line and the field come back when the search ends or matches the section's title.

| Refused because | Reason shown |
| --- | --- |
| It doesn't start with `/` and a character that isn't white space | Start the command with "/", with no space after it. |
| It has a line break | Keep the command on one line. |
| It's longer than 200 characters | That's too long. The limit is 200 characters. |
| It's already in the list | That command is already in the list. |
| The list already has 12 commands | You can keep up to 12 commands. |

## Keys

Keys lists every shortcut under its group (`KeysSection`). Each row shows the name of the action,
a small mark if you've changed its key, and the key itself, or "No key" when it's off. A key shows
its modifier symbols in the order the macOS menus use, then the key, with a space between the
parts, such as `⇧ ⌘ T`. Beside it are three buttons: Change records a new key,
Clear turns the shortcut off, and Reset puts back its default.

You change a key by recording it: Change starts the key recorder on that row and you press the new
shortcut. The recorder gets every key while it records, menu keys included, and Esc stops it
without a change. A key that Bifrost refuses shows its reason on the row while the recording
carries on, and a good key saves at once. Reset all keys, at the top of the section, asks first
with "This puts every key back to its Bifrost default." and then puts every shortcut back to its
default, while keeping any keys that a later version of Bifrost saved. The question is Bifrost's
in-window confirm dialog, the one the session actions use. While Save runs, Change and Reset all
keys are off, and while a dialog is open, Save is off, so nothing can start a save after Settings
has closed. Clear and Reset stay on, since Save waits for their saves.

If a key fails to save, the reason shows on the row of that key. It moves to the top of the section
when a search hides that row, and that's also where the reason of a failed Reset all keys shows, so
Save never keeps Settings open with no error in sight. The full rules, with each reason, are in
"Changing a key" in `docs/behaviour/keys.md`.

## Settings > Modules

A module is an add-on panel that someone writes in JavaScript, and Bifrost runs each one in its own
sandboxed process, the module host, while one of its panels is open. The section has four parts:
Slack, which the modules you allow can read once you connect it, the modules you've installed from
a GitHub release or a folder, which run whenever there's a host, the daily cap on every module's
jobs together, and Developer mode, which loads a module from a folder on your own Mac while you
build it and is off by default.

The section only shows in a build that has the module host (`ModuleHostPath`, and "Where a module
can run" in `docs/behaviour/modules.md`). Bifrost Dev finds the one `scripts/build-module-host.sh`
builds through the `BifrostModuleHost` key of `Config/Debug-Info.plist`, and the Release app runs
the one in its own `Contents/Helpers`. A Bifrost Dev whose host hasn't been built yet shows "This
build has no module host. Run scripts/build-module-host.sh, then open Bifrost Dev again." instead,
and a Release app whose host has gone missing "This copy of Bifrost is missing its module host, so
download Bifrost again to use modules."

Only one copy of Bifrost at a time runs modules on a support folder (`Modules/.lock` in
`docs/behaviour/stores.md`). A second one shows "Modules were running in another copy of Bifrost
when this one opened. Quit that one if it's still open, then open this one again to use them here."
When Bifrost can't take that lock at all it shows "Modules are off in this copy of Bifrost, as it
couldn't check whether another one is running them. Put that right, then open this one again to use
them here." and then the reason, such as "Cannot lock /path/Modules/.lock: Permission denied."

In all four cases a module's panel in a saved layout gives the same reason, the search
leaves the section out, and Bifrost never opens or creates the files described below, apart from
the lock.

### Slack

The Slack group comes first, with the heading Slack, a line that says where Slack stands and one
button that moves it on (`SlackGroup`, with its texts in `SlackRows`). Bifrost connects to one
Slack workspace at a time, and only the modules you allow `slack-read` read it, each only in the
public channels you choose for it (`docs/behaviour/modules.md`, "Slack").

- With no connection the line is "Connect Slack so the modules you allow can read the public
  channels you choose. Bifrost never reads direct messages." and the button is Connect Slack, which
  opens Slack's page in your browser.
- While that sign-in waits, the line says "Allow Bifrost in your browser to finish connecting."
  and the button is Cancel.
- Once connected, the line says "Connected to \<workspace\>." and the button is Disconnect, which
  cancels both of Bifrost's tokens at Slack and deletes them from your Mac. The workspace's name
  comes from Slack, so it loses any character that could change how the line reads, stays on one
  line, is cut at 64 characters, and reads "Connected to Slack." if nothing's left.
- After Slack has signed Bifrost out, the line says "Slack has signed Bifrost out, so connect again
  to keep reading channels." in the warning colour, and Connect Slack comes back.

Why the last Connect didn't work shows under the button in the error line's look: "Slack didn't
connect, as Allow wasn't pressed.", "Slack didn't connect in time, so try again.", "Bifrost couldn't
reach Slack, so check your connection and try again.", "Slack gave Bifrost more access than it
asked for, so Bifrost disconnected straight away.", "Bifrost couldn't save the Slack sign-in in
your keychain, so it didn't connect." or, with Slack's own error code, "Slack didn't connect
(\<code\>)." A Disconnect the keychain stopped says "Couldn't disconnect, the keychain didn't open.
Try again." and leaves Disconnect there, as Slack is still connected.

At the foot of the group, "Use your own Slack app" opens with an arrow. It's for a Slack app you've
made for your own workspace, which reads at Slack's usual limits rather than the ones Slack gives
Bifrost's own app until it's on the Marketplace. The hint reads "For a Slack app you've made for
your workspace, with PKCE and token rotation on and \<redirect\> as a redirect URL. Bifrost then
reads at your app's own limits.", with `bifrost://slack-auth` or `bifrost-dev://slack-auth`, as
each build has its own.
Under it come the Client ID field, Use this app and, while your app is the one in use, Use
Bifrost's app, and "Using your own Slack app." shows under the group's line meanwhile. While Slack's
connected, "Changing the app disconnects Slack, so you'll connect again afterwards." says what a
change does, and the field and buttons are off while a change waits on Slack.

- A client ID is two numbers of 1 to 20 digits with a dot between them, trimmed as every field is,
  and anything else says "That isn't a Slack client ID, which is two numbers with a dot between
  them." under the buttons until the field changes. Bifrost's own client ID goes as Use Bifrost's
  app does.
- A change that doesn't go through, as when the keychain stops the Disconnect, keeps what you typed,
  so you can try again. Once the app is in use the field shows its ID.
- The client ID goes into `slack.json`, whether or not Slack's connected, and there's no client
  secret anywhere, as the sign-in is PKCE.

### Installed modules

With the host there, the installed modules come after Slack, whether Developer mode is on or off
(user decision, 2026-12-07):

- **Installed modules** is the heading, in the strong label's look, with the hint "Each module runs
  in its own sandbox and only gets what you allow." Under it sit Install from GitHub…, Install from
  folder… and Check for updates.
- Install from GitHub… opens the install dialog, which asks for the repository and gets the latest
  release ready, and Install from folder… opens the system's folder picker as a sheet, with "Choose
  the folder that holds bifrost-module.json and module.js. Bifrost installs its own copy of both."
  and Install as its button. Either way Heimdall's panel then asks, and nothing is installed until
  you say Install (`docs/behaviour/modules.md`, "Installing a module"). Both buttons are off while
  an install runs. A refused install shows its reason under the buttons, in the error line's look
  with a close button, such as "A module with the id notes is already installed." The reason goes
  when you close it, when a later install works or when Settings closes, and a cancelled picker or
  dialog leaves it where it is.
- Check for updates checks every installed module, one after another, and it's off until every
  check has ended. Bifrost also checks by itself a minute after it starts and then every day. A
  source a check couldn't read goes to the Event log as "Couldn't check for updates: \<reason\>",
  once for each reason and with no module id, as it covers every module that met it, where an
  install, an update or a going back logs its own line with the module's id in front.
- Under the buttons comes "No modules installed yet.", or one row for each installed module in the
  order they were installed. A row shows the module's name with its id and tier badge beside it,
  then "1.2.0 · owner/name", its version and where it came from: the repo, or the folder with your
  home folder shown as `~` and without any character that could change how the row reads.
- Under that the row says where the module stands with its updates: "Checking for updates…" while
  a check runs, "Up to date." once one finds nothing newer, or, after you said Not now to a version
  that asks for more, "1.3.0 asks for 1 more permission. 1.2.0 will remain active until you
  approve." (or "asks for 2 more permissions") in the warning colour. A module has no such line
  before the first check after a start.
- The buttons on the right are Open, which opens every panel of the module, then "Update to 1.3.0…"
  while a newer version is on offer, or Review… in its place for a version that asks for more, then
  "Go back to 1.2.0" while the version before is older than the installed one, then Remove. Update
  to…, Review… and Go back are off while that module's install, update or going back runs, and
  Remove stays on.
- Why an update, a check or a going back didn't go ahead shows under the row with a close button,
  whether you pressed Update here or in the module's title bar, and so does a release the check
  won't use, such as one whose tag moved. When an update or a check failed only because GitHub
  couldn't be reached, was limiting requests or sent an answer Bifrost couldn't read, or the files
  or record couldn't be saved, Update to… or Review… stays beside the reason so you can try again.
  Any other reason, such as missing checksums, a manifest with no codeSha256 or a repo that's gone,
  would fail the same way on every press, so it takes Update to… away until a check offers the
  version again. A press while the module's install, update or going back is still running says
  "Bifrost is already working on this module, try again when it's done.", and a Go back to an
  older copy whose files don't match says "The older copy of this module is corrupted, so Bifrost
  can't go back to it." and leaves the module running. Why the module can't run, such as "This
  module's files changed on disk after you installed it, so Bifrost won't run them. Remove it and
  install it again.", shows with no close
  button and stays until an update or a going back puts the module on other files, or it's
  removed.
- A module that asks for permissions or module jobs has an arrow at the left of its row, which
  opens the same Permissions and Module jobs groups a dev module's row has (below). An installed
  module has no sample data switch.
- Remove takes the module off the list, closes its panels and forgets everything Bifrost kept for
  it, its version folders included. Installing it again asks for everything.

### The cap for all modules

Under the installed modules comes one row for the daily cap on every module's jobs together, which
shows whenever there's a host, with Developer mode on or off (user decision, 2026-12-16). It reads
"Daily jobs for all modules" in the strong text colour, with a field at its right that holds the
cap and takes a whole number from 1 to 1,000, ignoring anything else, and under it a dim line with
how many jobs every module has started today, such as "3 of 200 used today". The cap is 200 until
you change it, and it counts on top of each module's own daily cap, so a job needs room under both
(`docs/behaviour/modules.md`, "Module jobs"). The count starts again each local day, and removing a
module doesn't take its jobs off it. Both are kept in `heimdall.json`
(`docs/behaviour/stores.md`).

A new cap counts straight away, but while Bifrost can't save it a second line under the row says
"Bifrost couldn't save this change, so it may be undone after a restart. Bifrost is still trying.",
as a module's own row does. It goes once the cap has saved. When Bifrost couldn't read
`heimdall.json` there's no later try, so the line leaves out "Bifrost is still trying."

### Developer mode

Developer mode comes after the cap for all modules:

- **Developer mode** is the usual check box, with the hint "Load a module from a folder on this
  Mac while you build it. Turning this off stops those modules and unloads them." It saves straight
  away like any other check box, and it's stored as `developerMode` in settings.json, off by
  default.
- While it's on, "Load from folder…" sits under the hint. It opens the system's folder picker as a
  sheet on the window, with "Choose the folder that holds bifrost-module.json and module.js." at
  the top and Load as its button. A folder that Bifrost won't load leaves the list as it was and
  shows the reason under the button, in the error line's look with a close button, such as "That
  folder has no bifrost-module.json." (the full list is `LoadRefusal` in Heimdall). The reason goes
  when you close it, when a later load works, when Developer mode goes off or when Settings closes,
  and cancelling the picker leaves it where it is.
- Under that comes "No modules loaded from a folder yet.", or one row for each loaded module in
  the order they were loaded. A row shows the module's name with its id beside it, the folder it
  came from with your home folder shown as `~`, and Open, Reload and Remove on the right, which
  drop under the folder when the panel's too narrow for both. Open opens every panel of the module,
  Reload reads its folder again, and Remove takes it off the list and closes its panels. When a
  start or a Reload can't read the module's folder, the reason shows under its row in the error
  line's look with no close button, such as "Bifrost couldn't find this module's folder.", and it
  stays until a later start or Reload can read the folder, or the module's removed. Bifrost also
  looks for every module's folder each time the section shows, when Developer mode comes on and
  when the list opens, so a folder that moves while Bifrost runs shows on its row without a start.
  The folder text drops any character that could change how the row reads, such as a bidi
  control.
- A row also shows the module's tier badge, "Standard", after its id, and an arrow at its left,
  which opens it.
- An open row starts with "Use sample data", with the hint "Answers this module's calls from
  sample-data.json in its folder, so it never reaches your real data." Switching it either way
  asks nothing and starts an open module afresh (`docs/behaviour/modules.md`, "Use sample data").
  While it's on, the row's problem, such as "This module's folder has no sample-data.json.", shows
  under the switch in an open row and under the folder in a closed one.
- An open row has a Permissions group with one switch for each permission the module asks for,
  each with Bifrost's title for it and the author's reason under it, and Bifrost's own line under
  two of them. Under `slack-read` it's the channels the module reads, "Channels: #team-chat,
  #releases" or "No channels chosen yet.", by name once Bifrost has read the names this run and by
  id until then, as names are never stored, with "Choose channels…" under it while the switch is
  on, which opens Heimdall's channel picker. Under `open-links` it's which links open straight
  away, as the approval says it ("Permissions and the approval" in `docs/behaviour/modules.md`): the
  hosts you allowed that the manifest still names while it's on, and the manifest's own while it's
  off, as an Allow would give those. A switch reads On only while
  the grant counts. Turning one off works at once, and the module's next call to it is refused with
  `not-allowed`, a waiting job that needs it ends, and a Discuss request waiting on `discuss` goes.
  Turning `slack-read` off for a module that has stored something also offers, in Heimdall's
  panel, to clear what it stored (`docs/behaviour/modules.md`, "Clearing what a module stored").
  Turning one back on shows its approval in Heimdall's panel (`docs/behaviour/modules.md`,
  "Permissions and the approval"), so the switch only reads On once you've allowed it there. The
  switch of "Run module jobs without waiting for you to press Refresh" is off, and can't be
  changed, while the module's module jobs permission is off, as an Allow there would still leave
  it off.
- A module that asks for module jobs also has a Module jobs group, headed with how many it's
  started today, such as "3 of 50 today". It has a Model pick, which is Default, Opus, Sonnet or
  Haiku with the New session dialog's labels, and a Daily cap field that takes a whole number from
  1 to 500 and ignores anything else. Until you change them, the model and the cap follow the
  module's `suggests` as you last allowed it, then the standard 50 a day.
- Remove also forgets what Bifrost kept for the module: its permissions, its job settings, its
  storage and its job folder.

Turning Developer mode off stops every module that was loaded from a folder and closes its panels,
but Bifrost keeps the list of folders, so they come back when you turn it on again (user decision,
2026-11-30). Installed modules carry on as they were. The list lives in `Modules/dev-modules.json`
in the support folder, and the installed modules in `Modules/installed.json`
(`docs/behaviour/stores.md`).

### How the section is wired

Settings knows nothing about how modules run. The shell makes Heimdall's module hub with the window
and hands the section its links (`ModulesLinks`, built by `Shell.moduleLinks`): whether there's a
host, the installed rows with their update states and the dev rows, each with their permissions and
job settings, the folder pickers, the install dialog, Install, Load, Open, Update, Go back, Reload
and Remove, Check for updates, the sample data and permission switches, Choose channels…, the
cap for all modules with its count for the day, and the folder check. Slack has links of its own
(`SlackLinks`, built by `Shell.slackLinks`), and the shell maps the account's state to the group's
line, with the text of why the last Connect didn't work already filled in, so Settings never sees
Heimdall's account. The shell also gives the hub Developer mode each time the settings change, and
until the first time it does, a dev module's panel restored at launch shows no notice, so it never
says "isn't installed or loaded" for a moment while the settings open. If Bifrost stops first, the
hub counts Developer mode as off. A quit stops the update checks, waits for the last save of both
lists along with the other stores, then kills every module host. Each line a module or its host
logs reaches the Event log with the module's id in front, such as `ideas: ...`.

What the two files have to hold, how installs, updates and loads check them, how a module's panels
run and what they say when something goes wrong are in `docs/behaviour/modules.md`.
