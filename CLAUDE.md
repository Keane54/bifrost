# Bifrost native

The native Swift app. The Electron app is a behaviour reference only: build features the Swift and
AppKit way, never as a copy of the TypeScript code.

- Docs follow `docs/WRITING.md`: brief, humanised, explainer pages only for big architecture.
- Code comments and commit messages use the same natural voice as the docs, kept short: say what
  the code does and why, the way you'd explain it to a colleague. No em dash. Lines of 100
  characters or less.
- In-app text is friendly, plain English.
- Build it, verify it, ship it, and let everyday use show what's next (see "How a release happens").
- Run tests through `scripts/run-sandboxed.sh`; the full gate is `scripts/check.sh`.
- In a Swift test, `expectEqual(a, b)` checks that two things are the same, and `#expect` checks
  everything else, such as `!=`, a comparison with nil or any other condition. `expectEqual` is a
  plain function, so it costs far less to compile, and it says how two values or lists differ.
  `scripts/expect_equal.py` changes the old checks that surely mean the same, a folder at a time.
- A fake that needs Reviews goes in `BifrostReviewsTestSupport` and one that needs the chat or the
  canvas in `BifrostChatTestSupport`. Every test bundle waits for all that `BifrostTestSupport` uses
  to compile, so that one stays low.
- In `modules/`, `pnpm test` is the only full check of the TypeScript workspace. The commands in the
  README's "Build and test" for one test, one file, one package or a change, and `test:changed`,
  `test:types` and `test:coverage`, each run only part of it, so never take one of them passing for
  the whole workspace passing. Judge every Vitest run by its exit status, never its counts or the
  JSON's `success`: a type project whose tsc can't run fails the run while its tests still count as
  passed. While you work, run the file you're changing, then its package's `--project`, and leave
  `pnpm test` for the end, before you hand the work on. `test:changed` only follows imports, so it
  misses tests that run your code in a child process or read it from a file.
- The workspace's tests keep `node:assert/strict`, as they did under node:test, and new tests can
  use `expect`. Vite's loader runs the test files and is more forgiving than Node's, so a test that
  proves what real Node does (a child process, the CLI, a package's exports, the compiler, or code a
  generator writes) runs Node itself with `spawnSync(process.execPath, ...)`, asks
  `import.meta.resolve`, or has its project hand the files to Node with `server.deps.external`. A
  child that runs Vitest leaves the `VITEST` variables out of its environment. No test runs
  `scripts/pack.ts`, which clears and rebuilds `lib/`: test/pack-first.ts packs both packages once,
  before any test starts, and a test that needs them takes them with `inject('packed')` in a project
  that names that global set-up, as test/vitest-config.test.ts checks.
- Type tests are `*.test-d.ts` or `*.test-d.tsx` files that tsc checks in a `<package>:types`
  project rather than Node runs. Put every check, `@ts-expect-error` lines included, inside a named
  `test`, as an error outside one fails only the file. A type project's tsconfig extends the one its
  code is checked with, adds only `skipLibCheck`, and takes in its package's src as well as the type
  tests, as a module's globals, such as console, come from the framework it imports. The
  framework's files are checked again with `exactOptionalPropertyTypes` on in
  `framework:types-exact`, and a new type project goes on the list in test/vitest-config.test.ts.
- A test that tries one thing across many cases is a `test.each` or `describe.each` whose names
  say the case, such as `'$path $when, on a Bifrost $bifrost'`, rather than a loop in one test. Take
  the cases from the source of truth, such as the catalogue, the lock or a shared case table, only
  where that can't hide a defect, and work out what each case expects from something other than the
  code under test, such as comparing two revisions; where the code under test reads the same source,
  write the cases by hand.

## How a release happens

Bifrost is a personal productivity app with very few users, a large automated test suite and
corrections that ship quickly. The engineering is rigorous and the release process is light.

- **Finished means switched on.** A finished feature goes into the app everybody gets. No demo
  build,
  single-PR trial, acceptance period, "first" anything, checklist or separate yes for each switch
  stands before that. That nobody has used it by hand yet doesn't block a release, and neither does
  a risk that's only a theory.
- **What it does have to pass:** regression and integration tests, an independent review where it's
  warranted, realistic runs with fixtures and temporary repositories, and Debug and Release builds.
  Data loss, sending something twice, the wrong target, writes nobody asked for, leaked credentials
  and wider permissions get the full care every time. The app's own questions and consents stay.
