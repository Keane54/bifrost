// Example 1, the same for every candidate: a call and an option every host has, made directly.
import { bifrost } from '@bifrost-modules/module-framework'

export function latest(channel: string) {
  return bifrost.slack.history(channel, { limit: 20 })
}
