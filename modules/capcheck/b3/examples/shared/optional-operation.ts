// Example 2, the same for every candidate: a whole call that came in Slack 2 is checked by whether
// it's there, as C2 has it. The fallback only searches the messages already loaded, and says so,
// so the panel can label the scope.

import type { SlackMessage } from '@bifrost-modules/module-framework'
import { bifrost } from '@bifrost-modules/module-framework'

export async function find(
  channel: string,
  query: string,
): Promise<{ scope: 'all' | 'loaded'; messages: SlackMessage[] }> {
  const { search } = bifrost.slack
  if (search) return { scope: 'all', messages: (await search(query)).messages }
  const page = await bifrost.slack.history(channel)
  return { scope: 'loaded', messages: page.messages.filter(each => each.text.includes(query)) }
}
