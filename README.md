<div align="center"><img width=150 src="docs/images/bifrost-icon.png" /></div>

<h1 align="center">Bifrost</h1>

<div align="center">

[![CI][ci-badge]][ci] [![Release][release-badge]][release]

[![Swift][swift-badge]][swift] [![SwiftUI][swiftui-badge]][swiftui]
[![AppKit][appkit-badge]][appkit] [![SwiftTerm][swiftterm-badge]][swiftterm]
[![Sparkle][sparkle-badge]][sparkle]

[![Conventional Commits][cc-badge]][cc] [![semantic-release][sr-badge]][sr]

</div>

[ci-badge]: https://github.com/Keane54/bifrost/actions/workflows/ci.yml/badge.svg?branch=main
[ci]: https://github.com/Keane54/bifrost/actions/workflows/ci.yml
[release-badge]: https://github.com/Keane54/bifrost/actions/workflows/release.yml/badge.svg
[release]: https://github.com/Keane54/bifrost/actions/workflows/release.yml
[swift-badge]: https://shieldcn.dev/badge/Swift.svg?size=xs&logo=swift&logoColor=ffffff&color=f05138
[swift]: https://www.swift.org/
[swiftui-badge]: https://shieldcn.dev/badge/SwiftUI.svg?size=xs&color=0a84ff
[swiftui]: https://developer.apple.com/xcode/swiftui/
[appkit-badge]: https://shieldcn.dev/badge/AppKit.svg?size=xs&color=262626
[appkit]: https://developer.apple.com/documentation/appkit
[swiftterm-badge]: https://shieldcn.dev/badge/SwiftTerm.svg?size=xs&color=262626
[swiftterm]: https://github.com/migueldeicaza/SwiftTerm
[sparkle-badge]: https://shieldcn.dev/badge/Sparkle.svg?size=xs&color=262626
[sparkle]: https://sparkle-project.org/
[cc-badge]: https://shieldcn.dev/badge/Conventional_Commits.svg?size=xs&logo=conventionalcommits&logoColor=ffffff&gradient=fe5196%2C+f77062
[cc]: https://www.conventionalcommits.org/
[sr-badge]: https://shieldcn.dev/badge/semantic--release.svg?size=xs&logo=semanticrelease&logoColor=ffffff&color=494949
[sr]: https://github.com/semantic-release/semantic-release
[dmg]: https://github.com/Keane54/bifrost/releases/latest/download/Bifrost-arm64.dmg

Bifrost is a native macOS app for Claude Code. It shows every Claude Code session on your Mac in
one window, and you can run them all from there. Panels float inside the window, and you can move,
resize, snap and stack them, then save the layout by name.

## What it does

- Lists your sessions and keeps the list up to date every couple of seconds.
- Starts new sessions in the background. Each chat window is the real Claude Code terminal of a
  session.
- Takes control of a session that runs in another terminal app, such as Warp.
- Flashes a session that needs you, with an optional notification and sound.
- Shows each session's model and context use (with the optional Live details mod), and your 5-hour
  and 7-day limits.
- Hands a session's work over to a fresh session.
- Watches your GitHub pull requests. Huginn, its review agent, drafts reviews, answers comments on
  your own PRs, and works on merge conflicts and failed checks. You decide what goes out.
- Lets you review a pull request in a window of its own: read what changed, write comments and
  private notes, apply fixes and submit it all together. Select some code and press E to have it
  explained.
- Runs modules, which are extra panels you install, each with only the permissions you give it.
- Drafts your daily team update.
- Lets you dictate into a chat: hold Space and talk.

## Requirements

- A Mac with Apple silicon and macOS 26 or later.
- The Claude Code CLI (`claude`), on the PATH of your login shell.
- The GitHub CLI (`gh`) for Reviews, logged in with `gh auth login -s workflow`, so that
  Bifrost can push a merge that changes a workflow file.

## Install

