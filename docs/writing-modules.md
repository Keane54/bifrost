# Writing a Bifrost module

A module is an add-on panel for Bifrost that you write in TypeScript and React. It's two files: a
manifest, `bifrost-module.json`, which says what the module's called, which panels it has and which
permissions it asks for, and `module.js`, one bundled script that draws those panels with Bifrost's
own building blocks. Bifrost runs the script in a sandboxed process of its own, the module host, and
draws the panels itself, so a module looks and behaves like the rest of the app and can't reach
anything the user hasn't allowed. Heimdall is the part of Bifrost in between: it checks everything
a module sends before it reaches the screen, and every call it makes before Bifrost answers.

This guide goes from nothing to a released module: making one with the scaffold, what's in it,
what the build checks and how to read what it finds, the building blocks and the hooks, how text
and storage work, module jobs, reading Slack, links and sample data, trying it in Bifrost Dev,
testing it, releasing it and keeping its framework up to date.
[`behaviour/modules.md`](behaviour/modules.md) has every rule Bifrost keeps, in full, and this
guide points there for the details.

You'll need Node 26.13 or later and pnpm. Modules run in the released Bifrost, which carries its own
module host, and in Bifrost Dev once its host is built, as the README's "Running the app" explains.

## What a module can and can't do

A module can draw its panels and keep a small store of its own without asking for anything.
Everything else sits behind a permission, which the manifest asks for with a reason, and the user
allows it or doesn't when the module loads or installs:

| Permission | What it lets the module do | How you use it |
| --- | --- | --- |
| `notify` | Show notifications | `useNotify`, `bifrost.notify` |
| `read-sessions` | See the session list: names, states, folders and branches | `bifrost.sessions` |
| `read-usage` | See the user's plan usage | `bifrost.usage` |
| `read-service-status` | See the service status Bifrost checks | `bifrost.serviceStatus` |
| `llm-jobs` | Send text to an AI model for short jobs, with no web, files or tools | `useModuleJob`, `bifrost.job` |
| `llm-jobs-auto` | Run those jobs without waiting for the user to press Refresh, so it needs `llm-jobs` too | Nothing, it changes when jobs start |
| `discuss` | Suggest a session for the user to start | `useDiscuss`, `bifrost.discuss`, `DiscussButton` |
| `slack-read` | Read messages in the public Slack channels the user chooses | `useSlack`, `useSlackChannels`, `useSlackUser`, `bifrost.slack`, a `SourceLink` to a message |
| `open-links` | Open links in the user's browser, straight away for the hosts it names and after asking for any other | A `SourceLink` with an `href` |

The last two reach past Bifrost, so they're Permissive, and a module that asks for either shows the
Permissive badge rather than Standard. Each has a target the user picks or sees: the channels they
tick for `slack-read` in Heimdall's channel picker, and the hosts `open-links` names, which the
approval lists. Your module never picks either.

The user can turn any permission off later, and the module keeps running and gets `not-allowed`
for those calls, so it should still make sense without each one. Some things no module can ever
do, whatever it asks for, and every approval lists them: access secrets, use the network or read
files on the Mac, start, read, type into or change a session, change Bifrost's settings, skills,
hooks or repo trust, or give itself more permissions.

Your code runs in JavaScriptCore with the language's own built-ins and only the few globals the
host adds: `setTimeout`, `clearTimeout`, `queueMicrotask` and `console`, whose lines go to Bifrost's
Event log with the module's id in front. There's no DOM, no Node and no network, so `fetch`,
`document`, `process` and `setInterval` aren't there. Nor are helpers a browser or Node would give
you, such as `TextEncoder` and `structuredClone`, as the host adds nothing beyond its own few
globals and JavaScriptCore on its own has neither. The scaffold's `tsconfig.json` leaves the DOM
and Node out so that using one is a type error rather than a crash in Bifrost.

The module settings come from the framework: your `tsconfig.json` extends
`@bifrost-modules/module-framework/tsconfig.module.json`, which has the built-ins JavaScriptCore has
on the oldest macOS Bifrost runs on, so leave `target`, `lib` and `types` out of your own. A module
made before that gets a warning saying to use it. A dependency's types can still bring in more,
such as a `/// <reference lib>`, Node's types or a `declare global`, and the build warns about the
dependency when one does. Using something the module can't have through those declarations, such
as `fetch` or `Math.sumPrecise`, is an error, whether the dependency has code or not, as Bifrost
doesn't look for packages that patch globals. If you want your own implementation of something,
define it in your own code, or import it by name from the package that has it and call that.

The host also sets `__bifrostEnvironment` to `{ locale, timeZone }`. Local time in the host is
already the user's, so `Date` gives local times as you'd expect, but the host has no locale of its
own, so pass `__bifrostEnvironment.locale` to `Intl` when you format a date or a number. The
framework doesn't type it, so declare it where you use it:

```ts
declare const __bifrostEnvironment: { readonly locale: string; readonly timeZone: string }
```

### Compatibility reference

Bifrost runs on macOS 26.0 and later, so these are the APIs a module can't count on. The module
settings leave every one of them out, so using one is a type error.

These come with a later release of macOS 26, so they're left out until the oldest macOS Bifrost
runs on has them:

| API | First macOS with it |
|---|---|
| `Math.sumPrecise` | 26.2 |
| `Map.prototype.getOrInsert` | 26.2 |
| `Map.prototype.getOrInsertComputed` | 26.2 |
| `WeakMap.prototype.getOrInsert` | 26.2 |
| `WeakMap.prototype.getOrInsertComputed` | 26.2 |
| `Iterator.concat` | 26.4 |

These aren't there on any release of macOS 26:

- Shared memory, which is off in every JavaScriptCore context Bifrost makes: `SharedArrayBuffer`
  and `Atomics.waitAsync`.
- WebAssembly, which the host turns off: `WebAssembly`.
- Explicit Resource Management, which is behind a flag that's off: `DisposableStack`,
  `AsyncDisposableStack`, `Symbol.dispose` and `Symbol.asyncDispose`.
- ShadowRealm, which is behind a flag that's off: `ShadowRealm`.
- Temporal, which is behind a flag that's off: `Temporal`.
- Node's and the web's globals, as the host adds only its own few: `fetch`, `process`, `Buffer`,
  `require`, `module`, `exports`, `global`, `__dirname`, `__filename`, `setInterval`,
  `clearInterval`, `setImmediate`, `clearImmediate`, `structuredClone`, `atob`, `btoa`, `crypto`,
  `performance`, `navigator`, `window`, `document`, `localStorage`, `sessionStorage`,
  `XMLHttpRequest`, `WebSocket`, `URL`, `URLSearchParams`, `TextEncoder`, `TextDecoder`,
  `AbortController`, `AbortSignal`, `Headers`, `Request`, `Response`, `Blob`, `FormData`,
  `EventTarget` and `Event`.
- The console methods the host lacks, as its `console` has only `log`, `info`, `warn`, `error` and
  `debug`: `console.assert`, `console.clear`, `console.count`, `console.countReset`,
  `console.dir`, `console.dirxml`, `console.group`, `console.groupCollapsed`, `console.groupEnd`,
  `console.table`, `console.time`, `console.timeEnd`, `console.timeLog`, `console.timeStamp`,
  `console.trace`, `console.profile` and `console.profileEnd`.

## Making a module

```sh
pnpm create @bifrost-modules/module my-module
```

pnpm runs `@bifrost-modules/create-module`, which makes the module in a new folder, `my-module`.
The folder has to be new or empty, and it can't be inside a Bifrost checkout, as a module lives in
a repo of its own. The id comes from the folder's name and the name from the id, so `my-module`
becomes "My module", and you can pass either one:

```sh
pnpm create @bifrost-modules/module notes --id my-notes --name "My notes"
```

An id is 2 to 40 lower-case letters, digits and hyphens, starting with a letter, and a name is 1 to
40 characters on one line. Neither can be Bifrost or Heimdall in any mix of capitals, as those names
are Bifrost's own, and the name can't be one of the side bar's own buttons either, such as
Overview, Event log, Daily update, Settings or New session, nor start with one and go on with a
space and a dash, as your panel's side bar button would then have a tooltip that reads as
Bifrost's. The scaffold checks all of that before it writes anything and says what to
change.

It doesn't run `pnpm install` or `git init`, so those are yours:

```sh
cd my-module
pnpm install
pnpm test
pnpm build
git init
git add .
git commit -m "Start the module"
```

Commit `pnpm-lock.yaml` with the rest, as the release workflow installs exactly what it holds and
stops without it.

## What the scaffold made

