// Example 7, separate-operation candidate: a module that calls historyPage with nothing checking
// it's there, for the check, preview, apply and build that B3's test walks through. The same code
// is right once the module requires Slack 2.
import { bifrost } from '@bifrost-modules/module-framework'

export function olderThan(channel: string, cursor: string) {
  return bifrost.slack.historyPage(channel, { cursor })
}
