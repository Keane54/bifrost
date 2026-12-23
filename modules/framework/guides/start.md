# Making a module and trying it

From nothing to a module that's open in Bifrost and reloads as you save.

## Making it

You'll need Node 26.13 or later and pnpm.

```sh
pnpm create @bifrost-modules/module my-module
cd my-module
pnpm install
pnpm test
```

The folder has to be new or empty, and outside any checkout of Bifrost, as a module lives in a repo
of its own. The id comes from the folder's name and the name from the id, so `my-module` becomes "My
module", and `--id` and `--name` set either one yourself. It doesn't run `git init`, so do that when
you're ready, and commit `pnpm-lock.yaml` with the rest, as the release workflow installs exactly
what's in it.

It starts from one panel with a count that's still there next time, which is about as small as a
module gets. `--starter notes` starts from a bigger one, a note you can save and a Summarise button
that asks an AI model for a one-line summary. Both are recipes, whole modules that come with the
framework, tests and all. There's one that reads Slack and one that watches your plan's usage too.

## Working offline

The first `pnpm install` on a machine needs the network. After that the module installs without it,
as long as its `pnpm-lock.yaml` hasn't changed: `pnpm install --offline --frozen-lockfile`. That
uses the packages in pnpm's store and pnpm's own record that it has checked the lockfile, so if you
clear pnpm's store or cache you'll need to go online once more.

Don't count on that for a brand-new module. It has no lockfile yet, so pnpm needs the registry's
details for everything it might pick, starting with the pnpm version the module pins. Run the first
install before you go offline.

pnpm also waits a day before it installs a newly published version of anything, so a framework
version published today can't be installed for 24 hours, and pnpm stops with
`ERR_PNPM_NO_MATURE_MATCHING_VERSION`.

## What's in it

| File | What it is |
| --- | --- |
| `bifrost-module.json` | The manifest: the module's id, name, version, panels and permissions |
| `src/module.tsx` | The code |
| `test/module.test.ts` | A test that runs the module the way Bifrost does |
| `sample-data.json` | Answers to the module's calls, for tests and for Use sample data |
| `tsconfig.json` | Extends the framework's settings, so leave `target`, `lib` and `types` out of it |
| `biome.json` | The rules and layout `pnpm lint` checks |
| `pnpm-workspace.yaml` | Keeps the lockfile and `node_modules` in this folder, even inside another workspace |
| `AGENTS.md`, `CLAUDE.md` | What a coding agent should know, which is yours to add to |
| `.github/workflows/release.yml` | Releases the module when you push a version tag |

`pnpm build` checks the module and writes `dist`, the folder Bifrost loads. `pnpm test` builds and
then runs the tests, `pnpm typecheck` and `pnpm lint` check without building, and `pnpm format`
fixes the layout. Every version is pinned, so the module keeps building with what it was tested with
until you change one.

## Adding a module by hand: package.json and tsconfig.json

`pnpm create` writes everything above, so if you can, make one that way and move your code in. By
hand a module needs `bifrost-module.json`, `src/module.tsx` and these two.

`package.json` has `"type": "module"`, with `react` and `@bifrost-modules/module-framework` in its
`dependencies`, and `typescript`, `vite`, `vitest` and `@types/react` in its `devDependencies`. Give
`react`, `typescript` and `vite` the exact versions in the framework's `peerDependencies`, which are
the ones it's tested with.

`tsconfig.json` extends the framework's, which has what JavaScriptCore can run and no DOM or Node:

```json
{
  "extends": "@bifrost-modules/module-framework/tsconfig.module.json",
  "compilerOptions": {
    "strict": true,
    "noUncheckedIndexedAccess": true,
    "module": "preserve",
    "moduleResolution": "bundler",
    "jsx": "react-jsx",
    "verbatimModuleSyntax": true,
    "noEmit": true
  },
  "include": ["src"]
}
```

## The manifest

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

- `id` is how Bifrost knows the module, so its storage and what the user allowed stay with it. A new
  id is a new module. It's 2 to 40 lower-case letters, digits and hyphens, starting with a letter.
- `version` is `MAJOR.MINOR.PATCH`, and every release needs a new one.
- `framework` is 1, the only one there is.
- `panels` has one to eight, each with an id of up to 30 lower-case letters, digits and hyphens.
- `permissions` is what the module asks for. The permissions guide has the rest.
- `suggests` is the model (`opus`, `sonnet` or `haiku`) and the daily cap (1 to 500) for the
  module's jobs. The user can change both, so leave it out if the module runs none.

The build refuses anything Bifrost would, in Bifrost's own words, and a key it doesn't know is
refused with its path, so a typo never goes unnoticed.

## Trying it in Bifrost Dev

1. Run `pnpm build`.
2. In Bifrost Dev, open Settings > Modules and tick Developer mode.
3. Choose Load from folder and pick the module's `dist` folder. If the module asks for permissions,
   Bifrost asks you to allow them first.
4. Click Open on the module's row.

Then run `pnpm exec bifrost-module dev`, which builds again each time you save, and Bifrost reloads
the module by itself. A build that finds something wrong leaves `dist`, and the module you have
open, as they were. dev holds `dist` while it runs, so stop it before you build another way, and
start it again after you update the framework, TypeScript or Vite.

The Event log has the module's `console` lines, each reload, and why the module was paused if it
was. The pause you'll meet most is for a block Bifrost refused, and Resume starts the module again.

**Use sample data**, on the module's row, answers its calls from `sample-data.json` instead. Every
permission counts as allowed, as nothing real can be reached, and a job answers at once with no
Refresh to wait for.

## Next

`pnpm exec bifrost-module inspect recipe` lists the recipes, and a recipe and a file after it, as in
`inspect recipe slack-reader src/module.tsx`, prints one to copy from. Then `inspect guide` has
the rest of these guides.