| File | What it is |
| --- | --- |
| `bifrost-module.json` | The manifest |
| `src/module.tsx` | The code: one panel with a note you can save and a Summarise button that asks a module job for a one-line summary |
| `test/module.test.ts` | A test that runs the module the way Bifrost does |
| `sample-data.json` | Answers to the module's calls, for Use sample data and for the test |
| `package.json` | The scripts and the pinned versions |
| `biome.json` | The lint rules and layout `pnpm lint` checks the code against |
| `tsconfig.json` | The type check, with only what the host gives a module |
| `pnpm-workspace.yaml` | Makes the module's folder a pnpm workspace of its own, so its lockfile and `node_modules` stay in it even inside another workspace |
| `.github/workflows/release.yml` | Releases the module when you push a version tag |
| `.gitignore`, `README.md` | Keep `node_modules` and `dist` out of git, and say how to work on the module |

`package.json` has five scripts. `pnpm build` runs `bifrost-module build`, which checks the
manifest and the sample data the way Bifrost will, type checks the module, bundles `src/module.tsx`
into one script with Vite and writes `dist`: `module.js`, the manifest with `codeSha256` (the
SHA-256 of `module.js`) added, and a copy of `sample-data.json`. `dist` is the folder Bifrost
loads. The type check reads your `tsconfig.json`, and anything it finds wrong stops the build with
`dist` left as it was, so a module that doesn't type check never reaches Bifrost (see "What the
build checks"). The build only rewrites the files that changed, and it writes
`bifrost-publication.json` last, a record of the SHA-256 of each of the three files, so Bifrost can
tell a build that's finished from one that's still being written and never loads half of one. Two
builds into the same `dist` take turns, as the second waits for the first to finish.
`pnpm test` builds and then runs the module's tests with Vitest through `bifrost-module test`,
which gives Vitest the framework's own config, so the module has no config file for Vite or Vitest,
and `pnpm typecheck` runs `tsc`.
`pnpm lint` runs Biome over the module's TypeScript with the rules in `biome.json`, which are
Biome's recommended ones with a non-null assertion (`value!`) or an explicit `any` as an error
rather than the warning Biome makes it by default. It checks the formatting too, using the layout
in `biome.json` that the scaffold's code already has, and it only checks, so it never rewrites your
code. `pnpm format` is the one that rewrites it, so run that when `pnpm lint` complains about
layout. The release workflow doesn't run either, so they're yours to run when you like. Every
version is pinned exactly, the framework at the version of the scaffold you ran, so the module
keeps building with what it was tested with until you change one, and the package is private, so
it can't go to npm by accident.

The manifest holds this, spread over more lines:

```json
{
  "id": "my-module",
  "name": "My module",
  "version": "0.1.0",
  "framework": 1,
  "panels": [{ "id": "main", "title": "My module", "icon": "list" }],
  "permissions": [{ "id": "llm-jobs", "reason": "Summarises your note when you press Summarise." }],
  "suggests": { "model": "haiku", "dailyCap": 20 }
}
```

- `id` is how Bifrost knows the module, so its storage and what the user allowed stay with it, and
  a new id makes a new module.
- `version` is `MAJOR.MINOR.PATCH`, with an optional pre-release part such as `1.0.0-beta.1`, and
  every release needs a new one (see "Releasing").
- `framework` is 1, the only one Bifrost runs today (see "Keeping the framework up to date").
- `panels` lists one to eight panels, each with an id of 1 to 30 lower-case letters, digits and
  hyphens, a title and an optional icon from Bifrost's set (see "Building blocks").
- `permissions` gives each permission a reason of up to 200 characters on one line, with no quote
  marks, as the approval shows it in quotes. Write it for the person deciding. `open-links` can
  also name `hosts` (see "Links").
- `suggests` asks for the model (`opus`, `sonnet` or `haiku`) and the daily cap (1 to 500) of the
  module's jobs. The approval shows both, and the user can change them in Settings > Modules.

A key Bifrost doesn't know is refused with its path, such as `panels[0].width`, so a typo never
goes unnoticed. `bifrost-module build` refuses a manifest Bifrost would refuse, in Bifrost's own
words, and "The manifest" in [`behaviour/modules.md`](behaviour/modules.md) has every rule.

### What the build checks

The type check covers your own code: every TypeScript file the entry reaches or `tsconfig.json`
includes, wherever it lives outside `node_modules`, so shared source in a workspace beside the
module counts as yours, and JavaScript too once `checkJs` is on or the file starts with
`// @ts-check`. It checks each call to `bifrost` against what the manifest guarantees, so a call
from a later revision has to be guarded or required, and neither a `// @ts-ignore` or
`// @ts-expect-error` above one nor a `!` or a cast that takes its `undefined` away, through `any`
or another cast included, hides it. It checks every API you use against what the module runtime
has, as well as ordinary type errors.

Some code it can't vouch for: JavaScript without `checkJs`, a file with `// @ts-nocheck`, and a
file a project your `tsconfig.json` references holds, which TypeScript leaves to that project.
Each of those stops the build with the file named, unless you pass `--allow-unchecked`, which
builds the module all the same and says it's only partially validated. The check leaves your
dependencies' code in `node_modules` to them, only trusts global declarations in the module's own
folder, so a shared `.d.ts` beside it that declares Node's globals doesn't make them yours, and
can't see a call through a name worked out while the module runs, such as `bifrost.slack[name]`.
It judges a `!` or a cast where it's written, so one you keep in a const and only call behind a
guard, as in `const search = bifrost.slack.search as Search` and then `if (search) search(q)`,
still stops the build: guard the call itself rather than the const. Whatever gets through, Bifrost
still refuses a call the host doesn't have when the module runs.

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
the two. Each of these has a code of its own, such as BF-INP-002 or BF-SYN-001, in the output and
in `--json`, and none of them touches `dist`.

