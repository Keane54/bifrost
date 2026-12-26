# Reading Slack

How to show messages from the user's Slack channels, and why a page is often late.

With `slack-read`, a module reads the public Slack channels the user ticked for it in Heimdall's
channel picker, and nothing else in Slack. Bifrost does the reading through a connection the user
makes once in Settings > Modules, so your module never sees a token. It can't search, post, or see
direct messages and private channels.

Start from `useSlackChannels` for the picker and `useSlack` for the messages. `inspect` has a card
for each, and the slack-reader recipe has them together.

## Write for the slow case

Until Bifrost is on the Slack Marketplace, Slack lets its app read one channel a minute in a
workspace, and every Bifrost connected there shares that. So a page often comes back with
`pending: true` and whatever Bifrost already holds, which can be nothing at first.

- **Show what's there and say it's waiting.** An empty pending page isn't an empty channel.
- **Let the hook fill it in.** `useSlack` reads again by itself once Bifrost has the messages.
- **Don't poll.** Asking more than once a minute gets the same page back. Nothing watches Slack, so
  a new message shows when the user presses Refresh, when you call `reload()` or when another module
  reads the channel.

## Showing a thread

`bifrost.slack.thread` gives a message and its replies, oldest first. The message has to be one
Bifrost has already read from the channel, with `replies` over 0, so take its `ts` from a page
`useSlack` gave you. Any other is `bad-input`.

A thread waits its turn as a channel does, but `useCall` doesn't fill in a pending one by itself.
Bifrost sends `update` once the read has ended, whether it worked or not, so ask again then. It can
drop that `update` while your module's busy, so ask once a minute as well for as long as it's
pending:

```tsx
function Thread({ channel, ts }: { channel: string; ts: string }) {
  const { value: page, loading, error, reload } = useCall(
    () => bifrost.slack.thread(channel, ts),
    { deps: [channel, ts] },
  )
  useEffect(
    () =>
      onSignal('update', () => {
        if (!page || page.pending) reload()
      }),
    [page, reload],
  )
  useEffect(() => {
    if (loading || error || !page?.pending) return
    const timer = setTimeout(reload, 60_000)
    return () => clearTimeout(timer)
  }, [page, loading, error, reload])
  return (
    <Stack>
      {error && <ErrorLine>Couldn't read this thread ({error.code}).</ErrorLine>}
      {page?.messages.map(message => <Text key={message.ts}>{slackText(message.text)}</Text>)}
      {!error && (!page || page.pending) && <Loading label="Waiting for Slack" />}
    </Stack>
  )
}
```

The timer stops once the thread's there or a read is refused. An `every` would go on asking after
that, for a page Bifrost already has.

A thread that's there asks for nothing more, so it doesn't notice when the module can't read the
channel any longer. `useSlack` does and drops its page, so draw the thread only while that page is
there: `{page && <Thread channel={channel} ts={ts} />}`.

## What to say when it can't read

| Code | What to do |
| --- | --- |
| `slack-not-connected` | Point the user to Settings > Modules, where they connect it |
| `channel-not-chosen` | Offer the channels from `useSlackChannels` instead |
| `channel-not-readable` | It's no longer accessible, so offer the others and no retry |
| `not-allowed` | Say the module isn't allowed to read Slack |
| `call-failed` | Keep what's on screen and offer a retry with `reload()` |

After `call-failed` `useSlack` tries again by itself after a minute, then after 2, 4, 8 and 16, and
every 16 from then on, so a panel that's left open gets over a Slack that was down. Refresh and
`reload()` still ask at once. The other Slack hooks wait for Refresh.

When Slack connects or goes, or the user changes the module's channels, the Slack hooks let go of
their pages, channels and names and ask again. They only let go of their own, so if you've put any
of it in state or a variable, drop it when the hook does.

## Showing a message

A message's `text` is in Slack's own markup and its `user` is an id. `useSlackUser` gives the name,
and `slackText` turns the markup into plain text:

```tsx
function Message({ channel, message }: { channel: string; message: SlackMessage }) {
  const name = useSlackUser(message.user) ?? 'Someone'
  return (
    <Stack gap={4}>
      <Text tone="dim">{name}</Text>
      <Text>{slackText(message.text)}</Text>
      <SourceLink label="Open in Slack" slack={{ channel, ts: message.ts }} />
    </Stack>
  )
}
```

Keep channel ids and a message's `ts` in storage if you need to find it again, and never its text or
who wrote it. A channel's id is only a name for it, so don't read anything into its first letter.
