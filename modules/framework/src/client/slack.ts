// React hooks over the Slack calls, and slackText, which turns Slack's markup into the text a panel
// shows. Bifrost reads Slack on demand within a budget every Bifrost in a workspace shares, so a
// page often comes back pending first, and Bifrost sends an update signal once the read lands or
// fails. An update can be lost when the module's queue to the host is full, so useSlack also asks
// again by itself every 10 seconds while its page is pending, six times at most, and
// useSlackChannels does the same while Bifrost answers too-fast as it waits for Slack's names. A
// read that Bifrost answers with call-failed has ended, so a hook keeps what it holds with the
// error and takes no notice of a read's own updates: asking again on each would keep a failing
// Slack busy for as long as the panel stays open. useSlack asks again by itself, a minute later at
// first and then after longer and longer waits, and the others wait for Refresh. The updates
// Bifrost sends when Slack connects or goes, and when the user changes the module's channels or
// slack-read, say so, and those wake every hook, as what the module can read has changed. What a
// hook held was read under the old access, so it goes at once, before the next answer, and nothing
// asked before the change fills it in again. That's only what these hooks keep: what the module has
// made of it since is the module's. Each hook makes its call through orAbsent, so on a Bifrost that
// hasn't got the call it sends nothing and gets not-available-yet, which ends the read until
// Refresh.
import { useCallback, useEffect, useRef, useState, useSyncExternalStore } from 'react'
import type { BifrostCallError, Json, SlackChannel, SlackPage } from './calls.ts'
import { bifrost } from './calls.ts'
import type { CallState } from './hooks.ts'
import { orAbsent } from './hooks.ts'
import { failedWait, losesAccess, retries, retryWait, wasUnasked } from './refusals.ts'
import { onSignal } from './signals.ts'
import { inTurn } from './turns.ts'

// Every call rejects with a BifrostCallError, whatever went wrong.
const refusalOf = (error: unknown) => error as BifrostCallError

// A refusal that ends the read until the user asks again: call-failed when Slack failed it, or one
// asking again wouldn't change. Bifrost has already said the read ended, so an update doesn't start
// it again, while Refresh still does. An ask the host or the call cap turned down isn't one, as
// whatever was waiting for Slack still is.
const endsTheRead = (error: BifrostCallError) => !losesAccess(error) && !wasUnasked(error)

const idle = { page: null, loading: false, error: null }

// The channels an update signal names, which Bifrost sends as {slack: [ids]}.
function updatedChannels(value: Json): readonly Json[] {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return []
  const channels = value.slack
  return Array.isArray(channels) ? channels : []
}

// Whether the update says what the module can read has changed, which a hook acts on even after
// a read that ended: {slack: [ids], connection: true} when Slack connects or goes, and {slack:
// [ids], chosen: true} when the user changes the module's channels or turns slack-read off or on.
// The hook forgets what it holds first, as it can't tell an untick from a new channel, and the
// next ask may take a while or be turned away before it gets as far as an answer.
function accessChanged(value: Json): boolean {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return false
  return connectionChanged(value) || value.chosen === true
}

// Whether the update says Slack has connected or gone, which changes the answer for every channel,
// the ones it doesn't name among them.
function connectionChanged(value: Json): boolean {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return false
  return value.connection === true
}

// Whether an update is one to list the channels or look a name up again for: it names a channel, or
// it says that what the module can read has changed, which is all that counts once a read has
// ended. One that does neither is about a key a later Bifrost has added, and costs no call.
function asksAgain(value: Json, stopped: boolean): boolean {
  return accessChanged(value) || (!stopped && updatedChannels(value).length > 0)
}

// What useSlack holds, with the channel it's for, so a new channel never shows the last one's page,
// even in the render before its load starts.
type PageState = { channel: string | null; page: SlackPage | null } & CallState

