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
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react'
import type { DiscussCard, JobAnswer, JobRequest, Json } from './calls.ts'
import { BifrostCallError, bifrost, messageOf } from './calls.ts'
import { losesAccess, retries, retryWait, wasUnasked } from './refusals.ts'
import { onSignal } from './signals.ts'
import { saveStored, storedValue, watchStored } from './stored-values.ts'

/** What every hook that makes a call says of how it's going, beside its value. */
export interface CallState {
  /** True while there's an answer to wait for. The last value stays, so keep showing it. */
  readonly loading: boolean
  /** Why Bifrost refused the last call, or null. Its `code` is the part to branch on. */
  readonly error: BifrostCallError | null
}

// Every call rejects with a BifrostCallError, whatever went wrong. The function an author hands
// useCall can throw anything, and a slip in it is a read that failed like any other.
const refusalOf = (error: unknown) =>
  error instanceof BifrostCallError ? error : new BifrostCallError('call-failed', messageOf(error))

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

// The shortest wait between useCall's polls, and the longest a timer takes, as a longer one would
// go off at once.
const shortestWait = 1_000
const longestWait = 2 ** 31 - 1

// How long useCall waits after an answer before it asks again, or null when it doesn't. Without an
// every it only does after a refusal that never got as far as a read, while it has retries left.
// Asking for a call this Bifrost hasn't got would never change anything.
function nextWait(
  every: number | undefined,
  error: BifrostCallError | null,
  left: number,
): number | null {
  if (error?.code === 'not-available-yet') return null
  const unasked = error !== null && wasUnasked(error)
  if (every === undefined || !(every > 0)) return unasked && left > 0 ? retryWait : null
  return Math.min(Math.max(every, unasked ? retryWait : shortestWait), longestWait)
}

/**
 * Reads something from Bifrost and keeps it for the panel to show, such as the session list, plan
 * usage, service status or a Slack thread, and polls it if you like:
 * `useCall(bifrost.sessions, { every: 60_000 })`. It needs whatever permission the call needs.
 *
 * A call with args goes in a function, with what it reads with in `deps`, compared as an effect's
 * are: `useCall(() => bifrost.slack.thread(channel, ts), { deps: [channel, ts] })`. When one of
 * them changes the old `value` goes and it asks again. Without `deps` a new channel would go on
 * showing the last one's messages.
 *
 * It asks when the component appears, on Refresh, on `reload()` and, with `every`, that many
 * milliseconds after each answer while the component is on screen, 1,000 at the least. Nothing
 * tells a module when sessions, usage or service status change, so they need an `every` to stay
 * right. A `pending` Slack thread has to be asked for again too, as `inspect guide slack` shows.
 *
 * `value` is null until the first answer. `loading` is true for the first read, a Refresh and a
 * `reload()`, but not a poll, so a panel doesn't blink. A refusal goes in `error` until the next
 * answer, and the polling goes on. After `too-fast` or `too-many-calls` it asks again in 10 seconds
 * or more, up to six times without an `every`. The last value stays, unless it's lost access.
 *
 * Give it `null` while there's nothing to ask, as `channel && (() => ...)` does with no `channel`.
 * Then `value` and `error` are null, `loading` is false, and it asks once there's a function.
 * `undefined` is a call this Bifrost hasn't got, which is `not-available-yet`, so one that may not
 * be there goes in as `list && (() => list(options))`. Any other error is `call-failed`.
 */
