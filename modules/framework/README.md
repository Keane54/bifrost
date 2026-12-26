# @bifrost-modules/module-framework

Everything a Bifrost module is built with, in one package: the building blocks its panels are made
of, the renderer that draws them in Bifrost, hooks for its calls and signals, a test harness that
runs a module the way Bifrost does, and the `bifrost-module` command that builds and releases it.

The quickest way in is `pnpm create @bifrost-modules/module my-module`, which makes a working
module with this package set up and pinned. The guides in this package's `guides` folder go from
there to a release, and `bifrost-module inspect guide` lists them.

## What a module looks like

```tsx
import {
  Button,
  Card,
  ErrorLine,
  Loading,
  Panels,
  Text,
  render,
  useStorage,
} from '@bifrost-modules/module-framework'

function Counter() {
  const [count, setCount, { loading, error }] = useStorage('count', 0)
  if (loading) return <Loading />
  return (
    <Card title="Counter">
      <Text>Presses: {count}</Text>
      <Button onPress={() => setCount(count + 1)}>Press</Button>
      {error && <ErrorLine>Couldn't load or save the count.</ErrorLine>}
    </Card>
  )
}

render(<Panels panels={{ main: () => <Counter /> }} />)
```

The count is 0 until the saved one has loaded, so the button waits for it, or a press would save 1
over whatever was there.

`main` is a panel named in the module's `bifrost-module.json`, and `Panels` only draws a panel while
it's open, so a closed one never runs. The module itself only runs while one of its panels is open,
so it can't do anything in the background. Every block's props are typed from Heimdall's own rules,
so your editor shows what each block takes. The module's `tsconfig.json` extends the framework's
`@bifrost-modules/module-framework/tsconfig.module.json`, as the scaffold's does, which has the
built-ins JavaScriptCore has on the oldest macOS Bifrost runs on and no DOM or Node, so `fetch`,
`document` or `Math.sumPrecise` is a type error, since a module can't count on any of them. Keep
`lib` and `types` out of your own tsconfig, as setting either replaces the framework's list.

## What's in it

- `@bifrost-modules/module-framework` has the building blocks (`Stack`, `Row`, `Card`, `Text`,
  `Button`, `TextField`, `List`, `SourceLink` and the rest), `render` and `Panels`, the hooks
  (`useStorage`, `useModuleJob`, `useCall`, `useRefresh`, `useDiscuss`, `useNotify`, `usePanels`,
  `useFocus`, and `useSlack`, `useSlackChannels` and `useSlackUser` for Slack), `slackText` for
  Slack's markup, `bifrost` for the calls themselves and `onSignal` for Bifrost's signals.
- `@bifrost-modules/module-framework/testing` has `openModule`, which opens the module in a test
  with its calls answered from its sample data, and `refuse`, to have one turned down. Underneath is
  `runModule`, which runs a bundled module in a `node:vm` context with only the globals Bifrost's
  host gives it, checks every batch it sends the way Heimdall does and lets a test press buttons,
  type into fields, send signals and move the module's clock on. It throws for an answer Bifrost
  could never give. `node:vm` isn't a sandbox, so it's for testing your own module, not for running
  code you don't trust. Its `sampleAnswers` answers the module's calls from its sample data, and
  `inventoryAt` makes the host inventory of an older Bifrost for a run to play.
- `@bifrost-modules/module-framework/build` has `bundle` and `buildModule`, and the checks behind
  the command: `checkManifest`, `readManifest`, `readSampleData`, `parseVersion` and `checkTag`.
  `buildModule` throws a `CheckError` with the type check's diagnostics when the check stops it,
  and a `BuildError` with a finding for each problem when it refuses the bundle.
- `@bifrost-modules/module-framework/release` has `attachRelease`, which the command's `release`
  runs.

## The command

Run it in a module's folder, usually through the module's own scripts. `bifrost-module help` lists
the commands, and `bifrost-module help <command>` says what one of them takes:

