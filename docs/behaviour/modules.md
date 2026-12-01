# Modules: behaviour

A module is an add-on panel that someone writes in JavaScript: a manifest, `bifrost-module.json`,
and one bundled script, `module.js`, that draws one or more panels with Bifrost's own building
blocks. Bifrost runs each module in a process of its own, the module host, which is sandboxed so
the module can't read your files, reach the network or start a program, and it draws the module's
panels itself, so they look and behave like any other panel. Heimdall is the part of Bifrost that
sits between a module and everything else: it starts and watches the host, checks everything the
module sends before any of it reaches the screen, and passes your clicks and typing back.

For now a module can only come from a folder on your own Mac while you build it, and only in
Bifrost Dev, behind a switch that's off by default. This page covers that switch, loading a module,
how its panels run and what they say when something goes wrong, and the caps Heimdall keeps. The
explainer page `docs/explainers/heimdall.html` shows how the pieces fit together, and Settings >
Modules has its own section in `docs/behaviour/settings.md`.

The code is in `Heimdall`: the rules in `Model` (the manifest, the shadow tree, the block schemas,
the caps and the notices), the runtime, the dev module store and the folder reads in `Services`,
and the hub, the mirror tree, the frame clock and the building block views in `UI`. The host itself
is the `bifrost-module-host` product (`BifrostModuleHost`), and the protocol, the sandbox profile,
the self-test and the exit codes it shares with Heimdall are in `BifrostModuleHostCore`.
`CleanSpawn` and `ProcessChannel` in `BifrostFoundation` start the host and talk to it
(`docs/behaviour/process.md`). The check app in `tools/module-host-check` runs the real host the way
Heimdall does, since the test sandbox can't run one, and its test module is the one the hands-on
tests load.

## Where a module can run

Nothing runs unless Bifrost has a module host and Developer mode is on, and every start checks both
again.

- Only Bifrost Dev can have a host. `scripts/build-module-host.sh` builds it into
  `.build/module-host/bifrost-module-host` and signs it ad hoc with the hardened runtime, and
  Bifrost Dev finds it through the `BifrostModuleHost` key of `Config/Debug-Info.plist`, as long as
  that's an absolute path to a file it can run and not a link (`ModuleHostPath`). It looks once, as
  it starts, so a host built while Bifrost Dev runs needs a restart.
- The Release app has no host and no module UI. Settings > Modules shows its later-build text there,
  and Bifrost never opens or creates the list of modules described below.
- Developer mode is a check box in Settings > Modules, stored as `developerMode` in settings.json
  and off by default.

## Developer mode

Turning Developer mode on lists the modules loaded from a folder, starts any of them with a panel
open, and checks that each module's folder is still there. Turning it off stops every one of those
modules and closes its panels, but Bifrost keeps the list of folders, so they come back when you
turn it on again (user decision, 2026-11-30).

The settings open in the background as Bifrost starts, so a module panel in a saved layout can
exist before Bifrost knows whether Developer mode is on. Until it does, the panel shows nothing at
all, so it never says for a moment that its module isn't loaded, and once it knows, the module
starts or the panel says why it can't. Developer mode being off at that point leaves the panel open
with its "isn't loaded" notice. If Bifrost stops first, the hub counts Developer mode as off.

## Loading a module from a folder

"Load from folder…" in Settings > Modules asks for a folder that holds `bifrost-module.json` and
`module.js`. The folder is untrusted, so Bifrost reads both files with a cap and never runs
anything from it: `module.js` only ever goes to the sandboxed host. Both files come from the one
open folder, so they can't come from two places if the folder moves halfway through.

The manifest needs these keys, and 1A reads no others, so a `version` or any other key is ignored:

- `framework`: the whole number 1. A higher number is newer than this Bifrost can run, and a lower
  one, a missing one or one that isn't a whole number counts as older.
