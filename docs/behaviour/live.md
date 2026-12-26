# Live details: behaviour

The Live details mod runs inside Claude Code and tells Bifrost what each session is doing as it
happens: a prompt starting, a tool finishing, a turn ending, the latest usage. For every event it
sends one JSON line to a Unix socket as `POST /v1/event`, and the Live details server passes each
good line to the registry, either as a state event or as a usage line.

The mod and the Bifrost skills reach Claude Code as plugins, and Bifrost installs, turns on, turns
off and removes them with the `claude plugin` commands. This page covers the server, the version
check that Live details needs, those plugin commands, the Live details control that drives them,
and the lock that keeps the changes to one at a time.

The server listens on the shared socket `~/.bifrost/live.sock`, which Bifrost Dev owns, and only
while the plugin is on. With a test home, every shared path moves inside the test home, so the
socket is `<test home>/.bifrost/live.sock`.

The code is in `BifrostLive/Model` (`LiveLine.swift`, `HTTPRequestParser.swift`,
`PluginText.swift`, `LiveNotice.swift`), `BifrostLive/Services` (`LiveServer.swift`,
`LiveControl.swift`, `LiveLog.swift`, `PluginCLI.swift`, `SerialLock.swift`, `LiveRetry.swift`),
`BifrostFoundation/Services` (`ClaudeVersion.swift`, which the ticket jobs use as well,
`UnixSocketListener.swift` and `SocketProbe.swift`). The Settings section, the model behind it and
the Setup dialog are in `BifrostSettings/UI` (`LiveSection.swift`, `LiveModel.swift`,
`SetupDialog.swift`). Where the native app deliberately differs from the Electron app,
`docs/ports/live/DELIBERATE-DIFFERENCES.md` explains how and why.

Further down, "Live details in Settings" covers what you see and press in Settings, "The warning
dot" covers the small square on the Settings button when something needs attention, and "The
Setup dialog" covers the panel of the first start.

## The lines of the mod

Each line is a fact from the mod, and the server turns it into the event that the registry
understands. A line that breaks the contract is dropped as a whole, while a bad field of a usage
line only loses that field.

- A line is a JSON object with `v` = 1, `kind`, `sid` (a UUID), `at` (milliseconds) and `seq`. A
  line with another `v`, a `sid` that isn't a UUID, or an `at` that isn't a number is dropped. A
  `seq` that isn't a whole number of 0 or more is left out, and the line stays.
- A byte of the body that isn't UTF-8 becomes U+FFFD, and the line stays.
- `kind` maps to an event as below. An unknown kind, an unknown `reason` of `turn.complete`, or a
  missing required text drops the line.

| `kind` | Other fields | Event |
| --- | --- | --- |
| `session.start` | none | SessionStart |
| `session.end` | `reason` (required) | SessionEnd |
| `turn.start` | none | UserPromptSubmit |
| `prompt` | `person` (required, `true` or `false`) | a prompt line (see "Who sent a prompt" below) |
| `ask` | none | PreToolUse of AskUserQuestion |
| `tool.done` | `tool` (required) | PostToolUse |
| `permission` | `tool` (required) | PermissionRequest |
| `turn.complete` | `reason` `answer` or `refusal`, and `answer` | Stop |
| `turn.complete` | `reason` `aborted`, and `answer` | TurnAborted |
| `turn.complete` | `reason` `error` | StopFailure |
| `stop.failure` | `error` | StopFailure, with the error for the Event log |
| `usage` | see below | a usage line |
| `doing` | `now` | what the session does (see "What a session does" below) |

The mod sends `turn.start`, `turn.complete`, `ask` and `tool.done` only for the main agent, so a
subagent's turns and tools never put the row back to work while the session still waits on you,
for example at a permission prompt. A session that was already open when you updated Bifrost keeps
its old copy of the mod, which still sends a subagent's tools, until you run `/reload-plugins` in it
or restart it.

The rest of the line rules:

- A `usage` line holds the model, the context (`tokens`, `window`, `percent`), `costUsd`, the rate
  limits (`five_hour` and `seven_day`, each with `percentUsed` and `resetsAt`), the version, the
  effort, the permission mode and the transcript path. A bad field is left out, and the line
  stays. An empty text counts as no text, `costUsd` and `tokens` must be 0 or more, `window` must
  be above 0, and `percent` must be between 0 and 100.
- A rate limit window with a reset time that doesn't parse, or a percent outside 0 to 100, is
  left out. A later good window of the same kind replaces an earlier one, and with no good window
  there are no rate limits at all.
- A reset time is ISO 8601, as `Date.ISO8601FormatStyle` reads it (V2), and it rounds to the
  nearest millisecond.
- Every text (the tool, the reason, the answer, the model, the version, the effort and the
  permission mode) goes through one clean, `cleanText`, which drops the characters that could
  change how the app shows it: the C0 and C1 controls, DEL, the line and paragraph separators
  (U+2028, U+2029), the bidi controls and marks (U+200E, U+200F, U+061C, U+202A to U+202E,
  U+2066 to U+2069), and the default-ignorable characters that show nothing (the soft hyphen,
  the combining grapheme joiner U+034F, the Khmer vowels U+17B4 and U+17B5, U+180E, U+200B,
  U+2060 to U+206F, U+FEFF, U+FFF9 to U+FFFB, the shorthand and musical format controls
  U+1BCA0 to U+1BCA3 and U+1D173 to U+1D17A, the tag characters and the Hangul fillers). The
  answer keeps its tabs and line breaks. The joiners
  (U+200C, U+200D) and the variation selectors (U+FE00 to U+FE0F), which emoji and some scripts
  need, stay. The names and the `waitingFor` texts of the session list go through the same
  clean.
