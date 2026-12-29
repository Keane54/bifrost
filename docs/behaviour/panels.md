# Session panels: behaviour

Besides the Overview, Bifrost has a few smaller panels that show what your sessions are doing. This
page covers the rules behind them. The Event log keeps its rules in `BifrostSessions/Model/Events/`
(`EventLog` and `LogView`), its state in `BifrostSessions/Services/Events/` (`EventLogModel` and
`EventBatcher`) and its panel in `BifrostSessions/UI/Events/`. What every part of Bifrost needs to
write to it is in `BifrostFoundation`: the record (`LogRecord`), the clean of each text
(`SafeLogText`) and the token mask (`TokenMask`). Show Info keeps its rules in
`BifrostWindows/Model/Info/` (`ShowInfo`) and its panel in `BifrostWindows/UI/Info/`
(`ShowInfoPanel` and `ShowInfoPanels`). The PR lookup that it uses lives in the sessions module:
`PRInfo` in `BifrostSessions/Model/Info/` and `PRLookup` in `BifrostSessions/Services/Info/`. The
Watchlist keeps its order rules in `BifrostSessions/Model/Watch/` (`WatchOrder`) and its panel in
`BifrostWindows/UI/Watch/` (`WatchlistPanel` and `WatchlistPanels`).

## The Event log

The Event log is a running list of what your sessions did, newest first. Each time a session
starts a turn, runs a tool, asks for permission or stops, Live details reports a state event, and
the log adds an entry for it. Bifrost adds its own lines too, such as the one that tells you macOS
didn't show a notification. What the sessions did lives in memory only, so that part starts empty
each time Bifrost starts. Bifrost's own lines and records stay for 14 days (see "On disk").

- The log keeps the newest 5,000 events. Bifrost's own lines and records have a list of their own
  with the newest 1,000, so a busy session with thousands of tool events never pushes out why
  something went wrong. The responses, the questions and the approvals have a list of 1,000 too, as
  a few busy sessions fill the first one in less than an hour. The panel shows the three together in
  the order they came. Each entry gets the next number of the log itself, not the number that the
  Live details mod gave its line.
- An event entry has the time of the event, the row ID of its session, the event's name (such as
  `PreToolUse`) and the tool, when the event has one. A turn that failed (`StopFailure`) is a
  record instead, and the next turn of that session that ends well closes it. Claude Code can say
  twice that one turn failed, once with the error and once without, and that's one row whichever
  comes first, as long as they're within 5 seconds of each other.
- The events come from the registry, which hands them out one at a time on a stream that has one
  reader: `EventLogModel.read` reads it in a single task, and nothing else does. While nobody reads
  the stream it holds the newest 1,000 events, so the first read can bring in events from a little
  earlier.
- What Bifrost adds is either a line, for something that went as it should, or a record, for
  something that didn't.

### Records

When something goes wrong, Bifrost writes a record rather than a line (`LogRecord`). It has:

- what Bifrost was doing, such as "Getting the code", and what it was about: a pull request, a
  session, a module, or nothing in particular.
- where it comes from: GitHub and pull request work, sessions and agents, modules, the Daily update,
  or Bifrost itself, which is everything else.
- how bad it is: Info, Warning or Error.
- whose it was. Either Bifrost couldn't do its own part, something it needs said no or didn't answer
  (GitHub, git, the network, the disk or macOS), the agent ended without what it was asked for,
  which says Huginn on a pull request, or one of your settings says no, in which case nothing is
  broken.
- what happened, why, what you can do about it and the setting it depends on, as far as Bifrost
  knows, and one line of detail as GitHub, git or macOS gave it.

The same thing going wrong again is one row, with how many times it happened and when it was first
and last. It moves to its last time and shows that time's detail. Another pull request or another
reason is a row of its own. Once the same work goes well, the row says when, and if it goes wrong
after that a new row starts. That holds after a restart too: the first save, read or round that
works closes what was still going wrong when Bifrost last quit, so Problems shows what's still
wrong. A few things are never tried again by themselves, such as an approval, so those rows stay red
until you do.

A record never holds chat, a prompt, code, or what somebody wrote on a pull request. What the agent
or its CLI printed when it failed can hold any of those, so that's only there while Bifrost runs
(see "On disk"). Besides the steps below, a home folder in a line or a record becomes `~`, and a
user name or password in a web address goes. What went as it should is still a plain line, with
where it comes from.

