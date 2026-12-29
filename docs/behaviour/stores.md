# The stores: behaviour

Bifrost keeps its settings and state in a few JSON files in its support folder. This page covers
how it reads and writes them: the safe write that every store shares, what a store does with a
file it can't fully use, the rules of each file, and the folders in your home that Bifrost shares
with Claude Code.

The support folder is `~/Library/Application Support/Bifrost`, or `Bifrost Native Dev` for Bifrost
Dev. It can hold files that no version reads any more, such as `import.json` and the
`.before-import` copies in Bifrost Dev's. Bifrost leaves those alone.

The shared file code is in `BifrostFoundation/Services` (`JSONFile`, `FileSaver` and `StoreLog`),
and each store lives with its module: `SettingsStore` and `Settings` in `BifrostSettings`,
`UIStateStore` and `UIState` in `BifrostLayout`, `WindowStateStore`, `WindowState` and
`UnsentTextStore` in `BifrostWindows`, and `DevModuleStore`, `InstalledModuleStore`,
`HeimdallStore`, `ModuleStorage` and Slack's `SlackConnectionFile` in `Heimdall`. Slack's tokens are
the one thing kept outside the support folder, in a keychain item (`SystemKeychain`). The registry's
own file, `registry.json`, has its rules in `docs/behaviour/registry.md`. `setup-panel-seen` isn't a
store: it's an empty file that only says the Setup panel has shown (`docs/behaviour/live.md`, "When
it opens").

## The safe write

Every store writes its file the same way, so a crash doesn't leave half a file behind, and the file
is synced before the rename so that a power cut shouldn't either.

- A write goes to a temporary file in the same folder, named with a new UUID and ending in `.tmp`,
  and opened with `O_EXCL` so that it can never take over a file that's already there. The write
  syncs that file with `F_FULLFSYNC` (falling back to `F_BARRIERFSYNC`, then `fsync`) and then
  renames it over the real file, which gets the mode 0600. If any step fails, the temporary file
  is removed and the old file stays as it was, apart from a failed sync of the folder (below), when
  the new file is already in place.
- That's enough for whole files, but not for the newest one, as until the disk gets round to keeping
  the rename a power cut can bring the old file back. `heimdall.json` is the one file where that
  matters enough to wait for, so its save also syncs the `Modules` folder after the rename
  (`WriteSteps.syncingFolder`) and only counts as saved once that's done. It adds about 2.5 ms to a
  save of about 4.5 ms, off the main actor. When the folder can't be synced the save counts as
  failed and is tried again. A volume that has no way to sync a folder at all, which says so with
  `EINVAL`, `ENOTSUP` or `EOPNOTSUPP`, is let off, and there a power cut can still undo the rename.
- The text uses two spaces of indent, sorted keys, `/` left unescaped and a final newline.
- The stores of the UI state, the window state and the unsent text each have one save task
  (`SaveQueue`), which writes the newest state off the main actor, one write at a time. A state
  that's waiting while a write runs gives its place to any newer state, so the file always ends up
  with the newest one. A store can ask its save task to try a failed write again on its own, after 5
  seconds, then 30, then every minute until it saves or a newer state takes its place, and only the
  first failure in a row is logged. `heimdall.json` and `unsent-text.json` do.
- Opening a store decodes the file once, and a save encodes the value once.
- The stores log to the macOS unified log under the category `stores`: a read error, a kept copy,
  a failed copy, a refused value, a failed write of the UI or window state, and the settings keys
  that fell back to their defaults. Paths and error texts are kept private in the log. Health
  hears of a failed save as well, from each of the modules' stores too.

## Loading a file

These rules decide what a store does with a file that's missing or that it can't fully use. The
aim is that Bifrost always starts, and never writes over data it didn't manage to read.

- A missing file, or a file whose values the store can't use, gives the defaults, and saving
  works as normal.
- A file that doesn't parse at all is copied to `<file>.unreadable` once, just before the first
  save over it. A file doesn't parse when the JSON parser refuses it, or when a raw value or an
  unknown field holds a value with no JSON form (a number that `Double` can't hold, or a lone
  surrogate), also in a file of another version, and the decode then throws `NoJSONForm`. The same
  kind of value in a typed field is just a bad value, so that field gets its default.
- If the copy before the first save fails, as it can on a full disk, nothing is saved and the old
  file stays. Each later save tries the copy again, so saving starts once there's a copy, and only
  the first failure is logged. It's the same for the copy of a file from a later version.
- A read error, such as a folder at the path or no permission, gives the defaults and turns saving
  off, so the store never writes over a file it didn't read. For `settings.json`, Settings says so
  on each of its pages, also when it's the copy above that fails.
- Each stored type keeps the unknown top-level fields of its file and writes them back when it
  saves, so a file from a newer app loses nothing. A known key never counts as an unknown field.
- A bad field gets its default, and the other fields stay.

## settings.json

The settings file holds every preference the user can change. Bifrost checks each change as a
whole before it writes anything, so the file only ever holds valid settings.

The version is the whole number 1, and any other version gives the defaults. A file of a later
version is copied to `settings.v<version>.backup.json` once, before the first write over it. The
name shows the version as a whole number with no `.0`, or as the decimal text of the number when
it isn't a whole number.

The settings with a range or a set of choices:

| Setting | Allowed values | Default |
| --- | --- | --- |
| Poll | 1, 2, 3, 5 or 10 s | 2 s |
| Panel transparency | 0 to 50 %, in steps of 5 | 15 % |
| Interface scale | 80 to 150 %, in steps of 10 | 100 % |
| Escalation | 0 to 120 minutes (0 turns it off) | 10 minutes |
| Snap distance | 0 to 32 units | 8 units |
| Terminal font size | 9 to 24 | 13 |
| Reviews: sessions at once | 1 to 10 | 3 |
| Reviews: pause | 15, 30, 60, 120, 240 or 480 minutes | 60 minutes |
| Reviews: poll | 1, 2, 5 or 10 minutes | 2 minutes |

The text settings have their own rules:

- Slash commands: at most 12, each one only once. A command starts with `/`, the character after
  it isn't white space, it has no CR or LF (these checks look at Unicode scalars), and it has at
  most 200 characters. The first bad command refuses the edit.
