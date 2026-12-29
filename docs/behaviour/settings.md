# Settings: behaviour

Settings is the window where you change how Bifrost works. This page covers how the window is laid
out, how its search finds a setting, how links lead to one row and back, how your changes are
saved, and how the list of slash commands is edited. What the settings file holds, and the checks
each value has to pass before it's written, are in the settings.json part of
`docs/behaviour/stores.md`.

What Settings does is in files that know nothing about its look: the table of sections and rows
(`SettingsTable`), the search (`SettingsFinder`), the way through it (`SettingsNavigator`), the
state of each row (`SettingsRowValue`), the save tracker and the draft rule (`SaveTracker.swift`),
the slash list edits (`SlashList`) and the effects of a change (`SettingsEffects`). `SettingsModel`
joins them. The window is AppKit, a split view with the sections at the left and the rows at the
right (`SettingsWindow`, `SettingsSidebar` and `SettingsContentController`), and each page draws
its rows with the section views (`SettingsPageView`, then `GeneralSection`, `ReviewsSection`,
`ModulesSection` and the others). How it looks is in "How it looks" below.

The shell makes the model and the window once the settings store opens, and hands the model its
links to the window and the services at that point (`SettingsLinks`, built by
`Shell.settingsLinks`). The login item behind Start at login is in `BifrostSettings/Services`
(`LoginItem.swift`), and the rules of the key editor belong with the other key rules, in
`BifrostKeyboard/Model` (`KeyEditor.swift` and `KeyRecording.swift`).

## The window

You open Settings with the gear button at the bottom of the side bar, with Settings… in the Bifrost
menu, with Cmd+, or with Esc in the main window (the Esc rule in `docs/behaviour/keys.md`), and all
of them bring it to the front when it's open already. It opens at the section you had last. That's
kept in the app's defaults on this Mac (`RememberedPage`) and not in the settings file, so it comes
back after a restart too. An open that comes before the settings have loaded waits for them.

Settings used to be a panel, so a saved layout can still have it. The layout opens without it, and
without the frame when nothing else was in there (`WindowLayout.load`). The saved layout itself
stays as it was, and anything in Bifrost that asks for the panel gets the window
(`WindowLayoutModel.intercept`).

Closing the window first ends the edit of the field you're in, waits for the saves and then closes
("Saving" below). Esc does the same, once it has nothing else to do. Its questions, such as the one
of Reset all keys, come up in Bifrost's own dialog over this window, and until you've answered,
nothing behind the dialog takes a key and the window doesn't close.

When Bifrost can't save the settings at all, since the file couldn't be read or copied as Bifrost
started ("Loading a file" in [stores.md](stores.md)), every page says at its top that changes are
lost when Bifrost quits, and that the Event log has the reason.

## How it looks

Settings has the look of every rebuilt window ("The rebuilt windows and panels" in
[look.md](look.md)): square, dark, names and values in Geist Mono, and whole sentences in the system
font. `SettingsLook` has the sizes and the parts that all sections share, and `SettingsChrome`
what's round the pages: the strip with the title, the search field and the rows of the sidebar.

- The line on top of the window has the accent at full strength while the window has the keyboard.
- Each group has a band from edge to edge with its name, and it stays at the top while its rows go
  by.
- A setting that works at once has a switch. A check box is for choosing several of something, such
  as the permissions of a module or the tools of a run.
- A field has the accent round it while you type in it, and red while it holds a text that wasn't
  saved.
- A warning or an error has a sign in its colour, and its sentence stays in the colour of any other
  text.
- When the window gets narrow, a control goes under its label.

## Where each row lives

There are nine sections, by what you'd come for: Bifrost itself, then what you do with it, then what
you've added.