- **If it's broken, fix it.** If a real correctness or security problem can't be solved now, say so
  and recommend something proportionate. What can wait goes in the backlog.
- **Decide the routine things yourself** and write down the larger ones, with the reason and the
  alternatives. Ask about real product decisions, risks that stay, anything destructive, and
  anything that needs the owner's credentials.
- **Building a feature that writes isn't leave to use it.** Agents never review, approve, push or
  change anything in somebody's real repositories while they test.
- **The introduction to a big release is yours to write.** When you prepare one, draft
  `docs/releases/<version>.md` from the finished work, as polished notes for the people who use
  Bifrost, and show it to the owner. semantic-release's own notes follow it. Small releases don't
  need one, and it never holds up a release ("Release notes" in `docs/release.md`).
- **The owner says yes to merging and publishing,** unless they've already said so for that release.
- The report at the end is short: what's in and on, what was tested, the real risks left, what's put
  off, and what's still needed to publish.

## The module system

Each part, and the one rule to keep to in it:

- `modules/protocol`: a JSON spec for each capability, and the generator. A call changes in its
  spec, never in a `*.generated.swift` file or a `generated` folder.
- `modules/framework`: what an author installs. `src/client`, `src/blocks` and `src/renderer` go
  into every built module, so they have to work on every Bifrost it supports.
  - `src/build` checks and bundles a module, and only a finished build ever reaches `dist`.
  - `src/build/compiler` is ModuleCompiler, the one type check every author's tool goes through.
    Only its `adapter.ts` imports TypeScript.
  - `src/dev` rebuilds on each save, with the same checks and publication as `build`.
  - `src/eir` is Eir, the remedies behind `bifrost-module fix`. It never applies a stale plan.
  - `src/testing` is the harness, which has to refuse whatever Bifrost would.
- `modules/framework/recipes`: example modules `inspect recipe` prints for people to copy. Packing
  stops unless each one builds and passes its tests.
- `modules/create-module`: the scaffold, which pins every version exactly. Its starters are copies
  of two recipes, made by the build.
- `modules/host-check` has the test modules, built as an author's are, `modules/test` and
  `modules/scripts` the workspace's tests and packing, `modules/capcheck` the compiler's benchmark.
- `Packages/Bifrost/Sources/Heimdall`: the Swift host, the only check that counts at run time.
- `Packages/Bifrost/Sources/BifrostModuleHost*`: the process a module runs in, which puts its
  sandbox on and proves it before it reads any input.

What to run for a change, with the `pnpm` ones from `modules/` after a `pnpm build`:

- Swift: the README's `run-sandboxed.sh` command with `--filter BlocksTests`, say, as a suite's
  type is named after the file it tests.
- The module host or `ModuleRuntime.swift`: `scripts/build-module-host.sh`, then
  `scripts/module-host-check/old-clients.sh`, the only tests here that run the real host.
- Blocks, limits, or the manifest, sample data, link or host protocol rules in Swift:
  `pnpm exec vitest run --project framework schema manifest build.test testing clean cuts`. They
  read the Swift as text, so if tidying it fails one, teach `test/swift-source.ts` the new form.
- A spec: `node modules/protocol/generate.ts`, then `pnpm exec vitest run --project protocol` and
  the Swift suites with `--filter 'CapabilityExamples|HostInventory|CallTests'`.

Where to start on something new:

- A call: its spec, then its service in `Heimdall/Services/Capabilities`. A new secret also goes in
  `TokenMask.swift` and `scripts/check_forbidden.py`, and a new outside service in `PRIVACY.md`.
- A block: `ui.json`, which both sides' rules and the component come from, then its view in
  `Heimdall/UI/Blocks` and its case in `BlockView.swift` there. A new kind of prop needs `PropType`,
  `PropRule` and its check on both sides too, and the build names what's missing. A block, prop,
  choice or icon can still come after a release, and "How `ui` grows" in
  `modules/protocol/README.md` says what that takes.
- A diagnostic: `src/build/compiler/index.ts` for the type check or `src/build/inputs.ts` for the
  bundle, then its words in `src/build/diagnostics.ts`, which every message and `inspect` read. Then
  run `node modules/framework/tools/tables.ts`, which writes its row in the build guide.
- A remedy: a file in `src/eir`, its request in `src/eir/index.ts` and its flag in `src/cli.ts`.
