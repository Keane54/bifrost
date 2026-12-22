# Processes, the claude program and the environment: behaviour

Bifrost runs a few programs of its own, mostly `claude` itself, and reads facts about others, such
as which terminal app a session runs in. This page covers how it runs a program, how it talks to
one that keeps running, which environment a child gets, how it finds claude when it starts, and
how it reads the details of a process without starting a program.

The code is in `BifrostFoundation` (`Services/ProcessRunner.swift`, `Services/ProcessLines.swift`,
`Services/CleanSpawn.swift`, `Services/ProcessChannel.swift`, `Model/HomeLocator.swift` and
`Model/AppIdentity.swift`) and in `BifrostSessions`
(`Services/ProcessInspector.swift`, `Services/ClaudeCLI.swift`, `Model/ChildEnvironment.swift` and
`Model/LoginEnvironmentText.swift`). Where the native app deliberately differs from the Electron
app, `docs/ports/process/DELIBERATE-DIFFERENCES.md` explains how and why.

## The process runner

`ProcessRunner.run(_:)` runs one program and gives back one `ExecResult`. It never throws, so every
way a run can end, from a timeout to a program that never started, comes back as a value that the
caller can check.

- The result holds how the run ended (`ExecEnd`), stdout and stderr. `succeeded` is true only for
  `exited(0)`.
- A run ends in one of six ways: `exited(code)`, `timedOut`, `overflow`, `cancelled`,
  `notStarted` or `signal(n)`. A program that exits with code 0 after the timeout counts as
  `exited(0)`, because it finished its work.
- The run and its spawn use the blocking executor, not a thread from Swift's pool, and a cancel or
  a timeout never waits for a spawn.
- No signal goes to a program after its termination handler has run. Foundation reaps the program
  just before it calls that handler, so the gap is very short.
- The default timeout is 10 s. At the timeout, the runner sends the command's kill signal (SIGKILL
  by default, so a program that ignores SIGTERM still stops), and the result comes when the
  program ends.
- A command can ask for SIGTERM instead, when a SIGKILL could leave its work half done. The
  program then gets a grace, 5 seconds unless the command gives another, on the runner's clock.
  If it hasn't ended by then, it gets SIGKILL, so a program that ignores SIGTERM can't hold a run
  for ever. One that ends within the grace gets no SIGKILL. The grace also starts when a cancel
  or the output limit sends SIGTERM. A cancelled run returns at once, unless its command waits for
  the end of the program (as the first-line read does), and then it returns after that end. A
  command can turn the grace off, and then it has to set its own limit for the wait; the first-line
  read never turns it off.
- The output limit is 1,048,576 bytes each for stdout and stderr. Output of exactly the limit is
  fine, and one byte more stops the program with `overflow`. The runner keeps the first
  1,048,576 bytes of each stream.
- A cancel of the calling task sends the command's kill signal and the result comes straight
  away. A task that's cancelled before the start starts no program.
- A command can ask to wait for its end (`waitsForEnd`). Then the result of a cancel comes only
  once the program has ended, after the grace and a SIGKILL if it needs them, so the caller knows
  that nothing of the run still runs. Such a command needs SIGKILL or a grace, or the wait could
  last for ever.
- A command can ask to own its process group (`ownsGroup`), which only a module job does.
  Foundation's `Process` starts each program as the leader of a group of its own, and the runner
  checks that straight after the start, killing a program that doesn't lead one so its run ends
  `notStarted`. Every signal then goes to the whole group and to the program itself, in case it
  has moved to another group, and one more SIGKILL goes to the group once the program has ended,
  unless a stop's SIGKILL already reached it while the program ran. So nothing the program started
  outlives the run, unless it left the group with `setsid` or `setpgid`, or was started through
  launchd (`open`, `launchctl` or an XPC service) and so was never in it. That last SIGKILL goes
  after Foundation has reaped the program, so if the group is empty by then and a new process got
  the same pid and made itself a group leader in that moment, it would get it. That needs the pid
  counter to come all the way round, so we don't expect to see it. A program that ends before the
  check keeps its result.