- The terminal font family has 1 to 64 characters, none of `" ' \ ; { } < >` and no control
  character. The size and the family are checked separately.
- Text values are trimmed. White space means `Character.isWhitespace` (the Unicode White_Space
  property), so NEL counts as white space and U+FEFF doesn't. The trim removes whole
  `Character`s, so a combining mark on a space at either end goes with it.
- The Reviews ignore list holds at most 50 entries of the form `owner/repo` or `owner/*`, in lower
  case and each only once. The owner is 1 to 39 ASCII characters and starts with a letter or a
  digit, and the repo is `*` or 1 to 100 ASCII characters.
- Every length limit counts `Character`s, so an emoji counts as one.

Two settings pick the apps of Open project and Open in terminal, which
`docs/behaviour/actions.md` describes. The rules are in `Settings.swift`.

- The terminal app is Warp, Ghostty, iTerm2 or Terminal, or Automatic (no value), which means the
  first installed one of that list. The same list, in the same order, is the order in which Open
  in terminal looks for a terminal app.
- The project app is the default app of Open project, which the Open project key uses. Its
  Settings select offers the installed apps without Finder. A saved Finder, which an older file
  can hold, still loads and shows as Automatic.
- The default app is never Finder. It's the saved app when that's installed, then VS Code, then
  Zed, then the first terminal app of the installed list, and with none of them there's no
  default.

Developer mode (`developerMode`) is a plain flag that's off by default. Any Bifrost with a module
host shows it, in Settings > Modules, and the modules it loads from a folder are kept apart from the
settings, in `Modules/dev-modules.json` in the support folder.

Every change to the settings is an edit, a closure that changes them, for example
`try await store.edit { $0.rowFlash = false }`.

- The store checks the result as a whole (`Settings.validated()`). The first bad field refuses
  the edit with its reason (`.refused(SettingsRefusal)`), and the settings stay as they were. The
  check also gives back the clean form of the text values, trimmed and with the ignore entries in
  lower case. An edit that changes nothing writes nothing.
- A good edit writes the file first and then updates the settings. A failed write throws
  `.notSaved` with the error of the write (`FileError`) and keeps the old settings. When saving is
  off, the settings change but nothing is written.
- Edits run one at a time, in the order of the calls, and each runs on the newest settings after
  the earlier ones end, so two quick changes never start from the same old value.
- The app follows the settings through observation (`Observations`), and `waitForWrites` lets the
  quit wait for each edit that's running or waiting.
- `keys` stays as raw JSON, so a save keeps any entry that a later version wrote.
  `Settings.validated()` leaves `keys` alone, so a change of the keys is checked before its edit
  starts, against the keys the store holds. `dailyUpdate` is a typed block that keeps its unknown
  fields (see `daily-update.md`), and `validated()` checks its limits.
- A key edit names the slots it changes, each with a binding or `null` for Off (`KeyEdit`). Each
  name has to be a slot that Bifrost knows, and each value has to be a binding that the slot can
  take, under the same rules as loading the file. The edit is also refused when it gives two actions
  of one class the same key, with "Two actions can't share the same key." A conflict that's already
  in the file can stay, so an edit of another slot, or of the same two slots with the same key,
  still saves. The edit changes only the slots it names, and an edit that gives each slot the key it
  already has writes nothing. The key recorder of Settings > Keyboard checks its key the same way
  before it saves (`docs/behaviour/keys.md`, "Changing a key").
- Decoding the file (`StoredSettings`) gives the settings, the sorted list of keys whose stored
  values fell back to their defaults (the load logs them on one line), and the version of a file
  of a later app. A list that lost an item, or a font with a bad part, is on that list too. A file
  that an older version wrote loads the same, and a save of the same settings writes the same bytes.

## ui-state.json

This file remembers the canvas: the current layout, the layouts the user has saved by name, the
config of each Overview, the history of the New session dialog, a raw value that a later panel
will use, the two choices of the fixed layout, the groups you've folded in the Reviews panel, and
what the Event log shows.

- It holds the current layout, at most 20 named layouts, the Overview configs (`overviews`), the
  dialog history (`history`) and the raw state of the Performance panel (`performance`). The
  configs and the history follow their own rules, which `docs/behaviour/windows.md` describes. A
  version other than the whole number 1 gives the empty state, but its unknown fields are kept.
- A layout has its frames in z-order (`frames`), the places of closed panels (`memory`) and the
  sessions in each Overview (`inside`), by the panel ID of the Overview: the `tabs`, which of them
  is `active`, those `beside` them, and `tilesWidth` and `tilesHeight` once somebody has dragged the
  line. The key is left out while there's nothing in it. A session that isn't a good ID, or is in
  two places, goes on its own, and a frame wins over an Overview. A Bifrost from before 2.3 doesn't
  know the key: its Overview opens without the sessions, which run on, and its next save leaves the
  key out. In a layout it saved every chat is in a frame, and that's where it stays.
- `layoutMode` is `"fixed"` when the window shows the fixed layout, and the key is left out for
  Panels. `fixedRightFolded` is `true` when the user has folded the right column, and is left out
  otherwise. Anything else in either key reads as the default, so a bad value never stops the
  file loading.
- `reviewsFolded` lists the groups of the Reviews panel's Reviewed and Closed tabs that you've
  folded, by name (`approve`, `comment`, `requestChanges`, `merged` and `closed`), sorted, and the
  key is left out while nothing is folded. A value that isn't a list reads as nothing folded, and an
  item that isn't a string goes on its own. Reviews ignores a name it doesn't know, from a newer
  Bifrost say, so the next fold in this copy writes only the names it knows.
- `eventLogShows` is what you last picked in the first menu of the Event log (`everything`,
  `activity`, `problems` or `errors`), and the key is left out until you do. The Event log starts
  with Problems for a name it doesn't know.
- A layout name is trimmed and has 1 to 40 characters. Saving under a name that's already there
  puts the new snapshot in that layout's place, and a new name goes at the end. A 21st new name is
  refused because the list is full. Two names are the same when they're equal Swift strings, so
  two forms of one accented letter are one name, and a load keeps the first of them.