// Only the newest ask's answer counts, and the call and every come from the latest render.
// '' and false are there with null for what a && gives before its function.
export function useCall<T>(
  call: (() => Promise<T>) | null | '' | false | undefined,
  options: { every?: number; deps?: readonly unknown[] } = {},
): CallState & { value: T | null; reload(): void } {
  const { every, deps = [] } = options
  const nothing = !call && call !== undefined
  // Stands for what's being asked, a new object whenever one of the deps changes, or there's
  // something to ask after nothing. What's held says which it's for, so nothing from an earlier
  // question is ever drawn, even before the new one has been asked.
  // biome-ignore lint/correctness/useExhaustiveDependencies: the caller gives the deps
  const question = useMemo(() => ({}), [...deps, nothing])
  const unanswered = { question, value: null, loading: !nothing, error: null }
  const [state, setState] = useState<{ question: object; value: T | null } & CallState>(unanswered)
  const current = useRef({ call, every })
  useLayoutEffect(() => {
    current.current = { call, every }
  })
  const asker = useRef<{ load(): void; wait(): void } | null>(null)

  // biome-ignore lint/correctness/useExhaustiveDependencies: only a new question starts again
  useEffect(() => {
    if (nothing) return
    let latest = 0
    let asking = false
    let last: BifrostCallError | null = null
    let left = retries
    let timer: ReturnType<typeof setTimeout> | undefined
    // Starts the wait for the next ask afresh, or leaves it to the answer that's on its way.
    const wait = () => {
      clearTimeout(timer)
      const time = asking ? null : nextWait(current.current.every, last, left)
      if (time === null) return
      timer = setTimeout(() => {
        left -= 1
        ask()
      }, time)
    }
    const settled = (mine: number, error: BifrostCallError | null, change: () => void) => {
      if (mine !== latest) return
      asking = false
      if (error === null) left = retries
      last = error
      change()
      wait()
    }
    const ask = () => {
      clearTimeout(timer)
      asking = true
      const mine = ++latest
      const made = async () => orAbsent(current.current.call || undefined)()
      made().then(
        value =>
          settled(mine, null, () => setState({ question, value, loading: false, error: null })),
        refused => {
          const error = refusalOf(refused)
          settled(mine, error, () =>
            setState(now => ({
              question,
              value: losesAccess(error) ? null : now.value,
              loading: false,
              error,
            })),
          )
        },
      )
    }
    const load = () => {
      left = retries
      setState(now => {
        if (now.question !== question) return unanswered
        return now.loading ? now : { ...now, loading: true }
      })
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
  }, [question])

  // biome-ignore lint/correctness/useExhaustiveDependencies(every): a new every starts a new wait
  useEffect(() => asker.current?.wait(), [every])

  const reload = useCallback(() => asker.current?.load(), [])
  const { value, loading, error } = state.question === question ? state : unanswered
  return { value, loading, error, reload }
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

/**
 * Saves something and has it back next time, such as a setting, a draft or the last channel
 * picked: `const [note, setNote, { loading, error }] = useStorage('note', '')`. It's like
 * `useState`, but it survives closing the panel, an update and a restart, and every component that
 * uses a key shares its value. Needs no permission.
 *
 * The value is `initial` while the stored one loads, not only when nothing's stored, so check
 * `loading` before you act on it or let anything save. **A save before the first read has come back
 * replaces what's stored.** A read that's `too-fast` or `too-many-calls` goes again after 10
 * seconds, still `loading`. Any other refusal goes in `error`, and Refresh reads again.
 *
 * The set function shows the new value at once and never rejects. It gives `true` when Bifrost
 * takes the save, even if a newer one overtakes it, and `false` when it's refused. Then the value
 * goes back, and `error` says why for the newest save. Saving on every key press is fine, as one
 * that's `too-fast` goes again by itself. Keep things that change together under one key, and don't
 * use `bifrost.storage.set` on a key a hook shows, as the hook's next save replaces it.
 *
 * Saving `null` removes the key, so the value is `initial` again. Over about 32 KiB as JSON
 * (`limits.callArgsBytes`) is `call-too-large`, so give a growing list a key for each day. Over
 * 1 MiB in all is `storage-full`. A key is 1 to 64 of `a-z`, `0-9`, `.`, `_` and `-`. The value's
 * type is `initial`'s, widened. Name it for a union or an empty array, as in
 * `useStorage<'list' | 'grid'>('view', 'list')`, and in a generic hook of your own.
 */
// A named type takes the first signature: with none named, T has nothing to infer from and stays
// never, which leaves the second. A generic hook has to name its own, as TypeScript can't match a
// widened T to T itself, and an empty array gives never[] without one.
//
// The set function gave Promise<void> in 1.7.0, so what a save gives goes by where it's used: a
// boolean, unless that place wants a Promise<void>, such as a function a module declared so, which
// still compiles. The condition keeps it a boolean where the place asks for only true, as a save
// can be refused, and it's outside the promise so an awaited one still fits a useState setter.
export function useStorage<T extends Json = never>(
  key: string,
  initial: NoInfer<T>,
): [
  T,
  // biome-ignore lint/suspicious/noConfusingVoidType: what it's for, as the comment above says
  <R extends boolean | void = boolean>(
    value: T,
  ) => [R] extends [boolean] ? Promise<boolean> : Promise<R>,
  CallState,
]
/**
 * @remarks Saves something and has it back next time. The value is `initial` while the stored one
 * loads, so check `loading` before you act on it or let anything save, as a save before then
 * replaces what's stored. The set function never rejects: it resolves to `false` when Bifrost
 * refuses the save, and `error` says why. The type is `initial`'s, widened, unless you name one.
 */
// It's a tag as TypeScript runs the docs of every overload together, and an editor shows this one
// for a call that names no type.
export function useStorage<T extends Json>(
  key: string,
  initial: T,
): [
  Widened<T>,
  // biome-ignore lint/suspicious/noConfusingVoidType: as in the first signature
  <R extends boolean | void = boolean>(
    value: Widened<T>,
  ) => [R] extends [boolean] ? Promise<boolean> : Promise<R>,
  CallState,
]
export function useStorage<T extends Json>(
  key: string,
  initial: T,
): [T, (value: T) => Promise<boolean>, CallState] {
  const subscribe = useCallback((changed: () => void) => watchStored(key, changed), [key])
  const { value, loading, error } = useSyncExternalStore(subscribe, () => storedValue(key))
  // The first initial for each key is kept, as an object literal is a new one every render, and an
  // effect that depends on the value would run each time.
  // biome-ignore lint/correctness/useExhaustiveDependencies: only a new key takes another initial
  const fallback = useMemo(() => initial, [key])
  const set = useCallback((next: T) => saveStored(key, next), [key])
  return [value === undefined ? fallback : (value as T), set, { loading, error }]
}

/**
 * Asks an AI model to do a short job on some text, such as summarise it or sort it:
 * `const { run, result, loading, error } = useModuleJob()`, then
 * `run({ prompt: 'Sum this up in one line.', input: note })` from a button. Needs `llm-jobs`.
 *
 * Nothing runs until you call `run`, and then the job waits for the user to press Refresh in the
 * panel's title bar, unless the module also has `llm-jobs-auto`. So say in the panel that it's
 * waiting for Refresh while `loading` is true. The model can't use the web, files or tools.
 *
 * Every `run` is a job of its own that counts against the user's plan and the day's cap, even when
 * a newer one takes its place, so give the button `disabled={loading}`.
 *
 * `result` is `{ text }`, or `{ json }` for a job with `json: true`, which can be any JSON value,
 * so check its shape. It stays while a newer `run` goes, and only the newest one's outcome shows.
 *
 * `run` never rejects, so a button can call it as it is, and a refusal goes in `error`.
 * `job-cap-reached` means the module has used its jobs for today and `bifrost-job-cap-reached`
 * that all modules together have, so asking again today won't help. `job-cancelled` comes after 10
 * minutes without starting, `job-timed-out` after 2 minutes of running, `job-not-json` when the
 * answer wasn't JSON, and `job-failed` when there was none. A prompt over `limits.jobPrompt` or an
 * input over `limits.jobInput` is `bad-input`. The whole call over 32 KiB as JSON, such as about
 * 16,000 Cyrillic characters or 10,900 Chinese or Japanese ones, is `call-too-large`.
 */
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

/**
 * Does something when the user presses Refresh in the panel's title bar, for as long as the
 * component is on screen: `useRefresh(() => setPage(0))`. It doesn't run when the component first
 * appears. Needs no permission.
 *
 * `useCall`, `useSlack`, `useSlackChannels` and `useSlackUser` already read again on Refresh, so
 * this is only for what they don't do. The listener from the latest render is the one that runs.
 */
export function useRefresh(listener: () => void): void {
  const current = useRef(listener)
  useLayoutEffect(() => {
    current.current = listener
  })
  useEffect(() => onSignal('refresh', () => current.current()), [])
}

/**
 * Suggests a session for the user to start, with cards they can copy from:
 * `const { request, error } = useDiscuss()`, then
 * `request('Fix the build', [{ label: 'Log', text: log }])`. Needs `discuss`.
 *
 * Bifrost shows the request, and only the user can start the session, with a prompt they write
 * themselves. The cards aren't sent with it. The module never hears what they did. For a button,
 * `DiscussButton` does the same with no code and never has to wait after a cancel.
 *
 * `request` never rejects, and a refusal goes in `error`: `discuss-open` while Bifrost is showing
 * any module's request, `discuss-too-soon` for a while after the user cancelled one of this
 * module's, which starts at 5 seconds and doubles to 5 minutes, and `bad-input` for a title that's
 * empty or over 80 units, or more than 8 cards, a label over 40 or a text that's empty or over
 * 4,000 (`limits.discussTitle` and the rest). The whole request over 32 KiB as JSON
 * (`limits.callArgsBytes`), as eight full cards are, is `call-too-large`. Hidden characters go, and
 * a line break or a tab in the title or a label becomes a space.
 */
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

/**
 * Shows the user a notification: `const notify = useNotify()`, then
 * `notify('Build finished', 'All 12 checks passed.').catch(() => {})`. Needs `notify`.
 *
 * Unlike what the other hooks hand back, `notify` rejects when Bifrost refuses it, with a
 * `BifrostCallError`, so catch it. `not-allowed` means the user hasn't allowed notifications for
 * the module, and `too-fast` that it's sent more than about 10 a minute. Call it from an effect or
 * a press, never while drawing.
 *
 * The module's name goes in front of the title, which is one line of up to 80 units, and the body
 * takes up to 300 and can have line breaks (`limits.notifyTitle` and `limits.notifyBody`). More
 * than that is `bad-input`. Hidden characters go, a tab becomes a space, and so does a line break
 * in the title. It resolves when Notifications are off in Settings too, so it can't tell you that
 * the user saw it.
 */
// It has no state to keep, so this is bifrost.notify itself.
export function useNotify(): (title: string, body?: string) => Promise<void> {
  return bifrost.notify
}
