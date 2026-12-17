// Example 6, revision candidate: a small wrapper of the author's own, which asks again once when
// Bifrost says too-fast, around the Slack 2 client's history.
import { BifrostCallError, bifrost } from '@bifrost-modules/module-framework'

export function retrying<A extends unknown[], R>(call: (...args: A) => Promise<R>) {
  return async (...args: A): Promise<R> => {
    try {
      return await call(...args)
    } catch (error) {
      if (error instanceof BifrostCallError && error.code === 'too-fast') return call(...args)
      throw error
    }
  }
}

export async function olderThanRetrying(channel: string, cursor: string) {
  const slack = bifrost.slack.atRevision(2)
  return slack ? retrying(slack.history)(channel, { cursor }) : undefined
}