- With no input, stdin is empty and closed. A program that ends before it reads its input still
  gives its result, and the app doesn't crash (Bifrost handles EPIPE).
- A name with no slash is looked up on the `PATH` of the command's environment, or on
  `/usr/bin:/bin` when there's no `PATH`. That's `ProgramLookup`, the app's one lookup. Empty and
  relative folders are skipped, and only a regular file that the user can run counts, never a
  folder.
- Output is read as UTF-8, and a byte that isn't valid UTF-8 becomes U+FFFD.

When a run doesn't succeed and the program wrote nothing to stderr, the runner fills stderr with a
native Swift text:

| How the run ended | stderr |
| --- | --- |
| A signal ended the program | `<program> stopped with signal <n>.` |
| The time limit stopped the program | `<program> did not finish within <n> s.` |
| The output went over the limit | `The output is over the limit of <n> bytes.` |
| A cancel stopped the program | `Bifrost stopped the program.` |
| The program didn't start | `Cannot start <program>: <reason>.`, or `Cannot start <program> in <folder>: <reason>.` when the folder is the problem |

## Stopping at the first line that fits

Some programs only need to run until they print one particular line. The Daily update probes the
MCP servers this way: the first event of `claude -p` lists the servers, and nothing after it
matters. `ProcessLines.firstLine(_:where:)` runs the program, hands each line of stdout to a test,
and stops the program at the first line the test accepts, which it then returns. It runs on the
same process core as the process runner, so the start, the limits, the kill signal and the grace
work exactly as above; only the split into lines is its own.

- A line ends at each LF, and a CR just before the LF isn't part of it. When the program ends by
  itself, the text after the last LF is the last line. Empty lines never reach the test.
- stdin is empty and closed, as for any command with no input.
- The program also stops at the command's time limit, at its output limit and when the caller is
  cancelled. Each stop sends the command's kill signal, and a SIGTERM turns into SIGKILL after the
  command's grace (5 seconds unless it gives another).
- The call always waits for the program to end, also after a stop or a cancel. The signal goes to
  the program only, so a child that the program started can outlive it.
- After a stop the call doesn't wait for stdout to close. If the program ends by itself with no
  accepted line while a child of it still holds stdout open, the call ends at the time limit.
- With no accepted line, or a program that didn't start, the result is nil.

## Talking to a program that keeps running

A module host keeps running for as long as its module does, and Bifrost talks to it in lines both
ways. `ProcessChannel` is the long-lived sibling of the runner for that, and `CleanSpawn` is how
it starts the program.

- `CleanSpawn` uses posix_spawn rather than Foundation's `Process`, because `Process` can't reset
  the signal handlers or the signal mask, so a child would start with whatever Bifrost ignores or
  blocks. The child gets every signal at its default, an empty mask, utility QoS, an empty
  environment and the folder `/`. It only gets its three pipes, as every other descriptor closes,
  even one that isn't marked close-on-exec. That's the PTY start's flag set without
  `POSIX_SPAWN_SETEXEC`.
- The program needs an absolute path, since nothing is looked up on a `PATH` and the child starts
  in `/`. The spawn runs on the blocking executor, like the runner's.
- Lines go in and out without their LF, and the channel adds and strips it.
- Nothing reads stdout until the caller asks for a line, and then only until it has one, 64 KiB at
  a time. A child that writes faster than Bifrost reads fills the pipe and waits, so the pipe
  itself is the back-pressure and an unread child uses no CPU.
- The caller gives each read a line limit, and the read fails as soon as the unfinished line
  passes it, so a child can't make Bifrost hold more than the limit and one read. A last line with
  no LF at the end of stdout is dropped, as it may have been cut short.
- Lines into the child go through a bounded outbox. `offer` refuses a line when the outbox is
  full, and `send` waits its turn for room, so lines always keep their order. One pump writes the
  outbox to stdin, and waits on the pipe when it's full.
- A child that closes its stdin or ends gives the pump a broken pipe error, never a SIGPIPE, and
  the outbox takes no more lines after that. Closing the outbox lets the lines already in it go
  out, then closes stdin so the child sees the end.
