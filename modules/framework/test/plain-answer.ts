// The smallest answer to each call that Bifrost could give, for a test that only asks whether a
// call is answered. The harness turns down one Bifrost couldn't, so null no longer does for every
// call.
import type { Json } from '../src/client/calls.ts'

const nothingToRead = { fetchedAt: null, messages: [], pending: false }

export function plainAnswer(name: string, args: Json): Json {
  switch (name) {
    case 'sessions.list':
    case 'serviceStatus.get':
    case 'slack.channels':
      return []
    case 'slack.history':
    case 'slack.thread':
      return nothingToRead
    case 'llm.job':
      return (args as { json?: boolean }).json === true ? { json: null } : { text: '' }
    default:
      return null
  }
}
