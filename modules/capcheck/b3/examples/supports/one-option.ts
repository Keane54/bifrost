// Example 3, function-reference candidate: one later option. The guard narrows history itself,
// and the fallback is explicit, as reading the first page again would repeat messages.
import { bifrost } from '@bifrost-modules/module-framework'

export async function olderThan(channel: string, cursor: string) {
  const { history } = bifrost.slack
  if (bifrost.host.supports(history, 'cursor')) return history(channel, { cursor })
  return undefined
}