`module.js` can be up to 4 MiB, and a build that's bigger is refused. `pnpm exec bifrost-module
analyze` shows where the bytes go: it bundles the module as the build does, without the type check
and without writing anything, and prints the real size against the limit, then an estimate for
each package, your own code among them, largest first, and last the bytes no package accounts for,
such as the bundler's wrapper. Only the real size is exact, as the estimates come from the bundle's
source map, which credits code the minifier merged to whichever source came just before it, but they
always add up to the real size, and they're usually enough to tell which dependency to trim.
`--json` gives the same as data, each estimate as `estimatedBytes`.

### Reading what the build found

What the type check and the bundle find goes to stderr, one finding after another in the order of
where each one is, so stdout only ever has the line that says what was built. Each finding reads
`<file>:<line>:<column> - <code>: <message>`, leaving out whatever part of the place it hasn't got,
with what you can do about it indented underneath. TypeScript's own errors keep their `TS` codes,
the bundler's warnings keep Rolldown's, such as `EVAL`, at their place in your file as you wrote it
and with Rolldown's help under them, and Bifrost's checks have codes of their own that stay the
same from one release to the next, so they're the thing to search for or branch on:

| Code | What it's about |
| --- | --- |
| BF-CAP-001 | A call from a later revision than the module guarantees, made without testing for it (see "Hooks and calls") |
| BF-CAP-002 | A `requires` entry this framework can't meet, a revision it hasn't got or a capability it doesn't know |
| BF-CAP-003 | A setting the capability checks need, such as `strictNullChecks`, turned off in your tsconfig |
| BF-CAP-004 | A file the type check couldn't look at, which `--allow-unchecked` lets through |
| BF-CAP-005 | Types that declare APIs Bifrost may not have, brought in by a dependency, a file of the module's own or its own `lib` or `types` setting, or a tsconfig that doesn't extend the framework's module settings, which is a warning |
| BF-CAP-006 | An API the module runtime hasn't got, either not yet on the oldest macOS Bifrost runs on or never, such as `fetch` (see "Compatibility reference") |
| BF-INP-001 to 010 | Something the bundle can't take: a file outside the module's dependencies, a package it doesn't declare, a second copy of a package, a dev dependency, a build or test tool, a file in the output folder, one of Node's modules, a stylesheet, a worker or a file named in `new URL(..., import.meta.url)`. `new Worker(new URL(...))` is refused for its `new URL`, so it gives BF-INP-010, with BF-SYN-001 for its `import.meta`, rather than a worker's BF-INP-009 |
| BF-SYN-001 to 004 | Code in `module.js` that JavaScriptCore on macOS 26.0 can't run: a form it hasn't got, a regular expression, other syntax it doesn't know, or `module.js` not parsing as a script |
| BF-LIM-001 | `module.js` over 4 MiB |
| BF-PUB-001, BF-PUB-002 | `dist` couldn't be written, as another build or `bifrost-module dev` holds it, or a write failed |

A few of these don't have their words yet, so the text says little or nothing about them for now,
and `--json` has every detail. With `--json` the command puts one JSON document on stdout and
nothing else: `schemaVersion`, which only goes up if a reader of this one would misread it, an
`outcome`, what was built when it was, and `diagnostics`, every finding with every field it has,
such as a BF-CAP-001's `operation`, `minimum` and `introduced`, so a script or an agent can act on
the fields without reading the text. The exit code says how it went whichever way you run it: 0
when it built, 1 when it refused, as for a build the type check stopped, 2 for a usage it doesn't
take, and 3 when the tools themselves went wrong rather than your module, such as TypeScript
missing.

## Building blocks

A module draws only with Bifrost's building blocks, which the framework exports as React
components. There's no HTML, and a block offers no colours, fonts or sizes beyond its own props, so
every module fits the app around it.

| Block | What it draws | Holds |
| --- | --- | --- |
| `Stack` | Blocks one under another, with a `gap` from 0 to 32 and an `align` | Blocks |
| `Row` | Blocks side by side, with a `gap` and an `align` | Blocks |
| `Card` | A box round its blocks, with an optional `title` | Blocks |
| `Toolbar` | A row of controls with a line under it, for the actions at the top of a panel | Blocks |
| `List` | Blocks one under another like a Stack, but only the ones in view are drawn, so it suits a long list | Blocks |
| `Text` | Text in a `tone` of normal, dim or strong, cut short after `lines` lines when you give it | Text |
| `Heading` | A heading of `level` 1 to 3 | Text |
| `Badge` | A small label in one of Bifrost's tones | Text |
| `Stat` | A `label` and a `value` | Nothing |
| `Button` | A button with a `label` or text, an optional `icon` and `style`, and `onPress` | Text |
| `Segmented` | Two to eight `options` side by side, with `onChange` | Nothing |
| `Select` | A pop-up of one to 50 `options`, with `onChange` | Nothing |
| `TextField` | A text field, with `onChange` after each edit and `onSubmit` on Return | Nothing |
| `Loading` | A spinner with an optional `label` | Nothing |
| `EmptyState` | A `title`, a `detail` and an `icon`, for when there's nothing to show | Nothing |
| `ErrorLine` | A line in the error colour | Text |
| `DiscussButton` | A button that offers the user a session to start, with a `title` and `cards` | Nothing |
| `SourceLink` | A link with a `label` that only Bifrost opens, on the user's click: a web page (`href`) or a Slack message (`slack`) | Nothing |
| `Panel` | One of the module's panels, which `Panels` makes for you | Blocks |

Every prop is typed from the same rules Heimdall checks, so your editor shows what each block takes
and `pnpm typecheck` refuses what Bifrost would: a `gap` that's a string, a Stat without its value,
an icon Bifrost hasn't got or a block inside a Text. The types, with a line on each block, are in
`lib/blocks/types.d.ts` in the framework's package (`modules/framework/src/blocks/types.ts` in the
Bifrost repo), and the rules behind them in `blocks/schema.ts` beside it. Icons come from
Bifrost's own twelve: `check`, `x`, `copy`, `plus`, `info`, `list`, `eye`, `activity`, `gauge`,
`puzzle`, `message-square` and `chevron-right`.

A TextField owns its text while it has the focus, so typing never waits on your module. Give it a
`value` and an `onChange` as you would in React, and the framework sends what Bifrost needs to tell
your value from newer typing, so you never set `valueSeq` yourself.

## Hooks and calls

The hooks wrap Bifrost's calls with types and a loading and error state, and can't do anything the
call itself can't. The functions they hand back never reject, so a button can call one as it is,
and a refusal lands in `error`, a `BifrostCallError` with a `code` that stays the same, so you can
branch on it.

- `useStorage(key, initial)` gives `[value, set, { loading, error }]`. The value is `initial` until
  the stored one loads, and `set` shows the new value at once and goes back to the stored one if
  Bifrost refuses it.
- `useModuleJob()` gives `{ run, result, loading, error }`. `run({ prompt, input, json })` starts a
  job, and `result` is `{ text }`, or `{ json }` for a job with `json: true`.
- `useRefresh(listener)` runs the listener each time the user presses Refresh in the panel's title
  bar.
- `useDiscuss()` gives `{ request, error }`, where `request(title, cards)` asks Bifrost to show a
  Discuss request, which the user can start a session from.
- `useNotify()` gives the notify function itself, which rejects with the refusal, as there's no
  state to keep.
- `usePanels()` and `useFocus(listener)` follow the module's panels (see the next section).
- `useSlack(channel, { limit })`, `useSlackChannels()` and `useSlackUser(id)` read Slack, and
  `slackText(text, names)` turns Slack's markup into plain text (see "Reading Slack").

The session list, usage and service status have no hook, so call them from an effect and again
from `useRefresh`, which is what Refresh is for:

```tsx
import { bifrost, Text, useRefresh } from '@bifrost-modules/module-framework'
import type { BifrostCallError, Session } from '@bifrost-modules/module-framework'
import { useEffect, useState } from 'react'

function SessionCount() {
  const [sessions, setSessions] = useState<Session[] | null>(null)
  const [error, setError] = useState<BifrostCallError | null>(null)
  const load = () => {
    bifrost.sessions().then(setSessions, setError)
  }
  useEffect(load, [])
  useRefresh(load)
  if (error !== null) return <Text tone="dim">Couldn't read the sessions ({error.code}).</Text>
  return <Text>{sessions === null ? 'Loading…' : `${sessions.length} sessions`}</Text>
}
```

`bifrost` holds every call, `limits` the caps on what each one sends and `onSignal(name, listener)`
Bifrost's raw signals, for when a hook doesn't fit. "Calls" in
[`behaviour/modules.md`](behaviour/modules.md) lists every call, what it needs and what each
refusal code means.

Every call so far is in the framework baseline, which every Bifrost that runs modules has, so each
one is always on `bifrost`. A call that comes in a later Bifrost, say a `bifrost.slack.search`,
will only be there when the Bifrost running your module has it, and its type says it might not
be, so test for it and fall back:

```ts
const search = bifrost.slack.search
const found = search ? await search(query) : searchLoadedMessages(query)
```

If you'd rather not keep a fallback, require the revision that brings the call instead.
`bifrost-module fix --require slack@3 --dry-run` shows the change it would make to
`bifrost-module.json` and what the type check would find afterwards, and `--apply` makes it. The
call is always there after that, but a Bifrost older than that revision won't start the module.

`bifrost-module fix` only ever adds or changes the one `requires` entry it was asked for and leaves
every other entry in the manifest as it was. It changes nothing when the module already counts on
that revision, whether from `requires`, a permission or the baseline, so running it twice is safe,
and a revision this framework hasn't got is refused with BF-CAP-002. `--apply` works the change out
afresh, writes nothing if the manifest changed after it read it, and checks the module again once
it's written. A script or an agent can preview and apply exactly the same thing: `--dry-run --json`
gives the change, the diagnostics and a `planId`, and `--apply --plan <planId>` applies that plan
only if nothing it rests on has changed since, a comment in your code included, so run the dry run
again when it refuses. A build never changes the manifest itself.

Whether a call is there says nothing about what the user allowed, so one you've tested for can
still be refused with `not-allowed`. A hook over a call that isn't there makes no call and reports
`not-available-yet` in its `error`. `bifrost.host.revision(capability)` gives the revision of a
capability the Bifrost running your module has, such as `bifrost.host.revision('slack')`, or
`undefined` when it doesn't have that capability.

### Options from a later Bifrost: withOptions()

A call can gain an option in a later Bifrost too. Every option a call has so far is in the
baseline, so you pass it as it is, but say a later Bifrost lets `bifrost.slack.history` take a
`cursor`, for the messages before one you've shown. The Bifrost running your module might be older,
so `cursor` isn't in the call's type, and you ask for it with `withOptions()`, which hands back the
same call typed to take it when that Bifrost does, and `undefined` when it doesn't:

```ts
const page = bifrost.slack.history.withOptions('cursor')
// The messages before the oldest one shown, or none where this Bifrost can't page.
const older = page ? (await page(channel, { cursor: oldest })).messages : []
```

The fallback shows nothing older rather than calling `history` again without `cursor`, which would
only read the newest page a second time. Name two options and you get the call only when that
Bifrost takes both:

```ts
const ranged = bifrost.slack.history.withOptions('cursor', 'since')
const lastWeek = ranged ? await ranged(channel, { cursor: oldest, since: weekAgo }) : null
```

Asking makes no call, so it's fine on every render, and the call it hands back sends exactly what
you pass it. You can name any option that came after the call itself, so one that came with it,
or a misspelt one, is a type error, and a name that could be either of two, such as a variable typed
`'cursor' | 'since'`, unlocks neither. Pass a later option without asking and your editor says the
value isn't assignable to `undefined` or `never`, as that's all the call can count on taking.

Once a later framework's baseline has `cursor`, every Bifrost your module can run on takes it, so
`history` takes it directly, but `withOptions('cursor')` still compiles and always hands back the
call, so code you wrote against the older framework keeps working without a change. You can drop
the guard then if you like, but you don't have to.

The call `withOptions()` hands back fits anywhere `typeof bifrost.slack.history` does, so a hook or
helper of your own that takes the call can be handed `page ?? bifrost.slack.history` on every
render, and ask `withOptions('cursor')` on whatever it's given. As with a whole call, a Bifrost that
takes an option can still refuse the call, with `not-allowed` or `slack-not-connected` say.
`withOptions()` is for an option and the check above for a whole call, and
`bifrost.host.revision()` is for anything else, such as telling a newer refusal apart.

### Typing useStorage

A stored value takes its type from `initial`, widened, so `useStorage('note', '')` saves any
string, `useStorage('count', 0)` any number, and an object keeps its shape with each field widened.
Name the type when the default doesn't say enough:

- A union stays as you name it: `useStorage<'list' | 'grid'>('view', 'list')`.
- An empty array widens to nothing, so `useStorage('items', [])` gives `never[]` and nothing can go
  in it. Write `useStorage<string[]>('items', [])`. `null` is the same, so write
  `useStorage<string | null>('picked', null)`.
- In a generic hook of your own, name the type, `useStorage<T>(key, initial)`, as TypeScript can't
  match the widened type to `T` while `T` is still generic.

### What goes in storage

Each module has a store of its own, up to 1 MiB of JSON, with keys of 1 to 64 characters of `a-z`,
`0-9`, `.`, `_` and `-`. It survives a reload, an update and a restart, and goes when the module's
removed, or when the user clears it after your module loses Slack, which restarts a running module
with nothing stored. A set that would go over the cap is refused with `storage-full` and changes
nothing, and Bifrost writes the store a moment after a change, so a burst of sets writes once.

Keep what your module works out itself there, along with links and ids. Don't keep a copy of
something someone wrote elsewhere, such as a message or a comment (a close paraphrase counts as a
copy), or anyone's name. Keep the link or the id instead and fetch the text when you show it, so an
edit or a deletion shows up as it really is. What the user types into your own panel, like the
scaffold's note, is theirs, so that's fine to keep.

## Panels, usePanels and useFocus

A module draws each panel its manifest names, and `Panels` does it for you:

```tsx
render(<Panels panels={{ main: () => <Notes />, detail: () => <Detail /> }} />)
```

`render` can only be called once. `Panels` draws an entry only while Bifrost has that panel open,
even if it's minimised or in a back tab, so nothing runs for a panel nobody has open. Each entry
gets a component of its own, so its hooks belong to its panel. Until Bifrost's first list of open
panels arrives it draws them all. Name each entry after a panel in the manifest, as a `Panel` the
manifest doesn't have is refused.

`usePanels()` gives the ids of the open panels in the manifest's order, or `null` before the first
list, and draws again whenever the list changes, for when you'd rather decide what to draw yourself.

`useFocus(listener)` calls the listener with a panel's id each time that panel gets the keyboard
focus: when a frame of it is clicked, its tab comes to the front or the window comes back to it. A
focus is a moment, not a state, so a component that mounts later never hears a focus that's already
gone, which matters for a panel that opens while the module's running. Bifrost sends the new list of
panels and then the new panel's focus straight after, and that panel's own `useFocus` may not be
listening yet. So read the focus where the panel's parent can keep it, in a component that's always
on screen, and keep the focused id in state:

```tsx
function Module() {
  const [focused, setFocused] = useState<string | null>(null)
  useFocus(setFocused)
  return (
    <Panels
      panels={{
        main: () => <Notes focused={focused === 'main'} />,
        detail: () => <Detail focused={focused === 'detail'} />,
      }}
    />
  )
}

