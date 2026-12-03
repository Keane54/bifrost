# Modules: behaviour

A module is an add-on panel that someone writes in JavaScript: a manifest, `bifrost-module.json`,
and one bundled script, `module.js`, that draws one or more panels with Bifrost's own building
blocks. Bifrost runs each module in a process of its own, the module host, which is sandboxed so
the module can't read your files, reach the network or start a program, and it draws the module's
panels itself, so they look and behave like any other panel. Heimdall is the part of Bifrost that
sits between a module and everything else: it starts and watches the host, checks everything the
module sends before any of it reaches the screen, and passes your clicks and typing back.

For now a module can only come from a folder on your own Mac while you build it, and only in Bifrost
Dev, behind a switch that's off by default. This page covers that switch, loading a module, how its
panels run and what they say when something goes wrong, what a module can ask Bifrost for and the
permissions that guard it, and the caps Heimdall keeps. The explainer page
`docs/explainers/heimdall.html` shows how the pieces fit together, and Settings > Modules has its
own section in `docs/behaviour/settings.md`.

The code is in `Heimdall`: the rules in `Model` (the manifest, the permissions, the calls, the
shadow tree, the block schemas, the caps and the notices), the runtime, the call router, the core
that keeps each module's grants, storage and jobs, the stores and the folder reads in `Services`,
and the hub, Heimdall's panel, the mirror tree, the frame clock and the building block views in
`UI`. The host itself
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
turn it on again (user decision, 2026-11-30). It also answers every approval waiting in Heimdall's
panel No, a Load's included, and takes any Discuss request off it, and a permission you switch back
on in Settings while it's off asks nothing. A Load or a Reload that was still reading its folder
puts no approval up afterwards. You didn't deny anything, so a Reload whose approval it answers or
holds back keeps the module as it was without saying its permissions were denied.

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

The manifest needs these keys, and Bifrost reads two optional ones as well (below). It reads no
others, so a `version` or any other key is ignored:

- `framework`: the whole number 1. A higher number is newer than this Bifrost can run, and a lower
  one, a missing one or one that isn't a whole number counts as older.
- `id`: 2 to 40 lower-case letters, digits and hyphens, starting with a letter, and not `bifrost`
  or `heimdall`.
- `name`: 1 to 40 characters on one line, with no hidden characters, not blank, and not Bifrost or
  Heimdall in any case, so a notification or a heading can't pass for one of Bifrost's own. Both
  checks first take out every character that draws as nothing (white space, line breaks, format
  characters such as joiners, the blank braille pattern and the Hangul fillers), so "Bifrost" with
  one of them added is still refused, and a name, title or reason made only of them is blank.
- `panels`: one to eight panels, each with an `id` of 1 to 30 lower-case letters, digits and
  hyphens, which no other panel of the module has, and a `title` of 1 to 40 characters with no
  hidden characters that isn't blank.

No character in a name, a title or a reason can carry more than four combining marks, as a pile of
them hangs far enough below its line to paint over the next one, and real text doesn't stack that
many.

Two more keys are optional:

- `permissions`: a list of what the module asks for, each as `{"id": …, "reason": …}`, with a
  known id (see "Permissions"), the author's reason in 1 to 200 characters on one line with no
  hidden characters, not only spaces and no quote mark (`"`, `“`, `”`, `«` or `»`), as the approval
  shows it in quotes, and each id at most once. Leaving the list out asks for nothing.
  `llm-jobs-auto` needs `llm-jobs` in the same list.
