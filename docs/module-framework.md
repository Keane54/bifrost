# Working on the module framework

This is for changing the framework that modules are built with. To write a module, start with
[`writing-modules.md`](writing-modules.md).

The framework and the scaffold live in `modules/` in the Bifrost repo, a pnpm workspace with the
framework (`framework`), the scaffold (`create-module`), the host check's test modules
(`host-check`), which use the framework as an author's module does, and the capability specs
(`protocol`). `pnpm --dir modules test` builds, type-checks and tests all of it, and
`scripts/check.sh` runs that too. `pnpm --dir modules lint` runs Biome over the workspace's
TypeScript with the same rules a new module gets, and `scripts/check.sh` runs that as `biome ci`. It
leaves out the generated files, which the generator's own check guards. The SDK's type tests, the
framework's `test/*.test-d.ts` and `.test-d.tsx`, are checked by tsc in the module's own program,
once as they are and once with `exactOptionalPropertyTypes` on, as part of `pnpm test`. Biome
formats all of it and keeps its imports sorted, except in the framework's two index files, whose
exports set the order the SDK's modules load in, and `biome ci` checks both. The framework and the
scaffold go to npm from Bifrost's Release workflow, as [`release.md`](release.md) explains.

## The module system

These are its parts, each with the one rule to keep to in it:

- `modules/protocol`: a JSON spec for each capability, and the generator. A call changes in its
  spec, never in a `*.generated.swift` file or a `generated` folder.
- `modules/framework`: what an author installs. `src/client`, `src/blocks` and `src/renderer` go
  into every built module, so they have to work on every Bifrost it supports.
  - `src/build` checks and bundles a module, and only a finished build ever reaches `dist`.
  - `src/build/compiler` is ModuleCompiler, the one type check every author's tool goes through.
    Only its `adapter.ts` and `later.ts` import TypeScript.
  - `src/dev` rebuilds on each save, with the same checks and publication as `build`.
  - `src/eir` is Eir, the remedies behind `bifrost-module fix`. It never applies a stale plan.
  - `src/testing` is the harness, which has to refuse whatever Bifrost would.
- `modules/framework/recipes`: example modules `inspect recipe` prints for people to copy. Packing
  stops unless each one builds and passes its tests.
- `modules/create-module`: the scaffold, which pins every version exactly. Its starters are copies
  of the recipes, made by the build.
- `modules/host-check` has the test modules, built as an author's are, and `modules/test` and
  `modules/scripts` the workspace's tests and packing.
- `Packages/Bifrost/Sources/Heimdall`: the Swift host, the only check that counts at run time.
- `Packages/Bifrost/Sources/BifrostModuleHost*`: the process a module runs in, which puts its
  sandbox on and proves it before it reads any input.

Don't add anything to the generator, the type check or `bifrost-module fix` until a real call, block
or module needs it. Nothing in the SDK came later than its first version yet, so what's there for
that has only ever run on made-up examples.

### What to run for a change

The `pnpm` ones run from `modules/`, after a `pnpm build`.

- Swift: the two commands in the README's "Build and test", with `HeimdallTests` and
  `--filter BlocksTests`, say.
- The module host or `ModuleRuntime.swift`: `scripts/build-module-host.sh`, then
  `scripts/module-host-check/old-clients.sh`, the only tests here that run the real host.
- Blocks, limits, or the manifest, sample data, link or host protocol rules in Swift: the
  framework's tests that read the Swift as text. If tidying it fails one, teach
  `test/swift-source.ts` the new form.

  ```sh
  pnpm exec vitest run --project framework schema manifest build.test testing clean cuts \
      access drawn-props
  ```

- A spec: `node modules/protocol/generate.ts`, then `pnpm exec vitest run --project protocol` and
  the Swift suites with `--filter 'CapabilityExamples|HostInventory|CallTests'`.

### Where to start on something new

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

## Its tests

- `pnpm test` is the only full check of the TypeScript workspace, so leave it for the end, before
  you hand the work on, and never take a narrower run passing for it. While you work, run the file
  you're changing, then its package's `--project`. The README's "Build and test" has the commands
  and what each one misses. Judge a run by its exit status, never its counts or the JSON's
  `success`.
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

## Recipes, specs and packing

