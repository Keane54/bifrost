// Example 5, operation-local candidate: a hook that offers older messages only where the host
// pages. more is undefined on a host without cursor, so the panel just doesn't show the button.
// It asks withOptions on every render and calls every hook every time, so nothing about the host
// decides which hooks run.

import type { BifrostCallError, SlackMessage } from '@bifrost-modules/module-framework'
import { bifrost } from '@bifrost-modules/module-framework'
import { useEffect, useState } from 'react'

export function useMessages(channel: string) {
  const [messages, setMessages] = useState<SlackMessage[]>([])
  const [error, setError] = useState<BifrostCallError | null>(null)
  useEffect(() => {
    let live = true
    bifrost.slack.history(channel).then(
      page => live && setMessages(page.messages),
      (refused: BifrostCallError) => live && setError(refused),
    )
    return () => {
      live = false
    }
  }, [channel])
  const page = bifrost.slack.history.withOptions('cursor')
  const last = messages.at(-1)
  const more =
    last !== undefined && page
      ? () => {
          page(channel, { cursor: last.ts }).then(
            older => setMessages(now => [...now, ...older.messages]),
            setError,
          )
        }
      : undefined
  return { messages, error, more }
}
