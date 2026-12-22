# Running on an older Bifrost

How to use something from a later Bifrost without leaving everyone else behind.

A module runs on whichever Bifrost the user has. Every call so far is one that every Bifrost with
modules has, so there's nothing to do for those. A call that comes later is only on `bifrost` where
the user's Bifrost has it, and the build stops with BF-CAP-001 until you say what happens without
it. There are two ways. The examples use a `slack.search` that doesn't exist, to stand in for one.

## Test for it and have a fallback

```ts
const search = bifrost.slack.search
const found = search ? await search(query) : searchLoadedMessages(query)
```

Keep that shape, with the call in a constant and the constant checked, as it's the one the type
check can follow into an `onPress` or an effect. Going by `bifrost.host.revision('slack')`, or a
helper of your own, may be just as safe, but the check can't tell. In a component it's
`useCall(search && (() => search(query)), { deps: [query] })`, whose `error` is `not-available-yet`
where the call isn't there.

A `!`, a cast or a `// @ts-ignore` on the call itself doesn't get past the check, but a cast one
step away does, such as `const host = bifrost as any`. The call would only fail on the user's Mac
instead, so don't use one.

## Or require it

```sh
pnpm exec bifrost-module fix --require slack@1 --dry-run
```

```text
Every Bifrost that runs modules has Slack 3.
```

That's the answer for everything there is so far. For a later revision it shows the change to
`requires` in the manifest and what the check would find afterwards, and `--apply` makes it. The
call is always there after that, but a Bifrost older than that won't start the module, so only do it
when the module makes no sense without the call.

A script or an agent can apply exactly what it previewed: `--dry-run --json` gives a `planId`, and
`--apply --plan <planId>` refuses if anything it rests on has changed since. A build never changes
the manifest.

## Blocks, and what goes on them

A block that comes later is the same as a call: it's `undefined` on a Bifrost without it, and the
build stops until you test for it. None has yet, so the `Divider`, the `footer` and the tones here
are made up.

```tsx
{Divider ? <Divider /> : null}
```

For a prop, a choice, an icon or a handler that comes later, hand it to `ifSupported` with the block
it's for, and spread what you get. That's the props as they were where the user's Bifrost has them,
and nothing where it hasn't. You don't have to know which Bifrost brought what, only to put anything
it should fall back to first, as the last one wins. `ifSupported` comes with the first thing there
is to ask about, so it isn't in the SDK yet either.

```tsx
<Badge tone="accent" {...ifSupported(Badge, { tone: look.tone })}>{state}</Badge>
```

It goes by the value too, so a tone every Bifrost has still shows on an old one. Several props in
one go are all there or none are, so ask separately for ones that can do without each other. When
there's something to draw instead, keep the answer:

```tsx
const footer = ifSupported(Card, { footer: `Built at ${time}` })
return (
  <Card title={name} {...footer}>
    {footer ? null : <Text tone="dim">Built at {time}</Text>}
  </Card>
)
```

## withOptions, for a later option on a call

An option that came after its call isn't in the call's type, so ask for it. `withOptions` gives back
the same call typed to take it, or `undefined` on a Bifrost that doesn't. No call has a later option
yet, so none has `withOptions` yet either, and `cursor` is made up as `slack.search` is:

```ts
const page = bifrost.slack.history.withOptions('cursor')
const older = page ? (await page(channel, { cursor: oldest })).messages : []
```

Have the fallback do something true without the option. Calling `history` without `cursor` here
would only show the newest page twice.

## A signal is only a hint

You can listen for a later signal with no guard and nothing in `requires`, as an older Bifrost just
never sends it, and the check has nothing to say about it. Bifrost can also drop one when a module
is busy, so have something true to do without it. While its page is pending, `useSlack` asks again
every 10 seconds, six times at most, and then waits for `update` or Refresh. `useSlackChannels` only
does that after `too-fast` or `too-many-calls`, so if the `update` for a newly ticked channel is
lost, the list stays as it was until Refresh or `reload()`. `inspect` with a signal's name says
which revision brought it.

If the module can't be right without hearing something, use the call it goes with, and guard or
require that. In a signal's value, read the keys you know and leave the rest, as a later Bifrost can
add more.

## Being there isn't being allowed

A call you've tested for can still be refused with `not-allowed`. The two are separate, and
`inspect` with the call's name keeps them apart.

To try the fallback, give `runModule` an older Bifrost with `inventoryAt`, as the testing guide
shows.