- `bifrost-module build` checks `bifrost-module.json` and `sample-data.json` the way Bifrost will,
  type checks the module through its `tsconfig.json`, bundles `src/module.tsx` into one script with
  Vite and writes `dist`, the folder Bifrost loads. A type error, a capability call the
  manifest doesn't guarantee or a file the check can't look at stops it, and so does a bundle that
  takes a file from outside the module's declared dependencies, imports one of Node's modules or
  holds code macOS 26.0's JavaScriptCore can't run, such as a decorator or a `using` declaration,
  each with its code and where it is, and `dist` stays as it was. The build
  rewrites only the files that changed and writes `bifrost-publication.json` last, the record of
  each file's SHA-256 that tells Bifrost the build is whole, and a second build into the same
  folder waits for the first. `dist` is the build's own, so each build deletes anything else in it.
  A file you save while it builds makes it start again, so what it bundles is always what it
  checked.
  `--allow-unchecked` lets a module with files the check can't look at, such as JavaScript without
  checkJs, build all the same, only partially validated, and `--json` puts the outcome on stdout as
  JSON and nothing else.
- `bifrost-module dev` builds the module as `build` does, then again each time you save, until
  you stop it with Ctrl-C, so Bifrost reloads it after every edit. Each build goes through the
  same checks and the same publication as `build`, so a type error or a bundle the build would
  refuse leaves `dist` as it was, and when you save again before a build finishes, only the newest
  edit's build reaches `dist`. The type check runs in a worker thread beside the bundle. dev
  watches `src`, the files the type check and the bundle read, the manifest, the sample data and
  the config files, through kqueue, with a poll every second for anything that misses, and of
  `dist` only whether it's still there, so it builds again if you delete it. A local import that
  isn't there yet is watched for too, so making its file is enough to build again. Each watched
  file holds a file watch open and is looked at once a second, which costs a few milliseconds of
  CPU a second for a scaffolded module's 35 files and about 30 for a module whose build reads
  2,000. It holds `dist`'s lock while it runs. A `bifrost-module build`
  beside it, such as the one in `pnpm test`, writes nothing and is done as soon as `dist` holds the
  same build, which dev has usually put there already. If it doesn't within ten seconds, `build`
  says what's using `dist` and exits with 1, which is BF-PUB-001 in `--json`. Without `--json` dev
  shows what each build found, as `build` does, with `build`'s own line for the first build and for
  each one that follows an error, and with it, each build is one line of JSON on stdout, with what
  it built and how long the type check, the bundle and the publication took, or why it stopped. It
  takes `--allow-unchecked` too. dev keeps the SDK it started with, so after you
  update the framework, TypeScript or Vite, stop it and start it again.
- `bifrost-module test` runs the module's tests with Vitest, through Vitest's own `vitest run` and
  a config the framework ships, so the module needs no `vitest.config.ts`, and the command doesn't
  read one it has. That config is the build's own base, with each test file run in Node, `test`,
  `expect` and `vi` imported from `vitest` rather than global, and stubbed env, stubbed globals
  and spies put back after every test. Anything after `test` goes to Vitest, such as a file name
  to run only that file, `-t <name>` or `--watch`, apart from `--config`, `--configLoader`,
  `--root`, `--dir` and `--project` in any form Vitest reads them (`-r`, `--r` and `-p` among
  them), which would swap the framework's config or the module's folder for another. It runs the
  Vitest in the module's own `devDependencies`, it's the only command that loads Vitest, and it
  exits with Vitest's own status.
- `bifrost-module analyze` bundles the module as `build` does, without the type check, and writes
  nothing. It prints `module.js`'s real size against Bifrost's 4 MiB limit, then an estimate of
  how many of those bytes each package accounts for, the module's own code among them, largest
  first, and last the bytes no package accounts for, such as the bundler's wrapper. Only the real
  size is exact. The estimates come from the bundle's source map, which credits code the minifier
  merged to whichever source came just before it, so they say roughly where the bytes come from,
  and they always add up to the real size. `--json` gives the same as data: `bytes`, `limit`,
  each package's `estimatedBytes` and the `unattributed` ones. A module over the limit is still
  analysed, and exits 0.
- `bifrost-module release <tag>` checks the tag is the manifest's version, builds, and attaches
  `bifrost-module.json` and `module.js` to the tag's GitHub release with `gh`, then checks GitHub's
  checksums match. Run it again and it leaves a file that already matches as it is and adds one
  that's missing, but it refuses a release with a different one, as Bifrost won't use files that
  change on a tag it's seen. The scaffold's release workflow runs it when you push a tag. It takes
  `--allow-unchecked` too.
