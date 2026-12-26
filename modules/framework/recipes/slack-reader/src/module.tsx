import {
  type BifrostCallError,
  Button,
  Card,
  EmptyState,
  ErrorLine,
  List,
  Loading,
  Panels,
  Row,
  render,
  Select,
  type SlackMessage,
  SourceLink,
  Stack,
  slackText,
  Text,
  Toolbar,
  useSlack,
  useSlackChannels,
  useSlackUser,
  useStorage,
} from '@bifrost-modules/module-framework'

function SlackReader() {
  const { channels, loading, error } = useSlackChannels()
  const [picked, setPicked, saved] = useStorage('channel', '')
  // The user can untick the channel they picked last time, so fall back to the first one.
  const channel = channels.find(({ id }) => id === picked) ?? channels[0]

  if (saved.loading || (loading && !channel)) return <Loading label="Finding your channels" />
  if (error && !channel) {
    return <Problem error={error} text="Couldn't list your channels. Press Refresh to try again." />
  }
  if (!channel) {
    return (
      <EmptyState
        icon="list"
        title="No channels chosen"
        detail="Choose the ones this module can read in Settings > Modules."
      />
    )
  }

  return (
    <Stack>
      <Toolbar>
        <Select
          label="Channel"
          options={channels.map(({ id, name }) => ({ value: id, label: `#${name}` }))}
          value={channel.id}
          onChange={setPicked}
        />
      </Toolbar>
      {saved.error && <ErrorLine>Couldn't load or save which channel you picked.</ErrorLine>}
      <Messages channel={channel.id} />
    </Stack>
  )
}

function Messages({ channel }: { channel: string }) {
  const { page, loading, error, reload } = useSlack(channel, { limit: 10 })
  const messages = page?.messages ?? []

  const problem = error && !loading && (
    <Problem error={error} text="Couldn't read this channel." onRetry={reload} />
  )
  if (messages.length > 0) {
    return (
      <Stack>
        {problem}
        <List gap={8}>
          {messages.map(message => (
            <Message key={message.ts} channel={channel} message={message} />
          ))}
        </List>
        {/* The ones it has so far show while Bifrost reads the rest. */}
        {page?.pending && <Loading label="Waiting for Slack" />}
      </Stack>
    )
  }
  if (problem) return problem
  // Bifrost takes turns to read Slack, so an empty page isn't an empty channel while it's pending.
  if (!page || page.pending) return <Loading label="Waiting for Slack" />
  return <EmptyState icon="message-square" title="No messages in this channel yet" />
}

function Message({ channel, message }: { channel: string; message: SlackMessage }) {
  const name = useSlackUser(message.user) ?? 'Someone'
  const sent = new Date(Number(message.ts) * 1000)
  return (
    <Card>
      <Row>
        <Text tone="strong">{name}</Text>
        <Text tone="dim">
          {sent.toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })}
        </Text>
      </Row>
      <Text>{slackText(message.text)}</Text>
      <SourceLink
        label="Open in Slack"
        slack={{ channel, ts: message.ts, thread: message.threadTs }}
      />
    </Card>
  )
}

function Problem({
  error,
  text,
  onRetry,
}: {
  error: BifrostCallError
  text: string
  onRetry?: () => void
}) {
  switch (error.code) {
    case 'slack-not-connected':
      return (
        <EmptyState
          icon="message-square"
          title="Slack isn't connected"
          detail="Connect it in Settings > Modules."
        />
      )
    case 'not-allowed':
      return (
        <EmptyState
          icon="info"
          title="This module isn't allowed to read Slack"
          detail="You can allow it in Settings > Modules."
        />
      )
    // The user has to choose again, or Slack has taken the channel away, so a retry gets the same
    // answer and the select above has the channels that are left.
    case 'channel-not-chosen':
      return <ErrorLine>You haven't chosen this channel for this module.</ErrorLine>
    case 'channel-not-readable':
      return <ErrorLine>This channel is no longer accessible.</ErrorLine>
    default:
      return (
        <Stack align="leading">
          <ErrorLine>{text}</ErrorLine>
          {onRetry && <Button onPress={onRetry}>Try again</Button>}
        </Stack>
      )
  }
}

render(<Panels panels={{ main: () => <SlackReader /> }} />)