- A save that fails is tried again after 5 seconds, then 30, then every minute, and once more when
  the window closes or you quit.
- Each layout remembers the places of closed panels, but only 200 of chats and Show Info panels, as
  every session adds one and the file has a limit. That goes for a file with more of them too.
- On load, a bad item goes and the others stay: a repeated layout name, a frame with no good
  panel ID, or a rect that isn't finite or has no size. An active panel that isn't one of its
  frame's panels gives way to the first panel. `locked` and `minimised` are only true when the
  file says `true`.
- A panel that Bifrost no longer has goes the same way, such as the Proposals panel of 2.0 (the ID
  `answer`). The others in its frame stay with the frame where it was, a frame that held nothing
  else goes, and the next save leaves it out, along with the `sizes` that 2.0 wrote for it.
- A state of more than 1,000,000 bytes of compact JSON is refused and logged, and nothing is
  written. The check counts the compact size of the text about to be written, so the state isn't
  encoded twice.
- The store saves 500 ms after the last change, and holds its saves during a drag. When the
  window closes and when the app quits, `saveNow` saves any change at once and waits for the
  write.
- A file that an older build wrote loads the same, and a save of the same state writes the same
  bytes, apart from a panel that's gone.

## window-state.json

This file remembers how the main window was last shown: its display mode and the bounds of the
normal window, which means the window when it isn't full screen or borderless.

- Saved bounds smaller than 400 x 300 are dropped. The saved bounds are used only when at least
  100 x 40 points of the top 40 points of the window lie inside one screen's work area, so the
  user can grab the title bar. Otherwise the window opens in the centre at 1440 x 900. The window is
  never smaller than 800 x 500.
- The file's origin is the top-left corner of the primary screen, with y going down. The shell
  converts the AppKit frames to and from this form, and it waits 500 ms after the last move or
  resize before it saves.

## unsent-text.json

This file keeps what you've typed and not sent yet, so a quit or a crash doesn't lose it: the draft
of each session's send box, and the first prompt of New session. It's private text, so like every
store's file it's in the support folder with the mode 0600.

- A change is saved within 500 ms, and typing on doesn't put that off. A message that was sent, or
  whose session you deleted, goes from the file at once. Closing the window and quitting save
  whatever's left.
- A save that fails is tried again on its own, and at once when the window closes or you quit. Until
  one works, the error line says "Bifrost couldn't save the text you haven't sent. It keeps trying,
  but until that works a restart would lose it." You can close it, and it only comes back for a
  failure after a save that worked.
- `messages` has the drafts by session ID, `newSession` has the prompt of the dialog, and `starting`
  has the prompt of a start until its session has it ("New session" in [actions](actions.md)).
- Deleting a session in Bifrost takes its draft, and the Delete dialog says so. A session that goes
  from the list any other way, for example because it was removed in a terminal, keeps its draft
  here with no time limit. Nobody asked for that text to go and it takes up next to nothing, so it's
  there if the session comes back, and in the file if it doesn't.
- A file that doesn't parse, or that has something other than text where a text should be, is copied
  to `unsent-text.json.unreadable` as the app starts, and Bifrost uses the texts it could read. A
  file that can't be read at all is left alone, and nothing is saved over it. Either way the error
  line says so, with where the file is. If the copy fails, as on a full disk, it says where the
  damaged file still is, and nothing is saved over that one until there's a copy.
- Nothing in the file goes to a log or to Health. They only get paths, kept private, and the reason
  of a failure.

## Modules/.lock

Everything Bifrost keeps for modules is saved whole from what one copy of it has in memory. If two
copies of the same app ran modules on one support folder, as `open -n` can start them, the later
save of one could give back a permission you'd taken away in the other, on a healthy disk and with
nothing to show for it. So one copy at a time runs modules, and holds an exclusive lock on
`Modules/.lock` while it does (`ModulesLock`, on the same `FileLock` Reviews and the Daily update
use).

- It covers `heimdall.json`, the stamps in `module-grants`, `installed.json` with the installed
  copies, `dev-modules.json`, every `storage.json`, the module job folders and Slack's connection.
- The app takes it before it opens any store, and never lets it go itself. macOS frees it as the
  process ends, so it outlives the last save of a quit, and a crash or a force quit frees it too.
- A copy that's quitting can take 2 s over its last saves, so a start that finds the lock held tries
  again every 100 ms for 4 s, and its window comes up that much later ("The start order" in
  `docs/behaviour/shell.md`). A start that finds it free doesn't wait.
- A copy that still hasn't got it brings the other one to the front and ends, so two copies don't
  save the other files over each other either. When it finds no other copy of the app, and in a test
  home, it goes on without modules until it's opened again. It then opens none of those files, and
  Settings > Modules says "Modules are in use by another copy of Bifrost. Quit that copy, then
  reopen this one." It doesn't watch the other copy, so that stays up after the other one quits. A
  module's panel in a saved layout says the same. The rest of the copy works as usual.
- When the lock can't be taken at all, as when the support folder can't be written, `Modules` is a
  link or the volume has no locks, Bifrost doesn't wait, and goes without modules rather than
  without the lock. Settings > Modules then says "Modules are off, because Bifrost couldn't check
  whether another copy is running them. Quit any other copy, then open this one again." with the
  reason after it, and so does a module's panel.
- No program Bifrost starts gets the lock, so a Claude run, a git or a module host that's still
  going after a crash doesn't keep modules off at the next start. The file closes on exec, and each
  of the three ways Bifrost starts a program closes everything else it has open as well. A chat's
  start forks first, and that fork has the lock until its exec, normally a moment later.
- The lock is on the file that was there when it was taken and not on its name, so the file has to
  stay while Bifrost runs. If it's deleted, or the whole of `Modules` is, the next copy makes a new
  one and locks that. Nothing in Bifrost deletes it.
- Bifrost and Bifrost Dev have a support folder each, so both can run modules side by side. The
  settings and the layout have no lock and keep what the last copy saved. Neither holds what a
  module is allowed, but Developer mode is in the settings, and it's what lets a dev module run at
  all. So if you turn it off in one copy and then change any setting in the other, it's on again at
  the next start, and the dev modules run with what you'd allowed them.