### What gets a record

| From | What went wrong |
| --- | --- |
| GitHub and pull requests | A refresh of GitHub, Reviews that couldn't be turned on, a clone that failed, reading a pull request before something is sent to it, an approval, a review or a delete of a draft that GitHub didn't take or that Bifrost can't be sure of, the same for a merge, an update of a branch, "Ready for review" and an edit or a delete of your own comment, a push of your changes, an explanation of code that failed, a read or an update of a ticket, and an approval that Bifrost itself stopped, which is Info |
| Sessions and agents | A turn that ended with an error, Claude Code that Bifrost can't find, a session list that couldn't be read or saved, a command on a session that failed, and Live details that couldn't start or save its setup |
| Modules and Heimdall | A module that stopped or couldn't start, one that this Bifrost can't run, a check for updates, a job that failed, permissions that couldn't be saved, and Slack: the sign-in, a read or a sign-out |
| Bifrost itself | A file that couldn't be read or saved, the login item, a notification that macOS didn't show, your usage, the status of the services and the check for an update |

A refresh and a check that Bifrost makes again by itself is a warning, and so is anything that costs
you nothing. The rest are errors. The parts that already told the macOS log or `health.log` what
failed still do, and those same calls write the record (`RecordingStoreLog`, `RecordingSessionsLog`,
`RecordingLiveLog`, `RecordingReviewsLog` and `AppServices.followHealth`). What stays in the macOS
log alone is the work around something that did get a record, such as each step of putting files
back, and what nobody would look for here, such as an alert sound that didn't play.

### On disk

Bifrost's own lines and records go to `event-log.json` in its logs folder (`~/Library/Logs/Bifrost`
for the released app), next to `health.log`, so you can still look up what went wrong after a
restart. Only you can read the file. It's kept to the newest 1,000 entries, and what's older than 14
days goes when Bifrost starts and at each save. A row that was still going wrong when Bifrost
closed goes on counting.

What your sessions did never goes there. Nor does what a module logs, the detail of a record about a
module, or what the agent or its CLI printed, as Bifrost can't know what's in it. After a restart
such a row still has what happened and why. The first new entry is saved at once, as Bifrost could
be about to crash, then the log saves at most every two seconds, and once more when you quit. A file
Bifrost can't open is left alone, and then the log is in memory only. One that makes no sense is
written over at the next save, as it's only a log, and an entry of a newer version is left out. A
save that fails is in the macOS log.

`EventLogModel.clear` empties the log, the events of the sessions included, and the file with it.

### Safe texts

A tool name comes from Claude Code, and a line can hold the text of an error, so the log treats
both as untrusted. Before a text goes into the log:

1. Line breaks and tabs become spaces, so the words stay apart and a row stays one line.
2. Hidden characters go: control characters, zero-width characters and the bidi controls, which
   could make the rest of a row read in a different order. This is the same rule that names use
   (`withoutHiddenCharacters`). The default-ignorable characters go too, such as a soft hyphen,
   a word joiner or a variation selector, since they show nothing at all. A mark you can see,
   such as a combining accent or a no-break space, stays.
3. The token mask hides each secret (see below).
4. A text longer than 500 characters is cut to 499 and ends with "…".

Removing the invisible characters before the mask means one hidden inside a token can't break
the token up and slip it past the mask, and cutting after the mask means a cut can never leave
the first half of a token on screen. A notice counts as "the same text" after these steps, so two
refusals that differ only in a secret still give one line.

## The token mask

`TokenMask.mask` replaces each secret in a text with `***` before the text reaches a log or the
screen. It hides the token that the caller knows about (every time it appears, as plain text) and
anything that has the shape of a known token:

