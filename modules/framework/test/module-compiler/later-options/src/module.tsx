// A module that uses the later options, written as an author would against the installed SDK. It
// draws one panel with the hook, and puts its reads and bifrost itself on globalThis.later, so the
// test can call each one in the bundle the build makes. A real module would only render.
import { Button, bifrost, Panels, render, Stack, Text } from '@bifrost-modules/module-framework'

import { between, olderThan } from './reads'
import { olderThanRetrying } from './retrying'
import { useMessages } from './use-messages'

function Messages({ channel }: { channel: string }) {
  const { messages, error, more } = useMessages(channel)
  return (
    <Stack gap={8}>
      {messages.map(each => (
        <Text key={each.ts}>{each.text}</Text>
      ))}
      {error !== null && <Text>{error.code}</Text>}
      {more !== undefined && <Button label="Older" onPress={more} />}
    </Stack>
  )
}

render(<Panels panels={{ main: () => <Messages channel="C0123ABCD" /> }} />)

Object.assign(globalThis, { later: { bifrost, olderThan, between, olderThanRetrying } })