- Stderr is read all the time, but only its last bytes are kept, as many as the caller asks for,
  to log when a host ends badly. Once the child has been reaped the tail holds everything it
  wrote, even if a grandchild still holds stderr open.
- The footprint comes from `proc_pid_rusage`, and there's none once the child has been reaped.
- `kill()` sends SIGKILL only while the child hasn't been reaped. The reap, every signal and every
  footprint read happen under one lock, so nothing ever goes to a pid that the system has handed
  to another process.
- A cancel ends every wait: a read gives no line, a waiting send gives false, and the pump stops
  and closes stdin. A cancelled wait for the exit kills the child, so it still ends with the real
  exit.
- Dropping the channel closes its pipes, and kills and reaps a child that hasn't been reaped yet.

## The child environment

A child must never see the terminal or the Claude Code session that started Bifrost, because
Claude Code changes how it behaves when it sees those variables. Started from Finder, Bifrost
doesn't have them anyway, so removing them keeps a development run the same as a real one.

- The environment drops `CLAUDECODE`, `TERM_PROGRAM`, `TERM_PROGRAM_VERSION`, `TERM_SESSION_ID`
  and every key that starts with `CLAUDE_CODE_` or `WARP_`. All other keys stay, and so does
  `CLAUDE_CODE_OAUTH_TOKEN`: it has the prefix, but it's a plan's long-lived token that you set
  yourself, and says nothing about a session. For the same reason the variables that choose a cloud
  provider stay: `CLAUDE_CODE_USE_BEDROCK`, `CLAUDE_CODE_USE_MANTLE`, `CLAUDE_CODE_USE_VERTEX`,
  `CLAUDE_CODE_USE_FOUNDRY`, `CLAUDE_CODE_USE_ANTHROPIC_AWS` and
  `CLAUDE_CODE_USE_ANTHROPIC_GOOGLE_CLOUD`. The ones that skip a provider's own sign-in
  (`CLAUDE_CODE_SKIP_BEDROCK_AUTH` and the like) still go.
- A PTY child also gets `TERM=xterm-256color` and `COLORTERM=truecolor`. A claude run without a
  terminal gets neither.

## Which account pays

An API key in your shell is often there for another program, but Claude Code uses
`ANTHROPIC_API_KEY` ahead of your plan: always in a print run, and in a session once you've said yes
to it. So Bifrost only lets the key into what it runs when it knows that no plan would pay, and
while you have a plan none of its runs get it. `ClaudeAccount` holds that rule and `ClaudeRunner`
asks it for the environment of each run, so the session list, new sessions, chats, reviews, ticket
jobs, the daily update and module jobs all follow it.

Bifrost asks with `claude auth status --json`, run without the key, and goes by the method in the
answer:

| Method | What it means | The key |
| --- | --- | --- |
| `claude.ai` | You're signed in with a plan | Stays out |
| `oauth_token` | The long-lived token of a plan, from your shell or Claude Code's own settings | Stays out |
| `none` | Nobody is signed in without the key | Goes in |
| `api_key`, `api_key_helper` | You gave Claude Code a key of its own | Goes in |
| `third_party` | You use a cloud provider, which comes before the key | Goes in |
| Anything else | A sign-in this version has no name for | Stays out |
| No answer that Bifrost can read | The account isn't known | Stays out |

- With a key in the environment Bifrost asks before anything else runs. If that check fails, the
  start goes on and three more checks follow, after 2, 10 and 30 seconds.
- A new session, a resume, a print run and the trust terminal of Reviews ask again just before they
  start, as Take control does before it ends the session in your terminal, but only when they'd get
  the key or when the account isn't known. So a sign-in with a plan counts from the next run, and
  with a plan or without a key nothing ever waits for a check. Runs that start together share one.
  The session list and the other short commands don't ask, as they don't use a model.
- The attach of a chat doesn't ask either, and nor does the one a hidden send makes, as a check on
  each chat would slow them all down for a rare case. It normally shows a session that's already
  running. But if the session stopped since the last read of the list, Claude Code can start it
  again at the attach, and just after a sign-in that nothing has noticed yet, that start still has
  the key.