## Modules/dev-modules.json

This file remembers the modules loaded from a folder in Developer mode, so they come back after a
restart and when Developer mode is turned on again (`DevModuleStore` in Heimdall). Only a build with
the module host ever opens it, and `docs/behaviour/modules.md` says what a module is and how
one loads.

- It holds `version` 1 and `modules`, the list in the order the modules were loaded. Each entry has
  the module's manifest as Load read it, the folder it came from, the SHA-256 of the `module.js`
  that Load or Reload read, and `sampleData`, whether the module uses sample data, which reads as
  false when it's missing.
- Each entry is read on its own, so one that doesn't decode or has a manifest that Load would
  refuse now doesn't cost you the others, and the log names it as `modules[<index>]`, with the id
  when the entry decoded. Bifrost holds an entry like that rather than dropping it (see "Entries
  Bifrost can't use" below). An entry saved before manifests had a version reads as version
  `0.0.0`, and the next Reload reads the real one. A file of another version opens with no modules,
  and one of a later version is copied to `dev-modules.v<version>.backup.json` once, before the
  first save over it.
- The `Modules` folder is made with the mode 0700, or set back to it, as the store opens. If that
  fails, the list still opens but is never saved, so the file can't land in a folder that others
  can list.
- The list saves through one save task, as the UI state does, and a quit waits for its last save.

### When a list can't be read

Heimdall keeps what you allowed a module and what it stored by its id alone, and a Load or an
install forgets both before it asks, as the id is free. When `dev-modules.json` or `installed.json`
opens empty over a file with something in it, Bifrost can't tell whether the id is free
(`ModuleListState`), and what it does depends on whether it will ever save over that file. The same
goes for a Reload whose folder now holds another id.

- A list Bifrost won't save over refuses all three before anything's asked or forgotten: either file
  when it or the `Modules` folder can't be read or made private, and `installed.json` when it's of
  another version or its `modules` isn't a list.
- A list it will save over can't refuse, or nothing could ever be added again: either file when it
  doesn't parse, and `dev-modules.json` when it's of another version or its `modules` isn't a list.
  There the module asks for everything afresh, but what the id has stored stays, even if you answer
  Don't allow. That lasts until Bifrost quits, as by then the file names only what's been added
  since.

### What never changes in these files

An older Bifrost can come back to any of these files, and there are two changes it can't meet
without losing something. So neither is ever made.

- The `version` of `heimdall.json`, `installed.json`, `dev-modules.json` and each module's
  `storage.json` stays 1. An older Bifrost opens a later version empty and saves its own over it,
  with only a backup that nothing reads again, or in the case of `installed.json` shows no modules
  at all. A new field does the job instead, at the top of the file, a record or an entry, as every
  Bifrost keeps the ones it doesn't know there.
- The format of a module's id never widens from 2 to 40 lower-case letters, digits and hyphens,
  starting with a letter. An older Bifrost drops an entry with any other id and deletes its folder.
  A new kind of name, such as one with an owner in it, goes in a new field beside the id.

### Entries Bifrost can't use

These rules hold for `dev-modules.json` and `installed.json` alike (`KeptEntries`), so going back to
an older Bifrost for a while loses nothing of what a later one wrote.

- An entry nothing has changed goes back exactly as it was read, down to the fields this Bifrost
  doesn't know. One that has changed, as an update or a Reload changes it, is written fresh with the
  unknown fields at its top still in it, but not those further down, so that's where a later
  Bifrost puts any new field.
- An entry that doesn't decode, or that Bifrost couldn't have written, is held. It's never one of
  the modules, so nothing can start it, and every save writes it back as it was, in its place. The
  manifest is checked as the file has it, so a key this Bifrost doesn't know is always noticed.
- A held entry keeps its id, so nothing else can be loaded or installed under it, and its whole
  folder under `installed` stays, along with what you allowed it and what it stored. It has a row in
  Settings > Modules with Remove, which needs only the id and takes the entry, the folder and the
  rest with it.
- When an id is there more than once, the first entry Bifrost can trust wins, and if it can't trust
  any the first is held. The others go at the next save, as does an entry with no id Load would
  take, and the log names each of them.
- An entry whose permission this Bifrost doesn't know is an ordinary one, as it can be read, and
  it's the start that refuses it.

## Modules/installed.json

This file is the record of every installed module, and every start of one trusts it to name the
folder that holds the module's files and the SHA-256 of both of them (`InstalledModuleStore` in
Heimdall). Saving it is what moves a module onto a new version, as the safe write swaps the whole
file at once, so a module is always on exactly the version the file names. Only a build with the
module host opens it, and it follows the rules of `dev-modules.json` above.

- It holds `version` 1 and `modules`, the list in the order the modules were installed. Each entry
  has the module's `id`, the `manifest` of its current version, its `source`
  (`{"kind": "github", "repo": "owner/name"}` or `{"kind": "folder", "path": "/abs/path"}`),
  `repoID`, `current` and `previous`, and `tags`, which maps each release tag you approved to the
  commit it pointed at then, the newest 100 by the versions they name.
- `repoID` is the GitHub repo's numeric id, which stays with the repo through a rename or a move, so
  a check can tell the repo the module came from apart from another that takes its name later. It's
  a whole number above 0 for a GitHub install and `null` for a folder install. A module installed
  before Bifrost kept it has none until its next check that passes (user decision, 2026-12-09).
- `current` and `previous` (or `null`) each give the `version`, its `tag` and `commit` (both `null`
  for a folder install), `manifestSha256` and `codeSha256`, the `folder`, and `installedAt` in
  whole milliseconds since 1970.
- Each entry is read on its own and checked as one Bifrost could have written, so one that doesn't
  decode, has an id that isn't its manifest's or one Load wouldn't take, has a manifest Load would
  refuse now, gives hashes or a folder name of the wrong shape, has a tag that doesn't name its
  version or a commit that isn't 40 lower-case hex, or has a `repoID` that doesn't fit its source is
  held, as "Entries Bifrost can't use" says, and the log names it as `modules[<index>]`. A
  `previous` that fails the same checks only costs the module its way back while this Bifrost runs:
  it stays in the file until an update or a going back replaces it, and the log names it as
  `modules[<index>].previous`. The repo goes through the install dialog's checks as it's read, and a
  folder path has to be absolute, so a hand-edited file can't point an update anywhere else.