- `id`: 2 to 40 lower-case letters, digits and hyphens, starting with a letter.
- `name`: 1 to 40 characters on one line, with no hidden characters.
- `panels`: one to eight panels, each with an `id` of 1 to 30 lower-case letters, digits and
  hyphens, which no other panel of the module has, and a `title` of 1 to 40 characters with no
  hidden characters.

The framework goes first, so a module built for another version hears that rather than something
about a key whose shape has moved on. The file has to be one JSON object that nests no more than
16 levels deep and is no bigger than 1 MiB, as no manifest comes close to that.

`module.js` has to be a plain file of at most 4 MiB that isn't empty and is UTF-8 text. A FIFO or
anything else that isn't a plain file is refused as unreadable without waiting on it, and a file
over the cap is refused before it's read in. Load records the SHA-256 of the code it read, and
every later start checks the file against it.

A folder Bifrost won't load leaves the list as it was, and Settings shows the reason under the
button (`LoadRefusal` and `ManifestRefusal`):

| Refused | Text |
| --- | --- |
| No manifest | That folder has no bifrost-module.json. |
| No code | That folder has no module.js. |
| Manifest isn't JSON, too deep or too big | bifrost-module.json isn't valid JSON. |
| Bad id | bifrost-module.json needs an id of 2 to 40 lower-case letters, digits and hyphens, starting with a letter. |
| Bad name | bifrost-module.json needs a name of 1 to 40 characters, with no hidden characters. |
| Bad panels | bifrost-module.json needs one to eight panels, each with its own id of 1 to 30 lower-case letters, digits and hyphens, and a title of 1 to 40 characters. |
| Newer framework | This module needs a newer version of Bifrost. |
| Older framework | This module was built for an older version of Bifrost. |
| module.js over 4 MiB | module.js is bigger than 4 MB. |
| module.js isn't UTF-8 | module.js isn't UTF-8 text. |
| module.js is empty | module.js is empty. |
| Another loaded module has the id | A module with the id \<id\> is already loaded. |
| The folder or a file can't be read | Bifrost couldn't read that folder. |
| The folder has gone | Bifrost couldn't find this module's folder. |

Modules join the list in the order they're loaded, and the list lives in `Modules/dev-modules.json`
in the support folder (`docs/behaviour/stores.md`).

## Reload and Remove

Reload reads the module's folder again and records the new code's hash, and if a panel of the
module is open, the module starts afresh with what's there now. A Reload that Bifrost refuses keeps
the module as it was: one that's running carries on and Settings shows the problem on its row, and
one that isn't shows the problem in its panels as well. A folder that now holds a module with
another id puts that module in the old one's place in the list, and the old module's panels close,
and so does a panel whose id the new manifest no longer names.

Remove takes the module off the list, stops it and closes its panels. A quit waits for the last
save of the list, along with Bifrost's other stores.

## A module's panels

A module draws each panel its manifest names as a `Panel` node under the root of its tree, and the
panel `module:<module id>:<panel id>` shows that node's blocks in one scrolling column, in Bifrost's
font and colours at the Interface scale. Open in Settings > Modules opens every panel of the module.

- A loaded module's panel takes its title from the manifest and shows a "Dev" badge after it. A
  panel of a module that isn't loaded is called "Module" and has no badge, as nothing says what it
  was (`docs/behaviour/windows.md`).
- The module starts with its first open panel and stops when its last one closes. It keeps running
  while any of its panels is open, whether that panel shows, sits in a minimised frame or waits in
  a back tab of a stack, but it only sends its screen to Bifrost while at least one of them shows,
  and none counts as showing while Bifrost's window is closed, minimised or hidden with the app.
  A window that's only covered still counts, so switching apps doesn't redraw every panel. A
  panel that shows again draws the module as it is now, from Heimdall's own copy of its tree, and
  a panel that's closed and opened again starts the module from nothing.
