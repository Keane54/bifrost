// Example 3, revision candidate: one later option. The author asks for Slack 2, the revision
// cursor came in, and the fallback is explicit, as reading the first page again would repeat
// messages.
import { bifrost } from '@bifrost-modules/module-framework'

export async function olderThan(channel: string, cursor: string) {
  const slack = bifrost.slack.atRevision(2)
  return slack ? slack.history(channel, { cursor }) : undefined
}