| Secret | Its shape |
| --- | --- |
| GitHub fine-grained token | `github_pat_`, then 20 or more letters, digits and underscores |
| GitHub token | `ghp_`, `gho_`, `ghr_`, `ghs_` or `ghu_`, then 20 or more letters, digits, underscores and hyphens, and any more of them after a dot, which never hold the start of another GitHub token |
| Anthropic key or token | `sk-ant-`, then 20 or more letters, digits, underscores and hyphens |
| AWS access key ID | `AKIA` or `ASIA`, then exactly 16 capital letters and digits |
| Slack token | `xox` and one of `a`, `b`, `e`, `p`, `r` or `s`, then `-` and 10 or more letters, digits and hyphens, with an optional `xoxe.` before it, and `xapp-` or `xwfp-` with the same body |
| npm token | `npm_`, then 20 or more letters and digits |
| Stripe key | `sk_live_`, `sk_test_`, `rk_live_` or `rk_test_`, then 16 or more letters and digits |
| Google API key | `AIza`, then exactly 35 letters, digits, underscores and hyphens |
| GitLab token | `glpat-`, then 20 or more letters, digits, underscores and hyphens, and any more of them after a dot |
| JSON web token | `eyJ` and its characters, a dot, `eyJ` and its characters, a dot, then the signature (which can be empty), starting at the start of a run of token characters |
| Private key block | `-----BEGIN … PRIVATE KEY-----` to its `END` line, or to the end of the text when there's key data but no `END` line |
| Bearer header | `Bearer` and a space, then 16 or more token characters and any `=` padding |
| Basic header | `Authorization:` and `Basic`, then the encoded name and password |
| Login in npm's settings | `_authToken=`, `_auth=` or `_password=` at the start of a line or after the registry, then 10 or more token characters |
| Password in an address | What's between the `:` after the name and the `@` before the host, as in `https://name:password@host` |

For the last four only the value goes, so "Authorization: Bearer abc…" becomes
"Authorization: Bearer ***" and still makes sense. The word can be in any case. A password that
only names a variable, such as `${TOKEN}`, or that's `***` already, stays as it is. A token shorter
than its shape isn't hidden, and text around a token stays as it was. The mask reads the text as
code units rather than as characters, so a combining accent typed straight after a token doesn't
hide the token from it.

The mask also hides each literal secret the caller gives it, when it has 8 or more units, in the
same way as the caller's known token. It reads the text with the characters that show nothing left
out, such as a zero-width space or a bidi control, and a match takes its whole span of the real
text, hidden characters included, so a character slipped into the middle of a token can't split it
into two harmless halves. The list (`TokenMask.isHidden`) is every character Bifrost refuses in a
text apart from tab and LF, plus the joiners and variation selectors that text keeps for emoji and
anything else that's default-ignorable. This is what Heimdall's secret filter uses on a module's
data (`docs/behaviour/modules.md`).

## The Event log panel

The panel shows the log as a table, newest first, with three menus, a search and the number of
entries that show on top. It starts with Problems from all categories, as the events of a busy
session are nearly always what's in the way.

- **The menus** are which kind (Everything, Activity, Problems, which are warnings and errors, or
  only Errors), where from (All categories, or one of the five sources), and one session, pull
  request or module. They all have to fit, so Errors with GitHub and pull requests shows only the
  errors of GitHub.
- **Activity** is where to look when you've been away and want to see what happened in all sessions.
  It only has the ends of their turns, the questions, the approvals and the turns that failed, in
  the words of the Overview: "New response", "Question", "Requires approval, Command" and "Error,
  You've reached a usage limit." (`LogView.activity`). A question in ordinary words is a new
  response here, as the log doesn't know what a response says, and a turn that ends while its agents
  still work is one too. A session that ended unexpectedly isn't in the log.
- The last menu has everything the log has an entry about, the sessions first, each part sorted by
  label in English order, where case and accents count for less than the letters themselves. Two
  sessions with the same name are two items. A choice stays in the menu after its last entry leaves
  the log, so the menu always says what the table shows. While it's open its list holds still, and a
  new session joins it once it closes, so an item never moves under the pointer.
- **The search** looks at every word that a row or its details show, and all the words you type have
  to be there. Esc empties it, and a second Esc gives the keys back to the window.