| Section | What's in it |
| --- | --- |
| General | Start at login, the two apps that open things, the introduction and the updates |
| Appearance | The layout, the display mode and the snap distance, how the Overview shows your sessions, the text, and the background, under [a small Bifrost](#the-small-bifrost) that shows what you've chosen |
| Alerts | The macOS notification, the sound, the row flash of the Reviews panel and the escalation time |
| Keyboard | The table of the keys (`docs/behaviour/keys.md`) |
| Sessions | Live details, the poll interval, account usage, the slash commands and the skills |
| Pull requests | Watch GitHub, what Bifrost does by itself, its commits, the review requests, Huginn, and the copies on this Mac |
| Daily update | When it comes, how it's written, what goes in it and the work areas |
| Connections | The MCP servers that each job of Bifrost gets |
| Modules | The installed modules and their daily cap, Slack and Developer mode |

`SettingsTable` is the only place that says this. The sidebar, the search and the links all read
it, and `SettingsTableTests` fails when a row isn't in it exactly once. A row that doesn't exist in
this build, such as Slack without a module host, isn't shown or found, and a section with nothing
left in it goes as well. Modules is the exception: while a build that should have a host can't use
it, the section stays and says why at the top.

While Live details or Claude Code needs your attention, Sessions has an amber sign beside its name,
and the Settings gear of the side bar has its square ("The warning dot" in `live.md`).

"Automatic work" starts with one sentence that adds up its four settings, such as "On your own pull
requests, Bifrost fixes failed checks without asking." (`AutomaticWork`).

This page covers the rows of Bifrost itself, the slash commands and Modules in full. The others have
their own pages: the keys in `docs/behaviour/keys.md` ("Changing a key"), the pull requests in
`docs/behaviour/reviews.md` ("Settings > Pull requests"), the Daily update in
`docs/behaviour/daily-update.md` ("Settings > Daily update") with the connections ("Connections"
there), Live details and the skills in `docs/behaviour/live.md` ("Live details in Settings") and
`docs/behaviour/skills.md` ("Skills in Settings"), and the updates in `docs/behaviour/updates.md`
("Updates in Settings").

### The rows of Bifrost itself

The label is the one thing that names a row, and `GeneralRow` holds each one exactly as it appears.

| Label | Section | Control |
| --- | --- | --- |
| Start at login | General | On or off |
| Terminal app | General | A menu: "Automatic (first installed: Warp, Ghostty, iTerm2, Terminal)", then each installed terminal app |
| Default app for "Open project" | General | A menu: "Automatic (VS Code, else Zed, else your terminal app)", then each installed app except Finder |
| Introduction | General | A "Show introduction" button that opens the Setup dialog again ("The Setup dialog" in `docs/behaviour/live.md`) |
| Layout | Appearance | Panels or Fixed, with a hint |
| Display mode | Appearance | Window, Borderless or Fullscreen |
| Snap distance | Appearance | Pixels from 0 to 32 |
| Style | Appearance | Live tiles or Folder tabs, for every Overview ("Folder tabs" in `docs/behaviour/overview.md`) |
| Position | Appearance | Top or Side, for folder tabs |
| Size | Appearance | Standard or Compact, for folder tabs, with the hint "Compact shows only the signs." |
| Interface scale | Appearance | A menu from 80% to 150%, in steps of 10 |
| Terminal font | Appearance | The family as a text field with a menu of common families beside it, and the size in points from 9 to 24 |
| Panel transparency | Appearance | A menu from "0% (solid)" to 50%, in steps of 5 |
| Animated background | Appearance | On or off, with the hint "Slowly shifting colours behind the panels. Turn it off to save battery." |
| macOS notification | Alerts | On or off |
| Sound for red alerts | Alerts | On or off |
| Row flash | Alerts | On or off |
| Escalation time | Alerts | How long a new response waits before the sound plays: minutes from 0 to 120, where 0 turns escalation off |
| Poll interval | Sessions | A menu: 1, 2, 3, 5 or 10 seconds |
| Account usage from Anthropic | Sessions | On or off, with the hint "Usage from all your devices. Reads the Claude Code login from the Keychain, macOS may ask to allow this." It's off until you turn it on, here or in the Setup dialog. When it can't read your login, the reason shows under the row (`AccountUsageProblem`, in [usage.md](usage.md), "What each answer does") |

A few rows need more than their control to explain them:

- The two app menus only list apps that are installed on this Mac. Bifrost looks for them each time
  Settings opens, and again whenever you change the Terminal app, because the list for "Open
  project" ends with the chosen terminal app. A saved app that isn't installed any more stays in
  its menu with "(not installed)" after its name, such as "Ghostty (not installed)".
- Finder is never a choice for "Open project". A settings file that still names Finder, from an
  older version, shows Automatic.
- The font menu offers SF Mono, Menlo, Monaco and Courier New, and a family you pick there saves
  straight away. A typed family is trimmed and checked first, and a bad one gets "Use 1 to 64
  characters, without quotes or ; { } < >." While this Mac doesn't have the family, a line under
  the row says so, as the terminal shows SF Mono instead.
- Display mode isn't a setting, because the window keeps its own mode in window-state.json. The row
  shows the main window's mode and follows a change from the View menu, the Fullscreen key or the
  green button. Picking a mode in the row changes the window the same way the View menu does.
- Layout picks the view mode of the main window, and unlike Display mode it is a setting of the
  app, saved in ui-state.json. The hint under it says "Fixed puts your sessions, the chat and
  Reviews in three set columns." The change applies at once, and your panels, saved layouts and
  modules stay as they are ("The fixed layout" in `docs/behaviour/windows.md`).
- Fixed has no Overview, so its three rows are dimmed there, as Snap distance is. With live tiles
  only Position and Size are, as those two are about folder tabs.
- When a change of the login item fails, the reason stays under the Start at login row until a
  later change works (see "Start at login" below). If macOS is waiting for your approval, the row
  also has an "Open System Settings" button, which opens Login Items & Extensions.

### The small Bifrost

Above the rows of Appearance there's a small Bifrost that always shows what you've chosen: Panels
with an Overview in its style, position and size, or the three columns of Fixed. It stays in view
while the rows scroll, so you can try a choice and see what it does without going back to the main
window, where it works at once too. In a low window it gives up some of its height, so the rows
always have half of the room, and in a narrow one it leaves the chat out, so you can still see the
tiles.

Every 2.6 seconds something happens in it, so you also see what moves: a question comes in, another
one is answered, a response comes in, somebody reads one, and an idle session goes back to work.
After a choice it waits again, so you see that first. It all stops while Appearance isn't on the
screen, and it takes no clicks and no keys.

`LayoutPreview` draws it at two thirds of the Interface scale. The tiles, the folder tabs and the
tabs of the sessions are the same views as in the main window with the same calculations, and the
sessions in the columns of Fixed are its own lines. The chat, Reviews, Usage and Service status are
only drawn. Its sessions are made up (`PreviewSessions`), so yours are never in it. The shell hands
it to Settings (`SettingsLinks.layoutPreview`), as the views of the panels belong to another part.

## Finding a setting

The search reads the name of every section and row, the line under it, its choices, and other words
people use for the same thing (`SettingsRowText.swift`), so "voice" finds the examples of your
updates, and "agent" and "Claude" find the rows of Huginn. It also finds each shortcut by
its name or its key, each slash command, skill and module, and three things that aren't settings but
are looked for here: the Event log, Performance and the Usage HUD, which open their own panels.

- A question works, since words such as "why" and "my" don't count: "why isn't it fixing my CI"
  finds Fix failed checks automatically. So do another ending ("notifications") and one wrong
  letter.
- Every other word has to fit. When nothing fits them all, you get what fits the most.
- A name beats another word for it, and that beats a hint, a choice or the name of the section.
  Results that fit much worse than the best one are left out.
- A query that can only be a key, such as "cmd shift t" or "⌘L", finds just the keys.

The results are the rows themselves, under the place each one lives, such as "Pull requests ›
Review requests", so you can flip a switch without going anywhere (`SettingsResultsView`). A long
one, such as the work areas, only has its name and a Show button. A click beside the controls goes
to the row in its section. Half-typed text belongs to the row and not to the place that shows it,
so it's there in both. For a screen reader, a new count is said as you type, such as "3 results.",
or `No settings match "xyz".`

- Cmd+F goes to the search field, and from there Down and Up choose a result and Return goes to it.
  Only Cmd+F with no other modifier counts, and it matches the way every Bifrost shortcut does
  (`docs/behaviour/keys.md`): on a Russian or Greek layout the F key still works, while on Dvorak
  it's the key that types F.
- Esc clears the search, and in an empty field it closes Settings. While an input method is
  composing text, Esc only cancels the composition and does neither.

### Finding a key

You can search by the key itself, the way the table shows it (`⇧⌘T`, or with spaces) or
the way you'd type it (`cmd shift t`, `cmd+shift+t`, `Command + Shift + T`). Each part of the query
must name a part of the key, in any order. These are the names the search knows:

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

The caret `^` counts as Control, because the table's ⌃ looks just like it. The symbols can be
written with no space between them, and `+` works as a space.

A part of one character must be a whole name, so "t" only means the key T and "cmd shift t" doesn't
find Cmd+Shift+Tab. A longer part only needs to be the start of a name, so "sh" means Shift and
"cmd shift ta" does find Cmd+Shift+Tab. A shortcut that's off is never found by a key. You can mix
the two as well, so "take cmd" finds Take control.

## Links and Back

A link opens one row: it ends a search, scrolls to the row and marks it until you go somewhere
else, and it opens what's folded, such as the permissions of a module or a run of keys. When the
link came from somewhere, a button at the top names it, such as "stock-sync #64", and it or Cmd+[
takes you back there. The part you came from is never closed or changed meanwhile, so nothing in it
is lost. A search result and a "Needs" line lead back the same way, one step at a time, and Back
from what a row needs goes to that row, since the two are often on one page. Picking a section in
the sidebar is a new start.

| From | It opens |
| --- | --- |
| Reviews, and the review window | Watch GitHub while it's off, else the row about handling comments |
| The line about failing CI in the review window | Fix failed checks automatically |
| Daily update | The Daily update section |
| Choose channels… of a module | Slack |
| Help > Keyboard Shortcuts | Keyboard |
| Settings… in the Bifrost menu, the gear, Cmd+, and Esc | The section you had last |

## Changed rows and Reset

A row that isn't on its default has a small square beside its name. While the pointer or the
keyboard is at it, it also says what the default is, such as "Default: 2 seconds", with a Reset for
that row alone. In a search and in the list below that's always there. A list and a text you typed
have no Reset, since it would throw your words away, and the keys keep the Reset they have. The two
times of the Daily update depend on each other, so a Reset of one can be refused, with the reason.

At the foot of the sidebar is how many rows aren't on their default, such as "3 changed", and a
click lists them as a search does its results. Lists, texts and keys count too. A
row that can't do anything yet is left out, and so is what only the window knows, such as the
display mode. With nothing changed the line isn't there. A row you put back stays in the list until
you leave it, so another one never moves under the pointer.

A row that can't do anything yet is dimmed and says what it needs, such as "Needs Watch GitHub", as
a link to that row. It still takes changes, which count once it works.

## Saving

Every change in Settings saves straight away through the settings store. If a change is refused or
can't be written, its row shows the reason, after "Not saved." when what you typed is still in the
field, and the error stays until you close it or a later save of that row works. Going to another
section or searching never drops it.

There's no button to finish with, as closing the window does what one would do. It ends the edit of
the field you're typing in, so that text saves just as if you'd clicked away, then it waits until
every save has finished, and only then the window goes. If a row still has a failed save, Settings
stays open and goes to that row, so you see the error. That happens once: when you close again with
nothing new wrong, it closes, and a text that was refused is still in its field the next time. While
the close waits, the sidebar, the search and the text fields are off, so nothing you type can slip
in after it has looked at the fields. Quitting Bifrost ends the edit too. The rules behind it
(`SaveTracker`, driven by `SettingsModel`):

- The last save a row started decides the state of that row, whatever order the results come back
  in. A good save of one row never clears the error of another.
- The close waits for every save that's running, including one that starts while it waits.
- Closing a row's error clears its failure, but a save of that row that's still running still
  counts when it ends.

Some fields hold a draft: text you've typed that only saves on demand, such as a new slash command.
Before the close waits, it saves each draft that has text in it, in the order the drafts were added.
A draft that saves empties its field before its save counts as finished, so a second close never
adds the same command twice. A draft that you've just sent with Enter is still saving, so the close
waits for that save instead of starting another, and if it fails the draft is there for the next
one. A draft with nothing but spaces has nothing to save. Typing in the field clears the reason of a
refused draft. Esc empties the field and adds nothing, and only closes Settings once there's nothing
in it. A draft stays when you go to another section and while the window is closed, until Bifrost
quits.

Other text fields save when you leave them or press Enter, such as the terminal font family, and Esc
puts back the saved value. In a field of many lines, such as an example of the Daily update, Undo in
the field brings back what Esc took away. With nothing typed, Esc closes Settings. The text is
trimmed first. If the trimmed text is the value that's already saved, nothing is saved and the field
shows the saved value again. An empty field still tries to save, so that you see why it's refused
(`DraftRule`). A number field refuses text that isn't a whole number in the range of its row before
anything saves, with "Enter a whole number from 0 to 32." or the range of that row. A refused text
stays in its field with the reason under it, so you can put it right rather than type it again. In a
row with several fields, such as the terminal font, the reason stays until that field is put right
or given up, whatever the others save. A text whose write failed is marked in the same way. The caps
of the modules do the same, and when the close stops at one, its module opens.

## When a setting changes

Most settings need nothing more than the save to take effect. The window applies its look, the
Interface scale, the snap distance, the panel transparency, the animated background and the terminal
font of the chats included, every time the settings change. The registry follows the escalation time
and the poll interval on its own, and Reviews follows its settings, Row flash among them
(`ReviewsParts`). A few settings reach further, into macOS or into a part of
the app that has to start, stop or rebuild something, and that work is the effect of the change
(`SettingsEffects`). Bifrost compares the settings before and after each change and runs one effect
for each of these settings that changed, always in this order:

| Order | Setting | Effect |
| --- | --- | --- |
| 1 | Start at login | The login item is registered or removed, as described below |
| 2 | The key of Close Panel, Fullscreen, Settings or Open PR Workspace | The menu is built again, so it shows the new key |
| 3 | Account usage from Anthropic | The account usage poll starts or stops |
| 4 | Check for updates automatically | The updater's automatic checks and downloads turn on or off |

Only the keys of Close Panel, Fullscreen, Settings and Open PR Workspace rebuild the menu, because
they're the only ones it shows that you can change. Every other key change goes straight to the key
handling of the window. A key that's stored but reads the same as before, such as a slot set to its
own default, changes nothing.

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
log. The services also hold on to it (`AppServices.loginItemProblem`), and Settings shows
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
- The field is a draft, so closing Settings adds a command you've typed but not added yet, as
  described in "Saving" above.
- Each command has Move up, Move down and Remove. Moving the first command up, or the last one down,
  leaves the list as it is. If one of these saves fails, its reason shows under the list, apart
  from the reason under the field, so a good move never hides why a new command was refused.

| Refused because | Reason shown |
| --- | --- |
| It doesn't start with `/` and a character that isn't white space | Start the command with "/", with no space after it. |
| It has a line break | Keep the command on one line. |
| It's longer than 200 characters | That's too long. The limit is 200 characters. |
| It's already in the list | That command is already in the list. |
| The list already has 12 commands | You can keep up to 12 commands. |

## Settings > Modules

A module is an add-on panel that someone writes in JavaScript, and Bifrost runs each one in its own
sandboxed process, the module host, while one of its panels is open. The section has four parts:
the modules you've installed from a GitHub release or a folder, which run whenever there's a host,
the daily cap on every module's jobs together, Slack, which the modules you allow can read once you
connect it, and Developer mode, which loads a module from a folder on your own Mac while you
build it and is off by default.

The rows only show in a build that has the module host (`ModuleHostPath`, and "Where a module
can run" in `docs/behaviour/modules.md`). Bifrost Dev finds the one `scripts/build-module-host.sh`
builds through the `BifrostModuleHost` key of `Config/Debug-Info.plist`, and the Release app runs
the one in its own `Contents/Helpers`. A Bifrost Dev whose host hasn't been built yet shows "This
build has no module host. Run scripts/build-module-host.sh, then open Bifrost Dev again." instead,
and a Release app whose host has gone missing "This copy of Bifrost is missing its module host, so
download Bifrost again to use modules."

Only one copy of Bifrost at a time runs modules on a support folder (`Modules/.lock` in
`docs/behaviour/stores.md`). A second one shows "Modules are in use by another copy of Bifrost. Quit
that copy, then reopen this one." When Bifrost can't take that lock at all it shows "Modules are
off, because Bifrost couldn't check whether another copy is running them. Quit any other copy, then
open this one again." and then the reason, such as "Cannot lock /path/Modules/.lock: Permission
denied."

In all four cases the reason is at the top of the section, a module's panel in a saved layout gives
the same one, and Bifrost never opens or creates the files described below, apart from
the lock.

### Installed modules

With the host there, the installed modules come first, whether Developer mode is on or off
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
- Remove asks you to confirm, by the module's name, then takes the module off the list, closes its
  panels and forgets everything Bifrost kept for it, its version folders included. Installing it
  again asks for everything.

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

### Slack

The Slack group has the heading Slack, a line that says where Slack stands and one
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
your keychain, so it didn't connect.", "Token rotation is off in your Slack app, so turn it on and
connect again." or, with Slack's own error code, "Slack didn't connect (\<code\>)." Connect,
Disconnect and the buttons that change the app are off while a Disconnect waits on Slack. A
Disconnect the keychain stopped says "Couldn't disconnect, the keychain didn't open. Try again." and
leaves Disconnect there, as Slack is still connected.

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
  so you can try again. Once the app is in use the field shows its ID. An ID you typed and never
  used goes when Settings closes, as the field would look as if that app was in use.
- The client ID goes into `slack.json`, whether or not Slack's connected, and there's no client
  secret anywhere, as the sign-in is PKCE.

### Developer mode

Developer mode comes last:

- **Developer mode** is the usual switch, with the hint "Load a module from a folder on this
  Mac while you build it. Turning this off stops those modules and unloads them." It saves straight
  away like any other switch, and it's stored as `developerMode` in settings.json, off by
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
  drop under the folder when the window's too narrow for both. Open opens every panel of the module,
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
  started today, such as "3 of 50 today". It has a Model pick, which is Default, Fable, Opus, Sonnet
  or Haiku with the New session dialog's labels, and a Daily cap field that takes a whole number
  from 1 to 500 and ignores anything else. Until you change them, the model and the cap follow the
  module's `suggests` as you last allowed it, then the standard 50 a day.
- Remove asks you to confirm, by the module's name, as it also forgets what Bifrost kept for the
  module: its permissions, its job settings, its storage and its job folder.

Turning Developer mode off stops every module that was loaded from a folder and closes its panels,
but Bifrost keeps the list of folders, so they come back when you turn it on again (user decision,
2026-11-30). Installed modules carry on as they were. The list lives in `Modules/dev-modules.json`
in the support folder, and the installed modules in `Modules/installed.json`
(`docs/behaviour/stores.md`).

### How the section is wired

Settings knows nothing about how modules run. The shell makes Heimdall's module hub with the window
and hands the section its links (`ModulesLinks`, built by `ShellModules.settingsLinks`): whether
there's a host, the installed rows with their update states and the dev rows, each with their
permissions and job settings, the folder pickers, the install dialog, Install, Load, Open, Update,
Go back, Reload and Remove, Check for updates, the sample data and permission switches, Choose
channels…, the cap for all modules with its count for the day, and the folder check. Slack has links
of its own (`SlackLinks`, built by `ShellModules.slackLinks`), and `HeimdallRows` maps the account's
state to the group's line, with the text of why the last Connect didn't work already filled in, so
Settings never sees Heimdall's account. The shell also gives the hub Developer mode each time the
settings change, and until the first time it does, a dev module's panel restored at launch shows no
notice, so it never says "isn't installed or loaded" for a moment while the settings open. If
Bifrost stops first, the hub counts Developer mode as off. A quit stops the update checks, waits for
the last save of both lists along with the other stores, then kills every module host. Each line a
module or its host logs reaches the Event log with the module's id in front, such as `ideas: ...`.

What the two files have to hold, how installs, updates and loads check them, how a module's panels
run and what they say when something goes wrong are in `docs/behaviour/modules.md`.