- A file of another version, or with no version, opens with no modules and is never saved over,
  and so is a version 1 file whose `modules` isn't a list. An install then says "Bifrost couldn't
  save this module's files." before it asks anything, and the file and every folder under
  `installed` stay as they were. A save that named only this build's modules would let the next
  open's tidy take all the others, which is why there's no backup copy here as the other files
  have. A Load is refused too (see "When a list can't be read" above).
- A file that doesn't parse at all opens with no modules too, and its folders stay through that
  open, but it is saved over: it's copied to `installed.json.unreadable` before the first save,
  and the open after that save tidies away every folder the new record doesn't name.
- The list saves through one save task, and an install, an update or a going back only counts once
  the file holds its record. A quit waits for the last save.

## Modules/installed/\<id\>/

Each installed version has a folder of its own, `Modules/installed/<id>/<16 hex>/`, holding
`bifrost-module.json` and `module.js`. The name is the first 16 hex characters of the manifest's
SHA-256, and the manifest holds `codeSha256`, so the name stands for the pair, and a version folder
is never changed once it's written. A module keeps the folder of its installed version and of the
one before it, and an update deletes the folder of the version before that once the record that
drops it has saved.

- New files are written into `Modules/installed/<id>/.staging-<UUID>/`, synced, read back and
  hashed, then renamed into place, and the folder above is synced too. `installed` and a module's
  own folder are each synced into the folder above when they're first made, so the record never
  names a folder that isn't on disk. A folder already at that name with the same files is kept,
  and one whose files differ is swapped for the new one in a single rename.
- Folders are 0700 and files 0600, set on the open folder or file so the umask can't change them.
  `installed`, each module's folder and everything in them are opened without following a link, so
  a link in place of any of them is refused for a write, and deleted as a link, never followed.
- When the store opens, anything under `installed` that the record doesn't name as a current or
  previous version goes: a staging folder or a finished version that a crash left before its record
  saved, the version a crash left behind after it, and a stray file or folder. This only runs when
  the record can be trusted to be complete, which means the file is missing or is a version 1 file
  whose list decoded, so a file that doesn't parse or one a later Bifrost wrote leaves every folder
  where it is. A held entry keeps its whole folder for as long as the file has it, and a `previous`
  Bifrost can't read keeps its own, so a later Bifrost's module isn't lost to an older one.
- Remove deletes the module's folder once the record without it has saved.

## Modules/heimdall.json

This file is Heimdall's own record of each module, apart from the list of folders. It holds what you
allowed each module, the settings of each of those permissions, such as the Slack channels you chose
for `slack-read`, how many jobs the module has started today, the sessions Discuss started, and the
daily cap on every module's jobs together with how many they've started today. Only a build with the
module host opens it (`HeimdallStore`), and it follows the rules of `dev-modules.json` above.

