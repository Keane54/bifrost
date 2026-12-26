// Keeps a hook that can ask a lot at once, such as one for each row of a list, from filling the 32
// calls the host lets a module have waiting.

// Gives a function that makes the calls it's handed, no more than most of them at a time, with the
// rest in line, first come, first served.
export function inTurn(most: number): <T>(made: () => Promise<T>) => Promise<T> {
  let going = 0
  const waiting: (() => void)[] = []
  return async made => {
    if (going < most) going += 1
    else await new Promise<void>(resolve => waiting.push(resolve))
    try {
      return await made()
    } finally {
      // The place goes straight to the next one that's waiting, so none can slip in between.
      const next = waiting.shift()
      if (next === undefined) going -= 1
      else next()
    }
  }
}
