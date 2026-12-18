// The Slack demo module, Channel digest: one panel that shows the newest messages in the channels
// the user chose for it, through useSlack, each with its author's name and an Open in Slack link,
// and a web link that asks before it opens, as open-links names no host, so a hands-on run can try
// slack-read, the channel picker, Slack's links and the link confirm. It also keeps the channel it
// last showed in its storage and opens on it next time, so the run can try Bifrost's offer to clear
// what a module stored once it loses Slack. Every text the user sees here, and the reasons in
// slack-demo-module.json, is demo text that only this module shows.

import type { SlackMessage } from '@bifrost-modules/module-framework'
import {
  Badge,
  Card,
  EmptyState,
  ErrorLine,
  List,
  Loading,
  Panel,
  Row,
  render,
  Select,
  SourceLink,
  Stack,
  slackText,
  Text,
  useSlack,
  useSlackChannels,
  useSlackUser,
  useStorage,
} from '@bifrost-modules/module-framework'
import type { ReactNode } from 'react'
import { useEffect, useState } from 'react'

const ABOUT = 'https://example.com/'
const WAITING = 'Waiting for Slack…'
// The storage key of the channel it last showed.
const LAST_CHANNEL = 'last-channel'

// The text cut to max UTF-16 units, never through the middle of a pair, as the names slackText
// puts in can make a message longer than Bifrost sent it, and a text node holds 8,000 at most.
function cut(text: string, max: number): string {
  if (text.length <= max) return text
  let kept = text.slice(0, max - 1)
  if (/[\uD800-\uDBFF]$/.test(kept)) kept = kept.slice(0, -1)
  return `${kept}…`
}

// One message: its author's name as the title, its text as plain text, how many replies it has
// and a link that opens it in Slack, which Bifrost builds itself.
function Message({
  channel,
  message,
  names,
}: {
  channel: string
  message: SlackMessage
  names: Readonly<Record<string, string>>
}) {
  const author = useSlackUser(message.user)
  const replies = message.replies === 1 ? '1 reply' : `${message.replies} replies`
  return (
    <Card title={author ?? undefined}>
      <Stack gap={6}>
        <Text>{cut(slackText(message.text, names), 4_000)}</Text>
        <Row gap={8}>
          {message.replies > 0 ? <Badge>{replies}</Badge> : null}
          <SourceLink
            label="Open in Slack"
            slack={{ channel, ts: message.ts, thread: message.threadTs }}
          />
        </Row>
      </Stack>
    </Card>
  )
}

// The channel's newest messages. A page often comes back pending first, while Bifrost waits its
// turn to read Slack, and useSlack loads it again once the read lands.
function Messages({
  channel,
  names,
}: {
  channel: string
  names: Readonly<Record<string, string>>
}) {
  const { page, error } = useSlack(channel)
  // A passing refusal, such as a read Slack failed, keeps the last page, so the line goes above
  // whatever it has.
  const failed =
    error === null ? null : <ErrorLine>{`Couldn't read this channel (${error.code}).`}</ErrorLine>
  if (page === null || (page.pending && page.messages.length === 0)) {
    return failed ?? <Loading label={WAITING} />
  }
  return (
    <List gap={8}>
      {failed ?? (page.pending ? <Loading label={WAITING} /> : null)}
      {page.messages.map(message => (
        <Message key={message.ts} channel={channel} message={message} names={names} />
      ))}
    </List>
  )
}

// The chosen channels in a Select, and the messages of the one it shows under it: the one the
// user picks, or else the one it last showed while it's still chosen, or else the first. It waits
// for its storage before it picks, so it doesn't read the first channel on the way.
function Digest() {
  const { channels, loading, error } = useSlackChannels()
  const [picked, setPicked] = useState<string | null>(null)
  const [kept, keep, stored] = useStorage<string | null>(LAST_CHANNEL, null)
  const channel = stored.loading
    ? null
    : (channels.find(each => each.id === picked)?.id ??
      channels.find(each => each.id === kept)?.id ??
      channels[0]?.id ??
      null)
  // Keeps the channel it shows whenever that changes, but not again after a set Bifrost refused,
  // so a storage that refuses can't have it ask on every render.
  useEffect(() => {
    if (channel !== null && channel !== kept && stored.error === null) void keep(channel)
  }, [channel, kept, keep, stored.error])
  // Channel names for slackText, so a channel a message mentions shows by its name.
  const names = Object.fromEntries(channels.map(each => [each.id, each.name]))
  const failed =
    error === null ? null : <ErrorLine>{`Couldn't list the channels (${error.code}).`}</ErrorLine>
  let body: ReactNode
  if (failed !== null && channel === null) {
    body = failed
  } else if (channel === null && (loading || stored.loading)) {
    body = <Loading label={WAITING} />
  } else if (channel === null) {
    body = (
      <EmptyState
        title="No channels chosen yet"
        detail="Choose channels for this module in Settings > Modules."
        icon="message-square"
      />
    )
  } else {
    const options = channels.map(each => ({ value: each.id, label: `#${each.name}` }))
    // A passing refusal keeps the channels, so the line goes above them.
    body = (
      <Stack gap={12}>
        {failed}
        <Select options={options} value={channel} onChange={setPicked} />
        <Messages channel={channel} names={names} />
      </Stack>
    )
  }
  return (
    <Panel id="main">
      <Stack gap={12}>
        {body}
        <Row>
          <SourceLink label="About this demo" href={ABOUT} />
        </Row>
      </Stack>
    </Panel>
  )
}

render(<Digest />)
