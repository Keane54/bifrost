// React hooks over the calls and signals. Each one wraps a call with its types and a loading and
// error state for the panel to show, and can do nothing the call itself can't. The functions that
// useStorage, useModuleJob and useDiscuss hand back never reject, so a button can call one as it
// is, and a refusal lands in error. A hook whose call the host doesn't have makes no call and
// reports not-available-yet in error, through orAbsent, rather than throwing while it renders.
//
// A hook over a call with options that came later, which a host may not take, takes the call to
// make as an argument, typed as bifrost has it, rather than reading it off bifrost. A module hands
// it page ?? bifrost.slack.history on every render, so every hook still runs unconditionally, and
// the hook asks withOptions on whatever it was given for an option it can use, such as cursor for
// an older page, offering that only when the answer is a call. The call withOptions hands back fits
// wherever bifrost's own is asked for, so nothing else is needed. No hook's call has a later
// option yet, and client.test.ts tries the pattern on the protocol fixture's next step.
import { useCallback, useEffect, useLayoutEffect, useRef, useState } from 'react'
import type { DiscussCard, JobAnswer, JobRequest, Json } from './calls.ts'
import { BifrostCallError, bifrost } from './calls.ts'
import { onSignal } from './signals.ts'

export interface CallState {
  readonly loading: boolean
  readonly error: BifrostCallError | null
}

// Every call rejects with a BifrostCallError, whatever went wrong.
const refusalOf = (error: unknown) => error as BifrostCallError

// Bifrost's own text for not-available-yet, which core.json gives.
const notAvailableText = "This call isn't available in this version of Bifrost."

// A call as a hook makes it: the call itself when the host has it, or, when it's absent, one that
// makes no call and rejects with not-available-yet, so the hook reports it in error like any other
// refusal. Every hook's call is in the framework baseline today, but the Slack hooks go through it
// anyway, so a client made against a lower baseline, as the same-bundle tests make, reports the
// missing call rather than throwing, and a later hook over a call above the baseline uses it the
// same way, as orAbsent(bifrost.slack.search).
export function orAbsent<A extends unknown[], R>(
  made: ((...args: A) => Promise<R>) | undefined,
): (...args: A) => Promise<R> {
  return made ?? (() => Promise.reject(new BifrostCallError('not-available-yet', notAvailableText)))
}

// The refusals that mean the module can't read something any more: its permission taken away, the
// module turned off, the channel unticked or Slack disconnected. These clear what a hook holds. Any
// other, such as too-fast or a read that failed, passes, so the last value stays.
const accessRefusals: readonly string[] = [
  'not-allowed',
  'module-off',
  'channel-not-chosen',
  'slack-not-connected',
]
export const losesAccess = (error: BifrostCallError) => accessRefusals.includes(error.code)

// The refusals of an ask that never got as far as a read, as the host or the call cap turned it
// down, so asking again in a while may well work.
const unaskedRefusals: readonly string[] = ['too-fast', 'too-many-calls']
export const wasUnasked = (error: BifrostCallError) => unaskedRefusals.includes(error.code)

// How long a hook leaves it before it asks again after one of those, as neither says how long.
export const retryWait = 10_000

// The shortest wait between useCall's polls, and the longest a timer takes, as a longer one would
// go off at once.
const shortestWait = 1_000
const longestWait = 2 ** 31 - 1

// How long useCall waits after an answer before it asks again, or null when it doesn't. Asking
// for a call this Bifrost hasn't got would never change anything.
function pollWait(every: number | undefined, error: BifrostCallError | null): number | null {
  if (every === undefined || !(every > 0) || error?.code === 'not-available-yet') return null
  const least = error !== null && wasUnasked(error) ? retryWait : shortestWait
  return Math.min(Math.max(every, least), longestWait)
}

/**
 * Reads something from Bifrost and keeps it for the panel to show: `useCall(bifrost.sessions)`, or
 * `useCall(() => bifrost.slack.thread(channel, ts))` for a call with args. It asks when the
 * component appears, when the user presses Refresh and when `reload` is called, and with `every` it
 * also asks again that many milliseconds after each answer, for as long as the component is on
 * screen. The shortest wait is 1,000.
 *
 * `value` is null until the first answer. `loading` is true during the first read, a Refresh and a
 * `reload`, but not a poll, so a panel doesn't blink. A refusal goes in `error`, which the next
 * answer clears, and doesn't end the polling, though after `too-fast` or `too-many-calls` the next
 * poll is at least 10 seconds away. The last value stays through a refusal, unless it says the
 * module can't read it any more, such as `not-allowed`.
 *
 * A function that reads something else on a later render doesn't ask again by itself, so give the
 * component a `key` that changes with what it reads. A call that may not be on this Bifrost can go
 * in as it is, or as `list && (() => list(options))`, and gives `not-available-yet` when it's not.
 */