- The answer is then cut at 4,000 Characters, and the short texts at 200 Characters, so a cut
  never splits an emoji. A short text that the clean leaves empty counts as no text.
- The transcript path must start with the byte `/`, have at most 1,024 UTF-16 units (the mod's
  limit), and hold none of the characters above, because a bidi control can make one path look
  like another. A path is never cut or cleaned, because that names a different file. For the same
  reason, a `cwd` in the session list that holds one of them counts as no folder.
- Nothing uses the transcript path yet. Whatever uses it later has to resolve its links first and
  accept only a regular `.jsonl` file of this user below `<shared home>/.claude/projects/`, and
  it must never hand the path to a shell, because the path comes from another program.
- The time of a line is its own `at`, but never later than the time of receipt: a line with a time
  in the future gets the time of receipt (L4), so it can't hide the real events that come after
  it. When `at` is more than 10 s before the time of receipt, the time of receipt is used too. A
  time with a fraction gives the whole millisecond towards zero.
- A lone surrogate in a JSON text becomes U+FFFD, and the line stays (L1). This step can go once
  the mod of phase 4d cuts its texts on Character boundaries.

## What a session does

The state events say when a turn starts and ends. The field `now` says what's going on in between:
the running tool and since when, the question or the command that waits for you, the agents, and the
commands in the background. A `doing` line has nothing else, and `turn.start`, `turn.complete` and
`ask` have it too.

- `now` is whole each time, so a line that got lost, or a Bifrost that opened late, is put right by
  the next one. One goes out at each change, at most every 2 s when only the running tool changed,
  and every 30 s in any case.
- The mod must never slow a session down or break it. It waits for nothing but the session itself, a
  fault of its own stays inside its hook, only one `doing` line is on its way at a time, and a line
  stays below the server's limit by leaving out the agents' answers first and then the ended agents.
- A prompt names its command only while exactly one is undecided. The mod counts the calls that
  Claude Code says to ask about, from there until they run or end, as Claude Code itself says
  nothing when a second prompt opens or when one of two is answered.
- An agent has ended when its report comes, or at the end of its turn for a workflow's agent or a
  teammate, which send no report. The mod also asks Claude Code for its own list of agents: at the
  start, a moment after an agent starts or ends, and once a minute while one runs. So a missed end
  is put right, and an agent that the list doesn't have any more is one that nobody has news of. It
  shows as such, and nothing waits for it.
- A login with Claude Code's own guard (a Team or Enterprise plan, or a managed Mac) skips the
  `classic` hooks. A prompt still comes up there, from `session.state`. A background command only
  shows in the turn that started it, and an error has no reason.
- Every text is masked and then cut as it's parsed (`ActivityText`), so nothing after the parser
  ever has it as it came. The mask takes the known forms of tokens, and in a command also what
  follows a name such as `PASSWORD=`, `--token` or `Authorization:` and the password in a URL. It
  can't know every secret.
- All of it stays in memory. It isn't saved, and it doesn't go to the Event log.

## How much of the limits is left

The mod also gives every session one tool, `limits_left`, so an agent can look before it starts
several agents or hours of work, and can answer you when you ask. It says how much of the 5-hour and
the 7-day limit is used and when each resets, or "not known". It never says a cost, anything about
extra usage or a spend limit, or what to do about it.

- The numbers are the ones Claude Code has from its last answer (`$.session.usage()`), so they can
  be a little older than the ones in the Usage HUD. A plan with only one of the two limits gets one.
- The mod answers the call itself in `tool.call`, so no permission prompt comes up, in manual and
  plan mode as well. Nothing about it goes to Bifrost, and it works with Bifrost closed.
- It waits behind Claude Code's tool search, so a session that never asks only pays for its name.
- A pull request's round hasn't got it. Its `--restricted` loads none of the plugins you've turned
  on, this one included, and Bifrost only hands it the one with its skills (`PRSessionArgs`). That's
  what keeps it out, as `--tools` doesn't close the list for the tools of a plugin that's loaded.
- A Claude Code that doesn't take the tool goes on without it.

## Who sent a prompt

Claude Code doesn't only start a turn when you type. A background task that finishes, a message
from another session or agent, a schedule, a channel or Claude Code itself can each hand a session
a prompt, and Bifrost has to tell those apart from yours, so that it only notifies you about the
turns you're waiting on ("A finished turn" in `docs/behaviour/alerts.md`).

The mod makes that call inside Claude Code and sends a `prompt` line for every prompt the session
receives, with one flag, `person`. No text of the prompt leaves Claude Code. Instead of looking at
the words, the mod reads the prompt's origin, which Claude Code stamps where the prompt was queued
and which no plugin can change:

