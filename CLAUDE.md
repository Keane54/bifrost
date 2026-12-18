# Bifrost native

The native Swift app. The Electron app is a behaviour reference only: build features the Swift and
AppKit way, never as a copy of the TypeScript code.

- Docs follow `docs/WRITING.md`: brief, humanised, explainer pages only for big architecture.
- Code comments and commit messages use the same natural voice as the docs, kept short: say what
  the code does and why, the way you'd explain it to a colleague. No em dash. Lines of 100
  characters or less.
- In-app text is friendly, plain English.
- Run tests through `scripts/run-sandboxed.sh`; the full gate is `scripts/check.sh`.
- In `modules/`, `pnpm test` is the only full check of the TypeScript workspace. The commands in
  the README's "Build and test" for one test, one file, one package, a change or JSON results only
  cover what Vitest runs, and `test:changed`, `test:types` and `test:coverage` say what they skip,
  so never take one of them passing for the whole workspace passing. Judge every Vitest run by its
  exit status, never its counts or the JSON's `success`: a type project whose tsc can't run fails
  the run while its tests still count as passed.