- `suggests`: what the module would like for its module jobs, `{"model": …, "dailyCap": …}`, with
  either key left out. The model is `opus`, `sonnet` or `haiku`, and the cap a whole number from 1
  to 500. The approval shows both on `llm-jobs`, and Settings > Modules can override them.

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
| Bad id, or `bifrost` or `heimdall` | bifrost-module.json needs an id of 2 to 40 lower-case letters, digits and hyphens, starting with a letter. |
| Bad, blank or reserved name | bifrost-module.json needs a name of 1 to 40 characters, with no hidden characters. |
| Bad panels | bifrost-module.json needs one to eight panels, each with its own id of 1 to 30 lower-case letters, digits and hyphens, and a title of 1 to 40 characters. |
| Bad permissions or a repeated one, or a reason with a quote mark | bifrost-module.json needs each permission declared, with a known id, and a reason of 1-200 characters. llm-jobs-auto needs llm-jobs too. |
| A permission this version doesn't know | This module asks for a permission this version of Bifrost doesn't support: \<id\> |
| Bad suggestion | bifrost-module.json suggests only supports opus, sonnet or haiku models, with a daily cap from 1-500. |
| Newer framework | This module needs a newer version of Bifrost. |
| Older framework | This module was built for an older version of Bifrost. |
| module.js over 4 MiB | module.js is bigger than 4 MB. |
| module.js isn't UTF-8 | module.js isn't UTF-8 text. |
| module.js is empty | module.js is empty. |
| Another loaded module has the id | A module with the id \<id\> is already loaded. |
| The folder or a file can't be read | Bifrost couldn't read that folder. |
| You answered Don't allow when Load asked | This module didn't load, as its permissions were denied. |
| The folder has gone | Bifrost couldn't find this module's folder. |

A module that asks for no permissions starts at once. One that asks for at least one shows the
approval in Heimdall's panel first (see "Permissions and the approval"), and the module only joins
the list if you allow it.

Modules join the list in the order they're loaded, and the list lives in `Modules/dev-modules.json`
in the support folder (`docs/behaviour/stores.md`).

## Reload and Remove

Reload reads the module's folder again and records the new code's hash, and if a panel of the
module is open, the module starts afresh with what's there now. When the new manifest asks for
permissions you haven't answered yet, the approval shows first with the new ones marked, and
"Don't allow" there keeps the module as it was and says "This version asked for permissions you
denied, so the module wasn't reloaded." A manifest that now suggests a higher daily cap or another
model for its jobs asks for `llm-jobs` again in the same way, and the module's jobs keep the cap
and model you allowed until you allow the new ones. A Reload that Bifrost refuses keeps the module
as it was: one that's running carries on and Settings shows the problem on its row, and one that
isn't shows the problem in its panels as well. A folder that now holds a module with another id
puts that module in the old one's place in the list, and the old module's panels close, and so does
a panel whose id the new manifest no longer names.

Remove takes the module off the list, stops it and closes its panels, and Bifrost forgets
everything it kept for the module: its jobs end, what you allowed and its job settings go, its
storage and its job folder are deleted, and an approval or a Discuss request that was waiting for it
closes. Loading the same folder again asks again and starts the counter from 0. A quit waits for
the last save of the list, along with Bifrost's other stores.

## A module's panels

A module draws each panel its manifest names as a `Panel` node under the root of its tree, and the
panel `module:<module id>:<panel id>` shows that node's blocks in one scrolling column, in Bifrost's
font and colours at the Interface scale. Open in Settings > Modules opens every panel of the module.

- A loaded module's panel takes its title from the manifest and shows its tier ("Standard") and a
  "Dev" badge after it. A panel of a module that isn't loaded is called "Module" and has no
  badge, as nothing says what it was (`docs/behaviour/windows.md`).
- The title bar has a Refresh button for the module. It makes the module read its data again, as
  it hears a `refresh` signal while it runs, and it lets the module's waiting jobs start. While
  jobs are waiting it reads "Refresh · 2 waiting" in the strong text colour. A bar too narrow for it
  has Refresh in the Panel menu instead (`docs/behaviour/menu.md`).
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
| The host crashed | Stopped unexpectedly with exit code \<n\>. (or "with signal \<n\>.") |
| The host used too much memory | Stopped because it used \<n\> MB of memory. |
| The host stopped answering | Stopped because the module was not responding. |
| A module job failed | A module job failed: \<detail\>. |