| Origin | Counts as yours? |
| --- | --- |
| `composer` (Enter at the prompt, also through `claude attach`), `bridge` (a Remote Control client), `sdk` (the host of an SDK or `-p` session), `slack-ping` (a ping for the session from Slack) | Yes, unless Claude Code hides the prompt from you (`isMeta`) |
| `auto-continuation` (Claude Code carrying on by itself: a resume after a usage limit, a retry, or the follow-up prompt of a command, an accepted goal or an approved plan) | No |
| `unclassified` (a prompt with no provenance, such as a teammate's reply in an agent team, which Claude Code never presumes came from you) | No |
| `plugin`, even with `asUser`, since a plugin can submit a prompt from any hook, a timer included | No |
| `task-notification`, `scheduled-trigger`, `peer`, `peer-send-message`, `projects-relay`, `channel`, `coordinator`, `observer`, `observer-activity`, and any origin the mod doesn't know | No |

The first row is the same list that Claude Code's own `sec-default` mod uses to decide that a
person prompted, with the same rule about hidden prompts. The mod also accepts `human`, Claude
Code's own name for typed input, in case a build ever hands it to a hook without turning it into
`composer` or `bridge` first. The test in `scripts/test-live-mod.ts` pins every kind in the table.

A prompt with no origin, which an older Claude Code could give, gets no line at all. Bifrost keeps
the newest prompt that counts as yours for each session ID, numbered from one counter for the
whole run, so a `/clear` that moves the row to a new session ID can't hide a prompt or repeat
one. The number only counts while the row is live, so with Live details off every yellow box
notifies as before.

The flag is only as good as the origin, and that has limits:

- A prompt that reaches the session over a path Claude Code can't vouch for, such as a socket of
  the same user, arrives as `unclassified` and doesn't count, even when you sent it.
- A turn that Claude Code starts after you choose something in its interface counts as Claude
  Code's. Approving a plan with a cleared context is the one you'll notice: the plan runs in a new
  session ID as `auto-continuation`, so the end of it stays quiet.
- An origin that a later Claude Code adds counts as not yours until the mod learns it. A new way
  for you to send a prompt would stay quiet until then.
- A message from a channel that an MCP server relays (`channel`) never counts, even when you wrote
  it, because anyone in the channel can write there.
- A program that drives a session through the SDK counts as you, and in an SDK or `-p` session
  Claude Code calls any prompt without a stamp `sdk`, so those turns still notify.
- The mod sends the line as the prompt is submitted, before the plugins after it have their say,
  so a prompt that another plugin then drops still counts.
- A running session picks up a new copy of the mod only after `/reload-plugins` or a restart (see
  "The Live details control" below). Until then it sends no prompt lines and keeps the old rule.

## The HTTP rules

The parser only takes the one request that the mod sends, `POST /v1/event HTTP/1.1` with a
`Content-Length` and a JSON body, and refuses every other form. Keeping it that narrow keeps the
parser small and its memory bounded.

- One request for each connection, and every answer has `Connection: close`.
- The head (the request line, the header lines and the empty line) has at most 16,384 bytes, and
  the body limit is 65,536 bytes.
- Every line ends with CR LF, and a bare LF or CR is bad at once.
- The request line is `METHOD target HTTP/1.1`, with one space between the parts. A header line
  is a name, `:` and a value. The name is printable ASCII with no space, and it compares without
  case.
- `Content-Length` is ASCII digits, with only spaces or tabs around them. Two `Content-Length`
  lines are bad, and with no `Content-Length` the body is empty.
- A `Transfer-Encoding` line is bad, because the mod sends no chunks.
- The checks at the end of the head run in this order: the framing (bad), the `Host` line (400),
  the method and the target (404), then the size (413). These answers come before the body. A
  good request gets 204 with no body.
- A bad request closes the connection without an answer, and so does a client that ends its side
  before the request is complete. A request that isn't complete after 5 s closes without an
  answer too.
- With 64 connections open, a new connection is closed at once.

## Starting and stopping

The server can start and stop at any moment, including while a start is still preparing its
socket. These rules make sure that two starts never fight over the path, and that Bifrost never
removes a socket that belongs to another program.

- A start while the server listens answers at once. A start while another start runs waits for
  it, so two starts give one prepare and one listen.
- A stop cancels the start that runs, and that start then says "not listening". A start that a
  stop cancelled before it ran does nothing: no folder, no probe and no listen.
- The server holds the listener from the start of its listen, so a stop during the listen closes
  the listener at once. That listen ends when the listener's cancel is complete, and the listener
  then removes a stale socket at the path (the file of that listen). A socket of another program
  stays.
- A start after a stop waits until the cancelled start has ended, so its probe never finds the
  socket of the old listen.
- The error of a failed start stays until the result of the next start. A stop clears the error.
- A stop only removes the socket file at once when the server listened, so it never removes
  another program's socket after a race for the path. A second stop does nothing.
- The prepare makes the folder, and each missing parent, with mode 0700. It then opens the folder
  without following a link and checks the open folder itself: it has to be a folder of this user,
  and its access list must have no entry that allows anyone in, because such an entry would let
  another user past the mode 0700. When Bifrost can't read the access list, it doesn't listen
  either. Then it sets the mode 0700 on that open folder.
- Next the prepare takes a lock on `live.lock` beside the socket, without waiting. The lock file has
  to be a regular file of this user with one link, so the lock never belongs to another file. Only
  the holder of that lock probes the path, removes a stale socket and listens, so two copies of the
  app (the Dev and the Release app, say) never race for the socket. When another process holds the
  lock, the start fails with `Another program listens on <path>.`. The lock stays held until the
  socket file is gone again at the stop, and the lock file itself stays in the folder.
- The probe then checks the path, and a stale socket file (one that no program listens on) is
  removed. Just before the listener starts, Bifrost checks again that nothing is at the path,
  because the bind of the listener would follow a link put there.
- Once the listener is ready, Bifrost sets the mode 0600 on the socket file without following a
  link, and checks with `lstat` that the path holds a socket of this user with mode 0600. If it
  doesn't, the listen fails and Bifrost closes it. Bifrost also notes the device and the inode of
  that socket file.
- A stop only removes the socket file when the file at the path still has that device and inode,
  so a file that another program put there stays.
- Network gives no descriptor for a connection, so the server can't check who the peer is. The
  folder checks, the folder's mode 0700 and the socket's mode 0600 keep other users out instead. A
  process of the same user can always connect, and a peer check couldn't tell the mod from such a
  process anyway, so there's no peer check and no raw listener (row N11).
- Each connection runs off the main actor, and so does the parse of its request. Only the event
  goes to the main actor, before the answer. The first line of a batch starts a wait of 50 ms, and
  every line that comes in that time reaches the registry with it, in the order of arrival, so a
  flood of lines rebuilds the session list at most once every 50 ms. Each answer comes after its
  batch reached the registry.
- With 64 connections open, the server closes each new connection at once. It counts those and
  writes one log line with the count a minute after the first of them, or at the stop, so a flood
  never floods the log.
- A failure of the listener closes the server, removes the socket file and logs one line,
  `Live details: server error. <text>`. It ends a start that's running, as a stop does, and that
  start gives the error. A new start straight after the failure listens again. The model of the
  settings hears of it at once, so the warning shows and its reads listen again (below).

A start that can't listen gives one of these reasons, which the Live details status and the log
show:

| Why | The reason |
| --- | --- |
| The path is over 103 bytes | `The socket path is too long: <path>` |
| The folder is a link, or another user owns it | `Bifrost doesn't listen in <folder>, because it's a link or another user owns it.` |
| The access list of the folder can let someone in, or Bifrost can't read it | `Bifrost doesn't listen in <folder>, because its access list can let other users in.` |
| A file that isn't a socket has the path | `<path> exists and is not a socket. Bifrost did not change it.` |
| Another program listens on the path, holds `live.lock`, or put a socket there just before the listen | `Another program listens on <path>.` |
| `live.lock` isn't a regular file of this user with one link | `<lock path> is not a regular file of this user with one link. Bifrost did not change it.` |
| After the listen, the path holds no socket of this user with mode 0600 | `The socket <path> is not a socket of this user with mode 0600. Bifrost closed it.` |
| The socket didn't answer the probe within 500 ms | `The socket <path> did not answer in 500 ms.` |
| A system call failed | `<action> <path>: <reason>.`, for example `Cannot create the folder <path>: Permission denied.` |

The keep-alive, the `Date` header, `Expect: 100-continue`, chunked bodies, HTTP/1.0, empty lines
before the request line and the other HTTP forms that only Node accepts weren't ported, because
the mod sends one simple request.

## The version check

Live details needs Claude Code 2.1.329 or later (`ClaudeVersionCheck.liveMinimum`), so before it
installs or updates the mod Bifrost asks Claude Code for its version. That's the first version with
every event the mod hooks, as `tool.run`, `session.state` and `agent.report` came last. Claude Code
checks the names when it loads the mod and refuses the whole file for one it doesn't know, so with
an older version nothing would arrive at all. `scripts/test-live-mod.ts` has the list of names that
version knows and fails when the mod hooks another, so a new event always means a look at the
number.

A feature passes its own minimum to the check, and Bifrost as a whole needs 2.1.299 or later
(`ClaudeVersionCheck.appMinimum`), which is the version that Settings warns about. In between the
two, everything but the new Live details works.

- The check runs `claude --version` with a 5 s limit and takes the number right before
  ` (Claude Code)` in the output, which is three groups of ASCII digits joined by dots, such as
  `2.1.329` in `2.1.329 (Claude Code)`. Any other number is left alone, because a wrapper of your
  own around claude can print another program's version first.
- A version manager can pick a claude by the folder, so a job that depends on the version runs the
  check in its own folder.
- It compares the versions part by part as whole numbers, so `2.10.0` is newer than `2.9.9`, and
  a zero at the start of a part changes nothing. The minimums are typed values in the code, so
  there's no minimum that the check can't read.
- A run that doesn't end with code 0, or output with no version number, gives no version, and no
  version is never OK. A part too large for a 64-bit whole number gives no version either. The
  check also says whether claude was there at all (`missing`), so the texts don't call a claude
  that runs "not found".

## The plugin commands

Each plugin lives in a local marketplace that Bifrost adds to Claude Code, and the plugin's ID
names that marketplace:

| Plugin | Plugin ID | Marketplace |
| --- | --- | --- |
| Live details | `bifrost-live@bifrost-local` | `bifrost-local` |
| The skills | `bifrost@bifrost-skills` | `bifrost-skills` |

Two commands read the state, and six change it. Each write command ends with
`--scope user --json`:

| Step | Command |
| --- | --- |
| Read the plugins | `claude plugin list --json` |
| Read the marketplaces | `claude plugin marketplace list --json` |
| Add the marketplace | `claude plugin marketplace add <folder> --scope user --json` |
| Install | `claude plugin install <plugin ID> --scope user --json` |
| Turn on | `claude plugin enable <plugin ID> --scope user --json` |
| Turn off | `claude plugin disable <plugin ID> --scope user --json` |
| Uninstall | `claude plugin uninstall <plugin ID> --scope user --json` |
| Remove the marketplace | `claude plugin marketplace remove <marketplace> --scope user --json` |

Only fixed values go to Claude Code as arguments: the IDs above and the marketplace folder. A value
that starts with `-` never goes to Claude Code, because it would read as an option, and the command
fails with `Bifrost won't pass <value> to Claude Code, because it starts with a dash.` The folder
must be a file URL with no base URL, an absolute path and no line break, or the command fails with
`The plugin folder path must be absolute and have no line break`, and Bifrost passes it with no
`/` at the end.

### Reading the lists

Claude Code can print a note, such as an update notice, before the JSON list, so the list starts at
the first line that begins with `[` and runs to the end of the output. Any item that isn't an
object is skipped.

- The plugin is the first item whose `id` is the plugin ID, and no such item means it isn't
  installed. It's on only when `enabled` is `true`. Its folder is `readFromFolder` when that's
  text, and only the text items of `errors` count.
- The marketplace is the first item whose `name` is the marketplace. Its `source` is the text of
  that field (empty otherwise), and its `path` is the text of that field, if any.
- A run that doesn't end with code 0, or output with no JSON list, fails with
  `Bifrost couldn't read the <plugin|marketplace> list from Claude Code: <reason>`. The reason is
  the trimmed stderr, or `it exited with code <n>` when stderr is empty, or `it gave no list` for
  output with no list.

### Reading the result of a write

A write command prints one JSON result line, and only the last line that isn't empty counts,
because Claude Code can print other lines first.

- `"outcome": "ok"` passes.
- `"failureCode": "already_in_goal_state"` passes too, because enable and disable exit with code 1
  for a plugin that's already on or off.
- Any other line with a `message` that isn't empty fails with that message.
- Otherwise, an exit with code 0 fails with `Claude Code gave no result.`, and any other end
  fails with the trimmed stderr, or with `claude exited with code <n>` when stderr is empty.

### Time limits

Every command has a 30 s limit. A command that the limit stopped fails with
`Claude Code didn't finish in 30 seconds.`, and Bifrost doesn't use its output, because it isn't
complete.

- A read gets SIGKILL at the limit. A cancel, for example when Bifrost stops a start, stops a read
  at once, and the read fails with `Bifrost stopped the Claude Code command.`
- A write gets SIGTERM at the limit, because a SIGKILL could leave its change half done. If it
  still runs 5 s later, the process runner sends SIGKILL.
- Nothing else ends a write, so a cancel or a quit of the app leaves it running. The caller waits
  until claude has ended, even after a cancel, and then gets the write's own result. The lock stays
  held until then, so an old command never changes the settings after the lock is free again.
- If a write's result still hasn't come 10 s after the SIGTERM, Bifrost stops the run and the
  command fails with the same text. A hung command therefore frees the lock after 40 s at most.
  The 40 s limit runs on a `SuspendingClock`, so the time while the Mac sleeps doesn't count.
- Both ends of a write's limit, at 30 s and at 40 s, write an error line to the log, and so does a
  write that ends by itself 30 s or more after its start, even with code 0.
- A quit of the app is the one case with no limit at all: a write that still runs when the app
  quits gets no SIGTERM at 30 s and no SIGKILL at 35 s, because the timers end with the app, and
  Claude Code finishes the command on its own. If the app starts again quickly, its first change
  can run while that old command still runs. Claude Code ends a plugin command within seconds, so
  in practice the old command is done long before anyone clicks.

### The test home

In a test home, each plugin command runs with `HOME` and `CLAUDE_CONFIG_DIR` pointing into the test
home, so it only changes files under it (`PluginCLI.environment(_:testHome:)`). Every other claude
call keeps the app's own env, so the session list stays the real one.

## One change at a time

The Live details and skills actions, and their starts, share one lock (`SerialLock`). Two changes
at the same time could both change the plugins of Claude Code or the same folder in `~/.bifrost`,
so only one change runs at a time.

- A change that comes while another change runs fails at once with
  `Another change is still running. Try again in a moment.`, and its work doesn't run.
- A change that fails frees the lock and keeps its own error.
- A start takes the lock in its turn: after the earlier starts and after the change that holds the
  lock. A change or a status read that comes while a start waits or runs waits until no start is
  left, even when a start fails or the caller is cancelled. Then the change takes the lock with the
  usual rule, so of two changes that waited, the first runs and the second is refused.
- A status read never takes the lock. It runs alongside a change, and a change runs alongside it,
  but it does wait for the starts, so it shows the state after them.
- A start can also run in a task of its own (`SerialLock.first`). It counts as a start from the
  moment of that call, so a status read or a change straight after it waits for it, even in the
  same turn of the main actor.
- The work that holds the lock can read the status, and that read runs at once, also while a start
  waits for the lock. A change or a start from inside that work would wait for itself, so it fails
  at once with the busy text, and a Debug build stops at an assertion. Each hold of the lock gets a
  token of its own, so a task that the work made and that outlives the work isn't inside it any
  more: it takes the lock as a new change.

## The Live details control

`LiveControl` is what the Live details section of Settings talks to. It runs the start rule when
the app starts, the four actions (Install, Turn on, Turn off and Remove) and the status read, and
it owns the server on the shared socket. It shares the one lock with the skills control, so only
one plugin change runs at a time, and every sync or removal of the mod folder happens inside it.

### The start rule

When the app starts, the control runs one start in the lock:

1. With `BIFROST_LIVE_LISTEN=1`, which only a development app with a test home honours (for a
   test by hand; the smoke test installs Live details through the test port instead), it listens
   at once and does nothing else.
2. Otherwise it reads the plugin list. With the plugin on, it checks the version of Claude Code,
   syncs the mod folder from the app, then listens. A failed copy still listens, because the old mod
   files still send lines.
3. When the plugin list can't be read, the plugin state is unknown, so it listens only when the
   mod's manifest (`~/.bifrost/mod/.claude-plugin/plugin.json`) exists.

With a Claude Code that's too old for the mod, the start leaves the mod folder alone and listens, so
the mod of an earlier Bifrost that works there goes on working. It does the same when the version
can't be read, because the earlier mod works with a newer Claude Code too, while the new one goes
silent with an older one. The first start after Claude Code has been updated copies the new mod by
itself.

A failed read or copy writes a line to the log, and the app goes on. The result of the listen
only goes to the server's own log line for now. A stop at the quit cancels the start: a start
that a stop came before does nothing at all, and a start that a stop cancelled never listens.
With no claude, the app makes no Live details control.

### The actions

Every action checks for the quit between two of its steps, and stops with
`Bifrost stopped the Claude Code command.` when it came. A cancel of the caller, for example a
closed section, ends an action the same way, but only before its first plugin write: once a
`claude plugin` write has run, the plugin state has changed, so the action runs to its end and
only the quit stops it. Each refusal comes before the step that would change something.

- **Install** refuses a Claude Code older than 2.1.329, and a marketplace called `bifrost-local`
  at another path, which belongs to another program. Then it syncs the mod folder, adds the
  marketplace (unless it's already Bifrost's), installs the plugin, turns it on if the install
  left it off, and listens.
- **Turn on** refuses an old Claude Code and a plugin that isn't installed, then syncs the mod
  folder, turns the plugin on and listens.
- **Turn off** stops the server first, because the server is the switch that acts at once, then
  turns the plugin off.
- **Remove** stops the server first, uninstalls the plugin, removes the marketplace only when it's
  Bifrost's (never one with another path), and removes the mod folder.
- Turn off and Remove end the live flag of every row straight after the stop, so no line can
  arrive after the change and the status shows 0 live sessions at once.
- No action reads or writes Claude Code's own settings file, `~/.claude/settings.json`. Only the
  `claude plugin` commands change what Claude Code has.

Sessions that run already pick up a change after `/reload-plugins` or a restart
(`LiveTexts.reloadNote`).

| When | The message |
| --- | --- |
| No claude | `claude was not found.` |
| Claude Code is too old | `Live details needs Claude Code 2.1.329 or later. This Mac has <version>.`, or `... Bifrost couldn't read the version of Claude Code.` with no version, or `... claude was not found.` when it didn't start |
| Turn on with no plugin | `Live details is not installed.` |
| Another program's marketplace | `A marketplace with the name bifrost-local already exists at <path or source>. Bifrost did not change it.` |
| A copy or removal of the mod folder failed | the text of that failure |
| Another change runs | `Another change is still running. Try again in a moment.` |

### The status

The status read waits for the start but takes no lock. It reads the plugin list, the mod folder
and the version at the same time, then the server and the live count. When the plugin is on and the
server doesn't listen, because its start was refused or it failed later, the read makes it listen
first, so every read is a new try. After Turn off or Remove it doesn't.

- `plugin`: `not-installed`, `enabled`, `disabled`, or `unknown` when the list can't be read.
- `modCurrent`: the mod folder has the app's bytes, and the plugin reads that folder (or the list
  names no folder).
