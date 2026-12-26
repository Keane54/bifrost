# Bifrost native

The native Swift app. The Electron app is a behaviour reference only: build features the Swift and
AppKit way, never as a copy of the TypeScript code.

- **This repository is public.** Keep the names of people, employers, customers and private projects
  out of it, in code, tests, docs and commits alike, and never commit a credential.
- Docs follow `docs/WRITING.md`. Code comments and commit messages use the same natural voice, kept
  short: say what the code does and why, the way you'd explain it to a colleague. No em dash. Lines
  of 100 characters or less.
- In-app text is short and professional. A state is one or two words ("Awaiting review", "Error"),
  a button says what it does, and nothing tells a story or explains what the reader can see. It says
  "agent", never the name of one.

## Finding your way

The app is one package, `Packages/Bifrost`, with a target for each area in `Sources` and its tests
in `Tests/<target>Tests`. In a target, `Model` has rules and values and does no I/O, `Services` has
files, processes and the network, and `UI` the views. What each feature does is in `docs/behaviour`,
and `docs/architecture.md` has a table that leads from a feature to its code and its page.

- **When a document and the code disagree, follow the code and say so.**
- **Features don't import each other.** When one needs something from another, the shell in
  `BifrostApp` hands it a closure.
- **A new type starts internal.** Make it `package` once another target needs it, and `public` only
  for the app target.
- **Read a section of a page, not the page,** as `reviews.md` alone is over 70,000 words. The
  comment at the top of a file often names its section, and `grep -n '^#'` lists them.
- **Change the page in the same commit** as the behaviour it describes.
- **A new kind of secret** goes in `TokenMask.swift` and `scripts/check_forbidden.py`, and a new
  outside service in `PRIVACY.md`.

## Building and testing

Build only the test bundle you need, then run the suites for your change. For the rule on merge
conflicts, `ConflictRule.swift`, that's:

```sh
scripts/run-sandboxed.sh swift build --package-path Packages/Bifrost --scratch-path .build/pkg \
    --disable-sandbox -Xswiftc -warnings-as-errors --product BifrostReviewsTests &&
scripts/run-sandboxed.sh swift test --package-path Packages/Bifrost --scratch-path .build/pkg \
    --disable-sandbox -Xswiftc -warnings-as-errors --skip-build \
    --test-product BifrostReviewsTests --filter ConflictRuleTests
```

- Keep the flags as they are, as other ones build everything again.
- A suite is usually named after the file it tests. If there's none, search `Tests` for the type or
  text you changed. Check that the last line counts some tests, in case the filter matched none.
- CI runs all of `scripts/check.sh` on a pull request, so you don't have to. Before a commit, run
  `scripts/hooks/pre-commit` once you've staged it, unless `git config core.hooksPath` says that Git
  already does. It checks the rules on what's staged.
- Tests only use the fake `claude` and `gh` and a home of their own, never anybody's real files,
  sessions or GitHub.
- `expectEqual(a, b)` checks that two things are the same, as it compiles far faster and says how
  they differ. `#expect` is for everything else, a comparison with nil included.
- One small decision gets a test of its rule. A whole round with real git takes far longer, so
  there's one for each way a round can end and no more.
- Don't write a test that counts how many there are of something, or that checks the exact words of
  a text, unless it's a warning or it goes to GitHub.
- `modules/` is TypeScript with checks of its own. Run the file you're changing while you work, and
  `pnpm test` there before you hand it on. Go by the exit status, never the counts.
  `docs/module-framework.md` has the map, what to run for each change and how its tests are written.

## Finished work

- **Finished means switched on,** in the app everybody gets, with no trial, checklist or separate
  yes for a switch first. `docs/release.md` says under "When a feature is ready" what it does have
  to pass. Data loss, sending something twice, the wrong target, writes nobody asked for, leaked
  credentials and wider permissions get the full care every time.
- **The owner says yes to merging and publishing,** unless they've already said so for that release.
  Also ask about real product decisions, risks that stay, anything destructive and anything that
  needs the owner's credentials. Decide the routine things yourself, and write down the larger ones
  with the reason and the alternatives.
- **Building a feature that writes isn't leave to use it.** Agents never review, approve, push or
  change anything in somebody's real repositories while they test.
- The report at the end is short: what's in and on, what was tested, the real risks left, what's put
  off, and what's still needed to publish.