- Changes wait for the next frame to reach the screen. If frames stop coming while a module keeps
  sending, as they can for a covered window, at most 2 MiB of them wait, counted by the lines
  they came in, which is about 20 MB once they're read. Past that Heimdall drops them and the
  panels draw the module again from its own copy of the tree on the next frame, so Bifrost's
  memory doesn't grow while nothing is drawn.
- Each start reads `module.js` again and only runs it when it still matches the hash Load or Reload
  recorded, so code that's been rebuilt since never runs unseen. The host gets the code once, with
  your locale and time zone, as it has neither of its own.
- A new host has 5 s to say hello, and its hello carries the result of its sandbox self-test. If
  any descriptor besides its three pipes was open, or a file read, a network connection or a process
  start got through, the module never runs.
- The panel's host never takes the keyboard focus itself, and a block that does, such as a text
  field, sits in Bifrost's control zone like any other panel's field (`docs/behaviour/keys.md`).

### Events and text fields

A click or a choice goes back to the module as an event for the handler the module gave the block:
a Button's `onPress` with no value, a Segmented or Select's `onChange` with the option's value, a
TextField's `onChange` with its text and `onSubmit` with its text on Return. Events go in the order
they happened, and only while the module runs with no notice. One that can't go, because 64 lines
are already waiting for the host or the line would be over the host's cap, is dropped rather than
end the host.

A text field owns its text while it has the focus, so a slow round trip through the module can't
lose a key press or put two in the wrong order (`FieldValueRule`).

- Each edit goes to the module with the next number in the field's sequence, its seq, and the
  module sends back the last seq it saw as `valueSeq` along with any `value` it sets.
- A value from the module goes straight in when the field isn't focused. While it's focused, the
  value goes in only when its `valueSeq` is at least the seq of the last edit typed, and an older
  value is dropped. A missing `valueSeq` counts as 0.
- While an input method is composing, such as when you type Japanese, nothing goes either way. The
  edit waits until the composition ends, and so does a value from the module, which then gets its
  check again.
- The field never holds more than its `maxLength`, 2,000 unless the module says otherwise and never
  more than 10,000. An edit that would take it past, such as a long paste, is cut down to what
  fits, and the text around it stays.
- Undo and Redo in the Edit menu work on the field's own history, and the module hears about the
  text they put back like any other edit.

### Notices

When a module isn't running as it should, its panels say so across the top, with a button when one
would help. Whatever the module last drew stays underneath, dimmed and with its clicks and typing
off, and a field that had the focus gives it up. A module that never got going has nothing to show
there.

| Notice | When | Button |
| --- | --- | --- |
| This module was paused because it sent more changes than Bifrost allows. | Heimdall refused a batch of changes, so it stopped the host | Resume |
| This module was stopped because it kept sending more changes than Bifrost allows. Close its panel and open it again to restart it. | A second pause within 2 minutes of a Resume | None |
| This module stopped unexpectedly. | The host crashed, ended by itself or broke the protocol | Reload |
| This module was stopped because it used too much memory. | The host's footprint went over 256 MB | Reload |
| This module stopped responding, so Bifrost stopped it. | Five pings in a row got no answer | Reload |
| This module's code has changed since it was loaded. | `module.js` doesn't match the hash Load or Reload recorded | Reload |
| This module couldn't start. | The folder couldn't be read, the host didn't start or gave no hello in time, its hello was wrong, its JavaScript engine didn't start, or the code was too big to send | Reload |
| Bifrost couldn't start this module safely, so it didn't run it. | The host's sandbox didn't turn on, or its self-test found a way out | Reload |
| This module isn't loaded. Load it again from Settings > Modules. | A panel restored from a saved layout whose module isn't in the list, or with Developer mode off | None |
| Bifrost couldn't find this module's folder. | A start or a Reload found the folder gone | Reload |

A pause always means a fresh host, because a module whose batch was refused no longer agrees with
Heimdall's copy of its tree, so every later batch would be refused too. Resume starts that fresh
host, and the module draws itself again from the start. A notice stays until Resume or Reload, or
until every panel of the module closes.