- `listening`, `liveSessions` (rows that are live and not parked), `claudeVersion` and
  `versionOk`. The state line doesn't wait for the next read to show how many sessions send: it
  takes the count of now.
- `error`: the texts of a failed plugin list, a plugin that Claude Code couldn't load and a server
  that doesn't listen, joined with a space. A linked `~/.bifrost` shows its folder check text here.

## Live details in Settings

The Live details section of Settings is where you see whether the plugin is working and where you
install, turn on, turn off or remove it. It reads everything through the control.

At the top is one state line, worked out from the status (`LiveNotice`):

| State | The line |
| --- | --- |
| No status read yet | `Checking Live details...` |
| Not installed | `Not installed.`, with the dim line "Without Live details, alerts come a little later and there is no model, context or cost. Can be turned on later in Settings > Sessions." |
| Off | `Off.` |
| On, listening, with the app's files | `On. 1 session is sending live details.` or `On. <n> sessions are sending live details.` |
| The list can't be read | the status error, else `Bifrost couldn't check Live details.` |
| On, but no listener | the status error, else `Live details is on, but Bifrost isn't receiving it. Try Turn off, then Turn on.` |
| On, with the app's files, but Claude Code is too old for them | `Live details needs Claude Code 2.1.329 or later.` |
| On, with the files of an earlier Bifrost, and Claude Code is too old for the app's or its version can't be read | the same as On |
| On, with other files and a new enough Claude Code | `Live details uses files that don't match this Bifrost. Restart Bifrost, or remove it and install it again.` |
| On, but Claude Code couldn't load the plugin | `Claude Code couldn't load the plugin.`, then the errors of the plugin list |

So with a Claude Code between 2.1.299 and 2.1.329, what you see depends on the mod that's there:

- After an update from an earlier Bifrost, Live details goes on working with the earlier mod. The
  section says "On." with the number of sessions, and the note below names the version it needs.
- With the new mod already there, from a development build or because Claude Code went back to an
  older version, nothing arrives and the section says which version it needs. Updating Claude Code
  is the way back, and the next session you start then sends its details. Remove won't help, as
  Install needs the same version.
- With no mod yet, the section says "Not installed." with the note, and Install refuses with the
  version it needs and the one this Mac has.

If you update Claude Code while Bifrost runs, the earlier mod stays until the next start, which is
why the line about other files starts with a restart.

Under the line come the buttons for that state (`LiveRules.actions`): Install when it isn't
installed, Turn on and Remove when it's off, Turn off and Remove when it's on, all three when it's
on with a problem, and Try again when the state can't be read. Turn on refuses an older Claude Code,
so it isn't there for a Live details that's on with one. Try again just reads the status again,
which also makes a server that should listen try once more. The buttons are greyed out while an
action or a read of this section or of Skills runs, as only one change runs at a time.

- **Install** doesn't install straight away. It first shows "Install makes these changes:" and a
  numbered list of the two steps: the copy of the plugin files to `~/.bifrost/mod`, and the
  marketplace and plugin install. A second Install under the list runs it, and Cancel goes back to
  the buttons.
- **Remove** asks first, with Bifrost's confirm dialog over the window: "Remove Live details",
  "Bifrost turns off Live details, and removes the plugin and the folder ~/.bifrost/mod.", and a
  Remove button. Cancel changes nothing.
  Without a confirm dialog, which only happens in a test, Remove is greyed out.
- A good Install or Turn on adds the reload note ("Sessions that run now get the change after
  /reload-plugins or a restart."), which stays until the next action.
- A failed action reads the status again, because it may have changed something before it
  failed, and then shows its text in an error line with a close button. The error, and the list of
  Install steps, go away when you close them or when Settings closes.

One more note can show under the buttons: "Live details needs Claude Code 2.1.329 or later." when
the installed Claude Code is too old for Live details and the state line doesn't say so already.
Below the top part, the section shows "Claude Code <version>" (or "Checking Claude Code..." until
the check ends) and the general version notice when there is one: "Claude Code <version> is older
than 2.1.299, which Bifrost needs. Update Claude Code.", "Bifrost couldn't read the version of
Claude Code." when claude ran and gave no version, or "Bifrost can't find Claude Code. Check that
the claude command works in a terminal." when there's none.

The section reads its status, with the buttons greyed out, once each time you open Settings: the
first time it shows. Going to another section and back doesn't run `claude plugin list` again, and
the next open of Settings reads again (`LiveModel.readOnce`). The app also reads the status, the
version and the skills status once as soon as the controls exist, quietly; a quiet read drops its
answer if an action or a section read started in the meantime, because that one brings a newer
status. If you open Settings before the controls exist, the section's read waits for them and takes
the place of that first read.

With no claude there's no control at all, and the section says `claude was not found.` with Try
again. The version notice then says that Bifrost can't find Claude Code. Try again, here, in Skills
or in the Setup dialog, looks for claude again the way the start does, and the buttons wait while it
looks:

- If claude is there by now, Bifrost does the rest of its start (`AppServices.findClaudeAgain`), so
  both sections show what you can do next, your sessions load and nothing needs a restart.
- If it still isn't, both sections say `Bifrost looked again, but claude still wasn't found.`, so
  you can see the press did something.

