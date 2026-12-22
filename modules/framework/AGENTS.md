# Working on a Bifrost module

This is for an agent writing or changing a Bifrost module. It ships with the framework, so it
matches the version the module has installed. The module's own AGENTS.md says what the module is.

## What a module is

A module is React with a manifest, `bifrost-module.json`, that names its panels and the permissions
it asks for. It draws with the SDK's blocks only, so there's no HTML, CSS or DOM. It runs in
JavaScriptCore as it is on macOS 26.0, with no Node, network or files, so `fetch`, `document` and
`process` aren't there. The only timers are `setTimeout` and `clearTimeout`, with no `setInterval`.

**Bifrost only runs a module while one of its panels is open.** It starts your code when the first
one opens, and stops it when the last one closes, along with its timers and any call that's still
waiting. A minimised panel or one in a back tab still counts as open. Nothing tells your module it's
about to stop, so save what you want to keep as it changes, and expect to start from the top each
time. If you're asked for something that runs in the background, say that it can't.

## Look it up, don't guess

These answer from the SDK that's installed, and from any folder. Add `--json` to read them as data.

- `pnpm exec bifrost-module inspect` says what the SDK has.
- `pnpm exec bifrost-module inspect find <words>` searches by what you want to do.
- `pnpm exec bifrost-module inspect <name>` shows one hook, block, call, type, permission or
  refusal: what it needs, its limits, what it's refused with and what refreshes by itself.
- `pnpm exec bifrost-module inspect guide` lists short guides to jobs such as reading Slack, testing
  or releasing, and a name after it prints one.
- `pnpm exec bifrost-module inspect recipe` lists the SDK's working modules, to start from one.

Look up each name before you use it, even one you think you know. "Isn't in SDK" means this version
hasn't got it, so don't declare it, cast to it or write a stand-in. When the answer has an
"Instead", do that. When there's nothing close, tell the person rather than working around it.

## The loop

1. `pnpm typecheck` checks the types and `pnpm lint` the code. `pnpm format` fixes the layout.
2. `pnpm test` builds the module and runs its tests.
3. `pnpm exec bifrost-module build --json` gives what the build found as data, each with a code, and
   what to do about it in `remedies`, or a `reference` to look up with `inspect`.

`pnpm exec bifrost-module inspect project --check` says what the module asks for and what to fix
first, and `pnpm exec bifrost-module analyze` shows what's in a bundle that's too big. Leave
`bifrost-module dev` to the person, as it never exits. If a build is refused with BF-PUB-001, ask
them to stop dev, and never end its process yourself. Don't edit `dist`, which each build writes.

## What's easy to get wrong

- **Text is cut and data isn't.** A label, a title or a block's text that's too long is cut to fit.
  An id, an option's value, a TextField's value or too many blocks pauses the module, and a call's
  args that are too long are refused. Keep those within `limits` yourself.
- **Any call can be refused.** The hooks put a refusal in `error`, and a call you make yourself
  rejects. Show something for loading, empty and refused, in your own words for each `error.code`.
- **Nothing watches for you.** `useCall` reads when its component appears and on Refresh, and keeps
  reading only if you give it `every`. A new Slack message only shows when something asks again.
- **A Button's words go inside it**, as in `<Button onPress={save}>Save</Button>`.
- **Storage isn't for other people's words.** Keep links and ids, not a message, a paraphrase of one
  or anyone's name, and fetch the text when you show it.

## Permissions and older Bifrosts

Ask only for what the feature uses, each with a reason that tells the user what it's for. If you add
one, say so. The user can turn any of them off later, so the module has to make sense without it,
and one it can do without should be `"optional": true`.

BF-CAP-001 means a call, a block or a prop may not be on every Bifrost the module runs on. The
typecheck refuses it too, but only the build says what to write. Give it a fallback, as in
`inspect guide older-bifrosts`, or ask the person before you raise the minimum, which leaves older
ones out. Once they agree, run these two, the second with the first's `planId`:

- `pnpm exec bifrost-module fix --require <capability>@<revision> --dry-run --json`
- `pnpm exec bifrost-module fix --require <capability>@<revision> --apply --plan <planId>`

Ask before you add `llm-jobs-auto` too, as it runs jobs without the user pressing Refresh. Never use
`--allow-unchecked` to get past a check.

## Tests

`runModule` plays Bifrost and `sampleAnswers` answers from `sample-data.json`. Look both up. Give a
state, press what the user would, and check `run.tree()`, `run.calls`, `run.errors` and
`run.refusals`. Move the module's clock with `run.advance`, not Vitest's fake timers. For a refusal
or a `pending` page, give an `answer` of your own, and for an older Bifrost, `inventoryAt`. Make the
sample data up, with no real names or messages in it.

## When you're done

Lint, typecheck and test all pass. Then tell the person what changed, which permissions the module
asks for now and why, and what to look at in Bifrost Dev, as a test can't show how a panel looks.
Never tag, push a tag or run `bifrost-module release <tag>`. That's the person's to do.