/**
 * Reads a Slack channel's newest messages, newest first:
 * `const { page, loading, error, reload } = useSlack(channel, { limit: 10 })`, then
 * `page?.messages`. Needs `slack-read`, and only reads public channels the user chose for the
 * module, which `useSlackChannels` lists. A null channel reads nothing.
 *
 * `page.pending` is true while Bifrost waits its turn to read Slack, which can take minutes, and
 * `messages` can be empty until then. So don't say a channel is empty while it's pending. `limit`
 * is 1 to 50, 30 when you leave it out, and a page can hold fewer.
 *
 * A pending page fills in by itself once Bifrost has read it. After that nothing watches Slack, so
 * a new message only shows once something asks again: the user's Refresh, your `reload()` or
 * another module's read. Asking more than once a minute gets the same page back. For a thread, use
 * `useCall` with `bifrost.slack.thread` and ask again while it's pending, as `inspect guide slack`
 * shows.
 *
 * `slack-not-connected` means the user has to connect Slack in Settings > Modules,
 * `channel-not-chosen` that they haven't ticked this channel, and `channel-not-readable` that it's
 * no longer accessible. Those and `not-allowed` clear the page, as does any change to what the
 * module can read. Any other refusal keeps it. After `call-failed` it tries again by itself after a
 * minute, and then after longer waits, up to 16 minutes, so offer a retry with `reload()` too.
 *
 * A message's `text` is in Slack's own markup, so draw it through `slackText`, and its `user` is an
 * id, which `useSlackUser` gives the name for. Keep channel ids and `ts` in storage, never the
 * text.
 */
// A channel's newest messages, which load when the channel is set and again when Bifrost's update
// names it or says Slack has connected or gone, when the user presses Refresh and when reload is
// called, and while the page is pending as above. A connection's update names only the channels the
// module has in that workspace, and one that isn't there gets another answer now all the same. The
// last page stays while it reloads and through a passing refusal, but goes as soon as an update
// says what the module can read has changed, and then the hook goes on asking after a refusal that
// never reached the reader, as it does for a pending page. An access refusal clears it, as the
// module can't read the channel any more. A refusal that ends the read, such as call-failed, stops
// the updates until the next ask, which is on Refresh, reload, another channel or an update that
// says what the module can read has changed, and after call-failed once failedWait is up as well.
// too-fast and too-many-calls never reached the reader, so the asking again goes on. A null channel
// reads nothing. Only the newest ask's answer counts.
export function useSlack(
  channel: string | null,
  options: { limit?: number } = {},
): CallState & { page: SlackPage | null; reload(): void } {
  const { limit } = options
  const [state, setState] = useState<PageState>({
    channel,
    page: null,
    loading: channel !== null,
    error: null,
  })
  const ask = useRef<(() => void) | null>(null)

  useEffect(() => {
    if (channel === null) {
      ask.current = null
      setState(now => (now.channel === null ? now : { ...idle, channel }))
      return
    }
    let live = true
    let latest = 0
    let left = retries
    let timer: ReturnType<typeof setTimeout> | undefined
    // Whether the last read ended in a refusal that ends it, so an update doesn't ask again.
    let stopped = false
    // How many reads in a row Slack has failed. A pending page in between is still waiting for the
    // next one, so only a page that's been read, or somebody asking, starts the count again.
    let failed = 0
    const again = () => {
      if (left <= 0) return
      left -= 1
      timer = setTimeout(() => load(true), retryWait)
    }
    const load = (retry: boolean, changed = false) => {
      clearTimeout(timer)
      timer = undefined
      if (!retry) left = retries
      if (changed) failed = 0
      stopped = false
      const mine = ++latest
      setState(now => {
        if (now.channel !== channel || changed) return { ...idle, channel, loading: true }
        return now.loading ? now : { ...now, loading: true }
      })
      // A limit goes in only when there is one, which sends the same and keeps this file's types
      // sound with exactOptionalPropertyTypes on, as the framework's exact type tests check it.
      orAbsent(bifrost.slack.history)(channel, limit === undefined ? {} : { limit }).then(
        page => {
          if (!live || mine !== latest) return
          setState({ channel, page, loading: false, error: null })
          if (page.pending) again()
          else failed = 0
        },
        error => {
          if (!live || mine !== latest) return
          const refused = refusalOf(error)
          if (losesAccess(refused)) {
            setState({ channel, page: null, loading: false, error: refused })
            return
          }
          setState(now => ({
            channel,
            page: now.channel === channel ? now.page : null,
            loading: false,
            error: refused,
          }))
          stopped = endsTheRead(refused)
          if (!stopped) again()
          if (refused.code !== 'call-failed') return
          timer = setTimeout(() => load(false), failedWait(failed))
          failed += 1
        },
      )
    }
    const asked = () => {
      failed = 0
      load(false)
    }
    ask.current = asked
    load(false)
    const offRefresh = onSignal('refresh', asked)
    const offUpdate = onSignal('update', value => {
      const named = updatedChannels(value).includes(channel)
      const changed = accessChanged(value)
      if (connectionChanged(value) || (named && (changed || !stopped))) load(false, changed)
    })
    return () => {
      live = false
      clearTimeout(timer)
      offRefresh()
      offUpdate()
    }
  }, [channel, limit])

  const reload = useCallback(() => ask.current?.(), [])
  const current = state.channel === channel
  return {
    page: current ? state.page : null,
    loading: current ? state.loading : channel !== null,
    error: current ? state.error : null,
    reload,
  }
}