Bifrost never looks by itself in between, as each look runs a login shell.

The search finds the section by its name and other words for it, such as "plugin", and by the state
line, the button labels and the Claude Code line.

## The warning dot

When something about Live details or Claude Code needs your attention, the gear at the bottom of the
side bar gets a small white square at its top right, and Sessions in Settings has a mark beside its
name. The gear's tooltip then says "Settings - requires attention", and a screen reader hears the
same text as the button's hint. The dot shows when any of these is true (`LiveRules.hasWarning`):

- the state line shows a problem (the five problem rows above);
- the general version notice shows;
- the plugin is installed, on or off, and Claude Code is too old for Live details. A plugin that
  isn't installed doesn't count, because leaving Live details out is your choice.

The first read at the start can fail for a moment, so while the dot shows Bifrost reads the
status again on a back-off (`LiveRetry`), and every read runs `claude plugin list`:

- A new warning starts the steps: reads at 1, 2, 5 and 10 minutes after it, then nothing more.
  No timer runs while there's no warning.
- A read of any kind that ended less than 30 seconds before a step counts as that step.
- When the window becomes the key window, Bifrost reads again if the last read ended 5 minutes or
  more ago.
- Each of these reads also checks the Claude Code version again when the last check wasn't good.
- Nothing reads again while an action of the section runs, and only one of these reads runs at a
  time.