- `bifrost-module fix --require <capability>@<revision>` raises the module's minimum of a
  capability, such as `slack@3`, in `bifrost-module.json`. With `--dry-run` it shows the change as a
  diff and what the type check would find afterwards, and writes nothing. With `--apply` it makes
  the change, but only if the manifest is still the one it read, and checks the module again. When
  the module already counts on that revision it says so and changes nothing, and it refuses one this
  SDK can't meet. `--dry-run --json` gives a `planId`, and `--apply --plan <planId>` applies that
  plan only if nothing it rests on has changed since, which is how an agent or a script applies
  exactly what it previewed.

- `bifrost-module inspect <name>` looks something up in the SDK you have installed: a call, a hook,
  a building block, a type, a permission or a refusal, by the name you'd write or most of it, such
  as `slack.history`. In a module's folder it also says whether every Bifrost the module runs on has
  the call and whether the manifest asks for its permission, but never whether the user will allow
  it, as that's only known when the module runs. Give it a prop such as `onChange` and it says which
  blocks have it. `inspect find <words>`, or just the words, searches by what you want to do and
  says why each answer matched, `inspect list <kind>` lists a kind, `inspect guide` prints a guide,
  `inspect recipe` shows the recipes, and `inspect` on its own says what there is. When the answer
  is no it says which no: something Bifrost has settled a module can't do, a built-in the runtime
  lacks, a name this SDK hasn't got, or one its reference doesn't cover yet, which says nothing
  either way. It works offline and in any folder, changes nothing, runs none of the module's code
  and loads neither TypeScript, Vite nor Vitest.

- `bifrost-module inspect project` says what this module declares, which Bifrost it needs and what
  set that, from the manifest alone. With `--check` it runs the build's type check as well, the only
  time inspect loads TypeScript, picks the one thing to fix first and lists the calls, hooks and
  blocks it could see the module use. It exits 1 when something would stop a build. It writes
  nothing and leaves the bundle to `build`, whose `--json` has everything.

What the check found goes to stderr, so stdout keeps the one line that says what was built, or the
diff. Each finding reads `<file>:<line>:<column> - <code>: <message>`, with what to do about it
indented underneath, and Bifrost's own checks have stable codes, such as BF-CAP-001 for a call or a
block the manifest doesn't guarantee or BF-INP-002 for a package the module doesn't declare.
`guides/build.md` lists them, and `inspect` explains each one. The command exits 0 when it built,
released, analysed, planned or applied a fix, found nothing to fix, looked something up or gave its
help, or when Ctrl-C stops dev, 1 when it refused or inspect's answer is no, 2 for a usage it
doesn't take and 3 when the tools themselves went wrong rather than the module, such as TypeScript
or Vitest missing, apart from test, which exits with Vitest's own status once Vitest is running.
With `--json`, stdout holds one JSON document whatever happens, a usage it doesn't take included,
apart from dev, which gives a line of it for each build.

## Testing a module

```ts
import { openModule } from '@bifrost-modules/module-framework/testing'
import { expect, test } from 'vitest'

test('a press counts', async () => {
  const run = await openModule()
  run.press(run.find('Button', 'Press'))
  await run.settle()
  expect(run.refusals).toEqual([])
  run.find('Text', 'Presses: 1')
})
```

`bifrost-module test` runs it with Vitest and the framework's own config, so the module needs no
config file, and the scaffold's `pnpm test` builds the module first and then runs that.

`run.refusals` says in plain words why Heimdall would refuse a batch, such as a `gap` outside its
range, naming the block and the prop, so you find out in a test rather than when Bifrost pauses
the module.

## Versions

The package needs Node 26.13 or later. React and Vite are peer dependencies at exact versions, as
the renderer's written against one React and the build bundles with Vite, so a module needs the
same ones, and the scaffold pins them for you. TypeScript is a peer too, so the framework's build
tools use the module's own compiler rather than installing a second one. Vitest isn't a peer, as
only `bifrost-module test` runs it, from the module's own install, and the scaffold pins it beside
the others. The framework goes to npm at Bifrost's version number with a Bifrost release that's set
to publish it, once the maintainer approves that, so some Bifrost versions have no framework of
their own, and `pnpm update @bifrost-modules/module-framework --latest` moves a module onto the
newest. If that release pins a different React, Vite or TypeScript, update those to match.