1. Download [Bifrost for Apple silicon][dmg] from the
   [latest release](https://github.com/Keane54/bifrost/releases).
2. Open the DMG and drag Bifrost to Applications.
3. Open Bifrost. A panel offers the optional features, and you can change them later in Settings.

Bifrost updates itself after that, and you can turn automatic checks off under Updates in Settings.
If you used the Electron version, it updates to this one by itself and keeps your layouts and
settings.

## Build and test

You need Xcode 27.3 or later. On a new Mac, also install the Metal Toolchain once:

    xcodebuild -downloadComponent MetalToolchain

CI runs the full check on every pull request, so you don't need to run it before each commit. When
you do want all of it on your own Mac, it's one command:

    scripts/check.sh

To hear of a broken rule before CI does, switch on the hook that checks what you've staged before
each commit. It takes a second or two and never changes a file, and you only do this once for the
clone and all its worktrees:

    git config core.hooksPath scripts/hooks

The check also builds and tests the module workspace in `modules/`, so it needs Node 26.13 or later
and pnpm, and its `modules-install` step needs the network, as it installs the workspace from its
lockfile and fills pnpm's cache for the scaffold's offline test. To run only the workspace's
checks, use `pnpm --dir modules test`, which builds, type-checks and runs every suite once. It's
the only command that checks everything, and the one CI runs. `pnpm --dir modules lint` checks the
workspace's lint and layout with Biome, as a new module's `pnpm lint` does, writing nothing.

The workspace's tests run on Vitest. From `modules/`, once `pnpm build` has built the framework:

    pnpm exec vitest run host-check/test/checks.test.ts -t aSignalIsLogged   # one test
    pnpm exec vitest run host-check/test/checks.test.ts                       # one file
    pnpm exec vitest run --project host-check                                 # one package
    pnpm exec vitest run --reporter=json --outputFile=.build/vitest.json      # results as JSON
    pnpm test:changed           # the tests that import what you changed, or pass a branch
    pnpm test:types             # the type tests, which tsc checks
    pnpm test:coverage          # V8 coverage, in modules/coverage as text, HTML and JSON

None of these is the full check, as each runs part of the suite or, like the JSON and coverage runs,
skips the build and the type check, so `pnpm test` is what says the workspace passes. Judge any run
by its exit status alone: when a type project's tsc can't run, Vitest exits with 1 but still counts
its type tests as passed, and its JSON can say `"success": true`. Coverage has no thresholds yet, as
V8 can't see code that runs bundled in a vm or in a child process, and they wait until that code is
accounted for. A coverage run with `--project` reports nothing, as Vitest 5.1.2 reads the include
list from the project's own folder, so narrow one with file paths instead. `pnpm test:watch` and
`pnpm test:ui` are there when you want them.

For a small change, check as you go with the narrowest of these that reaches what you changed, and
run the whole suite once at the end: the file you're working on while you work on it, which takes
seconds, then its package's project, then `pnpm test` before you hand the work on, merge or
release. Pick the project rather than `test:changed` to see a change through, as `test:changed`
and `vitest related` only follow imports. They miss a test that runs your code in a child process,
such as the framework's command, the generator, `pack.ts` or a scaffolded module, and one that
reads a file rather than importing it, such as a fixture, a template or a capability spec, while a
package's project holds all of them.

Vitest runs two workers on CI and, locally, the Mac's cores less four, from two up to eight. Set
`VITEST_MAX_WORKERS` or pass `--maxWorkers` to pick another number for a run.

Swift tests go through the test sandbox, which keeps them away from your real Claude Code files, the
network and the Keychain. As it has no network, fetch the packages once first:

    swift package resolve --package-path Packages/Bifrost --scratch-path .build/pkg

Then build the one test bundle you need and run some of its suites, with the flags the check uses,
so they share a build:

    scripts/run-sandboxed.sh swift build --package-path Packages/Bifrost \
        --scratch-path .build/pkg --disable-sandbox -Xswiftc -warnings-as-errors \
        --product BifrostKeyboardTests &&
    scripts/run-sandboxed.sh swift test --package-path Packages/Bifrost \
        --scratch-path .build/pkg --disable-sandbox -Xswiftc -warnings-as-errors \
        --skip-build --test-product BifrostKeyboardTests --filter HoldGateTests

Tests never touch a real Claude session. They use the fake `claude` in `scripts/fake-claude/`.

## Running the app

Run only the Debug app. Open `Bifrost.xcodeproj` and build the `Bifrost` scheme, which makes
`Bifrost Dev.app`. It keeps its data apart from the released app. Never start the Release build:
CI builds releases, as [`docs/release.md`](docs/release.md) explains.

To try the review window on your real pull requests next to the Bifrost you use, build Bifrost
Inside, which can read GitHub but not write there, and keeps everything in `~/.bifrost-inside`:

    scripts/inside.sh build
    scripts/inside.sh open
    scripts/inside.sh remove

`scripts/inside.sh trial build OWNER/REPO NUMBER` makes a third app, Bifrost Trial, for trying what
Bifrost sends on the real GitHub. It may only write to that one pull request, as
[`docs/behaviour/shell.md`](docs/behaviour/shell.md) says under "The trial build".

The session actions run the real `claude` on your real sessions, so try them on sessions named
`bifrost-test-...` first.

The Release app carries its own module host, and Bifrost Dev runs modules once you've built one:

    scripts/build-module-host.sh

The script builds the host into `.build/module-host` and signs it ad hoc, and `scripts/check.sh`
runs it too. Bifrost Dev looks for the host as it starts, so build the host first, or quit Bifrost
Dev and open it again afterwards. Then turn on Developer mode in Settings > Modules and load a
module's folder. The host check's test module is a good first one. Build it from the repo root:

    pnpm --dir modules install --frozen-lockfile --ignore-scripts
    pnpm --dir modules build
    pnpm --dir modules/host-check build

Then load `modules/host-check/dist`. [`docs/behaviour/modules.md`](docs/behaviour/modules.md) has
the rest, and to write a module of your own, start with
[`docs/writing-modules.md`](docs/writing-modules.md).

Slack connects from Settings > Modules too. Bifrost Dev's sign-in comes back through
`bifrost-dev://`, which macOS gives to just one Bifrost Dev, and every work tree's Debug build
claims it, so with more than one around the callback can land in another copy, which ignores it,
and the sign-in times out.

## Repo layout

| Path | What |
| --- | --- |
| `App/Bifrost/` | The app target. `Resources/` holds the Live details mod and the skills that the app bundles |
| `Packages/Bifrost/` | The Swift package, with one module for each area of the app |
| `Config/` | Build settings, those of Bifrost Inside and the trial build too, and the Debug app's Info.plist |
| `scripts/` | The check script, the test sandbox, the smoke test and the fake `claude` and `gh` |
| `tools/bench/` | The performance bench |
| `modules/` | The module workspace: `protocol`, the specs that the calls on both sides are generated from, the framework and the scaffold that go to npm, and the host check's test modules. The map in [`docs/module-framework.md`](docs/module-framework.md) says where each part is and what to run when you change it |
| `tools/module-host-check/` | The host check app, which runs the real module host the way Bifrost does |

## Docs

- [`docs/behaviour/`](docs/behaviour/) says what each feature does, in detail.
- [`docs/architecture.md`](docs/architecture.md) says how the app is put together and tested.
- The explainer pages show how the biggest parts fit together:
  [canvas and panels](docs/explainers/canvas-and-panels.html),
  [sessions and attach](docs/explainers/sessions-and-attach.html),
  [keyboard input](docs/explainers/keyboard-input.html),
  [Live details and skills](docs/explainers/live-and-skills.html),
  [Reviews](docs/explainers/reviews.html) and
  [Heimdall and modules](docs/explainers/heimdall.html).
- [`docs/writing-modules.md`](docs/writing-modules.md) is the way in to writing a module, and
  [`docs/module-framework.md`](docs/module-framework.md) to changing the framework it's built with.
- [`docs/release.md`](docs/release.md) explains releases.
- [`PRIVACY.md`](PRIVACY.md) says what Bifrost keeps and sends, Slack included.
- [`docs/WRITING.md`](docs/WRITING.md) explains how to write the docs.