The recipes are in `modules/framework/recipes`, each a folder with a `README.md`, a manifest, sample
data, `src` and `test`. Their README's front matter is what `inspect` lists and searches, so its
`uses` has to name things `inspect` knows. `pnpm --dir modules build` copies each one into the
scaffold's `template/starters`, so change them in `recipes` and build again. A new one goes in
`starters` in `create-module/src/scaffold.ts` too, and has one panel, as that panel gets the new
module's name. People and agents
copy a recipe as it is, so packing builds each one and runs its tests first and stops if one fails
or is skipped, and `node modules/scripts/recipes.ts <recipe>` does the same for one after a build.

The calls themselves are described in `modules/protocol`, one JSON spec for each capability, and
the files in the framework's `src/client/generated` and `src/testing/generated` are written from
those specs, along with Heimdall's side in Swift. To change a call, change its spec and run
`node modules/protocol/generate.ts` from the repo's root rather than editing what it wrote, as
`scripts/check.sh` fails on a generated file that isn't what its spec makes.
[`modules/protocol/README.md`](../modules/protocol/README.md) has the format.

To try the scaffold and the framework as an author would before they're released, pack both:

```sh
cd modules
pnpm pack-all
```

That prints the paths of the two tarballs, the framework's first. Then make a module from them in a
folder outside the repo, with `--framework` pointing at the framework's tarball, since a copy of the
scaffold that isn't a release has no version of its own to pin:

```sh
pnpm dlx file:<create tarball> <folder> --framework file:<framework tarball>
```

## Guides, tables and the reference

`bifrost-module inspect` answers from three places. The build writes `lib/reference/reference.json`
from the specs and from the doc comments on what the framework exports, so a new hook or a new type
is in it as soon as it has a doc. The BF codes are in `src/build/diagnostics.ts`, with what each one
means and every sentence the build has for it, and the guides are in `modules/framework/guides`.

A guide says how to do something, and names a hook or a call rather than repeat what its doc says.
It opens with a title and one short paragraph, which is what `inspect guide` lists it by, and it's
plain ASCII, as it's printed in a terminal. The table of codes, the table of permissions and what
the guide to older Bifrosts says of blocks are written by a tool, between markers, so change the
registry or the spec and then run:

```sh
pnpm --dir modules build
node modules/framework/tools/tables.ts
```

A test fails when one of them isn't what the tool would write, as does `tables.ts --check`.

## What the build checks, in full

The [build guide](../modules/framework/guides/build.md) has what an author needs. This is the rest
of it, for when you change a check. "You" here is the module's author.

The type check covers your own code: every TypeScript file the entry reaches or `tsconfig.json`
includes, wherever it lives outside `node_modules`, so shared source in a workspace beside the
module counts as yours, and JavaScript too once `checkJs` is on or the file starts with
`// @ts-check`. It checks each call to `bifrost` against what the manifest guarantees, so a call
from a later revision has to be guarded or required, and neither a `// @ts-ignore` or
`// @ts-expect-error` above one nor a `!` or a cast on the call itself hides it, through `any` or
another cast included. It checks every API you use against what the module runtime
has, as well as ordinary type errors.

Some code it can't vouch for: JavaScript without `checkJs`, a file with `// @ts-nocheck`, and a
file a project your `tsconfig.json` references holds, which TypeScript leaves to that project.
Each of those stops the build with the file named, unless you pass `--allow-unchecked`, which
builds the module all the same and says it's only partially validated. The check leaves your
dependencies' code and declarations to them, only trusts global declarations in the module's own
folder, so a shared `.d.ts` beside it that declares Node's globals doesn't make them yours, and
can't see a call through a name worked out while the module runs, such as `bifrost.slack[name]`.
Nor does it follow a cast one step away from the call, such as `(bifrost.slack as any).search(q)`,
or a `!` on a call you've copied into an object of your own. Those build, and then fail on a Bifrost
that hasn't got the call, so guard the call rather than cast round it.
It judges a `!` or a cast where it's written, so one you keep in a const and only call behind a
guard, as in `const search = bifrost.slack.search as Search` and then `if (search) search(q)`,
still stops the build: leave the cast out and guard the call as it is. Whatever gets through,
Bifrost still refuses a call the host doesn't have when the module runs.

