// Example 5, function-reference candidate: a hook that offers older messages only where the host
// pages. more is undefined on a host without cursor, so the panel just doesn't show the button.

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
  const { history } = bifrost.slack
  const last = messages.at(-1)
  const more =
    last !== undefined && bifrost.host.supports(history, 'cursor')
      ? () => {
          history(channel, { cursor: last.ts }).then(
            page => setMessages(now => [...now, ...page.messages]),
            setError,
          )
        }
      : undefined
  return { messages, error, more }
}