After the last step the dot stays until a focus read, a read of Settings or an action clears it.

## The Setup dialog

The first time Bifrost starts, it offers its three optional features in one panel: Live details,
the Bifrost skills and Account usage. They used to be steps that came one after the other, and one
panel shows the choices together, so you can see what's on offer and pick what you want (user
decision, 2026-12-22). Nothing is on until you turn it on, and each row can show what it would
change first. It's a box in the same dialog layer as the confirmations (`DialogHost`, see "The
dialogs" in `actions.md`), 640 units wide. The rules and the texts are in
`BifrostSettings/UI/SetupDialog.swift` and the box is in
`BifrostWindows/UI/Actions/SetupDialogView.swift`.

### When it opens

Once the start has read both the Live details status and the skills status, the dialog opens if
you haven't made a choice yet (`setupDone` is false in the settings) and the Live details plugin
is either not installed or in a state Bifrost can't read (`LiveRules.shouldShowSetup`). An
installed plugin, on or off, already counts as your choice, so Bifrost saves `setupDone`.

People who already use Bifrost, so with a choice made, get the panel once too, because it offers
things the older dialogs didn't (user decision, 2026-12-22). It shows everything as it is and
changes nothing by itself: what's on shows as on, what you turned down stays off, and Account usage
stays off until you turn it on.

