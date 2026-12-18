// Example 4, operation-local candidate: two later options in one request.
import { bifrost } from '@bifrost-modules/module-framework'

export async function between(channel: string, cursor: string, since: number) {
  const read = bifrost.slack.history.withOptions('cursor', 'since')
  return read ? read(channel, { cursor, since }) : undefined
}