- While the account isn't known, those runs don't start, and the place you started them from says
  "Bifrost couldn't check which account pays, so it didn't start this, as your API key could be
  billed. Try again, or look in Settings > General." Each new try checks again first. The trust
  terminal still opens, without the key. A plan that's known stays known when a later check fails,
  as it only keeps the key out.
- A plan that's known isn't asked about before a run, so a sign-out to go back to the key counts
  once Settings opens or Bifrost restarts. Until then the runs start without the key and aren't
  signed in.
- Settings > General says who pays, under Account that pays. It asks each time Settings opens, and
  again with Check again.
- When `ANTHROPIC_BASE_URL` is an address with a host other than `api.anthropic.com`, the key
  belongs to that gateway, and `ANTHROPIC_AUTH_TOKEN` comes before the key. You set those up for
  Claude Code itself, so with either of them the environment stays whole and no run waits for a
  check. A key that Claude Code's own settings give it stays too.
- With one of the cloud provider variables switched on (`1`, `true`, `yes` or `on`), the provider
  pays, as it would in your terminal. The key has no use there, so it stays out and no run waits for
  a check.
- A terminal you open keeps your key, also one that Open in terminal opens, as it gets its
  environment from your shell.

The background service of Claude Code is the one place this can't reach. The first session starts
it, and it hands the environment it started with to the sessions after that. So if Bifrost started
it while a key was all you had, or a terminal did with the key in its shell, later sessions can
still get the key after you've signed in with a plan. Bifrost can't read what the service has and
never stops it, because your sessions run in it. Settings says so when you have a plan and a key. To
clear it:

1. Run `claude daemon stop --any --keep-workers` in a terminal. That stops the service and leaves
   the sessions running.
2. Start a new session in Bifrost straight away, which starts a fresh service without the key.
   Claude Code's documentation says the running sessions stop when there's no service for about a
   minute. A service that you start from a terminal with the key in its shell has the key again.
3. Stop and resume the sessions from before the sign-in, the ones of your pull requests as well.
   They keep the key they started with until then.

These steps follow Claude Code's documentation and haven't been tried with an account. It goes the
other way as well: a service that started without the key may not give it to a session later, even
when the key is all you have.

## Finding claude when the app starts

When you start Bifrost from Finder or the Dock, it inherits launchd's short `PATH`, which can miss
the folder that claude lives in. So at the start, Bifrost asks your login shell where claude is,
and which environment to run it in.

- The app runs one interactive login shell: the shell it's given, else `SHELL`, else `/bin/zsh`.
  An interactive shell also reads `.zshrc`, which can add claude's folder to the `PATH`.
- The shell only gets `HOME`, `USER`, `LOGNAME`, `SHELL`, `LANG` and `TMPDIR`, so the path of
  claude comes from the same environment that the claude runs get.
- The script prints `command -v claude` between two claude markers, then `/usr/bin/env -0`
  between two env markers. The shell can print a banner or other text outside the markers.
- The shell has 5 s. On a timeout, a failure, or output that doesn't parse (a missing marker, an
  entry with no `=` or with an empty key, or no `PATH`), the app uses its own environment and logs
  one line with the reason and the time the shell took.
- The path of claude is the last line between its markers, and only an absolute path counts, so
  an alias doesn't.
- If the shell gives no path, the first claude on the app's own `PATH` wins, then the first
  runnable one of `~/.local/bin/claude`, `/opt/homebrew/bin/claude` and
  `/usr/local/bin/claude`.
- With a test home, the app uses the first claude on its own `PATH`, with its own environment,
  and never runs a real login shell.
- Without claude, the app reads no session list and logs `Bifrost cannot find claude, so it does
  not read the session list.` Each Overview then shows `Bifrost can't find Claude Code. Install
  it, then open Bifrost again.` in its error line. Try again in Settings > Live details, in Skills
  or in the Setup dialog runs the same lookup, login shell included, and the start goes on if it
  finds claude ([shell.md](shell.md)).

## Running claude

- Each claude run gets the child environment made from the login environment, and never gets
  input, because claude adds piped stdin to its prompt.
