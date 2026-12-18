// Example 4, separate-operation candidate: since came in Slack 3 as historySince, a call that takes
// cursor too, as historyPage couldn't gain an option without the argument-level check this
// candidate leaves out. Each later option needs a call of its own like this.
import { bifrost } from '@bifrost-modules/module-framework'

export async function between(channel: string, cursor: string, since: number) {
  const { historySince } = bifrost.slack
  return historySince ? historySince(channel, { cursor, since }) : undefined
}