render(<Module />)
```

`useRefresh(listener)` runs when the user presses Refresh in a panel's title bar, which is the
signal to read your data again, and Refresh also lets the module's waiting jobs start (see "Module
jobs and Refresh").

## Text

Everything your module draws goes through the framework's renderer, which cleans each string the
way Heimdall checks it before the string leaves the module, so text you pass on from a session
name, a job's answer or a field never gets your module paused:

- Hidden characters come out: control characters, zero-width spaces, bidi controls and the rest of
  the characters Heimdall refuses, which are listed in the framework's `text.ts` and held by a test
  to Bifrost's own list. The joiners and variation selectors that emoji need stay.
- Line breaks and tabs stay only where a block takes lines: the text inside a block that holds
  text, an EmptyState's `detail` and a TextField's value. Anywhere else, such as a label, a title,
  a placeholder or an option, each one becomes a space, so the words on either side stay apart.
- A lone surrogate, half of a character that cutting a string can leave behind, becomes the
  replacement character, `U+FFFD`.

This changes what options do in two ways. A Select or Segmented option whose value had a hidden
character comes back cleaned in `onChange`, so compare against the cleaned value, and two options
that differ only by a hidden character end up with the same value, which Heimdall refuses, as no two
options can share one.

Your module's text isn't cut to fit a cap for you, so keep each string within its cap. The one
exception is what a user types into a TextField, which Bifrost cuts to `maxLength`. The caps are
counted in UTF-16 units as a string's `length` counts them, and a module that goes over one is
paused with "This module was paused because it sent more changes than Bifrost allows." and a line
in the Event log that says what was wrong and where:

| What | Cap |
| --- | --- |
| A label, title, placeholder, option, Stat or panel id | 200 units on one line, or 80 for a DiscussButton's title |
| The text inside a block, and an EmptyState's detail | 8,000 units |
| A TextField's value | 10,000 units, and `maxLength` is 1 to 10,000, 2,000 when you leave it out |
| Every string in the module's tree together | 400,000 units |
| Blocks and text nodes in the tree | 5,000, nested at most 24 deep |
| Changes in one update of the screen | 20,000 |

The calls work the other way round: their text is checked rather than cleaned, so Bifrost never
shows something other than what you sent. A notification's title or body, or a Discuss request's
title or cards, with a hidden character, a line break where it can't go, more than four combining
marks on one character or more than its cap is refused with `bad-input`. `limits` holds each cap:
a notification's title is 80 units and its body 300, and a Discuss request's title is 80 with up to
8 cards, each with a label of up to 40 and a text of up to 4,000. A job's prompt (8,000) and input
(24,000) are the exception, as Bifrost cleans them before it measures them. A DiscussButton's
`title` and `cards` are props, so the renderer cleans those like any other. To send a notification
with no body, or a request with no cards, leave the arg out rather than passing `null`, which
Bifrost refuses with `bad-input`, and so does the harness.

## Module jobs and Refresh

A module job sends a prompt, and any input it works on, to an AI model through the AI command-line
tool Bifrost already uses, and gives back text or, with `json: true`, one JSON value. It needs
`llm-jobs`, it can't use the web, files or tools, and nothing about it is saved. The user picks the
model and a daily cap for each module in Settings > Modules, starting from what the manifest's
`suggests` asks for.

A job runs on the user's own account and counts against their plan's usage, so by default it waits
until they press Refresh in the panel's title bar, which reads "Refresh · 1 waiting" in the
meantime. That's why the scaffold's Summarise waits: the module asks only for `llm-jobs`. A module
that also asks for `llm-jobs-auto`, and gets it, runs its jobs as soon as they're asked for, but
that's the user's choice, so a module should work well without it.

Jobs also wait their turn, one at a time for each module and two across all of them, for at most
10 minutes, and each runs for at most 2 minutes. A job that doesn't finish comes back as a refusal:
`job-cap-reached` once your module has used its own daily cap, `bifrost-job-cap-reached` once every
module together has used the user's daily cap for all modules, `job-timed-out`, `job-cancelled`,
`job-failed`, or `job-not-json` for a JSON job whose answer wasn't one JSON value. Either cap means
no more jobs today, but only the first is about your module, so it's worth telling the two apart
in what the panel says. "Module jobs" in [`behaviour/modules.md`](behaviour/modules.md) has the
rest.

## Reading Slack

With `slack-read`, a module reads the public Slack channels the user ticked for it in Heimdall's
channel picker, and nothing else in Slack. Bifrost does the reading through a connection the user
makes once in Settings > Modules, so your module never sees a token. Any channel the user didn't
choose is refused with `channel-not-chosen`, and every Slack call gets `slack-not-connected` while
Slack isn't connected, so say so in your panel and point the user to Settings > Modules.

The hooks do most of the work:

- `useSlackChannels()` gives `{ channels, loading, error }`, the chosen channels Slack still has,
  each `{ id, name }` with no `#`, in the order the user chose them. It loads again on every
  update, as Bifrost sends one when the user changes the channels.
- `useSlack(channel, { limit })` gives `{ page, loading, error, reload }` for the channel's newest
  messages, newest first, with `limit` from 1 to 50, or 30 when you leave it out. `page` is
  `{ messages, fetchedAt, pending }`, and a `null` channel reads nothing. A new channel never
  shows the last one's page.
