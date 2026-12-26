# How Bifrost is put together

This page is for anybody about to change the Swift app. It says which part does what, how the parts
reach each other and how they're tested. What each feature does is in [`behaviour/`](behaviour/),
and the table in "From a feature to its code" leads from one to its code and its page.

## The targets

Nearly all of the app is in one Swift package, `Packages/Bifrost`, and the Xcode project adds little
more than the app delegate, the updater and the bundled files. The package is split into targets,
which are modules the compiler builds one by one, and `Package.swift` lists them so that each one
only uses targets above it in the list. They fall into five layers:

| Layer | Targets | What they're for |
| --- | --- | --- |
| Base | `BifrostFoundation`, `BifrostLayout`, `BifrostLook`, `BifrostKeyboard` | Running programs, `claude` included, and writing files safely, what goes in the log, the frames on the canvas, colours, controls and how written text is drawn, shortcuts |
| Sessions | `BifrostSessions` | The list of Claude Code sessions, which nearly every feature reads, and what you can do to one |
| Features | `BifrostReviews`, `BifrostDailyUpdate`, `BifrostLive`, `BifrostDictation`, `BifrostHealth`, `Heimdall` | One feature each |
| What you see | `BifrostSettings`, `BifrostChat`, `BifrostWindows`, `BifrostReviewsUI` | The Settings window, the chats, the main window with its panels, and everything you see of Reviews |
| The app | `BifrostApp` | Starting and quitting, and joining the rest |

The features don't import each other, which keeps a change to one from breaking another. The
compiler would let you add such a dependency with one line, so it's up to you not to. The layer
above can use any feature it shows, and that's where some of their views are: those of the Daily
update in `BifrostWindows` and those of Live details in `BifrostSettings`. Heimdall, dictation and
Health have their own.

A module, which is an add-on panel somebody else wrote, never runs inside the app. It runs in
`BifrostModuleHost`, a separate program that Heimdall starts and talks to, and the two only share
the messages in `BifrostModuleHostCore`. The [Heimdall and modules
explainer](explainers/heimdall.html) shows how that works.

## From a feature to its code

The folders are in `Packages/Bifrost/Sources`, and each target's tests are in `Tests/<target>Tests`.
The pages are in `docs/behaviour`.

| Working on | Rules and services | Views | Pages |
| --- | --- | --- | --- |
| Pull requests: rounds, CI, merge conflicts | `BifrostReviews`, such as `Model/Conflict` | `BifrostReviewsUI` | `reviews` |
| The review window (PR Workspace) | `BifrostReviews`: `Model/Queue`, `Diff`, `Draft` | `BifrostReviewsUI/UI/Workspace` | `review-window`, `review-code`, `review-diff` |
| Sessions, the Overview, actions | `BifrostSessions` | `BifrostWindows/UI`: `Overview`, `Actions` | `registry`, `overview`, `actions`, `input` |
| Alerts, usage, the Event log | `BifrostSessions` | the same | `alerts`, `usage`, `panels` |
| Chats, dictation | `BifrostChat`, `BifrostDictation` | the same | `chat`, `pty`, `dictation` |
| The Daily update | `BifrostDailyUpdate` | `BifrostWindows/UI/DailyUpdate` | `daily-update` |
| The main window, frames, menus | `BifrostLayout`, `BifrostWindows` | `BifrostWindows` | `windows`, `menu` |
| Settings, with a section for each feature, such as `ModulesSection.swift` | `BifrostSettings` | the same | `settings` |
| Shortcuts | `BifrostKeyboard` | `BifrostWindows/UI/KeyCommands.swift` | `keys` |
| Live details, bundled skills | `BifrostLive` | `BifrostSettings` | `live`, `skills` |
| Service status, Performance | `BifrostHealth` | the same | `health` |
| Running modules | `Heimdall` | the same | `modules` |
| Running programs and `claude`, saved files, log records | `BifrostFoundation` | | `process`, `stores` |
| Start, quit, joining it all up | `BifrostApp` | `BifrostApp/UI/Shell*.swift` | `shell` |

## Inside a target

Most targets have up to three folders. `Model` holds rules and values, with no files, processes or
network, so a test can check them as plain values. `Services` does the work that reaches outside,
and `UI` holds the views and the models behind them. `scripts/check_forbidden.py` fails when a file
is outside the three, or when `Model` or `Services` imports a UI framework. It also holds the rules
that keep people's things safe, such as which file may read the Keychain, start a terminal or write
to GitHub.

In the two Reviews targets a rule also stands without the folders above it, so `Model` never names a
type that `Services` or `UI` declares. `scripts/check_rules.py` fails when it does.

A type is internal until another target needs it, and then it's `package`. `public` is only for what
the app target in the Xcode project uses. That way the word tells a reader who depends on a type.

## How the parts reach each other

`Shell`, in `BifrostApp`, makes the main window and the panels. A feature that needs something from
elsewhere takes it as a closure, and the shell fills that in. The Modules section of Settings, for
example, shows what's installed without knowing Heimdall at all, as the shell hands it a set of
links. So a change that needs a new fact from another feature usually touches the feature, its view
and a line or two of the shell.

Each saved file has one store that owns it, and [`stores.md`](behaviour/stores.md) lists most of
them. Bifrost waits for their last saves when it quits, so a new store has to be part of that
(`Shell.quit`). The order in which everything starts is in [`shell.md`](behaviour/shell.md).

## How it's tested

Every target has a test bundle named after it, such as `BifrostReviewsTests`, and most suites are
named after the file they test. Tests run through `scripts/run-sandboxed.sh`, which keeps them away
from your real Claude Code files, the network and the Keychain. They work with a fake `claude`, a
fake `gh` and a home folder of their own.

While you work, build one bundle and run the suites that go with your change. The README has [the
two commands](../README.md#build-and-test). SwiftPM's `--filter` only picks what runs, never what
gets built, which is why the first command names the bundle. A bundle that needs more of the app
takes longer to build, so put a test in the lowest one that can prove the point: a rule in its
feature's own bundle, and only the joining in `BifrostAppTests`.

The shared fakes are in three targets for the same reason. `BifrostTestSupport` is under every
bundle, so it stays small. Fakes that need Reviews go in `BifrostReviewsTestSupport`, and those that
need a chat or the canvas in `BifrostChatTestSupport`.

GitHub runs all of `scripts/check.sh` on every pull request: every bundle, the module workspace, the
Debug and Release builds and a smoke test of the app. A new test target needs a place in one of the
shares in `scripts/check-tests.sh`, and the check fails until it has one.
