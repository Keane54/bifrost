# Bifrost native

The native Swift app. The Electron app is a behaviour reference only: build features the Swift and
AppKit way, never as a copy of the TypeScript code.

- Docs follow `docs/WRITING.md`: brief, humanised, explainer pages only for big architecture.
- Code comments and commit messages use the same natural voice as the docs, kept short: say what
  the code does and why, the way you'd explain it to a colleague. No em dash. Lines of 100
  characters or less.
- In-app text is friendly, plain English.
- Run tests through `scripts/run-sandboxed.sh`; the full gate is `scripts/check.sh`.
- In `modules/`, `pnpm test` is the only full check of the TypeScript workspace. The commands in the
  README's "Build and test" for one test, one file, one package or a change, and `test:changed`,
  `test:types` and `test:coverage`, each run only part of it, so never take one of them passing for
  the whole workspace passing. Judge every Vitest run by its exit status, never its counts or the
  JSON's `success`: a type project whose tsc can't run fails the run while its tests still count as
  passed.
- The workspace's tests keep `node:assert/strict`, as they did under node:test, and new tests can
  use `expect`. Vite's loader runs the test files and is more forgiving than Node's, so a test that
  proves what real Node does (a child process, the CLI, a package's exports, the compiler, or code a
  generator writes) runs Node itself with `spawnSync(process.execPath, ...)`, asks
  `import.meta.resolve`, or has its project hand the files to Node with `server.deps.external`. A
  child that runs Vitest leaves the `VITEST` variables out of its environment, and a test that runs
  `scripts/pack.ts`, which clears and rebuilds `lib/`, goes in the `workspace:packages` or
  `create-module` project, which run one file at a time after every other project;
  test/vitest-config.test.ts lists those tests.
- Type tests are `*.test-d.ts` or `*.test-d.tsx` files that tsc checks in a `<package>:types`
  project rather than Node runs. Put every check, `@ts-expect-error` lines included, inside a named
  `test`, as an error outside one fails only the file. A type project's tsconfig extends the one its
  code is checked with and adds only `skipLibCheck`, the framework's files are checked again with
  `exactOptionalPropertyTypes` on in `framework:types-exact`, and a new type project goes on the
  list in test/vitest-config.test.ts.