- `useSlackUser(id)` gives the name of someone who wrote or was mentioned in one of the module's
  channels, or `null` while it loads or when Bifrost doesn't know it. Every `useSlackUser` in the
  module shares one lookup a person, with four at a time, so a page of messages from the same few
  people makes a few calls.
- `slackText(text, names)` turns Slack's markup into plain text: `<@U…>` becomes `@` and the
  person's name from `names`, or `@someone`, `<#C…|name>` becomes `#name`, `<!here>` becomes
  `@here`, `<url|label>` its label, and `&amp;`, `&lt;` and `&gt;` their characters. `names` maps
  user and channel ids to names, such as the ones `useSlackUser` and `useSlackChannels` give. A
  name can make the text longer than Bifrost sent it, so cut it to fit a `Text`'s 8,000 units.
- `bifrost.slack.channels()`, `bifrost.slack.history(channel, { limit })`,
  `bifrost.slack.thread(channel, ts)` and `bifrost.slack.user(id)` are the calls underneath, for
  when a hook doesn't fit. A thread is read by its parent's `ts` and gives the parent, then its
  replies oldest first, and Bifrost only reads one whose parent it has seen in the channel with at
  least one reply, so any other is `bad-input`.

A message is `{ ts, user, text, threadTs, replies, edited }`: its id in the channel, its author's
id or `null`, its text in Slack's markup with hidden characters taken out and cut at 4,000 units,
the `ts` of the thread it's in or `null`, how many replies it has and whether it was edited. Joins,
leaves and the like never reach a module.

### Slack's budget and pending

Until Bifrost is on the Slack Marketplace, Slack lets its app read one channel a minute in a
workspace, and every Bifrost connected there shares that. So a page often comes back with
`pending: true` and whatever Bifrost already holds, which can be nothing at first. Show what's
there, say it's waiting, and let the hooks do the rest:

- Bifrost sends an `update` signal once the read lands or fails, and a hook reads again when the
  update names its channel.
- An update can be lost when the module's queue to the host is full, so `useSlack` also asks again
  by itself every 10 s while its page is pending, six times at most. `useSlackChannels` does the
  same after `too-fast`, which Bifrost answers while it waits its turn for the channels' names.
- A page can hold fewer messages than you asked for, as Bifrost cuts each answer to fit the host's
  line and keeps the newest.
- `call-failed` means Slack failed the read. The hooks keep what they show, with the error, and
  wait for the user's Refresh, your `reload()` or another channel, as asking again on every update
  would keep a failing Slack busy for as long as the panel's open. An update that says the user
  changed the module's channels, or that Slack connected or went, wakes them, as what the module can
  read has changed.
- An access refusal, `not-allowed`, `module-off`, `channel-not-chosen` or `slack-not-connected`,
  clears what a hook holds, and any other refusal keeps the last page with the error.

A user who connects through their own Slack app reads at Slack's usual limits, but write the
module for the slow case. And keep Slack's text out of storage: keep channel ids and message `ts`
values instead and read the messages again when you show them, as "What goes in storage" says.

## Links

A `SourceLink` is the only way a module can open anything. A press goes straight to Bifrost and
never to your module, so only the user's click opens a link:

```tsx
<SourceLink label="Open in Slack" slack={{ channel, ts: message.ts, thread: message.threadTs }} />
<SourceLink label="Release notes" href="https://example.com/notes" />
```

- `slack` opens a message in Slack, with `thread` for a reply, and a `null` thread counts as none,
  so a message's `threadTs` can go in as it is. It needs only `slack-read`, as Bifrost builds the
  link from the workspace's own address, and it opens straight away.
- `href` opens a web page, and needs `open-links`. A link to a host the manifest names opens
  straight away, any other asks the user first with the whole URL, and one that looks like it
  holds a token or key never opens.

A link draws off while a press would do nothing, such as without the permission it needs, for a
channel the user didn't choose or while Slack isn't connected, so you don't need to hide it, and
`disabled` turns it off yourself. Its tooltip is the whole URL, or "Open in Slack".

`open-links` names its hosts in the manifest, up to 10:

```json
{ "id": "open-links", "reason": "Opens the pages a message links to.", "hosts": ["example.com"] }
```

Name the exact hosts your links go to. A host is a public domain name in lower case, never an IP
address or a local name, and `*.example.org` covers every name under `example.org` but not
`example.org` itself. Bifrost lets a wildcard cover a shared suffix such as `*.github.io`, but a
wildcard trusts everything under it, which there means everyone's sites, and the approval tells the
user what each one covers. Leave `hosts` out and every link asks. A later version that names a host
the user hasn't allowed asks for `open-links` again.

The token check is a best effort. It finds tokens of the forms it knows and the secrets Bifrost
holds, but not one that's been reversed or encoded, so a host that opens straight away is trusted
with anything in its URL. That's why the approval tells the user to only allow sites they trust,
and why it's worth keeping the list short.

An `href` has to be an `https` URL of up to 2,048 units, with no user or password, no port but 443
and a host that passes the same rules, or Bifrost refuses the update and pauses the module, as it
does any other bad prop. A URL you take from a message, such as the target of Slack's
`<url|label>`, can be `http`, a `mailto:` or anything else, so only draw one you've checked is that
shape. The harness refuses an `href` the same way, so a test whose sample messages hold such a URL
shows it in `run.refusals`.

## Sample data

`sample-data.json` gives Bifrost answers to use instead of real ones while Use sample data is on,
and the scaffold's test answers from it too:

```json
{
  "version": 1,
  "storage": { "note": "Try Summarise on this note." },
  "calls": {
    "sessions.list": [{ "branch": null, "folder": "/tmp/x", "name": "One", "state": "idle" }],
    "usage.get": null,
    "serviceStatus.get": [],
    "llm.job": { "text": "A sample answer.", "json": { "items": [1, 2] } }
  }
}
```

A module that reads Slack can give its answers too, so it works with Use sample data and in tests
with no Slack connected:

```json
{
  "version": 1,
  "calls": {
    "slack.channels": [{ "id": "C0123ABCD", "name": "team-chat" }],
    "slack.history": {
      "C0123ABCD": [
        { "ts": "1765101600.000100", "user": "U0123ABCD", "text": "Hello <@U0123ABCD>",
          "threadTs": null, "replies": 0, "edited": false }
      ]
    },
    "slack.user": { "U0123ABCD": "user-a" }
  }
}
```

`slack.channels` lists up to 20 channels, each once, and those count as the ones the user chose.
`slack.history` keys each channel's messages, newest first, by its id, `slack.thread` keys a
thread's parent and replies by `C…/ts`, and `slack.user` keys each name by the user's id, with
`null` for anyone it doesn't name. A page from the file has `fetchedAt: null` and is never pending,
and a `SourceLink` press only writes a line to the Event log.

Every key but `version` is optional. Storage starts from `storage` and lives in memory, with the
real cap. The calls that read Bifrost's data get the file's answer, `llm.job` its `text` for a text
job and its `json` for a JSON one, and a call the file has no answer for gets `no-sample-data`. A
notification or a Discuss request only goes to the Event log. Each answer has exactly the keys the
real call gives, `usage.get` is the only one that can be `null`, and the file can be at most 1 MiB.
`bifrost-module build` checks the file as Bifrost will and copies it into `dist`, which is where
Bifrost reads it.

## Trying it in Bifrost Dev

1. Run `pnpm build` in the module's folder.
2. In Bifrost Dev, open Settings > Modules and tick Developer mode.
3. Click Load from folder… and pick the module's `dist` folder. A module that asks for permissions
   shows its approval in Heimdall's panel first, so click Allow.
4. Click Open on the module's row. The panel opens with a Dev badge after its title, and the side
   bar gets a button with the panel's icon.

A module that asks for `slack-read` puts Heimdall's channel picker up straight after the Allow, so
connect Slack in Settings > Modules first, or pick the channels later with "Choose channels…" on the
module's row.

Bifrost then watches `dist`, and 300 ms after a build writes new files it reloads the module by
itself, so you can keep it open while you work. A reload works as Reload in Settings does, so a
manifest that now asks for more asks first. It only ever takes a finished build, so while one is
still being written the module carries on as it was, and a build that changes nothing the module
uses, such as new sample data while it runs on real data, restarts nothing. The Event log has your
`console` lines, why the module was paused if it was, and "Reloaded after its files changed." after
each build, each line with the module's id in front.

