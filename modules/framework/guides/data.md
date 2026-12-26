# Reading and saving data

How to call Bifrost, keep what it says up to date, handle a refusal, save things and run a job.

## Hooks first

`inspect list hook` has the hooks and `inspect list call` the calls underneath them, on `bifrost`. A
hook keeps the answer, the loading and the error for you, and its functions never reject, so a
button can call one as it is. Use a call on its own when no hook fits, and catch what it rejects
with.

`useCall` reads anything that hasn't a hook of its own:

```tsx
import { bifrost, Text, useCall } from '@bifrost-modules/module-framework'

function SessionCount() {
  const { value, error } = useCall(bifrost.sessions, { every: 60_000 })
  if (value !== null) return <Text>{`${value.length} sessions`}</Text>
  if (error !== null) return <Text tone="dim">Couldn't read the sessions ({error.code}).</Text>
  return <Text>Loading...</Text>
}
```

Nothing tells a module when the session list, usage or service status changes. So `useCall` reads
when its component appears, when the user presses Refresh, and again while it's on screen if you
give it `every`. The polling stops with the component.

A call with args goes in a function, with what it reads with in `deps`:

```tsx
const { value } = useCall(() => bifrost.slack.thread(channel, ts), { deps: [channel, ts] })
```

Without `deps`, a new `channel` would go on showing the old one's messages under the new one's name.
A thread can be `pending` at first, and `inspect guide slack` shows how to fill it in.

When there's nothing to ask yet, such as before anyone has picked a channel, give it `null` in place
of the function, which `channel && (() => ...)` does. It asks once there's a function.

## When a call is refused

Every refusal is a `BifrostCallError` with a `code` that stays the same, so branch on that and write
the words yourself. `inspect` with a code says what it means, and a call's card lists the ones it
can give. A few need more than "try again":

- `not-allowed`: the user hasn't allowed the permission, or has turned it off. Say what the module
  can't show, and that it's in Settings > Modules.
- `too-fast` and `too-many-calls`: wait. `useCall` and `useStorage` do that by themselves.
- A code you don't know: a later Bifrost can add one, so have words for that too.

A refusal with something already on screen is worth a line above it rather than instead of it, which
is why the hooks keep the last value beside the error.

## Saving things

`useStorage` is like `useState`, but it's still there next time. The value is `initial` while the
stored one loads, so check `loading` before you act on it, and before you draw anything that saves.
A save that goes before the first read has come back replaces what's stored:

```tsx
const [picked, setPicked, { loading }] = useStorage<string | null>('channel', null)
const { page } = useSlack(loading ? null : picked)
```

- Keep what the module works out itself, along with links and ids. Don't keep a copy of what someone
  wrote elsewhere, a close paraphrase included, or anyone's name. Fetch it again when you show it,
  so an edit or a deletion shows up as it really is. What the user types into your own panel is
  theirs, so that's fine to keep.
- `error` can be about a read or a save, so word its line for both, such as "Couldn't load or save
  the note." A read that failed goes again on Refresh.
- The set function never rejects. It gives `true` when Bifrost took the save and `false` when it
  didn't, so check it before a second save that depends on the first, as in
  `if (await setDay(day)) await setRunning(null)`.
- Keep things that change together under one key, as one of two saves can be refused. An object an
  older version of your module saved comes back without the fields you've added since, so fill them
  in, as in `{ ...defaults, ...stored }`.
- Don't use `bifrost.storage.set` on a key a hook is showing. The hook doesn't hear about it, and
  its next save goes over the top.
- Save as things change rather than after a pause, on every key press if you like. When that's
  faster than Bifrost takes them, the hook makes sure the newest one goes in. Nothing tells the
  module its panel is closing, so anything it was still waiting to save is lost.
- One value stops at about 32 KiB, so give a list that grows a key for each day, such as
  `log.2026-12-22`, and drop the old ones by setting them to `null`. In UTF-8 that's about 16,000
  Cyrillic characters or 10,900 Chinese or Japanese ones, and a job's whole call stops there too.
- A key can't have capitals, and a Slack channel id is all capitals, so put the id in lower case for
  one, as in `ignored.${channel.toLowerCase()}`.
- Name the type for a union, an empty array or `null`, as in the example, and in a generic hook of
  your own. The default comes from `initial`, and `[]` on its own can hold nothing.

## Jobs and Refresh

`useModuleJob` sends text to an AI model and gives back text or JSON. It runs on the user's own
account and counts against their plan, so by default a job waits until they press Refresh in the
panel's title bar. Say so while it waits, or the panel looks stuck.

A module that also has `llm-jobs-auto` runs its jobs as soon as it asks. That's the user's choice,
so the module should work well without it.

`job-cap-reached` means your module has used its jobs for today, and `bifrost-job-cap-reached` that
every module together has, so it's worth telling the two apart in what you say.

`useRefresh` runs your own code on that same press. The reading hooks already listen for it.
