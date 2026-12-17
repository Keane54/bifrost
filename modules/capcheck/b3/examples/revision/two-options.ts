// Example 4, revision candidate: two later options together, which needs the revision the later of
// the two came in, Slack 3.
import { bifrost } from '@bifrost-modules/module-framework'

export async function between(channel: string, cursor: string, since: number) {
  const slack = bifrost.slack.atRevision(3)
  return slack ? slack.history(channel, { cursor, since }) : undefined
}