/**
 * Lists the Slack channels the user chose for the module, each `{ id, name }` with no `#`, for a
 * channel picker: `const { channels, loading, error, reload } = useSlackChannels()`. Needs
 * `slack-read`.
 *
 * The module can't choose or add one. The user does, with "Choose channels..." in Settings >
 * Modules, so point them there when `channels` is empty and `loading` is false with no `error`.
 *
 * It empties and reads again when the user changes the channels and when Slack connects or goes,
 * and it reads again on Refresh or your `reload()`. `slack-not-connected` and `not-allowed` empty
 * the list, and any other refusal keeps it.
 */
// The channels the user chose for the module, which load at first, again on every update that
// names a channel, as Bifrost sends one when the user changes them, and on the user's Refresh. An
// access refusal clears them, as does an update that says what the module can read has changed,
// before the next answer comes, and a passing refusal keeps them. too-fast and too-many-calls never
// reached the reader, and Bifrost answers too-fast while it waits its turn for the channels'
// names, which sends no update, so the list asks again by itself after 10 seconds, six times at
// most. One that ends the read, such as call-failed, keeps them with the error and stops the
// updates asking again until Refresh or an update that says what the module can read has
// changed, as for useSlack. Only the newest ask's answer counts.
export function useSlackChannels(): CallState & {
  channels: readonly SlackChannel[]
  reload(): void
} {
  const [state, setState] = useState<{ channels: readonly SlackChannel[] } & CallState>({
    channels: [],
    loading: true,
    error: null,
  })
  const ask = useRef<(() => void) | null>(null)

  useEffect(() => {
    let live = true
    let latest = 0
    let left = retries
    let timer: ReturnType<typeof setTimeout> | undefined
    let stopped = false
    const load = (retry: boolean, changed = false) => {
      clearTimeout(timer)
      timer = undefined
      if (!retry) left = retries
      stopped = false
      const mine = ++latest
      setState(now => {
        if (changed) return { channels: [], loading: true, error: null }
        return now.loading ? now : { ...now, loading: true }
      })
      orAbsent(bifrost.slack.channels)().then(
        channels => {
          if (live && mine === latest) setState({ channels, loading: false, error: null })
        },
        error => {
          if (!live || mine !== latest) return
          const refused = refusalOf(error)
          stopped = endsTheRead(refused)
          setState(now => ({
            channels: losesAccess(refused) ? [] : now.channels,
            loading: false,
            error: refused,
          }))
          if (wasUnasked(refused) && left > 0) {
            left -= 1
            timer = setTimeout(() => load(true), retryWait)
          }
        },
      )
    }
    ask.current = () => load(false)
    load(false)
    const offRefresh = onSignal('refresh', () => load(false))
    const offUpdate = onSignal('update', value => {
      if (asksAgain(value, stopped)) load(false, accessChanged(value))
    })
    return () => {
      live = false
      ask.current = null
      clearTimeout(timer)
      offRefresh()
      offUpdate()
    }
  }, [])

  const reload = useCallback(() => ask.current?.(), [])
  return { ...state, reload }
}

