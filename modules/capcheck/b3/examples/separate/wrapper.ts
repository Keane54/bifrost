// Example 6, separate-operation candidate: a small wrapper of the author's own, which asks again
// once when Bifrost says too-fast, around historyPage once it's known to be there.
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
  const { historyPage } = bifrost.slack
  return historyPage ? retrying(historyPage)(channel, { cursor }) : undefined
}
