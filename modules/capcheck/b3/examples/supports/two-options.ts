// Example 4, function-reference candidate: two later options together, one guard each.
import { bifrost } from '@bifrost-modules/module-framework'

export async function between(channel: string, cursor: string, since: number) {
  const { history } = bifrost.slack
  if (bifrost.host.supports(history, 'cursor') && bifrost.host.supports(history, 'since')) {
    return history(channel, { cursor, since })
  }
  return undefined
}