// How a lookup went: named, or ended by a refusal that only Refresh gets past, or open when Bifrost
// couldn't tell yet or never asked, so it's worth asking again.
type Lookup = 'named' | 'ended' | 'open'

// Names already looked up and the lookups on their way, shared by every useSlackUser in the module,
// so a page of 30 messages from three people makes three calls rather than 30. A name that isn't
// found isn't kept, so a later lookup asks again.
const knownNames = new Map<string, string>()
const lookups = new Map<string, Promise<Lookup>>()

// How many times what the module can read has changed. An id means nobody in particular in another
// workspace, and somebody the module may not ask about once a channel has gone, so every name goes
// each time, and a lookup from before keeps nothing it brings back.
let access = 0

// Every useSlackUser that's drawn, which draws again when a name comes or they all go.
const nameListeners = new Set<() => void>()
function subscribeToNames(listener: () => void): () => void {
  nameListeners.add(listener)
  return () => {
    nameListeners.delete(listener)
  }
}
function namesChanged() {
  for (const listener of [...nameListeners]) listener()
}

// Listens from the first lookup on, so it's ahead of every useSlackUser's own listener, and by the
// time those ask again the old names have gone. There's nothing to forget before that.
let listening = false
function forgetNamesOnChange() {
  if (listening) return
  listening = true
  onSignal('update', value => {
    if (!accessChanged(value)) return
    access += 1
    knownNames.clear()
    lookups.clear()
    namesChanged()
  })
}

// A lookup can wait several seconds while Bifrost reads Slack, and the host lets a module have 32
// calls waiting at once, so no more than four lookups go at a time, leaving room for the rest. One
// from before a change that's still out keeps its place, as the host is still working on it.
const lookUpInTurn = inTurn(4)

// A fresh lookup asks for a name that's known as well, which goes on showing until the answer.
async function nameOf(id: string, fresh = false): Promise<Lookup> {
  forgetNamesOnChange()
  if (knownNames.has(id) && !fresh) return 'named'
  const shared = lookups.get(id)
  if (shared !== undefined) return shared
  const lookup = lookUp(id).finally(() => {
    // After a change the one that's there now is somebody else's.
    if (lookups.get(id) === lookup) lookups.delete(id)
  })
  lookups.set(id, lookup)
  return lookup
}

function lookUp(id: string): Promise<Lookup> {
  const mine = access
  return lookUpInTurn(async () => {
    // Whoever still wants the name has asked again since the change.
    if (mine !== access) return 'open'
    try {
      const user = await orAbsent(bifrost.slack.user)(id)
      if (user === null || mine !== access) return 'open'
      knownNames.set(id, user.name)
      namesChanged()
      return 'named'
    } catch (error) {
      return endsTheRead(refusalOf(error)) ? 'ended' : 'open'
    }
  })
}

/**
 * Turns a Slack user's id, such as a message's `user`, into their name:
 * `const name = useSlackUser(message.user) ?? 'Someone'`. Needs `slack-read`.
 *
 * It's null while it loads, for a null id, when Bifrost can't tell and when the call is refused, so
 * always have something to show instead. It only knows people who wrote or were mentioned in a
 * channel the user chose, and it forgets every name and asks again when the user changes those or
 * Slack connects or goes.
 *
 * It's a hook, so give each message a component of its own rather than call it in a loop. Every
 * component that asks for the same person shares one call. Don't keep the name in storage.
 */
