// Example 3, separate-operation candidate: paging is a call of its own, historyPage, which came in
// Slack 2, so it's checked by whether it's there, like any later call. The fallback is explicit,
// as reading the first page again would repeat messages.
import { bifrost } from '@bifrost-modules/module-framework'

export async function olderThan(channel: string, cursor: string) {
  const { historyPage } = bifrost.slack
  return historyPage ? historyPage(channel, { cursor }) : undefined
}
