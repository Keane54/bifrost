# Writing a Bifrost module

A module is an add-on panel for Bifrost that you write in TypeScript and React. It's two files: a
manifest, `bifrost-module.json`, which says what the module's called, which panels it has and which
permissions it asks for, and `module.js`, one bundled script that draws those panels with Bifrost's
own building blocks. Bifrost runs the script in a sandboxed process of its own, the module host, and
draws the panels itself, so a module looks and behaves like the rest of the app and can't reach
anything the user hasn't allowed. Heimdall is the part of Bifrost in between: it checks everything
a module sends before it reaches the screen, and every call it makes before Bifrost answers.

To make one you'll need Node 26.13 or later and pnpm:

```sh
pnpm create @bifrost-modules/module my-module
cd my-module
pnpm install
pnpm test
```

The SDK is part of Bifrost, but its two packages go to npm on their own and not with every release
of the app. So the version npm gives you can be older than your Bifrost, and what's new in the
guides below may not be in it yet. A module's own guides always match the version it was made with.

Modules run in the released Bifrost, which carries its own module host, and in Bifrost Dev once its
host is built, as the [README](../README.md#running-the-app) explains.

## The guides

The guides ship inside the framework, so a module always has the ones that match its version, and
they work offline. In a module's folder, `pnpm exec bifrost-module inspect guide` lists them and
`pnpm exec bifrost-module inspect guide start` prints one. They're the same files as these:

| Guide | What it's for |
| --- | --- |
| [Making a module and trying it](../modules/framework/guides/start.md) | From nothing to a module that's open in Bifrost |
| [Drawing a panel](../modules/framework/guides/panels.md) | Blocks, text, links, and when your code runs |
| [Reading and saving data](../modules/framework/guides/data.md) | Hooks and calls, refusals, storage, and jobs for an AI model |
| [Reading Slack](../modules/framework/guides/slack.md) | Showing messages, and why a page is often late |
| [Permissions](../modules/framework/guides/permissions.md) | What a module can and can't do, and how it asks |
| [Running on an older Bifrost](../modules/framework/guides/older-bifrosts.md) | Using something new without leaving everyone else behind |
| [What the build checks](../modules/framework/guides/build.md) | What stops a build, and what each code means |
| [Testing a module](../modules/framework/guides/testing.md) | Playing the user and Bifrost in a test |
| [Releasing and keeping up to date](../modules/framework/guides/releasing.md) | Using your own module every day, getting it to other people, and moving to a newer framework |
| [Moving a module on from 1.7.0](../modules/framework/guides/upgrading.md) | What to change in a module made with 1.7.0 or earlier |

## Looking things up

The guides say how to do something, and leave each hook, block, call, limit and refusal to
`bifrost-module inspect`, which answers from the framework you have installed:

- `inspect find save a setting` searches by what you want to do.
- `inspect useStorage` shows one thing in full: what it needs, its limits and how it can fail.
- `inspect BF-CAP-001` explains a code the build gave, and so does the line it printed, in quotes.
- `inspect recipe` lists working modules to copy from.
- `inspect project --check` says what your module asks for and what to fix first.

[`behaviour/modules.md`](behaviour/modules.md) has every rule Bifrost keeps, in full, if you want to
know how its side works. To change the framework itself, see
[`module-framework.md`](module-framework.md).