- What you chose stays until Bifrost quits, also when the panel closes, and what you picked in the
  first menu is there after a restart too (`eventLogShows` in
  [ui-state.json](stores.md#ui-statejson)). Another choice goes back to the newest entry.
- Each row is 24 units high: the time (`14:03:07.045`, or the day and the clock when it isn't from
  today), a mark, the session and the text. The mark is a red cross for an error, an amber triangle
  for a warning, and a grey tick once it has worked again. The session shows the name of its row, or
  the first 8 characters of its ID when the row has gone, and a name goes through the same steps as
  a text of the log (see "Safe texts"). With no session the text starts in that column. A record
  that happened more than once has its count at the end, as in "7×". Only a mark has a colour of
  its own. What's still wrong is in the brightest text, and what works again is quiet.
- **A click opens the row**, and another one closes it. It gets the stripe of a selected row. Under
  it are the whole text if the row cuts it, why, what to do, what failed, what Bifrost was doing,
  when, where it's from and what GitHub, git or macOS said, as far as Bifrost knows. "Worked again"
  only shows when it did, as some things are never tried again by themselves.
- Under those: Go to the session, pull request or module while it's still there, Open in Settings at
  the setting it depends on, **Show around this time**, which drops every filter and puts the row in
  the middle of what came before and after it, and **Copy**, which copies the details. A right-click
  on any row copies its line or its details without opening it. A copy has the same hidden tokens as
  the row.
- **Your place stays.** New entries push the rows down only while you're at the top with no row
  open. Otherwise the row you look at stays where it is, and an open one stays open, also when the
  same thing happens again and it moves to the top.
- A text elsewhere in Bifrost that sends you to the Event log has a link to its entry, which opens
  the panel with that entry open: what's still wrong with it before what's over. If it's gone, the
  panel says "Details no longer available."
- With nothing to show, the panel says "No problems", "No events yet." for Everything and Activity,
  or "No results." when you've narrowed it down further. A session, pull request or module with
  nothing wrong has Show everything under that, as what it did is still there. Everything and
  Activity with Live details off say "Session activity requires Live details." with Open Settings.
  Live details counts as on only in the On state of Live details in Settings.
- The "…" at the end of the bar has "Clear the Event log…", which asks first and then empties the
  log and its file.
- The table changes at most once every 250 milliseconds. The first new entry shows at once, and
  everything that arrives in the next 250 milliseconds shows together at the end of that gap
  (`EventBatcher`), so a flood of thousands of events costs only a handful of table updates. A
  session row changes at every event, but the panel only looks at row names, so a change that
  keeps the name doesn't touch the table.
- **A small panel** gives its room to the rows. Under 320 units wide the time only shows in the
  details, and each label stands above its text. Under 420 a menu that leaves nothing out just says
  All or Any. When it's too low for more than a few rows (160 without the title bar), the search and
  the count wait until it's higher, unless you're searching. There, Search in the "…" menu opens
  it.
- The table never takes the keyboard focus and passes every key on, so clicking it leaves your
  focus where it was. Only the search takes it, and its edge has the accent while it does. The
  look is the shared one (`docs/behaviour/look.md`), and the sizes of this panel are in
  `EventLogLook`.

## Show Info

Show Info gathers everything Bifrost knows about one session into a single panel, so you can see
its IDs, its folder, its branch and pull request, its model and its limits without opening the
session itself. Each session gets its own panel, stored as `show-info:<session ID>`, and its title
follows the session's name, as in "Show Info: fix-login" (plain "Show Info" once the row has
gone). The panel reads the session's row from the session list, the one place that holds the rows,
so every change to the row shows straight away.

The values come in seven sections, always in this order:

| Section | Values |
| --- | --- |
| Session | Name, Claude Code name (only when a local name hides it), Session ID, Current conversation (only when it differs from the session ID), Short ID, Kind, PID |
| Files | Project folder, Transcript |
| Git | Branch, PR, Worktree |
| Model | Model, Effort, Permission mode |
| Time | Started, Duration |
| Cost and context | Cost, Context window, Context use |
| Limits and version | 5-hour limit, 7-day limit, Claude Code version |

- A value Bifrost doesn't know, or one that's empty, shows "-". Each label sits level with the top
  of its value, and the IDs and paths (Session ID, Current conversation, Short ID, Project folder
  and Transcript) use the system's monospaced font, SF Mono. The values can't be selected, because a
  SwiftUI control in a frame never gets the keyboard, which Cmd+C would need.
- The session ID is the ID that `claude --resume` needs, the same one Copy session ID copies. For
  a session in another terminal that's the conversation it shows now. For a background job it's
  the job's resume ID, which Bifrost may not know yet, so a job that has been cleared with
  `/clear` also lists the conversation it shows now as "Current conversation".
- Kind is "Owned" for a session that Bifrost started and "External" for one in another terminal,
  followed by the terminal app in brackets when Bifrost knows it, as in "External (Warp)".
- Started shows the clock on the same day ("09:07"), and otherwise the day, date and clock ("Thu 5
  Nov 14:03"), always on a 24-hour clock with English names and in your time zone. Duration is
  "Parked" for a parked session and otherwise a length such as "2 h 53 min". The panel's clock
  moves every second, so the duration keeps up while the panel is open. It rests while nobody can
  see the panel, and is right again when you can.
- Cost is the estimate from Claude Code with its "≈" mark, as in the Overview. Context window is
  a token count such as "200k tokens" or "1.5M tokens", with at most one decimal and a half
  rounded up, and context use is a whole percent.
- A limit shows its use and its reset, as in "62%, resets 14:03". Once the reset time has passed,
  Bifrost can't know the new use until the session sends another message, so the limit shows
  "Reset 3 min ago" instead, just like the Usage HUD. A plan with only a 7-day window hides the
  5-hour row, while a session with no limits yet shows both rows with "-".
- Worktree is the root of the session's Claude worktree, taken from its folder or, for a session
  that has stopped, from the worktree Bifrost saw while it ran. A plain folder shows "None".
- The PR line says "Loading..." while the PR lookup runs, then "#12 Fix (open)" for a pull
  request (the state in lower case), "None" for a branch with no PR, or the reason Bifrost
  couldn't check. A new folder or branch on the row asks again. While the panel is open it also asks
  again by itself, five minutes after an answer and 30 seconds after a failure, and keeps the line
  it has until the new answer is there.
- Until the first session list arrives the panel says "Waiting for the session list...", and once
  the list has no row for the session it says "This session isn't in the list any more."
- A session with no live line and no model gets a hint under the sections: "Turn on Live details
  in Settings to see the model, effort, cost and limits."

The panel has three small controls, none of which take the keyboard focus:

- The copy button after the session ID copies that ID, with "Copy session ID" as its tooltip. A
  background job whose resume ID Bifrost doesn't know yet copies nothing.
- A pull request shows as an underlined link that fades a little under the pointer, and clicking
  it opens the PR in your browser. The
  panel can stay open longer than the lookup keeps its answer, so the click asks the lookup again
  (which reuses a fresh answer and otherwise runs `gh` again), and only an `https` address opens.
- When one of those clicks fails, its reason shows in an error line after the values (at the
  bottom of the panel when the values don't fill it), and it stays there until you close it with
  the line's close button.

The values are plain text that you can't select, because a text selection needs the keyboard
focus (see the differences file).

## The PR lookup

The PR line comes from the GitHub CLI. `PRLookup` runs `gh pr view --json number,title,url,state`
in the session's folder, with the environment of the Claude Code runs so it finds the `gh` on your
login `PATH`, and gives it 10 seconds to answer. `gh` works out the branch of that folder itself,
so no value from the row ever becomes one of its arguments.

Before it runs anything, the lookup checks the row:

- A folder that isn't an absolute path (or holds a NUL character), a row with no branch, and a
  branch that starts with "-" all give "None" with nothing run. Git never names a branch with a
  leading "-", so such a value can't be a real branch.
- It then reads the folder, and gives those reads 2 seconds from their start, since a read can hang
  on a network volume that has gone offline. A wait for a free thread doesn't count. A folder that
  isn't there, one that Bifrost isn't allowed to search (so `gh` couldn't start in it), and one that
  doesn't answer in time all give "The session folder isn't there any more."
- A folder at or below one of the review folders (`StartPlan.branchSkipRoots`, the same folders
  in which Bifrost never runs `git`) gives "This is a review session, so Bifrost doesn't run gh in
  its folder." A review session can write the git config of its folder, and `gh` would read it.
  The check also compares the real paths, so a link into a review folder counts too.

What `gh` gives back turns into the PR line like this:

| `gh` gives | The PR line |
| --- | --- |
| A good exit with the number (a whole number), the title, the state and an `https://` address | The PR |
| An error that says "no pull requests found" (in any case) | None |
| No answer within 10 seconds | GitHub CLI (gh) didn't answer within 10 seconds. |
| No start, because `gh` isn't on the `PATH` or can't run | Bifrost can't find GitHub CLI (gh). |
| No start, because the folder went away after the check | The session folder isn't there any more. |
| Any other error | The first line of the error, without hidden characters, cut to 200 characters |
| An error with no text, output over the runner's 1 MiB limit, a run that was stopped, or a good exit without a usable PR | GitHub CLI (gh) couldn't check for a PR. |

The title and the state come from GitHub, so they lose any hidden characters too, which stops a
bidi control in a PR title from changing how the rest of the panel reads.

The lookup keeps each answer for one folder and one branch: a PR or "None" for 5 minutes, and a
failure for 30 seconds, so a fix shows soon without `gh` running again at once. Two lookups of the
same folder and branch at the same moment share one run of `gh`, and old answers drop out of the
cache whenever a new one comes in. When the app stops the lookup, any `gh` that's still running
is stopped and the lookup runs no more.

`AppOpener.openInBrowser` opens only an `https` address: anything else is refused with "Bifrost
only opens https addresses." and nothing opens, and the open gives up after 10 seconds.

The tests never run the real `gh`. They use a fake runner, or the fake in `scripts/fake-gh/gh`,
which answers `pr view` from `fake-pr.json` in the test home (or with GitHub's "no pull requests
found" error when the file is missing), and refuses to run unless `HOME` is the test home.

## The Watchlist

The Watchlist is a short list of the sessions you've chosen to keep an eye on, each in a colour
you picked and in an order you set yourself. You add a session with Add to watchlist in its row
menu, change its colour or take it off from the same menu, and drag the rows into the order you
want. The colour and the place belong to the session in the registry, next to its local name and
its priority, so the panel reads the rows from the session list like every other panel and never
keeps a copy of its own. It shares the Overview's model (`OverviewModel`) for the selection, the
terminal app icons and the Open and row menu actions, so a row behaves here as it does in the
Overview.

- Each watched session gets one row, 26 units high, in watch order. A row shows the session's icon
  ([which app it shows](overview.md#which-app-the-icon-shows)), its name and its state, on a tint of
  its watch colour at 12 % with a 3-unit stripe of the full colour down its left edge. The state
  always shows in full and a long name shortens to make room for it. A parked session's name is in
  the parked colour, and the state has the same colours as in the Overview.
- The selected session has the selection colour over its tint, with the stripe still on top, so
  you can always see the watch colour.
- A click selects a row. A click while you hold a hold key runs that key's command on the row
  instead and leaves the selection where it was. A double-click selects the row and opens the
  session, and a right-click (or a Control-click) opens the row menu without changing the
  selection. Every action looks the row up by its ID when it runs, so it always acts on the row
  as it is now.
- The rows never take the keyboard focus, so clicking one leaves your focus where it was, and the
  Bifrost keys act on the selection as usual.
- With nothing watched, the panel says "No sessions. Right-click a session, then Add to watchlist."

### Reordering

To reorder the list, press a row and drag it up or down. A press only becomes a drag once the
pointer has moved 4 units, the same distance a frame drag needs before it can stack, so a small
wobble during a click is still a click.

- While you drag, the row you're moving fades to 40 % and a thin line in the strong text colour
  marks where it will land. Over the upper half of a row the line goes above that row, and over
  the lower half it goes above the next one, or below the last row at the end of the list. A
  pointer above the list counts as the top and one below it counts as the end.
- No line shows while the drop would leave the row where it is, and letting go there changes
  nothing.
- Letting go anywhere else moves the row in the registry (`RegistryService.watchMove`), and the
  list redraws in the new order. Letting go of a drag never counts as a click, so the selection
  stays as it was.
- The drag is a drag session of macOS, so a picture of the row follows the pointer. Esc during a
  drag cancels it through the system: the row and the line go back, nothing moves or gets
  selected, and that Esc doesn't also open or close Settings. Letting go outside the list ends
  the drag the same way. Before the pointer has moved far enough, the press is still a click.
- If the move fails, for example because the row you dropped it next to has just left the list,
  the reason ("This session isn't in the list any more.") shows in an error line at the bottom of
  the panel. It stays until you close it with the line's close button or the next move works.

The rules behind this are in `WatchOrder`: `place` finds the row and the half under the pointer,
`dropTarget` turns that into the session the dragged row goes before, and `shouldMove` says
whether letting go should move it, which it never does for a cancelled drag or a drop in the
row's own place.