Rather than building after every edit yourself, run `pnpm exec bifrost-module dev` in the module's
folder. It builds the module as `pnpm build` does and then again each time you save, until you stop
it with Ctrl-C, so Bifrost reloads the module after every edit. Each build goes through the same
checks, so a type error leaves `dist`, and the module in Bifrost, as they were. It shows what each
build found as `pnpm build` does, once until it changes, though a build that went ahead doesn't say
so yet, and `--json` gives a line of JSON for each build as it finishes, with what it built and how
long the type check, the bundle and the write took. `bifrost-module dev` holds `dist` while it runs,
so a `pnpm build` beside it waits up to ten seconds and then stops with exit code 1. It doesn't say
why yet, but with `--json` the refusal is BF-PUB-001. dev keeps the framework it started with, so
after you update the framework, TypeScript or Vite, stop it and start it again.

Use sample data, on the module's row in Settings > Modules, answers its calls from
`sample-data.json` in `dist` and never reaches the real data, and the badge then reads "Sample
data". Switching it either way starts the module afresh. While it's on, every permission the
manifest asks for counts as allowed, as nothing real can be reached, a job answers at once from the
file with no Refresh to wait for, and the DiscussButton is off.

If a panel shows a notice across the top, "Notices" in
[`behaviour/modules.md`](behaviour/modules.md) says what each one means. The one you'll meet most
while writing a module is the pause after a refused update, and Resume starts the module again.

## Testing with runModule

`pnpm test` builds the module and runs its tests with Vitest, through `bifrost-module test`, which
finds the test files as Vitest does by default, such as `test/module.test.ts`, and runs them with
the config the framework ships: each file in Node, with `test`, `expect` and `vi` imported from
`vitest` rather than global, and stubbed env, stubbed globals and spies put back after every test.
`bifrost-module test` doesn't read a `vitest.config.ts` of your own, so a setting there, such as
`setupFiles`, does nothing. The scaffold's test shows the shape: it bundles the module, runs it,
presses Save and Summarise, and checks what Bifrost would show at each step.

```ts
const run = runModule(await bundle({ root }), {
  manifest: readJSON('bifrost-module.json'),
  answer: sampleAnswers(readJSON('sample-data.json')),
})
await run.settle()
run.press(run.find('Button', 'Summarise'))
await run.settle()
run.find('Text', 'A one-line note about trying Summarise.')
expect(run.refusals).toEqual([])
```

`runModule(code, options)` runs the bundle in a `node:vm` context with only the host's globals,
sends the list of open panels straight after the code as Bifrost does, and checks every update the
module sends against Heimdall's rules, a `SourceLink`'s `href` and `slack` included. It takes the
module's `manifest`, an `answer` for its calls, the `openPanels` (every panel when you leave it
out), the `locale` and `timeZone` that `__bifrostEnvironment` holds, and `slackChannels`, the ids of
the channels the user chose, so a Slack call for any other gets `channel-not-chosen` as in Bifrost.
Left out, `sampleAnswers` takes the channels its sample's `slack.channels` lists, and an answer of
your own hears every channel. The run it gives back has:

- `tree()`, what Bifrost would show, and `find(type, text)`, the first block of that type whose
  text or text props hold the text, which throws when there isn't one;
- `press(node)`, `edit(field, text)` and `signal(name, value)`, to act as the user and Bifrost
  would, such as `run.signal('refresh', null)` for a press of Refresh, or
  `run.signal('update', { slack: ['C0123ABCD'] })` for a Slack read that has landed;
- `calls`, `logs`, `batches` and `refusals`, to look at;
- `settle()`, which waits until the module has had 20 ms with nothing to do.

`refusals` says in plain words why Heimdall would refuse an update, naming the block and the prop,
such as `Stack node 3: gap 40 isn't a whole number from 0 to 32`. Bifrost pauses a module at its
first refused update, so the run stops there too, and `press`, `edit` and `signal` throw after it.

`sampleAnswers(sample)` answers calls from sample data as Bifrost does in sample mode. For anything
else pass your own `answer`, which gets each call's name and args and gives back the answer, or
throws `{ code, message }` to refuse it:

```ts
const sample = sampleAnswers(readJSON('sample-data.json'))
const answer: Answer = (name, args, context) => {
  if (name === 'llm.job') throw { code: 'job-cap-reached', message: 'No jobs left today.' }
  return sample(name, args, context)
}
```

Either way, a call whose permission the manifest doesn't ask for gets `not-allowed` before your
answer sees it, as in Bifrost. To run the tests without the build first, use
`pnpm exec bifrost-module test`. Anything after `test` goes to Vitest, such as a file's name to run
only that file, `-t Summarise` to run only the tests whose names match, or `--watch` to run them
again whenever you save, apart from the options that would swap the framework's config or the
module's folder for another, such as `--config` or `--root`.

A run plays the Bifrost your framework version came with, by the host inventory it hands your
module. To try an older one, pass `inventory`, and `inventoryAt` from the testing package makes it
from each capability's revision, leaving out any you don't name:

```ts
const older = runModule(code, {
  manifest: readJSON('bifrost-module.json'),
  inventory: inventoryAt({ storage: 1, notify: 1, slack: 1 }),
})
```

That Bifrost turns down a call it hasn't got with `unknown-call`, and one that came after the
framework baseline isn't on `bifrost` at all there, so your fallback runs without a call. If your
manifest's `requires` asks for more than it has, the module never starts and `logs` holds the line
Bifrost's Event log would get, such as
`finder 1.5.0 incompatible. Requires slack@2 (available: 1).` Pass `inventory: 'none'` to play a
Bifrost that sends no inventory, and your module's client assumes the baseline. That Bifrost
doesn't know `requires` either, so a module whose manifest has one never starts there, and `logs`
holds the text its Load turns the manifest down with.

### Where the harness differs from Bifrost

The harness runs your module as the host does, but a few things can't be the same:

- Local time is the test process's own, as one Node process has one time zone, so `timeZone` only
  reaches `__bifrostEnvironment`. Run the test with `TZ` set, such as `TZ=Asia/Tokyo pnpm test`, to
  try another one.
- A promise your module rejects and never handles fails the test, where Bifrost would only drop it,
  so catch what your calls can refuse, as the hooks do.
- Jobs answer at once, as they do with Use sample data on, where a real one waits for Refresh, and
  none of Bifrost's rate caps apply: on calls, storage sets, notifications or how fast the screen
  changes. Slack's answers come at once too and are never pending unless your own `answer` says
  so, and no update comes unless you send one.
- Bifrost's caps on the lines between it and the host aren't kept either, so a job's answer over
  64 KiB, which reaches a module in Bifrost as `call-too-large`, or an update over 1 MiB, which
  pauses it, goes through here.
- `edit` sends the text as it is, where Bifrost cuts a field's text to its `maxLength`, so a test
  that types past it sees more than a user could.
- Sizes are measured with `JSON.stringify`, which writes a few numbers differently from Bifrost, so
  a call right at the 32 KiB cap can come out a byte or two apart.
- `node:vm` keeps your module apart from Node's own globals, but it isn't a sandbox, so the
  harness is for testing your own module, not for running a `module.js` you don't trust.

### Testing against Bifrost

Module tests run in Node.js, which uses V8. Bifrost runs modules in JavaScriptCore, the JavaScript
engine included with macOS.

A test can therefore pass in Node and fail in Bifrost if it uses a JavaScript feature unavailable
on the user's Mac.

