// Example 3, operation-local candidate: one later option. withOptions hands back history typed to
// take cursor, or undefined, and the fallback is explicit, as reading the first page again would
// repeat messages.
import { bifrost } from '@bifrost-modules/module-framework'

export async function olderThan(channel: string, cursor: string) {
  const page = bifrost.slack.history.withOptions('cursor')
  return page ? page(channel, { cursor }) : undefined
}