That it has shown is kept in an empty file of its own, `setup-panel-seen` in the support folder
(`SetupSeen`), whichever way it opened:

- `setupDone` can't say it, as it's already true for the people who only saw the older dialogs. And
  two copies of Bifrost each write the whole of `settings.json`, so one could undo the other's note.
- For somebody who already uses Bifrost the file comes first and the panel second, so quitting or a
  crash while it's open doesn't bring it back. If the file can't be made, the panel doesn't open
  and the reason goes to the log, as otherwise it would come back at every start. The next start
  tries again.
- Only one copy of Bifrost can make the file, so when two start at once only one shows the panel.
- An older Bifrost doesn't know the file and leaves it alone, so going back to one and forward again
  doesn't bring the panel back.
- Before you've made a choice the file changes nothing: the panel opens at each start until you
  press Done or install Live details, as it always has.

If another dialog is open at that moment, the Setup dialog waits and opens as soon as that one
closes. It opens by itself at most once in each run of the app, and not at all once you've opened it
from Settings. After an update, What's new can come first, and the panel follows when you close it.
With a test home it never opens by itself unless the environment has `BIFROST_TEST_SETUP=1`
(`SetupDialog.opensAtStart`), so it can't cover the window of a test that doesn't ask for it.

### What it shows

The title is "Welcome to Bifrost" at the first start, and "Get started with Bifrost" when you open
the panel from Settings or already use Bifrost, and everything else is the same. Under it is
"Optional features. Can be changed in Settings at any time.", then a row for each feature, and Done
at the bottom.