The SDK targets macOS 26.0. Its TypeScript configuration excludes
[unsupported APIs](#compatibility-reference), including `Math.sumPrecise`, `Iterator.concat` and
the `getOrInsert` methods on `Map` and `WeakMap`.

The test harness also removes `WebAssembly`, `SharedArrayBuffer` and `Atomics`.

Before releasing a module, run `pnpm typecheck` and `pnpm test`, then try your changes in
Bifrost Dev.

## Releasing

A module's release is a GitHub release whose tag is its version, with `bifrost-module.json` and
`module.js` attached. Install from GitHub… installs a repo's latest release, and Bifrost checks
each installed module's repo for a newer one a minute after it starts and then every day. The
workflow the scaffold made does the work, so a release is:

1. Bump `version` in `bifrost-module.json` and commit.
2. Tag the commit `v` and the version, and push the tag:

   ```sh
   git tag v0.2.0
   git push origin v0.2.0
   ```

The workflow checks that the tag is the manifest's version before anything else, installs exactly
what `pnpm-lock.yaml` holds, checks the types and runs the tests, all in a job that can only read
the repo. Then a second job, the only one that can write, installs again without any package's
scripts and runs `bifrost-module release` with the tag, so your tests and their dependencies never
run beside the write token. That builds the module, creates the tag's release with GitHub's
generated notes and the two files (or adds the files to a release for the tag that hasn't got them
yet), and checks that GitHub's checksum of each file matches the file it built. The tag can be
`v0.2.0` or `0.2.0` for version `0.2.0`, and any other tag releases nothing. If there's a draft
release for the tag on GitHub, publish or delete it before you push the tag, as the command can't
see a draft and would try to make a second release beside it.

Bifrost shows the release's notes when it offers the update, so they're worth a line or two of
your own, which you can add on GitHub once the workflow has run.

A tag's files never change. The command won't add files to a release that already has them, and
Bifrost refuses a release whose files changed after it installed them, or a tag that's been moved
to another commit, so a fix always goes out as a new version.

A version with a pre-release part, such as `1.0.0-beta.1`, goes up as a GitHub prerelease. GitHub
never gives a prerelease as a repo's latest release, which is what Bifrost reads, so nobody gets
it from Install from GitHub… or as an update. To try one in Bifrost, download its two files into a
folder and use Install from folder… or Load from folder…. A pre-release also counts as older than
the same version without one, so `1.0.0` comes after `1.0.0-beta.1`.

## Keeping the framework up to date

```sh
pnpm update @bifrost-modules/module-framework --latest
```

That moves the module onto the newest framework, and then it's worth running `pnpm typecheck` and
`pnpm test` and trying the module in Bifrost Dev. The framework's published with every Bifrost
release, at Bifrost's version number, whether or not the framework itself changed, so the number
tells you which Bifrost it came with, and a newer one doesn't mean you have to update. React and
Vite are peer dependencies at exact versions, as the renderer's written against one React and the
build bundles with Vite, and so is TypeScript, so the framework's build tools share your module's
compiler. If the new framework pins different ones, pnpm says so and you update yours to match,
with `pnpm add react@<version>`, `pnpm add -D vite@<version>` and
`pnpm add -D typescript@<version>`. The scaffold pins Vitest too, for `bifrost-module test`, but it
isn't a peer, so pnpm won't say when it falls behind, and it's worth moving it to the version a new
scaffold pins with `pnpm add -D vitest@<version>` when you update.

The manifest's `framework` number is something else: the version of the contract between a module
and Bifrost, which only changes when a module built for one Bifrost can't run on another. Every
Bifrost so far runs `framework: 1` and nothing else. A module with a higher number gets "This
module needs a newer version of Bifrost.", and one with a lower number "This module was built for
an older version of Bifrost.", so leave it at 1 until a framework release says otherwise.

If you set pnpm up through the environment, for a proxy or a registry of your own, pnpm 12 reads
`pnpm_config_*` variables such as `pnpm_config_registry` and `pnpm_config_https_proxy`. It ignores
`npm_config_registry` and the like, though it still reads `npm_config_userconfig`, so an `.npmrc`
you point at that way still counts.

## Working on the framework itself

The framework and the scaffold live in `modules/` in the Bifrost repo, a pnpm workspace with the
framework (`framework`), the scaffold (`create-module`), the host check's test modules
(`host-check`), which use the framework as an author's module does, and the capability specs
(`protocol`). `pnpm --dir modules test` builds, type-checks and tests all of it, and
`scripts/check.sh` runs that too. `pnpm --dir modules lint` runs Biome over the workspace's
TypeScript with the same rules a new module gets, and `scripts/check.sh` runs that as `biome ci`.
It leaves out the generated files, which the generator's own check guards. The SDK's type tests,
the framework's `test/*.test-d.ts` and `.test-d.tsx`, are checked by tsc in the module's own
program, once as they are and once with `exactOptionalPropertyTypes` on, as part of `pnpm test`.
Biome formats all of it and keeps its imports sorted, except in the framework's two index files,
whose exports set the order the SDK's modules load in, and `biome ci` checks both. The
framework and the scaffold go to npm from Bifrost's Release workflow, as
[`release.md`](release.md) explains.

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

### Going back to the esbuild build

The framework bundles modules with Vite, and nothing in the workspace or in a new module installs
esbuild. If the Vite build ever has to go, reverting the joins that brought it onto
`feat/heimdall-integration`, and the joins built on it since, puts the esbuild build back. That's
the first choice for as long as the branch is there, for this section and the next, so keep it
after it's squashed onto main: on main the whole branch is one commit, so none of these hashes
exist there. A clone of main without the branch can use the patches in `docs/rollback` instead,
further down, which make the same change. With the branch, make one of your own from it, revert
the joins there, newest first, in one go, and bring back what doesn't need Vite:

```sh
git switch -c back-to-esbuild feat/heimdall-integration
git revert --no-edit -m 1 $(git log --format=%h --merges --first-parent 382a9c4e..)
git revert --no-edit -m 1 382a9c4e 91e14360 ec4e6a57 572512b9 23b7d696
git cherry-pick 3c07019e 06fd1e82 4268b2a5 252575a5 861285b0 f1778361 f9fe6373 afcd554f \
  c7f72265 426cf8e3 b795b651 710c77d4 864c8b88 9ea53cf9 8a553a62 a15b5328 b843ac1d cbff5a63 \
  bd1905a3 69b796b5 ef295c77 49875848 f315239c
git show feat/heimdall-integration:docs/rollback/esbuild-ports.patch | git apply --3way
git commit -m "fix(framework): port the fixes the cherry-picks can't take onto the esbuild build"
```

The first revert takes out every join that came after D2's, newest first, as those lanes changed
lines the joins below brought, and a join's revert stops on a conflict when a later commit has
changed its lines. These are the joins it found when these steps were last tried, and it takes any
made since as well:

| Join | Lane | What it brought |
| --- | --- | --- |
| 92577450 and any after it | R2C | The patches in `docs/rollback`, these two sections as they are now, and the release doc's lines on the build job's cache |
| 6f9e537e | R2E | The legacy read's second look taking the marker before the record, the release's private copies going when a signal ends it, the pins wording in the release workflow, dev counting a whole-second change time from the start of its second, the type check's view made only when the check found something, and two Swift test fixes |
| 882af00e | R2D | BF-INP-010's approved words, and the type check's view, which keeps what's in a file outside the module and the packages it declares out of the type check's findings |
| 0d47fa17 | R2B | The reader's second look that keeps a first publication into a legacy folder from handing Bifrost two builds at once, the Swift tests taking any TMPDIR and one bound on a child's stray QoS time, the tests that an Allow only answers the request it was shown, and the Release workflow's build job restoring no cache |
| 16a91a90 | R2A | The release uploading the bytes the build made, dev checking what a build read before it publishes and building again once a missing local import is there, Eir's plan ID covering what its preview read and its check of a revision before calling it guaranteed, the Minimum Node job's usage check, BF-INP-009's approved words and `minimumReleaseAge` in the scaffold |
| 98faa010 | N2 | The fix that keeps what's in a file outside the module's dependencies out of the bundler's findings |
| b934be65 | FRF | The final review's fix round: worker imports refused, the build machine's environment kept out of `import.meta.env`, the publication marker and Eir never writing through links, the Swift tests no longer leaving folders behind, `new URL(..., import.meta.url)` refused from its text, the Minimum Node job's paths and the docs brought up to date |
| 09debada | PF | One fake module host and CLI shared across the Swift tests, and the first version of these two sections |

What of theirs works without Vite comes back afterwards. The cherry-picks on the fourth line are
the commits that apply cleanly to the esbuild build, in the order they were made: the link fixes,
the release build restoring no cache and its doc lines, the reader's second look in both its fixes,
Eir's check of a revision, and the Swift and TypeScript test fixes. `esbuild-ports.patch` then
ports the four that don't apply as they are, which the patch's own first lines describe: the
release uploading the bytes the build made, with its private copies going when a signal ends it, a
plan ID covering what its preview read, and `minimumReleaseAge` in the scaffold. What doesn't come
back is built on what the joins below take: the input rule's refusals and their words (worker
imports, `new URL(..., import.meta.url)`, a module's own files out of its dependencies' reach, the
dev command among the tools), the fix to Vite's `import.meta.env`, dev's fixes and its watcher
test, the type check's view, the judging of the bundler's findings, the Minimum Node job's paths,
whose test is held to D2's packed entry point fixture, and its usage check, which is mostly the
tests of `test` and `analyze`, a refactor of the build's default file names, and the docs for
those. D2's join and those before it then come out in reverse order, and each takes everything its
lane brought:

| Join | Lane | What it takes with it |
| --- | --- | --- |
| 382a9c4e | D2 | The tests that follow one module through every entry point into the shared compiler, in the workspace and through the packed command, the record of what Bifrost 1.7.0's manifest check took, the fix that puts the bundler's findings and Rolldown's help back where they are in the module's own source, and the guide and READMEs brought up to the workflow that ships, the table of codes among them |
| 91e14360 | V3b | `bifrost-module test` and `bifrost-module analyze`, and a new module's tests on Vitest, with the seed's full install of the scaffold and the Minimum Node job's notes on both |
| ec4e6a57 | V3a | `bifrost-module dev`, with the lock a long-lived writer holds, dev's watcher, its timing run through the hub, and Rolldown's warnings made readable in what a build shows |
| 572512b9 | V2b | esbuild's removal, so esbuild is back as the framework's peer and in host-check, the capability lab, the scaffold and the lockfile, with the `allowBuilds` lines that tell pnpm to skip its install script, along with the fix that keeps the fixture-only options off the public build |
| 23b7d696 | V2a | The Vite build itself: the Vite bundle step and Vite as the framework's peer, the input rule for what goes into module.js and the syntax guard for macOS 26.0's JavaScriptCore, which only the Vite step calls, the syntax corpus test, and the SameBundle fixture as Vite built it |

