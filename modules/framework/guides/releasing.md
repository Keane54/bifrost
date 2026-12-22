# Releasing a module and keeping it up to date

How a module gets to other people, and how to move it to a newer framework.

## Releasing

A release is a GitHub release whose tag is the module's version, with `bifrost-module.json` and
`module.js` attached. The workflow the scaffold made does the work:

1. Bump `version` in `bifrost-module.json` and commit.
2. Tag the commit with `v` and the version, and push the tag:

   ```sh
   git tag v0.2.0
   git push origin v0.2.0
   ```

It checks that the tag is the version, installs exactly what `pnpm-lock.yaml` holds, checks the
types, runs the tests and attaches the two files. If there's a draft release for the tag, publish or
delete it first, as the command can't see a draft. Bifrost shows the release's notes when it offers
the update, so add a line or two of your own on GitHub.

People install it in Settings > Modules with Install from GitHub, and Bifrost looks for a newer one
every day and asks before it updates.

**A tag's files never change.** Bifrost refuses a release whose files changed after it installed
them, or a tag that moved, so a fix always goes out as a new version. If the workflow stopped part
of the way, run it again: it keeps the files that are already right and adds what's missing.

A version such as `1.0.0-beta.1` goes up as a prerelease, which nobody gets from Install from GitHub
or as an update. To try one, download its two files into a folder and load that.

## Updating the framework

```sh
pnpm update @bifrost-modules/module-framework --latest
```

Then run `pnpm typecheck` and `pnpm test`, and try it in Bifrost Dev. The framework has Bifrost's
version number, so it tells you which Bifrost it came with. A newer one doesn't mean you have to
update, as a module you've released goes on working.

React, Vite and TypeScript have to be the versions the framework was made with. The build stops when
one isn't, and gives you the command that puts it right. Vitest isn't one of those, so nothing tells
you when it's behind, and it's worth moving it to what a new module has when you update the rest.

The manifest's `framework` is something else, the version of the contract between a module and
Bifrost. It's 1 until a framework release says otherwise.

## Moving a module on from 1.7.0

The framework after 1.7.0 builds with Vite rather than esbuild, type checks as it builds and runs a
module's tests with Vitest, so a module made with 1.7.0 or earlier has some setup to change when
you update it. The module itself doesn't have to: it still says `framework: 1`, and every call,
hook and block it uses is still there.

**A module you've already built and released needs nothing.** It goes on installing and running as
it does now, and you only need these steps when you want to build it with the newer framework. If a
later Bifrost adds a session state or a usage source, that module gets it as text it's never seen,
so it's worth a new release if it would show nothing for one.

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

3. In each test, import `test` from `vitest` rather than `node:test`. `node:assert` works as it did,
   so your assertions can stay as they are.
4. In `tsconfig.json`, add the framework's module settings and take out `target`, `lib` and `types`,
   which they set for you:

   ```json
   "extends": "@bifrost-modules/module-framework/tsconfig.module.json",
   ```

5. In `pnpm-workspace.yaml`, take out `allowBuilds`, its `esbuild` line and the comment above them.
   Keep the file even if that leaves it empty, as it's what makes the folder a workspace of its own.
6. In `.github/workflows/release.yml`, change `node-version` to `"26"` in both jobs and add
   `check-latest: true` under each, so the runner doesn't use an older 26 it already has.
7. Run `pnpm install`, `pnpm typecheck` and `pnpm test`, and commit `pnpm-lock.yaml` with the rest.

Two things in your own code can stop it building:

- **A `switch` that covers every session state or usage source.** `SessionState` and the `source` of
  a usage reading can now be a value a later Bifrost adds, so TypeScript no longer takes a `switch`
  over the ones you know as covering them all, whether it ends in a `never` check or has no
  `default`. Give it a `default` that says something sensible about a state you don't know, and do
  the same for a lookup in an object keyed by state, which still compiles but finds nothing:

  ```ts
  function stateLabel(state: SessionState): string {
    switch (state) {
      case 'working':
        return 'Working'
      case 'needs-you':
        return 'Needs you'
      default:
        return state
    }
  }
  ```

- **Something the build used to let through.** It now stops on a type error, on a package you
  haven't declared and on code JavaScriptCore can't run, and says where each one is (the build guide
  has the codes).

The rest is there when you want it, and a module that uses none of it is fine. `requires` names the
revision of a capability your module can't do without, `optional` marks a permission it can, and
`limits` now holds the caps of the Bifrost your module is running on instead of the ones it was
built with. A module that has `requires` or `optional` in its manifest doesn't load in Bifrost 1.7.0
or earlier, which refuses a key it doesn't know.

If you set pnpm up through the environment, for a proxy or a registry of your own, pnpm 12 reads
`pnpm_config_*` variables such as `pnpm_config_registry` and `pnpm_config_https_proxy`. It ignores
`npm_config_registry` and the like, though it still reads `npm_config_userconfig`, so an `.npmrc`
you point at that way still counts.