| Row | Its text | The part that opens |
| --- | --- | --- |
| Live details | "Alerts as they happen, with model, context and cost." | What this changes: the numbered Install steps of Live details |
| Bifrost skills | "Skills for reviews, comments, plans and handing over sessions." | What this changes: the two Install steps of the skills |
| Account usage | "Plan usage from all your devices, even with no active sessions.", with the dim line "Uses your existing Claude Code credentials from Keychain. macOS may ask for permission." always under it | How this works: what the token is used for, how often, what Allow and Always Allow mean when macOS asks, and where the values come from when it's off |

The control at the right of a row shows its state, so there's no "On." or "Off." beside it:

- Install, while the plugin isn't installed.
- A switch, once it is. It turns the plugin on and off as the buttons in Settings do and never
  removes it, because Settings has Remove for that. Account usage is a setting with nothing to
  install, so it always has the switch.
- Try again, when Bifrost can't read the state of the plugin.
- A small spinner, while Bifrost reads that state for the first time or a change runs.

The switches are the native ones, where Settings has check boxes, because a switch shows its state
without a word beside it and takes the place of Install in the same column.

### How it behaves

- Each row stands alone. A change that fails shows its reason under its own row, and the section in
  Settings doesn't get that error. It stays until you press that row's control again. A change that
  fails after you've pressed Done shows its reason in the section instead. The problem of a plugin's
  status and the version notes of Live details show in the same place, and so does the reason that
  account usage gets no updates ([usage.md](usage.md), "What each answer does").
- Only one plugin change runs at a time, wherever it started, so the other plugin's control is
  greyed out until it ends. Account usage and Done always work.
- "Sessions that run now get the change after /reload-plugins or a restart." shows once, beside
  Done, after you've changed either plugin.
- Done closes the panel and saves `setupDone`, whatever's on or off, so the panel doesn't come back
  at the next start unless that save fails. A change that's still running carries on, as it does
  when you close Settings.
- Esc and a click on the dimmed canvas do nothing.
- Nothing moves when a row changes state: the controls share a column of one size, and the top of
  the box stays where it is, so an error or an open part only pushes down what's below it. With
  everything closed the panel fits the smallest window. When it doesn't fit, the rows scroll,
  with no scroll bar, and the title and Done stay in view. They scroll to a new line under a row,
  so it's never out of sight.

The Introduction row of Settings > General has a "Show introduction" button that opens the
same panel with everything as it is now. Opening it changes no setting.

## Live state is a hint, not an authority

The Live socket takes lines from any process of the same user, so a line can be forged. Bifrost
treats what the lines say as a hint for the display, never as the only reason for an action that
changes something:

- **Resume** and **Resume all** need the session list to agree that a parked row has stopped: no
  pid, and no entry in the last active list. A forged (or early) `session.end` parks a row at
  once, but while the active list still has its entry, Resume refuses it, so Bifrost never starts
  a second copy of a running session. That covers the 2.5 seconds or so after a start, when the
  entry has no pid and no status yet. After a stop the entry also stays in the list for a moment
  with no pid, and Resume refuses it until the entry goes, which is the safe side. The --all list
  runs on its own timer, so it can show a new session with no pid before any active list has it:
  such a row counts as listed until an active list read after it also lacks it. "After" goes by
  the order of the reads, which take turns because only one `claude agents` runs at a time, not
  by the clock, so a clock that steps back can't open a gap. Every parked session is in that
  state for the first seconds after Bifrost starts, until the second active poll (1 to 10
  seconds, by the Poll interval, or 15 seconds or more while the window is hidden). Resume and
  Resume all don't wait for that poll: they read the active list there and then, with "Checking
  sessions..." in the notice line, and decide on what it shows. If the list can't be read, they
  refuse the row with the reason (see "The check of the session list" in
  `docs/behaviour/actions.md`).
- **Delete** treats a row that only a line parked, while the active list still has its entry, as
  a running row: it stops an owned session and checks its tracked changes first, refuses an
  external session that runs in its terminal, and refuses a running row with no short ID. A row
  that only an --all read lists gets the same fresh read of the active list first, so Delete goes
  straight to `claude rm` when the session has stopped, stops it first when it's starting, and
  refuses it with the reason when the list can't be read.
- **The worktree delete** counts every row in the worktree as a sharer, parked or not, so a
  forged line can't make Bifrost remove a worktree that another session uses. `claude rm` keeps
  a worktree with unpushed commits or changes on its own.
- **Take control** needs the session list to agree that the session doesn't work: a session that
  the list shows as busy is refused, and one that it shows waiting on a prompt is
  refused as having an open prompt. So a forged `turn.complete`, which gives a yellow box, can
  never make Bifrost send SIGTERM to a Claude Code that works. In the moments after a start, when
  the entry has no pid yet, a line makes no Take control either: there's no process to signal,
  and a parked row isn't one that runs.
- **A send** of the session input is blocked while the session list shows the session waiting
  on a prompt, also when a line cleared the red box.
- **Approve** isn't in the native app yet. When it comes, it has to follow the same rule.

What a forged line can still change is what the rows show:

- A forged `session.end` parks a row. A sample of the session list with a pid that started after
  the park clears it, so for a row with a pid that's the next poll (2 s, or 15 s while the window
  is hidden). An entry with no pid never clears it, so such a row stays parked until a real
  session start.
- A forged `turn.complete` gives a yellow box. The box goes with the next real line of the mod,
  or once the session list has confirmed it and then shows the session busy again, so it can stay
  across polls.
- The time of a forged line (never later than its receipt) becomes the row's last event time, so
  a real event with an earlier time that arrives after it is skipped, and the row shows the
  forged time as its last activity.
- Rate limits only count from a session that the session list knows, and each window only when it
  resets between now and 8 days from now, so another program can't fake the plan's windows. A
  line whose windows all fail keeps the last good ones.
- The lines of session IDs that no row has are bounded: at most 1,000 events wait for a session
  to show, and at most 256 such session IDs keep any line data. The oldest goes first.
