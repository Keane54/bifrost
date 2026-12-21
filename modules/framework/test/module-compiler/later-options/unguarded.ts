// The module's reads with nothing guarding the later options, passed inline and through a
// variable, which the tests put in place of src/reads.ts. The check has to refuse both, as a
// Bifrost at the baseline takes neither option.
import { bifrost } from '@bifrost-modules/module-framework'

export function olderThan(channel: string, cursor: string) {
  return bifrost.slack.history(channel, { cursor })
}

export function between(channel: string, cursor: string, since: number) {
  const options = { cursor, since }
  return bifrost.slack.history(channel, options)
}
