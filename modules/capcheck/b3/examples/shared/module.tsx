// The examples' entry, the same for every candidate, as each candidate's files export the same
// names. It draws one panel with the hook, and puts the examples and bifrost itself on
// globalThis.b3, so B3's runtime test can call each one, and make the lookups, in the bundle the
// build makes. A real module would only render.
import { Button, bifrost, Panels, render, Stack, Text } from '@bifrost-modules/module-framework'

import { latest } from './guaranteed'
import { useMessages } from './hook'
import { olderThan } from './one-option'
import { find } from './optional-operation'
import { between } from './two-options'
import { olderThanRetrying } from './wrapper'

function Messages({ channel }: { channel: string }) {
  const { messages, more } = useMessages(channel)
  return (
    <Stack gap={8}>
      {messages.map(each => (
        <Text key={each.ts}>{each.text}</Text>
      ))}
      {more !== undefined && <Button label="Older" onPress={more} />}
    </Stack>
  )
}

Object.assign(globalThis, {
  b3: {
    bifrost,
    latest,
    find,
    olderThan,
    between,
    olderThanRetrying,
    mount: (channel: string) =>
      render(<Panels panels={{ main: () => <Messages channel={channel} /> }} />),
  },
})
