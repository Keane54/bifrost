// Example 7, function-reference candidate: a module that uses cursor with nothing guarding it, for
// the check, preview, apply and build that B3's test walks through. The same code is right once
// the module requires Slack 2.
import { bifrost } from '@bifrost-modules/module-framework'

export function olderThan(channel: string, cursor: string) {
  return bifrost.slack.history(channel, { cursor })
}