- It holds `version` 1, `modules`, a record for each module id, `discussSessions`, the ids of the
  sessions Discuss started, oldest first, which the module's session list leaves out, and
  `dailyCapInAll` and `jobsInAll`, described below. Each record has `grants` (`allowed` and
  `removed`, each a sorted list of permission ids), `settings`, `jobDay` (a `yyyy-MM-dd` date in the
  Mac's time zone, or `null`) and `jobsToday`, which is a count and not something you allowed, so it
  isn't one of the settings.
- `settings` holds what each permission may reach, under the permission's id:

  ```json
  "settings": {
    "llm-jobs": {"dailyCap": 5, "model": null, "suggests": {"dailyCap": 20, "model": "opus"}},
    "open-links": {"hosts": ["example.com"]},
    "slack-read": {"workspaces": {"T0123ABCD": ["C0123ABCD"]}}
  }
  ```

  For `llm-jobs`, `suggests` is `null`, or the manifest's `model` and `dailyCap` as you last allowed
  them, either left out when the manifest left it out, `model` is `""` for the default, or `opus`,
  `sonnet` or `haiku`, and `null` when you haven't picked, and `dailyCap` is `null` or 1 to 500. For
  `open-links`, `hosts` is `null` until you allow it, and then the hosts you allowed with it, up to
  10, or `[]` for one whose every link asks. A host only counts while the manifest still names it.
  For `slack-read`, `workspaces` has the channels you chose in each Slack workspace, up to 20, under
  its team's id. They're all ids, never a name, and a workspace with none left has no entry. The
  other permissions are only on or off, so they have no entry.
- A channel's id only names one within its workspace, so only the list of the workspace Bifrost is
  connected to counts, and the others wait for theirs (`HeimdallCore.channels(of:)`, which nothing
  that reads, lists or links to a channel goes round). Unticking a channel in one workspace leaves
  the same id alone in another. Bifrost Dev builds from before that kept `channels` with no
  workspace. Nothing says whose those were, so they read as none, they're gone with the record's
  next save, and you choose again with Choose channels….
- A permission's settings go wherever the permission goes. They're kept while it's in `allowed` or
  `removed`, so a switch you turn off and on again finds them as they were, and they're dropped once
  it's in neither, as after an update that no longer asks for it. That holds for a permission only a
  later Bifrost has too: its settings are kept exactly as they came while its id is listed, and go
  when it does, so they can't come back with an Allow that never showed them. The one thing that can
  outlive its permission is a daily cap you picked, when the record had no stamp (below), as it only
  ever makes the next Allow give less.
- An Allow that gives a permission afresh, or turns it back on, only gives what its ask showed. So
  it leaves out whatever a later Bifrost keeps for that permission that this one can't show, a field
  inside its settings or the whole entry of a permission that has none here
  (`PermissionSettings.allowAfresh`). A permission that still stands keeps those, as one of them
  could be what narrows it. The Slack channels you'd picked do come back with the switch, on
  purpose, and Settings lists them under it, but if a later Bifrost had something of its own beside
  them they go too and you choose again, as this one can't tell what it said about them.
- `ModulePermission.setting`, in `ModuleRecord.swift`, says which permission has which settings, and
  it's the only place that does. Reading, writing, dropping, taking back and seeing that a module
  may do less than before all go through it, so a new permission doesn't compile until somebody has
  answered there.
- Bifrost Dev builds from before `settings` wrote `suggests`, `model`, `dailyCap`, `channels` and
  `hosts` loose at the top of the record. They're read from there when the record has no `settings`,
  and the first change to the record writes only the new shape. A record that has both was last
  changed by one of those builds, which can't see `settings`, so each setting is the narrower of the
  two: the hosts in both, the lower cap, and the model from `settings`. Loose `channels` have no
  workspace, so they're none, and beside `settings` they take the ones there with them. Going back
  to one of those builds and changing something there therefore costs a module its channels, which
  you'd pick again.
- `dailyCapInAll` is the cap on every module's jobs together that you set in Settings > Modules, 1
  to 1,000, or `null` for the standard 200. `jobsInAll` is `null` until the first job starts, then
  `{"day": "yyyy-MM-dd", "count": n}`, the jobs every module together has started on that day in the
  Mac's time zone, which counts as 0 on any other day but the one before, as the date can go back
  while you travel. It's kept apart from the records, so a Remove
  doesn't give a module's jobs back for the day. Both keys are always written, and each is read on
  its own: a cap Settings wouldn't take goes and reads as the standard cap, and a `jobsInAll`
  without a `yyyy-MM-dd` `day` and a whole `count` from 0 to 1,000,000 goes and reads as 1,000,000
  jobs today, so a count that can't be read holds every module's jobs back until tomorrow rather
  than starting again from nothing. The open writes that down straight away, so it never holds them
  back for longer than the day it was found. The log names either as `dailyCapInAll` or `jobsInAll`.
  A file from before the cap has neither key and reads as the standard cap with no jobs, with
  nothing logged.
- Each record and each session id is read on its own, and the log names one that can't be used as
  `modules.<id>` or `discussSessions[<index>]`. A record nothing has changed goes back exactly as it
  was read, and one that has changed keeps the fields this version doesn't know at its top, inside
  `grants` and inside a permission's settings, where a later Bifrost could narrow a permission.
  Nowhere else below the top is kept, so any other new field goes at the top of a record, or of an
  entry in `installed.json` or `dev-modules.json`, and never inside `suggests`, `source`, `current`
  or `previous`. A new field that says what a permission may reach goes in that permission's
  settings, as one at the top of the record would outlive the permission. Only `grants`
  that can't be read makes a record unreadable. It then allows the module nothing and stays in the
  file until the module gets a new one or is removed, while a record under an id Load wouldn't take
  goes.
- Any other field of a record this version can't use takes the strict end and never the generous
  one, so it can't cost you what you'd turned off. A daily cap over the range reads as the top of
  it, and one under it or of the wrong type as the bottom, in `suggests` too. A `jobsToday` or
  `jobDay` that can't be read counts as a cap that's reached today, as `jobsInAll` does, and `hosts`
  or a workspace's channels that can't be read are none. An entry in `settings` that isn't an object
  is read as the strictest there is for its permission, no channels, no hosts or a cap of 1, and
  when `settings` itself isn't one, so is every permission you've answered about. `null` isn't an
  object either, so only a missing entry reads as nothing picked. Damage to the whole of `settings`
  takes the entries of permissions this version doesn't know with it. Their grants stay, and the
  first save here writes no entry for them, so a later Bifrost finds missing settings there rather
  than bad ones. That's left as it is, as Bifrost never writes a file like that. The file keeps the
  record as it was until something in it changes, so a later Bifrost with a wider range finds its
  own number again. Only the count is put right straight away: the open saves it as the cap reached
  that day, as with no job able to start nothing else might, and every launch would hold the
  module's jobs back again.
- A permission id this version doesn't know gives the module nothing here and stays in its list,
  after the known ones, so what you answered on a later Bifrost still stands once you're back on it.
  An Allow keeps only the ones the manifest still asks for. An id in both lists counts as removed. A
  model this version doesn't know reads as not picked, or in `suggests` as the default model, so at
  worst the next Reload asks again. A workspace that isn't a team's id, a channel whose id Bifrost
  wouldn't let a module read, a host Heimdall wouldn't take from a manifest, a repeat and anything
  past the caps are dropped, so a hand-edited file can't widen what a module reaches.
- The count starts again from 0 on a new day, and the list of Discuss sessions keeps the newest
  1,000 ids, which is 500 starts, as each start records its short id and its row id. A file of
  another version opens empty, one of a later version is copied to `heimdall.v<version>.backup.json`
  once before the first save over it, and a file that doesn't parse is copied to
  `heimdall.json.unreadable` first.
- A write that fails is tried again until it saves, and once more at a quit. A quit also waits for
  the save of anything you change while it's waiting, within the 2 seconds all its saves share.
- Remove deletes the module's record, and everything Bifrost kept for it, so loading or installing
  it again asks again. The records are kept by module id, so an update or a going back keeps what
  you allowed, and an install first forgets anything a Remove that didn't finish left under its id.

## module-grants/\<id\>

A full disk refuses to save `heimdall.json`, and the old file would then still allow something
you'd just turned off. Deleting a file usually still works on a full disk, so each module with
anything allowed, or with settings kept for a permission you've turned off, has a stamp, an empty
file at `module-grants/<id>` in the support folder, and a record only counts for either while its
stamp is there (`GrantStamps`, `ModuleRecord.needsStamp`).

- When the store opens, a record that allows something with no stamp keeps what you turned off, but
  allows nothing until you allow it again, which the module's next start asks you ("What a module's
  start asks" in `docs/behaviour/modules.md`). That Allow never gives anything the ask didn't show,
  so the settings of every permission go as well, those of a switch that's off included, as the file
  may be older than the last thing you took away. You pick your Slack channels again, and the hosts,
  the model and the job suggestion come from what the ask shows. Only a daily cap you'd picked
  stays, and the Allow drops that too when it's higher than the one the ask shows. Only a plain file
  counts as a stamp, and stamps that can't be read count as none.
- A module with everything turned off keeps its permissions' settings for when you turn one back on,
  so it needs a stamp as well. Without one those settings go the same way, a later Bifrost's among
  them, and turning `slack-read` back on brings the channel picker up. Your answers still stand, so
  its next start doesn't ask. Otherwise a channel you'd taken away could come back: with
  `slack-read` turned on and a channel unticked while the disk's full, the file still has it off
  with the old channels.
- Bifrost Dev builds from before that kept no stamp for a module with everything off, so the first
  open after one drops those modules' channels, hosts and models, once, and keeps their daily caps
  and answers. A module with anything allowed already has its stamp and loses nothing. Going back
  to one of those builds and changing such a module there costs it the same again.
- Taking anything away deletes the stamp first and saves the record after, in that order. That
  covers a permission's switch, a Slack channel you untick, a host, a lower daily cap or another
  model while `llm-jobs` is on, a Remove and a permission an update or a Reload no longer asks for,
  as `HeimdallStore` works out for itself that the module may do less than before. Any change of
  model counts, as Bifrost doesn't say that one costs less than another. The stamp only comes back
  once a write that has the change in it has landed, and an older write that lands meanwhile doesn't
  count.
- A permission you switch off in the approval of an update or a Go back is taken away as you answer,
  before the new version is saved, so it stays off when that save fails and the module stays on the
  version it was on.
- A stamp only vouches for a record this Bifrost read or wrote. When the stamps or `heimdall.json`
  can't be read at the open, or the record can't, an old stamp may still be there, so the first
  answer about the module deletes it whatever the answer is, and it's made again once that answer's
  saved. When the file itself can't be read nothing is saved at all, so the module asks again at the
  next open rather than having what the file said back.
- An Allow saves the record first and makes the stamp after, so in one running Bifrost a stamp is
  only made for what's been saved. That goes for a change made as Bifrost quits too, which only gets
  its stamp from its own save.
- So a write that fails, a crash or a quit between the two leaves the module with nothing allowed
  after a restart, and the most it costs you is allowing the rest of it again.
- While a change like that isn't saved, the permission's row in Settings > Modules says so, the
  Event log has a line, and Health shows the failed save. When the old stamp can't be deleted, or
  the disk can't be made to keep that it was, both say the change may be undone after a restart. If
  the store never saw what was taken, because it couldn't read the file, the rows of every
  permission you've answered about say it.
- When Bifrost couldn't read `heimdall.json`, nothing is saved for as long as it runs. Then there's
  no later try to promise, so the row and the Event log say the change applies until Bifrost quits
  and the module asks again after that. If the old stamp won't go either, they say the change may be
  undone, as above, and so does the row of the cap for all modules, but none of them says that
  Bifrost is still trying. A first copy that couldn't be made isn't like that, as each retry tries
  the copy again ("Loading a file", above).
- A power cut can undo whatever the disk hasn't been made to keep, so two things are synced. The
  `module-grants` folder is, as soon as a stamp's deleted, off the main actor and whether or not the
  save works, which takes about 3 ms. And the save doesn't count until the `Modules` folder is ("The
  safe write", above), so on a volume that can sync a folder, the disk is asked to keep the file
  before the stamp is made. Without the first, a stamp that had just been deleted was still there on
  a copy of the disk made 15 seconds later, when no save had gone through. Making a stamp isn't
  synced, as losing one only means you're asked again.
- A sync of a deleted stamp that fails is tried again with each retry of the save, and once more at
  a quit, which waits for it. When `heimdall.json` couldn't be read there's no save to retry, so
  only the quit does. A save that lands settles it, as the file is right by then.

These aren't the same thing, and each leaves something else behind. When Bifrost itself crashes,
whatever the file system already has is still there, so a deleted stamp stays deleted. When the file
system refuses a write or a delete, Bifrost knows and can say so. When the power goes, only what the
disk has been made to keep is sure to be there. And once a write is finished and synced, Bifrost
takes the disk's word for it.

What's left, and why:

| What can happen | Which kind |
| --- | --- |
| The power goes within a few milliseconds of what you took away, before the first sync is done, and it's on again after the restart. | Power loss. Until the sync has finished the change may not be on the disk. |
| The power goes while neither the save nor the sync of the deleted stamp has worked, which the row says. After a quit like that nothing asks the disk again until the module's next change. | Power loss, on a disk that's already refusing. |
| The support folder refuses the delete as well as the write until Bifrost quits, as when it's read-only or the disk is failing, so the old file and its stamp are both still there. The row says so from the moment it happens. | The file system refusing. Bifrost keeps trying, or tries once more at the quit when it couldn't read the file, but has nowhere else it writes this. |
| A disk says it has kept something when it hasn't, or something other than Bifrost puts an older copy of the support folder back, such as a restored backup. | Bifrost can't detect it. It relies on what the disk reports. |
| A build from before `Modules/.lock` runs beside this one on the same support folder, and either brings back what you took away in the other. | This build can't stop it, as the older one never looks for the lock. Quit the older one. |
| Somebody deletes `Modules/.lock`, or the whole of `Modules`, while Bifrost runs, and then opens a second copy, which locks a file of its own. Either can then bring back what you took away in the other. | Not something Bifrost does itself, and it doesn't look for it. Quit both copies and open one. |
| You turn Developer mode off in one copy and change a setting in the other, and it's on again after the restart. | A choice. The settings have no lock, and a dev module still only gets what you allowed it. |
| The power goes, or Bifrost crashes, after a save and before its stamp is made or kept, so the module asks again and you pick its channels again. | A choice. It's the safe way round, and syncing the stamp as well would only spare you the ask. |
| A cap or a model you change while `llm-jobs` is off, on a disk that refuses it, is the old one after a restart. | A choice. Turning `llm-jobs` on shows the cap and the model it gives, and never gives more. |
| The cap for all modules, on a disk that refuses it, is the old one after a restart. | A choice. It isn't what any one module may do, no stamp stands for it, and its row says it isn't saved. |

## Modules/data/\<id\>/storage.json

A module's own storage (`ModuleStorage`) is one file for each module, with `version` 1 and
`values`, an object of the module's keys and their JSON values. It's written as compact JSON, with
none of the indent of the other stores, so the bytes on disk are the bytes the 1 MiB cap counts, and
a rewrite after a smaller value is smaller too. That makes the file less readable by hand.

- The folder is made with the mode 0700 at the first write and not before, the file gets 0600, and
  a change waits a second for each 64 KiB the write takes (at least one and at most 16) before it
  reaches the disk with the newest values, so a full storage isn't rewritten every second. A write
  that fails is tried again after 16 seconds.
- A file that can't be read gives the module nothing and refuses its saves, and the module's next
  call reads it again.
- There's one storage for each module for as long as Bifrost runs, so a Reload never has two
  writers on one file. Remove closes it and deletes the folder, and so does Clear data in the offer
  Heimdall makes once a module loses Slack, after which the module's next call opens a new, empty
  storage (`docs/behaviour/modules.md`, "Clearing what a module stored").
- A value with no JSON form in a file keeps a copy of it before the first save, as the other
  stores do, and a later version's file opens empty and keeps its unknown fields.

## The module job folders

A module job runs in an empty folder of its own, `<temporary folder>/bifrost-module-jobs/<support
folder name>-<hash>/<module id>/`, made with the mode 0700 and emptied before and after each run, so
the CLI never has a file of yours or of an earlier job to read. The name holds a short hash of the
support folder's path, so Bifrost Dev, Bifrost and a test home never share one and never empty each
other's. Bifrost empties the whole folder when it starts and a module's own when the module is
removed. These folders, `Modules/`, each dev module's own folder and each folder a module was
installed from are the places Discuss won't start a session in (`docs/behaviour/modules.md`).

## slack.json

This file says which Slack workspace Bifrost is connected to, and which Slack app it signs in
through (`SlackConnectionFile` in Heimdall). It never holds a token, which only the keychain item
below does, or anything a module read. Only a build with the module host has one, and a Bifrost
with no connection in it never reads the keychain.

- It holds `version` 1, `connection` and `ownClientID`, each always written, an empty one as
  `null`.
  `connection` is `null`, or the workspace as it was when you connected: `teamID`, `teamName`,
  `teamURL` (its `https://….slack.com/` address), `userID` (your own Slack user id), `clientID` (the
  app the connection was made with, `null` for Bifrost's own) and `connectedAt` in whole
  milliseconds since 1970. `ownClientID` is `null`, or the client ID of your own Slack app, which
  stays whether or not Slack's connected.
- Two more keys are only there when they're needed. `disconnecting` is `true` from just before the
  first revoke of a Disconnect until the workspace is forgotten, so a start that finds it isn't
  connected and finishes the Disconnect. `signedOut` is the workspace Slack signed Bifrost out of,
  in the form of `connection`, until you connect again or disconnect, and only keeps Settings
  saying so.
- A file that's missing or doesn't parse, or a connection whose team or user id isn't of Slack's
  form, reads as no connection. A `teamURL` that isn't `https://<name>.slack.com/` reads as empty,
  which only stops links to Slack messages, and a client ID Bifrost wouldn't take from the field,
  or Bifrost's own, reads as none, so a hand-edited file can't widen anything. Settings cleans the
  workspace's name before it shows it.
- It's written whole with the mode 0600, off the main actor: at a connect once the tokens are in
  the keychain, at a Disconnect or a sign-out once they've gone, and when you change the app.

## Slack's keychain item

Slack's two tokens live in one generic password item with the account `tokens`, as compact JSON of
the access token, its expiry (`expiresAt`, in whole milliseconds), the refresh token and the
workspace's `teamID` (`SystemKeychain`). Its service is the app's bundle id and `.slack`, so
Bifrost and Bifrost Dev each have their own, and an app with a test home adds `.test-` and the
first 12 hex characters of the SHA-256 of the test home's path, so a test copy never touches the
real item (`SecretService`).

- The Release app keeps it in the data protection keychain, readable only while the Mac is
  unlocked, never synchronised and never moved to another Mac, under the first access group of its
  `keychain-access-groups` entitlement. When the keychain refuses that, it falls back to the login
  keychain with one Event log line a launch, "Slack: the keychain wouldn't keep Bifrost's sign-in
  in its own item, so it's in your login keychain instead.", reads look in both, and a Disconnect
  clears both.
- Bifrost Dev, which is signed ad hoc and can't have that entitlement, only uses the login keychain.
- Only `SystemKeychain.swift` may import Security, and only the shell's Slack parts and the Release
  workflow's keychain check may make a `SystemKeychain`, which `scripts/check_forbidden.py` holds,
  so no test can reach a real item. Tests keep tokens in memory instead.

## The folders in your home

Some of Bifrost's state lives outside its support folder, where Claude Code can see it.
`SharedClaudeState` (in `BifrostFoundation/Model/SharedClaudeState.swift`) holds those paths for one
home, so every part of the app finds them in the same place, and a test home can never lead to a
real one:

| Path | What it's for |
| --- | --- |
| `<home>/.bifrost/live.sock` | The socket that the Live details mod sends its lines to |
| `<home>/.bifrost/mod` | The folder of the mod |
| `<home>/.bifrost/skills` | The folder that the skills plugin reads |
| `<home>/.bifrost/reviews` | The state, the clones and the worktrees of Reviews |
| `<home>/.bifrost/daily-update` | The settings and the drafts of the Daily update |
| `<home>/.bifrost/handovers` | The hand-over notes of the sessions |

- The names have to stay as they are. Claude Code keeps its trust in `~/.claude.json` by the path of
  each review clone, and the `bifrost-daily-update` skill reads
  `~/.bifrost/daily-update/settings.json`, so another folder would break both.
- The home is `StartPlan.sharedHome`. With a test home, that's the test home, so no test reaches a
  real path. Bifrost Dev uses the same folders as the release app, so the Reviews state and the
  Daily update state each have a lock.
- Only the start files in `BifrostApp/Services` (`AppServices`, `StartPlan` and `SystemPathCheck`)
  and the tests can make a `SharedClaudeState`, which the forbidden rule `shared-state` holds.
  Everything else gets the paths from `AppServices.sharedState`.
- It only holds paths: it reads no file and makes no folder. None of them is in
  `Library/Application Support`, so the app's own files can't end up there by accident.
