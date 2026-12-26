# Testing a module

How to run a module in a test, play the user and Bifrost, and what a test can't show.

`pnpm test` builds the module and runs its tests with Vitest. There's no config to write, and one of
your own isn't read. `pnpm exec bifrost-module test` runs them without the build, and takes what
Vitest takes, such as a file's name or `--watch`, which only hears a test being saved.

```ts
import { openModule } from '@bifrost-modules/module-framework/testing'
import { expect, test } from 'vitest'

test('saves the note', async () => {
  const run = await openModule()
  run.press(run.find('Button', 'Save'))
  await run.settle()
  run.find('Text', 'Saved')
  expect(run.refusals).toEqual([])
})
```

`openModule` reads the manifest and `sample-data.json` from the module's folder, bundles its code
and waits until it's drawn. It throws if the module has an error it didn't catch. `refusals` says
why Bifrost would pause the module, naming the block and the prop. `inspect OpenOptions --full` has
the options, and `inspect ModuleRun --full` everything on `run`.

## The format of sample-data.json

`sample-data.json` answers the module's calls, in tests and with Use sample data on in Bifrost:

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

Slack's answers are keyed by channel, by thread and by person:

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

When an answer's wrong, the build says which key it's at and what goes there, and with `--json`
those are the finding's `path` and `expected`:

```text
Expected a Slack channel ID at calls["slack.channels"][0].id.
```

`inspect` shows the shape and an example on each call's card, as `Sample`. A thread goes under
`slack.thread`, by its channel and `ts` with a `/` between, the message first and then its replies,
and that message is in the channel's history too with its `replies` counted. The channels listed
count as the ones the user chose. Everything but `version` can be left out, and a call with no
answer gets `no-sample-data`. The build names any key that's missing or that Bifrost doesn't know.
Make the data up, with no real names or messages, as it ships with the module's source.

## Refusals, and the user saying no

Name a call in `answers` to refuse it or answer it another way, such as with a `pending` page:

```ts
let busy = true
const run = await openModule({
  answers: {
    'llm.job': () => refuse('job-cap-reached'),
    'storage.get': (args, context, fromSample) => (busy ? refuse('too-fast') : fromSample()),
  },
})
```

Each one gets the call's args, a `context` whose `now()` is the time by the module's clock, and
`fromSample`, for the sample's own answer. A promise that never settles plays a call that's still
waiting.

An answer has to be one Bifrost could give, or the test would only show that the module agrees with
the test, so a made-up field or code throws. `laterValues` lets through a value that a later Bifrost
might add, to see that the module copes.

`denied: ['slack-read']` plays a user who said no to that permission.

## Time

Move the module's clock with `await run.advance(60_000)`, which runs the timers due in that time.
Vitest's fake timers don't reach the module, and throw here.

## Opening the panel again

`openModule({ after: run })` plays the user opening the panel another time, with what the first run
saved. `run.signal('panels', [])` closes the last panel, which ends the run as Bifrost would: the
timers stop and nothing the module does afterwards counts.

## An older Bifrost

```ts
const older = await openModule({ inventory: inventoryAt({ storage: 1, jobs: 1 }) })
```

`ui` is the blocks' own revision, and 1 when you leave it out. Anything on screen that came after it
is refused, as that Bifrost would refuse it.

A capability you don't name isn't there. If the manifest needs one that's missing the module never
starts, and `run.logs` has the line Bifrost would show. A run with no `inventory` plays the newest
Bifrost your framework knows, so a field an older one leaves out only shows up missing here.
`run.signal` throws for a signal, or a key of one, that came later than the Bifrost you're playing.

## What a test can't show

- **How it looks.** Try it in Bifrost, narrow and wide.
- **How fast it can ask.** None of Bifrost's rate limits apply here, and a job answers at once where
  a real one waits for Refresh.
- **A field's length.** `edit` sends all of the text, where Bifrost stops the user at `maxLength`.
- **Slack being slow.** A page is never pending unless your answer says so.
- **A thread Bifrost would refuse.** The sample answers for any `ts` it has, where Bifrost only
  takes a message it's already read from the channel, with replies.
- **JavaScriptCore.** Tests run in Node, so something can pass here and fail on the user's Mac.
  `pnpm typecheck` keeps out what it hasn't got.
- **Another time zone.** Set `TZ` for that, as in `TZ=Asia/Tokyo pnpm test`.

For a bundle or a manifest of your own there's `runModule`. Neither is a sandbox, so don't give one
code you don't trust.