- A print run (`claude -p`: the daily update, its probe, the ticket jobs and the module jobs) also
  gets `CLAUDE_CODE_DISABLE_FILE_MENTIONS=1`, on top of the clean environment. Claude Code opens
  every file that an `@path` in a prompt names, anywhere on the Mac, with no tool call and without
  asking, so without it a review comment or a ticket could pull a file of yours into a run that
  nobody is watching. `ClaudeRunner` adds it to every run with `-p` or `--print` in its arguments,
  so one that goes through it can't forget it, and the probe, which builds its own command, takes
  its environment from the same place. No other command gets it, because any of them can start the
  background service of Claude Code, which hands its own environment to your sessions, and there
  your mentions have to keep working.
- `listAgents` runs `claude agents --json`, with `--all` only when asked, and a 10 s limit. A run
  that doesn't succeed gives its trimmed stderr as the error, or, when stderr is empty, a text for
  how it ended (for example `claude stopped with code <n>.`).

## The process inspector

To find which terminal app a session runs in, and to read a session's terminal, Bifrost reads
process details through the process APIs of macOS. It never starts a program for this, because
every program start is slow on a Mac with an endpoint scanner (user decision, 2026-11-16).

- To find the terminal app of a process, the inspector walks up its parents one process at a
  time. `proc_pidinfo` gives the parent PID, and the command is `argv[0]` (from `sysctl` with
  `KERN_PROCARGS2`), as `ps -o comm=` shows it.
- For another user's process, or when that read fails, the command is the executable's path
  (`proc_pidpath`), and failing that the kernel's short name, as for a zombie.
- The same read gives the command of a single process, with its start time from the same
  `proc_pidinfo` call (`identity(of:)`). The session actions check both before they signal
  anything.
- The first process whose command lies inside an app bundle (`.app/`) gives the terminal app. The
  walk stops at PID 1 or below, at a missing process, at a loop, and after 64 steps. It only reads
  the chain of parents, never the whole process table.
- To find the `claude attach` clients of background sessions (`attachClients(own:)`), one
  `sysctl` call with `KERN_PROC_UID` lists every process of the user with its controlling terminal
  and start time. `claude attach` needs a terminal, so only the processes that have one get their
  arguments read, which is usually a few dozen out of several hundred. A command line counts when
  `argv[0]` ends in `claude`, `argv[1]` is `attach` and exactly one argument that isn't an option
  follows, with no more than eight arguments in all. Each client then gets the same walk up its
  parents, and a client whose walk reaches Bifrost's own process is one of Bifrost's own attaches,
  so it's left out. A client with no app on its walk keeps no app.
- The terminal device of a PID comes from `proc_pidinfo`, and the size of a terminal from
  `ioctl(TIOCGWINSZ)` on the device, opened read-only and never as the app's controlling
  terminal. A size that isn't valid gives none. `docs/behaviour/pty.md` has the rules of the size
  read.

## The test home and the app's identity

Tests must never touch your real files, so the development app can run against a safe folder that
stands in for your home.

- `BIFROST_TEST_HOME` moves the development app to that folder. The release app ignores it.
- The value must be an absolute path, and the check refuses `/`, your real home and any parent of
  it, also through a symbolic link and with different letter case.
- The app writes its shared state into the test home, so the check also refuses a folder inside
  the real data of Claude Code and Bifrost: `~/.claude`, `~/.claude.json`, `~/.bifrost`,
  `~/.bifrost-native-dev` and the two Bifrost folders in `~/Library/Application Support`. These
  are the folders that the test sandbox refuses.
- A refused value stops the app, so it never falls back to the real home by mistake. The app
  shows an alert, `<name> can't start`, with `Bifrost can't use the test home <value>. Use an
  absolute folder that isn't /, your home folder, a parent of it, or a data folder of Claude Code
  or Bifrost.`
- An empty value is refused too, and shows as `(empty)`.
- The bundle ID of the development app ends with `.native-dev`, and the release and development
  apps never share data folders.

The helper keys that run the app binary as Node, the latin1 option and the flags of Node's
`execFile` weren't ported, because the Swift runner has no use for them.
