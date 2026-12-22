# {{name}}

A Bifrost module, made with `pnpm create @bifrost-modules/module`. It has one panel with a note you
can save, and a Summarise button that asks an AI model for a one-line summary of it as a module
job. The code is in `src/module.tsx`, its test in `test/module.test.ts`, and `bifrost-module.json`
says what it is and which permissions it asks for.

Bifrost only runs the module while one of its panels is open, minimised ones and back tabs
included. When the last one closes the module stops, timers and all, so it can't do anything in the
background, and it starts again from the top when a panel opens.

## Commands

- `pnpm install` fetches the framework and the tools. Commit `pnpm-lock.yaml` too, as the
  release workflow installs exactly what's in it.
- `pnpm test` builds the module and runs its test with Vitest, through `bifrost-module test`,
  which brings the framework's own Vitest config, so the module needs none. The test loads the
  module the way Bifrost does and answers its calls from `sample-data.json`.
- `pnpm typecheck` checks the types. A module runs with no DOM and no Node, so `fetch`,
  `document` or `process` is a type error.
- `pnpm lint` checks the code with Biome, using the rules in `biome.json`, and checks its
  formatting too. A non-null assertion (`value!`) or an explicit `any` is an error there, so
  handle the missing case or name the type instead. It never changes a file.
- `pnpm format` rewrites the code into the layout Biome expects, which fixes what `pnpm lint`
  says about formatting.
- `pnpm build` writes `dist`, the folder Bifrost loads, once the module type checks and bundles.
  What stops it is named with its file, place and a code, such as BF-CAP-001, which the module
  guide explains.
- `pnpm exec bifrost-module dev` builds the module and then again each time you save, until you
  stop it with Ctrl-C, so Bifrost reloads it as you work.
- `pnpm exec bifrost-module analyze` shows how big `module.js` is against Bifrost's 4 MiB limit
  and roughly which package each part of it comes from.
- `pnpm exec bifrost-module fix --require <capability>@<revision> --dry-run` shows the change to
  `bifrost-module.json` that would let the module call something from a later Bifrost without
  testing for it, and `--apply` in place of `--dry-run` makes it. These three and
  `bifrost-module build` take `--json` for a script or an agent.

## Trying it in Bifrost

In Bifrost Dev, tick Developer mode in Settings > Modules, then use Load from folder… and pick the
`dist` folder. A module loaded from its folder like this reloads whenever you build, as Bifrost
watches its built files. With Use sample data on, Bifrost answers the module's calls from
`sample-data.json`, so you can try it without real storage or module jobs.

The module asks only for `llm-jobs`, so a Summarise waits until you press Refresh in the panel's
title bar.

## Installing it

Once the module has a release, anyone with Bifrost can install it from this repo:

1. In Bifrost, open Settings > Modules and choose Install from GitHub….
2. Paste the repo's address, such as `github.com/owner/name`, and choose Install.
3. Bifrost shows what the module asks for. Choose Install again if you're happy with it.

Bifrost checks for a newer release every day and asks before it updates.

If your repo is public, add the `bifrost-module` topic to it on GitHub, so people can find it there.

## Releasing

To release, bump `version` in `bifrost-module.json`, commit, and push a tag that's `v` plus the
version, like `v0.1.0`. The workflow in `.github/workflows/release.yml` checks the tag matches the
version, checks the types, runs the test and attaches `bifrost-module.json` and `module.js` to
that tag's GitHub release, which is what Bifrost installs. If the tag doesn't match the version,
nothing's released.