The module config sets `skipLibCheck`, so what's wrong inside a `.d.ts` file isn't reported. Plenty
of good packages, zod among them, have declarations that name `URL` or `AbortSignal`, which the
module runtime hasn't got, and you couldn't fix those. Your own code is still checked against them,
so using `URL` yourself is an error, but a type that isn't there reads as `any`, so what you do
with a `URL` a package hands you goes unchecked. It covers your own `.d.ts` files as well, so
a misspelt type in one turns into `any` without a word. Keep your types in `.ts` files, which are
always checked, and only use a `.d.ts` to describe something that has no types. To check one, run
`pnpm exec tsc --noEmit --skipLibCheck false` and look for your own files in what it says, or set
`"skipLibCheck": false` in your `tsconfig.json` if none of your dependencies trips it.

What the check finds only shows while everything it read is the module's own, TypeScript's, the
framework's, or from a package the module declares and that package's types, as TypeScript's
messages can quote any file the check reads. devDependencies count here, so a package you only
import types from can live there, as a type-only import never reaches the bundle. If a package's
types lead the check to a file outside all of those, such as one beside the module, everything it
found gives way to BF-INP-001 naming that file, the same refusal the bundle gives a file outside the
module's dependencies, and shared source beside the module counts as outside here unless it's a
package the module declares. A config your tsconfig extends from outside the folder, such as a
workspace's base config, is your own setting whatever it's called, so it doesn't count, though an
error in it, or an unknown option, shows as BF-INP-001 naming it rather than in its own words. A
JSON file a package's types import is code the check read, whatever it's called, so it counts.

The bundle has checks of its own. Everything in it has to come from the module's own files or a
package it declares in `dependencies` or `optionalDependencies`, and from what those packages
declare in turn, judged by where each file really is once links are followed. So a file outside
the module, a package you only have in `devDependencies`, a build or test tool, or a package that
only resolves because something else installed it, is refused with the file and the package
named, and so is one of Node's modules, such as `fs`, as Bifrost modules can't use Node.js APIs,
unless the package that imports it maps it to `false` in its `browser` field, which says it does
without it and gets an empty module instead. A stylesheet is refused too, as there's no page for
it to style, and so is a worker, such as a `?worker` import, as Bifrost has no way to start one.
So is `new URL('<path>', import.meta.url)` anywhere in a file's text, even in a string or a
comment, as Vite would read the file it names straight into the code where the checks above can't
judge it. Then `module.js` itself, as it'll be written, has to be code that JavaScriptCore on
macOS 26.0 parses, so decorators, auto-accessors, `using` and `await using` declarations,
`import.defer()`, `import.source()` and an `import()` the build couldn't resolve are each refused,
at their place in your code or with the dependency they came from. `import.meta` is refused too,
apart from what Vite replaces as it builds: `import.meta.env`, where `MODE` reads "production",
`PROD` true, `DEV` and `SSR` false, `BASE_URL` "/" and anything else undefined, whatever the
machine that builds it has in its environment, `import.meta.hot`, which is undefined, and
`import.meta.glob`, which becomes ordinary imports the checks above judge. Regular expressions are
checked with Node's own, which catches one that no engine takes but not every difference between
the two.

A dependency can also be written for a browser or Node and use something your module won't have,
such as `process` or `URL`. The build warns you with BF-SYN-005, the package and the name, unless
the package asks `typeof` about it first. It's only a warning, as your module may never run that
code, but if it does it fails with a `ReferenceError`, so test the part that needs the package. Each
of these has a code of its own, such as BF-INP-002 or BF-SYN-001, in the output and
in `--json`, and none of them touches `dist`.

The build needs the React, Vite and TypeScript the framework was made with, the same minor version
and no older. pnpm only warns when one of them doesn't match, so the build stops and gives you the
command that puts it right. Update all three when you update the framework. The first line of
`module.js` names the framework's version, so you can tell what an older release was built with.

`module.js` can be up to 4 MiB, and a build that's bigger is refused. `pnpm exec bifrost-module
analyze` shows where the bytes go: it bundles the module as the build does, without the type check
and without writing anything, and prints the real size against the limit, then an estimate for
each package, your own code among them, largest first, and last the bytes no package accounts for,
such as the bundler's wrapper. Only the real size is exact, as the estimates come from the bundle's
source map, which credits code the minifier merged to whichever source came just before it, but they
always add up to the real size, and they're usually enough to tell which dependency to trim.
`--json` gives the same as data, each estimate as `estimatedBytes`.
