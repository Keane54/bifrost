# @bifrost-modules/create-module

Makes a new Bifrost module that's ready to build, test and release:

```sh
pnpm create @bifrost-modules/module my-module
```

The folder has to be new or empty, or a repo you've just cloned. You get a module with one panel, a
count that's still there next time, plus a test that runs it the way Bifrost does, sample data to
try it with and a GitHub workflow that releases it when you push a version tag. GitHub only runs a
workflow at the top of a repo, so give the module one of its own.

`--starter` gives you more to begin with: `notes` saves as you type and asks an AI model for a
summary, `monitor` watches your plan usage, `service-watch` has a list with details, settings and
notifications, and `slack-reader` shows a channel. They're the framework's recipes, tests and all.

The id comes from the folder's name unless you pass `--id`, and the name comes from the id unless
you pass `--name`:

```sh
pnpm create @bifrost-modules/module notes --id my-notes --name "My notes"
```

It doesn't run `pnpm install` or `git init`, so those are yours to run:

```sh
cd my-module
pnpm install
pnpm test
pnpm build
```

Then, in Bifrost with Developer mode on, use Load from folder… in Settings > Modules and pick the
`dist` folder, and run `pnpm dev` to build it again each time you save, so Bifrost reloads it as you
work. When you commit, include `pnpm-lock.yaml`, as the release workflow installs exactly what's in
it. The module's own README covers its commands, trying it in Bifrost and releasing, and `pnpm exec
bifrost-module inspect guide` lists the framework's guides, which cover the rest.

## Installing with no network

The first `pnpm install` on a machine needs the network. After that the module installs without it,
as long as its `pnpm-lock.yaml` hasn't changed:

```sh
pnpm install --offline --frozen-lockfile
```

That uses the packages in pnpm's store and pnpm's own record that it has checked the lockfile, so
if you clear pnpm's store or cache you'll need to go online once more. `pnpm test` and `pnpm build`
don't need the network once it's installed.

Don't count on that for a brand-new module. It has no lockfile yet, so pnpm needs the registry's
details for everything it might pick, starting with the pnpm version the module pins, and stops with
"Failed to resolve pnpm" when it hasn't got them. Run the first install before you go offline.

pnpm also waits a day before it installs a newly published version of anything, so a framework
version published today can't be installed for 24 hours, and pnpm stops with
`ERR_PNPM_NO_MATURE_MATCHING_VERSION`. `pnpm create` picks a version that's old enough when there is
one, so this mostly happens if you ask for the newest by number. Waiting is the way round it.

## What it pins

The new module pins `@bifrost-modules/module-framework` at this package's own version, so it starts
on the framework it was released with, and pins React, Vite, Vitest, TypeScript and Biome exactly
too.
`pnpm lint` runs `biome check` over its code, so it checks formatting as well as lint, with a
non-null assertion or an explicit `any` as an error, and `pnpm format` tidies the formatting.
It needs Node 26.13 or later and pnpm, and it won't go inside a Bifrost checkout, as a module lives
in a repo of its own.