### The log

Each line a module logs reaches the Event log with the module's id in front, such as
`ideas: ...`, cut to 4 KiB and cleaned of anything that could change how the line reads. A module
can log 100 lines at once and then 20 a second, and the lines over that are counted, with "Dropped
3 log lines because the module sent them too fast." (or "Dropped 1 log line because the module
sent it too fast.") going in at most once a second and once more when the module stops. When a
host ends badly, the last 8 KiB of what it wrote to stderr goes to the log as well.

When a module stops for a reason its notice can't spell out, the log says which, with a short code
for whoever wrote the module:

| Why | Line after the module's id |
| --- | --- |
| Heimdall refused a batch | Paused because Bifrost refused a change it sent: \<code\>. |
| The host broke the protocol, or refused a line from Bifrost | Stopped because of a protocol error: \<code\>. |
| The host never got going | Couldn't start: \<detail\>. |

A refusal's code names what was wrong and where, such as `unknown-block Foo` or `bad-prop onClick
on 12`, with any name from the module cleaned of hidden characters and cut short, to about 64
characters. A crash, a memory kill and a hang have no code to add, so they show only their notice,
and a crash's stderr goes to the log as above.

Bifrost kills every module host as it quits, once its last saves are done (2 s at most), so no
module process outlives it.

## Caps

Heimdall keeps every module to these (`ModuleLimits.standard` in Heimdall, `HostLimits` in
`BifrostModuleHostCore`). A text cap counts UTF-16 units rather than characters, as that's what
bounds the bytes once the text is on a line, and one character can carry any number of combining
marks.

| Cap | Value |
| --- | --- |
| Nodes in a module's tree, text nodes included | 5,000 |
| How deep the tree goes, with the root at 0 | 24 |
| Changes (ops) in one batch | 20,000 |
| Change rate | A bucket of 20,000 ops that refills at 5,000 a second, where a batch costs at least 1 |
| Long text: text nodes and an EmptyState's detail | 8,000 units, line feeds and tabs allowed |
| Short text: labels, titles and option values | 200 units on one line |
| A text field's value | 10,000 units |
| A text field's `maxLength` | 2,000 by default, at most 10,000 |
| `module.js` | 4 MiB of UTF-8, not empty |
| The line that carries the code to the host | 8 MiB |
| Any other line to the host | 64 KiB |
| A line from the host | 1 MiB |
| JSON nesting on a line either way | 16 levels |
| Event lines waiting to go to the host | 64 |
| Lines the host has read but the module hasn't handled | 1,024, past which the host ends |
| Calls waiting for an answer | 32 |
| A call's args and name | 32 KiB of JSON and 64 characters |
| A log line | 4 KiB |
| Log lines | 100 at once, then 20 a second |
| Memory (the host's footprint) | 256 MB, read about every 250 ms |
| Pings | One a second, and five missed in a row stop the module |
| The hello | 5 s |
| A second pause after a Resume | Within 2 minutes stops the module |
| The host's stderr kept for the log | The last 8 KiB |
| Batches waiting for a frame | 2 MiB of the lines they came in (about 20 MB read), past which they're dropped and the panels draw again from a snapshot |
| `bifrost-module.json` | 1 MiB |

A module that goes over a tree or batch cap is paused, as is one that sends a line over 1 MiB, one
nested too deeply or one that isn't JSON. A line the host won't take ends the host instead, which
shows as a crash, though Heimdall checks its own lines against the host's caps first so that only a
host that's gone wrong meets one. The host keeps a module to the call caps itself: a 33rd call while
32 wait, or args over 32 KiB, gets a refusal such as `too-many-calls` straight from the host, and
Heimdall never hears of it. Every call that does reach Bifrost gets the refusal `not-available-yet`,
as there are no services for modules to call yet.

A Mac that sleeps, or App Nap holding Bifrost's timers, doesn't count against a module: a tick of
the watchdog that comes more than two pings late starts the count of missed pings again.
