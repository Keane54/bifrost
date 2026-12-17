// Example 6, operation-local candidate: a small wrapper of the author's own, which asks again once
// when Bifrost says too-fast. The wrapper has no withOptions, so it wraps the function withOptions
// hands back.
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
  const page = bifrost.slack.history.withOptions('cursor')
  return page ? retrying(page)(channel, { cursor }) : undefined
}