// The name of the user with this id, such as a message's author, or null while it loads, when
// Bifrost doesn't know it or the lookup is refused. Bifrost only names someone who wrote or was
// mentioned in one of the module's channels. A name that hasn't come is asked for again by itself
// after 10 seconds, six times at most, and on Refresh and Bifrost's update, as a lookup can give
// null while Bifrost waits its turn to read Slack. After a refusal that ends it, such as
// call-failed, it's only on Refresh or an update that says what the module can read has changed.
// That one takes every name away first, so a name that's known is asked for again as well, as it
// is on Refresh, since people change theirs.
export function useSlackUser(id: string | null): string | null {
  useEffect(() => {
    if (id === null) return
    let latest = 0
    let left = retries
    let timer: ReturnType<typeof setTimeout> | undefined
    let stopped = false
    const look = (fresh = false) => {
      clearTimeout(timer)
      stopped = false
      const mine = ++latest
      void nameOf(id, fresh).then(outcome => {
        if (mine !== latest) return
        stopped = outcome === 'ended'
        if (outcome !== 'open' || knownNames.has(id) || left <= 0) return
        left -= 1
        timer = setTimeout(() => look(), retryWait)
      })
    }
    const lookAfresh = (fresh: boolean) => {
      left = retries
      look(fresh)
    }
    look()
    const offRefresh = onSignal('refresh', () => lookAfresh(true))
    const offUpdate = onSignal('update', value => {
      if (asksAgain(value, stopped)) lookAfresh(false)
    })
    return () => {
      latest += 1
      clearTimeout(timer)
      offRefresh()
      offUpdate()
    }
  }, [id])

  const known = () => (id === null ? null : (knownNames.get(id) ?? null))
  return useSyncExternalStore(subscribeToNames, known)
}

/**
 * Turns the text of a Slack message into plain text to draw:
 * `<Text>{slackText(message.text, { [id]: name })}</Text>`. A message's text is in Slack's
 * markup, which shows as `<@U0123ABCD>` and `&amp;` if you draw it as it is.
 *
 * `names` maps user and channel ids to names, from `useSlackUser` and `useSlackChannels`. Someone
 * it hasn't got shows as `@someone`, and a link shows as its label. It makes no calls.
 */
// Slack's markup as plain text: <@U…> as @ and the person's name from names, or @someone when
// names hasn't got it, <#C…|name> as #name, <!here> as @here, <url|label> as its label and <url>
// as the url, with &amp;, &lt; and &gt; turned back into &, < and >. names maps user and channel
// ids to names, such as the ones useSlackUser and useSlackChannels give.
export function slackText(text: string, names: Readonly<Record<string, string>> = {}): string {
  const named = (id: string) => (Object.hasOwn(names, id) ? names[id] : undefined)
  return text.replace(/<([^<>]*)>|&(amp|lt|gt);/g, (_, inside?: string, entity = '') => {
    if (inside === undefined) return escapes[entity] ?? ''
    const bar = inside.indexOf('|')
    const target = bar < 0 ? inside : inside.slice(0, bar)
    const label = bar < 0 ? '' : unescapeSlack(inside.slice(bar + 1))
    if (target.startsWith('@')) return `@${named(target.slice(1)) ?? (label || 'someone')}`
    if (target.startsWith('#')) {
      const id = target.slice(1)
      return `#${named(id) ?? (label || id)}`
    }
    if (target.startsWith('!')) return label || `@${target.slice(1).split('^')[0]}`
    return label || unescapeSlack(target)
  })
}

const escapes: Readonly<Record<string, string>> = { amp: '&', lt: '<', gt: '>' }

// Turns Slack's three escapes back into their characters in one pass, so &amp;lt; becomes &lt;.
function unescapeSlack(text: string): string {
  return text.replace(/&(amp|lt|gt);/g, (_, entity: string) => escapes[entity] ?? '')
}