// Only the newest ask's answer counts, and the call and every come from the latest render.
export function useCall<T>(
  call: (() => Promise<T>) | undefined,
  options: { every?: number } = {},
): CallState & { value: T | null; reload(): void } {
  const { every } = options
  const [state, setState] = useState<{ value: T | null } & CallState>({
    value: null,
    loading: true,
    error: null,
  })
  const current = useRef({ call, every })
  useLayoutEffect(() => {
    current.current = { call, every }
  })
  const asker = useRef<{ load(): void; wait(): void } | null>(null)

  useEffect(() => {
    let latest = 0
    let asking = false
    let last: BifrostCallError | null = null
    let timer: ReturnType<typeof setTimeout> | undefined
    // Starts the wait for the next poll afresh, or leaves it to the answer that's on its way.
    const wait = () => {
      clearTimeout(timer)
      const time = asking ? null : pollWait(current.current.every, last)
      if (time !== null) timer = setTimeout(ask, time)
    }
    const settled = (mine: number, error: BifrostCallError | null, change: () => void) => {
      if (mine !== latest) return
      asking = false
      last = error
      change()
      wait()
    }
    const ask = () => {
      clearTimeout(timer)
      asking = true
      const mine = ++latest
      orAbsent(current.current.call)().then(
        value => settled(mine, null, () => setState({ value, loading: false, error: null })),
        refused => {
          const error = refusalOf(refused)
          settled(mine, error, () =>
            setState(now => ({
              value: losesAccess(error) ? null : now.value,
              loading: false,
              error,
            })),
          )
        },
      )
    }
    const load = () => {
      setState(now => (now.loading ? now : { ...now, loading: true }))
      ask()
    }
    asker.current = { load, wait }
    load()
    const offRefresh = onSignal('refresh', load)
    return () => {
      // An answer still on its way is no longer the newest ask's, so it changes nothing.
      latest += 1
      clearTimeout(timer)
      offRefresh()
      asker.current = null
    }
  }, [])

  // biome-ignore lint/correctness/useExhaustiveDependencies(every): a new every starts a new wait
  useEffect(() => asker.current?.wait(), [every])

  const reload = useCallback(() => asker.current?.load(), [])
  return { ...state, reload }
}

// The type a stored value gets from its default, with each literal widened, so '' gives string, 0
// gives number and an object keeps its shape with string, number and boolean fields.
type Widened<T> = T extends string
  ? string
  : T extends number
    ? number
    : T extends boolean
      ? boolean
      : T extends readonly (infer Item)[]
        ? Widened<Item>[]
        : T extends object
          ? { [K in keyof T]: Widened<T[K]> }
          : T