A refusal's code names what was wrong and where, such as `unknown-block Foo` or `bad-prop onClick on
12`, with any name from the module cleaned of hidden characters and cut short, to about 64
characters. Two codes come from limits on the whole screen rather than one change: `too-much-text`
when the strings in the module's tree add up to more than 400,000 units, and `screen-backlog` when a
second backlog overflow comes within 5 seconds of the first. A crash, a memory kill and a hang have
no code to add, so they show only their notice, and a crash's stderr goes to the log as above.

Bifrost kills every module host as it quits, once its last saves are done (2 s at most), so no
module process outlives it.

## Permissions and the approval

Storage and a module's own panels need no permission. Everything else a module can ask Bifrost for
sits behind one, which the manifest asks for with a reason and you allow or don't. All of them are
Standard for now, and the title bar, the approval and Settings show a module's tier as a badge
(the highest tier it asks for, or Standard when it asks for nothing).

| Permission | What it lets the module do |
| --- | --- |
| `notify` | Show notifications |
| `read-sessions` | See your session list: names, states, folders and branches |
| `read-usage` | See your plan usage |
| `read-service-status` | See the service status Bifrost checks |
| `llm-jobs` | Send text to an AI model for short jobs. It can't use the web, files or tools. |
| `llm-jobs-auto` | Run module jobs without waiting for you to press Refresh |
| `discuss` | Suggest sessions for you to start |

A grant only counts while the manifest asks for it, you allowed it and you haven't turned it off,
and `llm-jobs-auto` also needs `llm-jobs`. Allow gives everything the manifest asks for apart from
what you turned off, and a permission you turned off stays off through Reloads. A grant the
manifest drops goes, so a later version that wants it back asks again.

The approval is the first thing in Heimdall's panel, which opens by itself (`HeimdallPanels` and
`ApprovalView`). It reads "Allow \<name\>?" with the module's id and folder under it, the tier
badge, the permissions it asks for each with the author's reason in quotes, and under `llm-jobs`
the cap and model its jobs would run with, such as "Up to 20 jobs a day, with Haiku." (a draft
text, with the standard cap and "the default model" for what the manifest leaves out), then the
list headed "What a module can never do": access secrets, use the network or read files on this
Mac, start, read, type into or change a session, change Bifrost's settings, skills, hooks or repo
trust, and give itself additional permissions. The buttons are Allow and Don't allow. The intro
line depends on why it shows:

| When | Intro | Marked "New" |
| --- | --- | --- |
| Load | It asks for these permissions. You can remove any of them later in Settings > Modules. | Nothing, as it's all new |
| Reload that asks for more | \<name\> now asks for more. The new permissions are marked. | The new ones, listed first |
| You turn a permission back on in Settings | You turned the marked permission back on in Settings, so it needs your Allow again. | That permission |

One approval shows at a time and the rest queue in order. Closing Heimdall's panel answers every
one of them No and cancels a Discuss request. Turning a permission off in Settings > Modules works
at once, and turning it back on shows an approval, so the switch only reads On once you've allowed
it.

## Calls

A module makes a call with `__bifrostCall(name, args)`, which the client library wraps as
`bifrost.sessions()`, `useModuleJob()` and so on, and gets a value back or an error with a stable
`code`. A module can't say who it is: Heimdall takes the module from the run that received the
call, never from the args. Heimdall checks every call in this order and refuses at the first
failure (`HeimdallRouter`): the call cap, that the module is still on, that Bifrost knows the call,
that you allowed its permission, the args and their caps, and the set or notification cap. The
host checks the line size and how many calls wait before any of that.

| Call | Needs | Args (only these keys) | Answer |
| --- | --- | --- | --- |
| `storage.get` | nothing | `key` | The value, or `null` |
| `storage.set` | nothing | `key`, `value` (`null` removes) | `null` |
| `notify` | `notify` | `title`, optional `body` | `null`, also when Notifications are off in Settings |
| `sessions.list` | `read-sessions` | none | Rows of `branch`, `folder`, `name`, `state` |
| `usage.get` | `read-usage` | none | `fiveHour`, `sevenDay`, `source`, `updatedAt`, or `null` |
| `serviceStatus.get` | `read-service-status` | none | A row for each service, with its incidents |
| `llm.job` | `llm-jobs` | `prompt`, optional `input`, optional `json` | `{text}`, or `{json}` for a JSON job |
| `discuss.request` | `discuss` | `title`, optional `cards` | `null` at once |

- The session list has at most 200 rows, newest activity first, and never a session Discuss
  started. `state` is `working`, `needs-you`, `error`, `idle` or `parked`, and `branch` can be
  `null`. The folder, the name and the branch go through the same cleaning as any text.
- Usage reads the account's values while they're fresh and the session's otherwise, as the Usage
  HUD does, with each window as `usedPercent` and `resetsAt`, and `source` says which. A window
  whose percent isn't a number is left out.
- Service status gives each service's `id`, `name`, `level`, `since`, `checkedAt` and its incidents
  (`impact`, `name`, `startedAt`, `status`), as the Service status panel last saw them. Times are
  whole milliseconds since 1970.
- A notification shows as "\<module name\>: \<title\>", and a click on it opens the module's
  first panel. With Notifications off in Settings nothing shows, but the call still answers `null`.
- The answer to every call but `storage.get` goes through the secret filter on the way out, so a
  token in a session name, a job's answer or anywhere else reaches the module as `***`. Every text
  and key in it is cleaned of hidden characters first, all but tab and LF, so a module that shows
  a session's name, a folder, a branch or a job's answer never pauses on one. Text you type into
  a module's own field isn't filtered, as a field exists to hand its text to the module (user
  decision, 2026-12-01).
- A title, a label, a card's text or a notification's body with a character that carries more
  than four combining marks is refused with `bad-input`, as the manifest's texts are.

A call Heimdall turns down gets one of these codes (`CallRefusal`), which an author can rely on:

| Code | Message |
| --- | --- |
| `module-off` | This module has been turned off or removed. |
| `not-allowed` | This module doesn't have the permission this call needs. |
| `unknown-call` | Bifrost doesn't know this call. |
| `bad-input` | This call's args aren't in the shape it needs. |
| `too-fast` | This module is making calls too quickly, so wait a moment and try again. |
| `storage-full` | This module's storage can't go over 1 MB. |
| `call-failed` | Bifrost couldn't finish this call, so try again later. |
| `job-cap-reached` | This module has used all its module jobs for today. |
| `job-cancelled` | This module job was cancelled before it finished. |
| `job-timed-out` | This module job took longer than 2 minutes, so Bifrost stopped it. |
| `job-failed` | This module job didn't give an answer. |
| `job-not-json` | This module job's answer wasn't one JSON value. |
| `discuss-open` | Bifrost is already showing a request, so wait until it's closed. |
| `discuss-too-soon` | Wait a moment before you ask again. |
| `not-available-yet` | Only a build with no call services gives this one, which no Bifrost Dev with a host does. |

The host's own refusals, `too-many-calls`, `call-too-large`, `bad-call` and `bad-answer`, stay as
they were, and Heimdall never hears of them.

### Storage

Each module has a small store of its own, which survives a Reload and a restart and goes when the
module's removed. Keys are 1 to 64 characters of `a-z`, `0-9`, `.`, `_` and `-`, the encoded values
add up to at most 1 MiB, and a change waits a second for each 64 KiB the values take, from one
second up to 16, before it reaches the disk, so a burst of sets writes once with the newest values
and a module that keeps setting a big value can't have its file rewritten every second. The wait
goes by the size the write takes, so values that grow while it runs make it wait longer. The file is
compact JSON, so the cap counts exactly the bytes on disk (`docs/behaviour/stores.md`). A set that
would go over the cap is refused with `storage-full` and changes nothing.

### Module jobs

`llm.job` runs a short job on the Claude Code CLI that Bifrost already found, with the model you
pick for the module. A job can't use tools, the web or any file, and nothing it does is saved: the
job runs in print mode with `--safe-mode`, no saved session, no slash commands, no tools, no MCP
servers, no settings files, no CLAUDE.md, no git details, no hooks, memory or skill shell
commands, every file read denied (`Read(//**)`), and a permission mode that turns down anything
it would ask about (`JobArgs`). `@path` mentions in the text are switched off as well. The text
goes in on stdin: "This is a Bifrost module job.", the prompt, the input in an `<input>` block
when there is one, and for a JSON job "Answer with only one JSON value and no other text." The
prompt and the input are cleaned and go through the secret filter first, as they leave the Mac, and
the answer is filtered on the way back. A JSON job whose answer isn't one JSON value, with or
without a fenced block around it, is `job-not-json`.

- **When it starts.** A job needs `llm-jobs` and room under the day's cap. It then waits for
  Refresh in the title bar, unless the module has `llm-jobs-auto`, and then for a place: one job
  for each module at a time and two in all. A free place goes to the module that started a job
  least recently, so two busy modules can't keep a third waiting. Permissions are read again while a
  job waits, so turning `llm-jobs` off ends it, and turning `llm-jobs-auto` on or off frees it or
  sends it back to wait for Refresh.
- **Caps.** The daily cap is 50 jobs unless the manifest suggests 1 to 500 and you allow it, or you
  set one in Settings > Modules, and a job counts once it starts, on the local day. A job waits at
  most 10 minutes for its turn and runs at most 2 minutes, with at most 1 MiB of output. The prompt
  takes up to 8,000 units and the input up to 24,000, and the host's 32 KiB cap on a call's args
  still comes first. Jobs run at utility priority.
- **Where it runs.** Each module has a job folder in a folder of its own in the per-user temporary
  folder, named after the support folder so Bifrost Dev and Bifrost never share one. It's emptied
  before and after every run, and all of them are emptied when Bifrost starts and when a module is
  removed.
- **When it stops.** A job ends when its module's last panel closes (user decision, 2026-12-01),
  when the module's removed, when Developer mode goes off and when Bifrost quits, and the CLI
  process goes with it, so none is left behind. A job that fails writes "A module job failed:
  \<detail\>." to the Event log, with the first line of what went wrong, masked and cut short, for
  example "the job stopped with code 1." or "the job's answer couldn't be read.". The module only
  gets `job-failed`.
- A job's model is the one you picked in Settings, then the manifest's suggestion as you last
  allowed it, then the Claude Code CLI's own default.

### Discuss

`discuss.request` and the `DiscussButton` block both ask Heimdall to show a request in its panel:
a title and up to eight cards, each with a label and a text the module wrote. The call answers
`null` at once, as the module only suggests, and doesn't hear what you do with it.

- The panel shows "\<name\> suggests a session", the module's title and cards in a dashed box
  under the line "From the module. These aren't sent with your prompt, so copy what you need.",
  each card with a Copy button that reads Copied once pressed, then your prompt, which always
  starts empty and is the only thing sent to the session, and the folder.
- Start session stays off until there's a prompt and a folder. Choose… picks the folder, and one
  that holds module data (`Modules/`, the module job folders and anything inside them) is refused
  with "Bifrost can't start a session in this folder because it contains module data. Choose
  another folder." So is each loaded module's own folder and anything inside it, as its author
  wrote it and a `CLAUDE.md`, settings or a hook there would steer the session. The check goes by
  the device and inode of each folder, so a link or a path through `..` can't get round it.
- The session starts with the default model and no permission mode, named "\<module name\>: " and
  the start of your prompt, and its chat opens as a New session's does. Bifrost remembers the ids
  of the sessions started this way, the newest 1,000 of them, which is 500 starts as each records
  two, the short id and the row id, and keeps them out of the module's session list.
- A start that ends with "Claude Code didn't give the new session an ID. Try again in a moment."
  (`startGaveNoId`) may still have brought a session up, as the CLI ended well but its id couldn't
  be read, so the request closes rather than inviting a second start.
- One request is open across all modules, and a second one is refused with `discuss-open`. After
  you cancel, that module waits 5 seconds (`discuss-too-soon`), and each cancel in a row doubles
  the wait, to 10 seconds, 20 and so on up to 5 minutes, so a module can't keep putting the same
  request back in front of you. Starting a session from one of its requests takes it back to 5
  seconds. A press of a DiscussButton skips the wait, as it's you asking.
- Turning off `discuss`, removing the module or turning off Developer mode takes its request off
  the panel without counting as a cancel.

The `DiscussButton` block takes `title` (1 to 80 characters on one line), `cards`, `label` and
`disabled`. It draws as a dialog button with a message icon that the module can't change and the
label, or "Discuss" when it gives none. A press builds the request from the block's own `title`
and `cards` and hands it straight to Heimdall, so the module never hears of it and can't fake one.
The button is off while the module shows a notice, after `discuss` is turned off and while the
module sets `disabled`.

### Heimdall's panel

Heimdall's panel (`heimdall` in the layout) holds one item at a time, an approval or a Discuss
request, and says "Nothing's waiting for you here." when you open it with nothing queued. It opens
by itself when something needs you and closes again once the last item has been answered. Everything
a module wrote in it is clipped to its own frame, so combining marks can't paint over the lines
around it, and the module's id and folder sit under each heading so a module can't pass itself off
as another or as Bifrost. Its frame has a purple top line and a purple border whenever it's the
active tab, and a purple glow instead of the cyan one only while it's on top
(`docs/behaviour/windows.md`).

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
| Calls per module | A bucket of 100 that refills at 100 a second, refused with `too-fast` past it |
| Storage sets per module | A bucket of 10 that refills at 10 a second |
| Notifications per module | A bucket of 10, with one back every 6 s |
| Storage | 1 MiB of encoded values, keys of 1 to 64 characters, a write waits 1 s for each 64 KiB, up to 16 s |
| A notification | A title of 1 to 80 units on one line, a body of up to 300 with LF allowed |
| A module job | A prompt of 1 to 8,000 units that isn't blank, an input of up to 24,000 |
| Module jobs | 50 a day unless set (1 to 500), 1 at a time for each module and 2 in all, 10 min to wait and 2 min to run, 1 MiB of output |
| A Discuss request | A title of 1 to 80 units, up to 8 cards of a label up to 40 and a text of 1 to 4,000, one open at a time, 5 s after a cancel, doubled for each cancel in a row up to 5 min |
| Discuss session ids remembered | The newest 1,000, two for each start |
| Combining marks | At most 4 on one character in a manifest's name, titles and reasons and a call's titles, labels, card texts and notification body |
| Text in the whole tree | 400,000 units across every string, text nodes and props |
| A second backlog overflow | Within 5 s of the first pauses the module |
| Batches waiting for a frame | 2 MiB of the lines they came in (about 20 MB read), past which they're dropped and the panels draw again from a snapshot |
| `bifrost-module.json` | 1 MiB |

A module that goes over a tree or batch cap is paused, as is one that sends a line over 1 MiB, one
nested too deeply or one that isn't JSON. A line the host won't take ends the host instead, which
shows as a crash, though Heimdall checks its own lines against the host's caps first so that only a
host that's gone wrong meets one. The host keeps a module to the call caps itself: a 33rd call while
32 wait, or args over 32 KiB, gets a refusal such as `too-many-calls` straight from the host, and
Heimdall never hears of it. Every other call reaches Heimdall's router (see "Calls").

A Mac that sleeps, or App Nap holding Bifrost's timers, doesn't count against a module: a tick of
the watchdog that comes more than two pings late starts the count of missed pings again.

## Known limits

These are known and left as they are for now.

- The list of sessions Discuss started, which the module's session list leaves out, lives in
  `heimdall.json`. If that file can't be read, Bifrost starts it afresh, and a module with
  `read-sessions` sees the sessions Discuss started before that again.
- A module job's CLI is a child of Bifrost, and Bifrost ends it when the job ends, but if Bifrost
  itself crashes mid-job nothing is left to end it, so it runs until it finishes or gives up on its
  own. Its folder is emptied the next time Bifrost starts.
- A job's answer has to fit the 64 KiB line Heimdall sends the host, so a bigger one reaches the
  module as `call-too-large`, the stand-in for an answer whose line the host wouldn't take, and the
  job still counts against the day's cap, as it ran.
- Discuss refuses a module's own folder and anything inside it, but not a folder above it. A
  session started above a module's folder can read that module's `CLAUDE.md` if it works on files
  there, as it would in any folder you pick.