So going back to esbuild costs `bifrost-module dev`, `test` and `analyze` and all of D2's work as
well as the Vite build, as they're all built on it, and a new module's tests go back to Node's own
runner. It also takes the input rule and the syntax guard, which only the Vite step calls, and with
them every protection they give: the esbuild build checks nothing of what goes into `module.js`, so
a file outside the module's dependencies, a package it doesn't declare, a build tool or one of
Node's modules goes in unrefused. Worker imports and `new URL(..., import.meta.url)` are Vite's to
follow, and esbuild reads no file for either, but nothing refuses them, and nothing holds
`module.js` to what JavaScriptCore on macOS 26.0 runs.

Two of those gaps show what's in a file outside the module, so anyone who'll build an untrusted
module with the esbuild build needs to know them. A file outside the module's dependencies that
esbuild can't parse, such as a key file a dependency imports, shows in the build's findings, in
text and in `--json`, with the line esbuild stopped on, as the fix that judged the bundler's
findings was Rolldown's and Vite's. And the type check shows its findings in a file outside the
module, text and all, such as a name TypeScript couldn't find in a `.ts` beside the module that a
dependency's types re-export, as the type check's view is built on the input rule's ownership
code. Neither cherry-picks back: closing them on the esbuild build means porting them by hand.
Only go back to esbuild with all of that in mind.

What's left is the tree as it was at 3bbfd540, V1b's join and the last one before Vite, so V1's rule
that Bifrost only takes a whole build and its folder watcher stay, with the fixes above on top.
3c07019e, the first cherry-pick, is the one commit of V2a's lane that has nothing to do with Vite:
at 3bbfd540 the workspace's check that old-clients.sh runs every real-host suite failed on V1b's
Build timing suite, which only runs when it's asked for, and 3c07019e made the check leave such
suites out. Only joins come out first, so check
`git log --oneline --no-merges --first-parent 382a9c4e..` for a commit made straight onto the
branch since D2's join, and revert that first too.

Without `feat/heimdall-integration`, in a clone of main, `docs/rollback/back-to-esbuild.patch`
makes the same change as the reverts and the cherry-picks. It's the difference between the tree
that was squashed onto main and the tree those steps give, so on that tree it gives exactly what
they give, and `esbuild-ports.patch` goes on top as it does above. On a later main,
`git apply --3way` merges each with whatever main has changed since, and stops on a conflict where
main has changed the same lines, as a revert would: fix the files it names and `git add` them, then
carry on with the next line. The patches can't take themselves out, so the folder goes on its own:

```sh
git switch -c back-to-esbuild main
git apply --3way docs/rollback/back-to-esbuild.patch
git apply --3way docs/rollback/esbuild-ports.patch
git rm -rq docs/rollback
git commit -m "revert(framework): bundle modules with esbuild again"
```

Either way, put the workspace back on esbuild and check it, from the repo's root:

```sh
pnpm --dir modules install --frozen-lockfile --prefer-offline
pnpm --dir modules seed-offline
node modules/framework/test/same-bundle.ts
git status --short
pnpm --dir modules test
```

The install puts esbuild back from the restored lockfile. The seed needs the network, as it fills
pnpm's cache with what a scaffolded module installs now, for the clean-machine test. Reverting
V2a's join, or the patch, put back the SameBundle fixture as esbuild built it, and `same-bundle.ts`
builds it again with esbuild, so `git status` should show nothing, and if it shows the fixture,
the client has changed since and what it wrote is the one to commit. `pnpm test` runs the
workspace's whole suite, the fixture's check and the clean-machine test among it, and
`scripts/check.sh` also runs the fixture in the real module host, in its old-clients step.

The commits on your branch are the whole rollback. If you made it from the integration branch,
take them onto main by cherry-picking them onto a branch from main with
`git cherry-pick feat/heimdall-integration..back-to-esbuild`, which applies as long as main hasn't
changed the same lines since the squash. The same goes for the next section's branch. A branch
made with the patch already starts from main.

A module scaffolded from this branch pins the framework, Vite and Vitest, and it keeps building,
testing and analysing with them for as long as it stays on the framework version it pins, as its
lockfile holds all three. Moving it onto a framework release made after this rollback changes two
things. pnpm installs esbuild as the framework's peer and then stops, as it hasn't been told whether
esbuild's install script can run, and writes `esbuild: set this to true or false` under
`allowBuilds` in the module's `pnpm-workspace.yaml`. And `bifrost-module test` has gone, so
`pnpm test` stops with the command's usage. To put the module right:

1. Set the `allowBuilds` line to `false`, as the scaffold had it, and add esbuild at the version
   the framework names:

   ```yaml
   allowBuilds:
     esbuild: false
   ```

   ```sh
   pnpm add -D esbuild@<version>
   ```

2. Run `pnpm remove vite`, as the framework no longer names Vite as a peer.
3. Move its tests back to Node's test runner, with the three steps at the end of the next section.

### Going back to node:test in the scaffold

A new module runs its tests with Vitest through `bifrost-module test`. If the scaffold ever has to
go back to Node's own test runner, put the scaffold's own files back as they were before it moved.
That's a change forward rather than a revert, so the framework, the Vite build and every fix since
stay as they are, the input rule's and the guard's among them:

```sh
git switch -c back-to-node-test feat/heimdall-integration
set -- modules/create-module/src/scaffold.ts modules/create-module/src/versions.ts \
  modules/create-module/template/test/module.test.ts modules/create-module/template/tsconfig.json \
  modules/create-module/test/scaffold.test.ts modules/scripts/seed-offline.ts
git log --oneline 11d9eda4.. -- "$@"
git checkout 11d9eda4^ -- "$@"
git commit -m "feat(create-module): scaffold modules on node:test again"
```

11d9eda4 is the commit that moved the scaffold onto Vitest, and it was the last to change any of
those six files, so this puts back exactly what it replaced: the template's test on `node:test`,
`pnpm test` as `bifrost-module build && node --test 'test/*.test.ts'`, Vitest out of a new
module's `devDependencies` and versions.ts, and the seed back to resolving the scaffold without
installing it. The clean-machine test reads the Vitest pin from the module it scaffolds, so with
no pin it runs the module's test on Node's runner, and needs no change. The `git log` line has to
print nothing, as a commit it lists has changed one of those files since, and that commit's change
would have to be made again by hand after the checkout. `set --` holds the six paths so the lines
work the same in zsh, macOS's own shell, which wouldn't split a plain variable into them.

Without `feat/heimdall-integration`, in a clone of main, `docs/rollback/back-to-node-test.patch`
puts the same six files back. It's 11d9eda4's change to them the other way round, so on the tree
that was squashed onto main it gives exactly what the checkout gives, and on a later main
`git apply --3way` merges it with any change main has made to those files since, stopping on a
conflict where it changed the same lines:

```sh
git switch -c back-to-node-test main
git apply --3way docs/rollback/back-to-node-test.patch
git commit -m "feat(create-module): scaffold modules on node:test again"
```

Either way, two docs still say tests run on Vitest: the scaffold's README, under `pnpm test`, and
the paragraph on testing earlier in this guide, so change those to Node's test runner as well.
Then, from the repo's root:

```sh
pnpm --dir modules install --frozen-lockfile --prefer-offline
pnpm --dir modules seed-offline
pnpm --dir modules test
```

The workspace's lockfile doesn't change, as the workspace has always had Vitest, and the seed needs
the network, as it has to fill pnpm's cache for the scaffold as it is now. Nothing here touches the
module client, so the SameBundle fixture stays as it is and needs no rebuild.

A module scaffolded from this branch pins Vitest and runs `bifrost-module test`, and it keeps
working on any framework release that still has that command, which this way back keeps. On a
framework release that hasn't got it, as after going back to esbuild, `pnpm test` stops with the
command's usage, and three changes put Node's test runner back:

1. In `package.json`, set the test script back to
   `"test": "bifrost-module build && node --test 'test/*.test.ts'"`.
2. In each test file, import `test` from `node:test` and `assert` from `node:assert/strict` in
   place of `vitest`'s `expect` and `test`, and write `expect(a).toEqual(b)` as
   `assert.deepEqual(a, b)` and `expect(a).toBe(b)` as `assert.equal(a, b)`.
3. Run `pnpm remove vitest`.