// One stored value: initial until the stored one loads, or for good if the key holds nothing. set
// shows the new value at once and goes back to the one Bifrost holds if the set is refused. A set
// made while the value loads wins over the load, and only the newest set's refusal goes back.
//
// The value's type comes from initial, widened, so useStorage('note', '') saves any string. A type
// named in the call is kept as it is, such as useStorage<'list' | 'grid'>('view', 'list'), which
// the first signature takes: with no type named, T has nothing to infer from and stays never. In a
// generic hook of your own, name the type, useStorage<T>(key, initial), as TypeScript can't match
// a widened T to T itself, and name it for an empty array too, which otherwise gives never[].
export function useStorage<T extends Json = never>(
  key: string,
  initial: NoInfer<T>,
): [T, (value: T) => Promise<void>, CallState]
export function useStorage<T extends Json>(
  key: string,
  initial: T,
): [Widened<T>, (value: Widened<T>) => Promise<void>, CallState]
export function useStorage<T extends Json>(
  key: string,
  initial: T,
): [T, (value: T) => Promise<void>, CallState] {
  const [state, setState] = useState<{ value: T } & CallState>({
    value: initial,
    loading: true,
    error: null,
  })
  // Each load and set takes a number from latest. saved is what Bifrost holds as far as the hook
  // knows, from the newest call that told it, which savedBy numbers, so a late answer to an older
  // call never overwrites it. shownSet is the set whose value shows before Bifrost has taken it.
  const latest = useRef(0)
  const saved = useRef(initial)
  const savedBy = useRef(0)
  const shownSet = useRef<number | null>(null)

  // Only a new key loads again, not a new initial, which an object literal would be every render.
  // A set for the old key has a lower number than the new load, so its answer changes nothing.
  // biome-ignore lint/correctness/useExhaustiveDependencies(initial): only a new key loads again
  useEffect(() => {
    const load = ++latest.current
    let live = true
    saved.current = initial
    savedBy.current = load
    shownSet.current = null
    // The first load starts from the state useState already holds, so that render is skipped.
    setState(now =>
      now.loading && now.error === null && Object.is(now.value, initial)
        ? now
        : { value: initial, loading: true, error: null },
    )
    bifrost.storage.get(key).then(
      found => {
        if (!live) return
        if (savedBy.current === load) saved.current = (found ?? initial) as T
        // A set's value stays on screen while Bifrost hasn't answered it, and the stored one shows
        // otherwise, including after a set that was refused before the load came back.
        const show = shownSet.current === null
        const stored = saved.current
        setState(now => ({ ...now, value: show ? stored : now.value, loading: false }))
      },
      error => {
        if (live) setState(now => ({ ...now, loading: false, error: refusalOf(error) }))
      },
    )
    return () => {
      live = false
    }
  }, [key])

  const set = useCallback(
    async (value: T) => {
      const mine = ++latest.current
      shownSet.current = mine
      setState(now => ({ ...now, value, error: null }))
      try {
        await bifrost.storage.set(key, value)
        if (savedBy.current < mine) {
          saved.current = value
          savedBy.current = mine
        }
        if (shownSet.current === mine) shownSet.current = null
      } catch (error) {
        if (latest.current !== mine) return
        shownSet.current = null
        const back = saved.current
        setState(now => ({ ...now, value: back, error: refusalOf(error) }))
      }
    },
    [key],
  )

  const { value, loading, error } = state
  return [value, set, { loading, error }]
}

// A module job. run starts one, and loading holds until its answer or refusal. The last answer
// stays in result while a new run goes, and only the newest run's outcome counts.
export function useModuleJob(): {
  run: (request: JobRequest) => Promise<void>
  result: JobAnswer | null
} & CallState {
  const [state, setState] = useState<{ result: JobAnswer | null } & CallState>({
    result: null,
    loading: false,
    error: null,
  })
  const latest = useRef(0)

  const run = useCallback(async (request: JobRequest) => {
    const mine = ++latest.current
    setState(now => ({ ...now, loading: true, error: null }))
    try {
      const result = await bifrost.job(request)
      if (latest.current === mine) setState({ result, loading: false, error: null })
    } catch (error) {
      if (latest.current !== mine) return
      setState(now => ({ ...now, loading: false, error: refusalOf(error) }))
    }
  }, [])

  return { run, ...state }
}

// Runs the listener each time the user presses Refresh in the panel's title bar, for as long as
// the component is on screen. The listener from the latest render is the one that runs.
export function useRefresh(listener: () => void): void {
  const current = useRef(listener)
  useLayoutEffect(() => {
    current.current = listener
  })
  useEffect(() => onSignal('refresh', () => current.current()), [])
}

// Asks Bifrost to show a Discuss request. Bifrost takes it at once, so there's no loading, only
// the refusal when there is one.
export function useDiscuss(): {
  request: (title: string, cards?: DiscussCard[]) => Promise<void>
  error: BifrostCallError | null
} {
  const [error, setError] = useState<BifrostCallError | null>(null)
  const request = useCallback(async (title: string, cards?: DiscussCard[]) => {
    setError(null)
    try {
      await bifrost.discuss(title, cards)
    } catch (refused) {
      setError(refusalOf(refused))
    }
  }, [])
  return { request, error }
}

// Shows a notification. It has no state to keep, so this is bifrost.notify itself, which rejects
// with the refusal for the module to show or ignore.
export function useNotify(): (title: string, body?: string) => Promise<void> {
  return bifrost.notify
}
