// The ways an author reads an option that came after its call: one option, two in one request,
// each with a fallback that makes no call, as reading the first page again would repeat messages.
import { bifrost } from '@bifrost-modules/module-framework'

export async function olderThan(channel: string, cursor: string) {
  const page = bifrost.slack.history.withOptions('cursor')
  return page ? page(channel, { cursor }) : undefined
}

export async function between(channel: string, cursor: string, since: number) {
  const read = bifrost.slack.history.withOptions('cursor', 'since')
  return read ? read(channel, { cursor, since }) : undefined
}
