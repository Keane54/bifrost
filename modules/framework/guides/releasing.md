# Releasing a module and keeping it up to date

How to use your own module every day, get it to other people, and move it to a newer framework.

## Using it yourself every day

A module that's only for you needs no release. Leave it loaded from its `dist` folder with Developer
mode on, and leave its panel open in your layout, so it starts with Bifrost. It keeps what it saved
through every build, and a build that fails leaves the last good one running.

If you build while Bifrost is closed, the panel says the module's code has changed since it was
loaded. Press Reload there.

**Remove deletes what the module saved.** Bifrost won't install a module while one with the same id
is loaded from a folder, or the other way round, so moving between the two means Remove first and
starting with nothing saved. Installing is for other people, so you don't need it for your own.

## Releasing

A release is a GitHub release whose tag is the module's version, with `bifrost-module.json` and
`module.js` attached. The workflow the scaffold made does the work:

1. Bump `version` in `bifrost-module.json` and commit.
2. Tag the commit with `v` and the version, and push the tag:

   ```sh
   git tag v0.2.0
   git push origin v0.2.0
   ```

GitHub only runs a workflow that's at the top of a repo, so the module needs a repo of its own.

The workflow checks that the tag is the version, installs exactly what `pnpm-lock.yaml` holds,
checks the types, runs the tests and attaches the two files. If there's a draft release for the tag,
publish or delete it first, as the command can't see a draft. Bifrost shows the release's notes when
it offers the update, so add a line or two of your own on GitHub.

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

Then run `pnpm typecheck` and `pnpm test`, and try it in Bifrost. The framework has Bifrost's
version number, so it tells you which Bifrost it came with. A newer one doesn't mean you have to
update, as a module you've released goes on working.

React, Vite and TypeScript have to be the versions the framework was made with. The build stops when
one isn't, and gives you the command that puts it right. Vitest isn't one of those, so nothing tells
you when it's behind, and it's worth moving it to what a new module has when you update the rest.

The manifest's `framework` is something else, the version of the contract between a module and
Bifrost. It's 1 until a framework release says otherwise.

## Coming from 1.7.0

The framework after 1.7.0 has tools of its own, so a module made with 1.7.0 or earlier needs some
setup changing before it builds. `inspect guide upgrading` has the steps and what can stop your code
building. A module you've already released needs none of them.
