# Moving a module on from 1.7.0

What to change in a module made with 1.7.0 or earlier, and what it does differently afterwards.

The framework after 1.7.0 builds with Vite rather than esbuild, type checks as it builds and runs a
module's tests with Vitest, so a module made with 1.7.0 or earlier has some setup to change when
you update it. Its manifest still says `framework: 1`, and every call, hook, block and type it uses
is still there.

## Modules you've already released

**These need nothing, unless the name is one of Bifrost's own.** They go on installing and running
as they were built, with the hooks and the limits they were built with.

A module can't be called what a button in Bifrost's side bar is called, such as Settings, or that
followed by a space and a dash. Bifrost won't install one that is, or update to it, though a copy
somebody already has goes on running. Point at the side bar's buttons to see their names. They
aren't all there all the time, so the sure way is to build with the newer framework, which stops and
says which name it is. Change `name` in `bifrost-module.json`, keep the `id`, and release it again.

Three things reach a released module from Bifrost itself:

- `toLocaleString()`, `Date`, `Intl` and the like follow the user's own language and region when you
  don't name one. They used to be US English for everyone.
- If a later Bifrost adds a session state or a usage source, they get it as text they've never seen,
  so one that would show nothing for it is worth a new release.
- A job can be refused with `bifrost-job-cap-reached`, a code they've never seen, when all the
  user's modules together have used up the day's jobs.

## The steps

1. Install Node 26.13 or later, which the framework's tools now need.
2. In `package.json`, change these entries and leave the rest. Vite takes the place of `esbuild`,
   so take that line out, and set the framework to the version you're moving to:

   ```json
   {
     "engines": { "node": ">=26.13" },
     "scripts": { "test": "bifrost-module build && bifrost-module test" },
     "dependencies": { "react": "19.3.1" },
     "devDependencies": {
       "@types/react": "19.3.4",
       "typescript": "7.1.2",
       "vite": "8.4.4",
       "vitest": "5.1.2"
     }
   }
   ```

3. In each test, import `test` from `vitest` rather than `node:test`. `describe` and `it` are there
   too, `before` and `after` are `beforeAll` and `afterAll`, and what a test did with its own `t`,
   such as `t.diagnostic`, needs Vitest's way of doing it. `node:assert` works as it did, so your
   assertions can stay as they are. A test now gets 5 seconds, where it had no limit, so move a
   `bundle` that's inside one into a `beforeAll`.
4. In `tsconfig.json`, add the framework's module settings and take out `target`, `lib` and `types`,
   which they set for you:

   ```json
   "extends": "@bifrost-modules/module-framework/tsconfig.module.json",
   ```

5. In `pnpm-workspace.yaml`, take out `allowBuilds`, its `esbuild` line and the comment above them.
   Keep the file even if that leaves it empty, as it's what makes the folder a workspace of its own.
6. In `.github/workflows/release.yml`, change `node-version` to `"26"` in both jobs and add
   `check-latest: true` under each, so the runner doesn't use an older 26 it already has.
7. Delete `pnpm-lock.yaml`. pnpm would keep esbuild from it, as Vite can use one, and then stop with
   `ERR_PNPM_IGNORED_BUILDS`. If you've packages of your own that shouldn't move, keep the lockfile
   and leave out step 5 instead. The module comes out the same either way.
8. Run `pnpm install`, `pnpm typecheck` and `pnpm test`, and commit the new `pnpm-lock.yaml` with
   the rest. pnpm can wait a day before it takes a version that's only just been published. If the
   type check or the build stops, the next section has the usual reasons.

## What can stop your code building

- **A `switch` that covers every session state or usage source.** `SessionState` and the `source` of
  a usage reading can now be a value a later Bifrost adds, so TypeScript no longer takes a `switch`
  over the ones you know as covering them all, whether it ends in a `never` check or has no
  `default`. Give it a `default` that says something sensible about a state you don't know, and do
  the same for a lookup in an object keyed by state, which still compiles but finds nothing. A
  state you hand to a type of your own, such as `'working' | 'idle'`, needs `SessionState` there:

  ```ts
  function stateLabel(state: SessionState): string {
    switch (state) {
      case 'working':
        return 'Working'
      case 'needs-you':
        return 'Requires attention'
      default:
        return state
    }
  }
  ```

- **An object with an entry for every refusal.** There are more codes now, so a
  `Record<RefusalCode, string>` has some missing, and the same goes for one keyed by permission or
  by block. Make it a `Partial<Record<RefusalCode, string>>` and fall back on the error's own
  message, and the next code won't stop it either.
- **Sample data that isn't quite what the call gives.** `sample-data.json` is checked field by
  field now, so a session with no `branch`, or with a field Bifrost doesn't send, stops the build,
  which names the field and the call.
- **A limit used as a type.** The values in `limits` are plain numbers now, where
  `limits.storageKey` used to have the type `64`.
- **Something the build used to let through.** It now stops on a type error, on a package you
  haven't declared and on code JavaScriptCore can't run, and says where each one is (the build guide
  has the codes).

A function of your own that's declared `Promise<void>` can go on returning what a save gives it.

## What works differently

Once it's built with the newer framework:

- **An imported `.txt` file** gives a `data:` URL where it gave the text, and nothing stops to tell
  you. Import it as `./notes.txt?raw`, and declare `*.txt?raw` where you declared `*.txt`.
- **`useStorage`** shares a key's value between every component that uses it. A read that's refused
  goes again, by itself when it was only too fast and on Refresh otherwise. The set function says
  whether Bifrost took the save, `true` or `false`, and saving `null` shows the initial value at
  once, where it used to do that only the next time.
- **`Panels`** draws nothing until Bifrost has said which panels are open, where it used to draw
  them all first, so a closed panel's effects no longer run.
- **`limits`** holds the caps of the Bifrost the module is running on, not the ones it was built
  with.
- **A long text** that's only there to be read is cut to its limit with an ellipsis. It used to
  pause the module.
- **Your tests** hold the answers you make up to what Bifrost could really send, and print dates and
  numbers as British English unless you give a `locale`.

The rest is there when you want it, and a module that uses none of it is fine. `requires` names the
revision of a capability your module can't do without, and `optional` marks a permission it can. A
module that has either in its manifest doesn't load in Bifrost 1.7.0 or earlier, which refuses a key
it doesn't know.
