// Example 6, function-reference candidate: a small wrapper of the author's own, which asks again
// once when Bifrost says too-fast. The guard goes on the SDK's function, not on the wrapper,
// which supports refuses, and the wrapper keeps the narrowed type.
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
  const { history } = bifrost.slack
  if (!bifrost.host.supports(history, 'cursor')) return undefined
  return retrying(history)(channel, { cursor })
}
