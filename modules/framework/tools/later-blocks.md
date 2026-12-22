A block that came later is the same as a call: it's `undefined` on a Bifrost without it, and the
build stops until you test for it. The `Divider`, the `footer` and the `festive` tone here are made
up, as `slack.search` is. Test the block itself, as the check can't follow a test you've kept in a
constant of its own.

```tsx
{Divider ? <Divider /> : null}
```

For a prop, a choice, an icon or a handler that came later, hand it to `ifSupported` with the block
it's for, and spread what you get. That's the props as they were where the user's Bifrost has them,
and nothing where it hasn't. You don't have to know which Bifrost brought what, only to write what
it falls back to before the spread, as the last one wins. The check doesn't see one written after
it, or after a `??`.

```tsx
<Badge tone="accent" {...ifSupported(Badge, { tone: look.tone })}>{state}</Badge>
```

It goes by the value too, so a tone every Bifrost has still shows on an old one. Keep a table of
tones or icons with `as const` and no type of its own, as `BadgeProps['tone']` only has the ones the
module is sure of:

```tsx
const tones = { passed: 'festive', failed: 'danger' } as const
```

Several props in one go are all there or none are, so ask separately for ones that can do without
each other. When there's something to draw instead, keep the answer:

```tsx
const footer = ifSupported(Card, { footer: `Built at ${time}` })
return (
  <Card title={name} {...footer}>
    {footer ? null : <Text tone="dim">Built at {time}</Text>}
  </Card>
)
```

A component of your own that takes what a Card does wants `CardProps`, not
`ComponentProps<typeof Card>`, which has each later prop in it by name to refuse it. Once you raise
the minimum, TypeScript may say a test for a block is always true, and then the test can go.
