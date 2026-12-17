// The harness for testing a module without Bifrost. runModule runs a module's bundle as Bifrost's
// module host does, in a node:vm context with only the host's globals, and checks every batch it
// sends the way Heimdall does, so a test sees what Bifrost would show and hears about anything
// Bifrost would refuse. sampleAnswers answers its calls from its sample data, replay plays raw
// batches into a tree, and BatchChecker checks raw ops against Heimdall's rules.
//
// A few things differ from Bifrost. The clock's local time is the test process's own, as one Node
// process has one time zone, so timeZone only reaches __bifrostEnvironment. A promise the module
// rejects and never handles fails the test, where Bifrost would only drop it, so a module should
// catch what its calls can refuse, as the hooks do. Bifrost's caps on how fast a module calls and
// changes its panels aren't kept here, and nor is a text field's maxLength when a test edits it.
// A call whose permission the manifest doesn't ask for is turned down with not-allowed before
// anything answers it, as Bifrost does with sample data or without.
import vm from 'node:vm'

import { maxWireID } from '../blocks/schema.ts'
import type { BlockType } from '../blocks/schema.ts'
import type { Json } from '../client/calls.ts'
import type { SignalName } from '../client/signals.ts'
import type { Op } from '../renderer/tree.ts'
import { channelOf, parseCall } from './call-args.ts'
import { BatchChecker } from './check-batch.ts'
import { checkCall, isWellFormed, prelude } from './host.ts'
import { replay } from './replay.ts'
import type { Shown, ShownNode } from './replay.ts'
import { permissionFor, refusalTexts, sampleAnswers } from './sample.ts'
import type { Answer, AnswerContext } from './sample.ts'

export { BatchChecker } from './check-batch.ts'
export { replay } from './replay.ts'
export type { Shown, ShownNode } from './replay.ts'
export { refusalTexts, sampleAnswers } from './sample.ts'
export type { Answer, AnswerContext } from './sample.ts'
export type { Json } from '../client/calls.ts'
export type { SignalName } from '../client/signals.ts'
export type { Op } from '../renderer/tree.ts'

export interface RunOptions {
  // The module's bifrost-module.json as JSON.parse gives it. Only its panel ids and the ids of
  // the permissions it asks for are read.
  manifest: unknown
  // Bifrost's side of the module's calls, sampleAnswers of an empty sample when left out.
  answer?: Answer
  // The panels Bifrost has open, every one in the manifest when left out. They go to the module
  // in the manifest's order, as Bifrost sends them.
  openPanels?: readonly string[]
  // What __bifrostEnvironment holds, en-GB and UTC when left out.
  locale?: string
  timeZone?: string
  // The inventory __bifrostEnvironment holds, in the shape Bifrost's code line carries it. Left
  // out, the module gets none, as a Bifrost from before the inventory gave none.
  inventory?: Json
  // The Slack channels the user chose for the module, by their ids. A Slack call for any other is
  // turned down with channel-not-chosen before the answer hears it, as Bifrost does, and the
  // sample answers list only these. Left out, the sample answers take the channels their
  // sample's slack.channels lists, as Bifrost's sample mode does, and an answer of the test's own
  // hears every channel.
  slackChannels?: readonly string[]
}

export interface ModuleRun {
  // Every batch the module sent, as the host sent it on.
  readonly batches: readonly Op[][]
  // Every call that got past the host's caps to Bifrost, in the order the module made them.
  readonly calls: readonly { name: string; args: Json }[]
  // The module's console lines, the lines an answer logs, and a line for each error the module
  // didn't catch, which Bifrost logs as Uncaught.
  readonly logs: readonly string[]
  // Why Heimdall would refuse a batch, in plain words. Bifrost pauses a module at its first
  // refused batch, so the run stops there too: later batches aren't checked, the tree stays as it
  // was, and press, edit and signal throw.
  readonly refusals: readonly string[]
  // What Bifrost shows: the Panels at the root and everything in them, with hidden nodes left out.
  tree(): Shown[]
  // The first block of the type on screen, in the order a reader goes down the tree, whose text or
  // any text prop holds match. It throws when there isn't one.
  find(type: BlockType, match?: string): ShownNode
  // Calls one of a node's handlers as Bifrost does when it's used, with value, which is null for
  // a Button's press. It throws when the node isn't on screen, hasn't got that handler or is
  // disabled, as nothing would reach the module then.
  press(node: ShownNode, prop?: string, value?: Json): void
  // Types the text into a TextField, which sends it to onChange with the field's next seq.
  edit(field: ShownNode, text: string): void
  // Sends one of Bifrost's signals, such as refresh or panels.
  signal(name: SignalName, value: Json): void
  // Waits until the module has had 20 ms with nothing to do: no batch, call, result or log. An
  // answer that's still running doesn't hold it up, so one that never comes can stand for a call
  // that's still waiting. It throws if the module is still busy after 5 seconds.
  settle(): Promise<void>
}

// The four hooks the prelude gives back, which the host calls into the module with.
interface Hooks {
  fire(id: number): void
  event(handler: number, json: string, seq?: number): void
  signal(name: string, json: string): void
  result(id: number, json: string): void
}

const isObject = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value)

// Runs the module's bundled code, then sends the panels signal straight after it, as Bifrost
// does, and gives back the run to look at and use.
export function runModule(code: string, options: RunOptions): ModuleRun {
  const panels = panelsOf(options.manifest)
  const permissions = permissionsOf(options.manifest)
  const open = openOf(panels, options.openPanels)
  const answer = options.answer ?? sampleAnswers({ version: 1 })
  const checker = new BatchChecker(panels)
  const batches: Op[][] = []
  // The batches Heimdall took, which are what it shows.
  const taken: Op[][] = []
  const calls: { name: string; args: Json }[] = []
  const logs: string[] = []
  const refusals: string[] = []
  let paused: string | null = null
  // The ids of the calls still waiting on a result, the last id given and each field's last seq.
  const waiting = new Set<number>()
  let lastCall = 0
  const seqs = new Map<number, number>()
  // Goes up with each batch, call, result and log, so settle can tell when the module is quiet.
  let activity = 0

  const log = (text: string) => {
    logs.push(text)
    activity += 1
  }
  const chosen = options.slackChannels === undefined ? undefined : [...options.slackChannels]
  const context: AnswerContext = chosen === undefined ? { log } : { log, slackChannels: chosen }

  // Whatever the module throws back into the host is logged, as the host's exception handler does.
  const deliver = (run: () => void) => {
    try {
      run()
    } catch (error) {
      log(`Uncaught ${String(error)}`)
    }
  }

  // The host's native hooks, which the prelude takes as arguments. A module's timers never keep
  // the test process running.
  const startTimer = (id: number, delay: number) => {
    setTimeout(() => deliver(() => hooks.fire(id)), delay).unref()
  }
  const sendBatch = (json: string): boolean => {
    let ops: unknown
    try {
      ops = JSON.parse(json)
    } catch {
      return false
    }
    if (!Array.isArray(ops) || !isWellFormed(ops)) return false
    batches.push(ops)
    activity += 1
    if (paused === null) {
      const lines = checker.check(ops)
      if (lines.length === 0) taken.push(ops)
      refusals.push(...lines)
      paused = lines[0] ?? null
    }
    return true
  }
  const sendCall = (name: string, json: string): number => {
    const checked = checkCall(name, json, waiting.size)
    if ('refusal' in checked) return checked.refusal
    // Ids stay within the protocol's whole numbers, as the host's do.
    lastCall = lastCall === maxWireID ? 1 : lastCall + 1
    const id = lastCall
    const args = checked.args as Json
    waiting.add(id)
    calls.push({ name, args: structuredClone(args) })
    activity += 1
    void answerCall(id, name, args)
    return id
  }

  // A result never comes back before the call has returned, as it has two processes to cross in
  // Bifrost. A call Bifrost's router would turn down is turned down before the answer sees it, in
  // the router's order: a name it doesn't know, then a permission the manifest doesn't ask for,
  // then args in the wrong shape, then a Slack channel the run doesn't name as chosen. An answer
  // that throws without a code turns the call down as call-failed, with what it threw as the
  // message, and one that can't be sent as JSON is bad-answer.
  const answerCall = async (id: number, name: string, args: Json) => {
    await new Promise(resolve => setImmediate(resolve))
    let outcome: object
    const parsed = parseCall(name, args)
    const needs = permissionFor(name)
    const channel = typeof parsed === 'string' ? null : channelOf(parsed)
    const refused =
      parsed === 'unknown-call'
        ? 'unknown-call'
        : needs !== null && !permissions.includes(needs)
          ? 'not-allowed'
          : parsed === 'bad-input'
            ? 'bad-input'
            : channel !== null && chosen !== undefined && !chosen.includes(channel)
              ? 'channel-not-chosen'
              : null
    if (refused !== null) {
      outcome = { error: { code: refused, message: refusalTexts[refused] } }
    } else {
      try {
        outcome = { value: (await answer(name, args, context)) ?? null }
      } catch (error) {
        outcome = { error: refusalOf(error) }
      }
    }
    let json: string
    try {
      json = JSON.stringify(outcome)
    } catch {
      const message = "The answer to this call couldn't be sent to the module."
      json = JSON.stringify({ error: { code: 'bad-answer', message } })
    }
    waiting.delete(id)
    activity += 1
    deliver(() => hooks.result(id, json))
  }

  // node:vm keeps the module apart from Node's globals, but it isn't a sandbox, so it's for testing
  // a module, never for running code you don't trust. V8 gives a new context WebAssembly,
  // SharedArrayBuffer and Atomics. The host turns WebAssembly off, as the check app proves, and a
  // module has no worker to share memory with, so all three go before the prelude runs, and a
  // module that leans on one fails here first.
  const sandbox = vm.createContext({}, { name: 'module' })
  vm.runInContext(
    'delete globalThis.WebAssembly; delete globalThis.SharedArrayBuffer; delete globalThis.Atomics',
    sandbox,
  )
  const start = vm.runInContext(prelude, sandbox, { filename: 'bifrost-prelude.js' }) as (
    ...natives: unknown[]
  ) => Hooks
  const environment = [options.locale ?? 'en-GB', options.timeZone ?? 'UTC']
  if (options.inventory !== undefined) environment.push(JSON.stringify(options.inventory))
  const hooks = start(startTimer, sendBatch, log, sendCall, ...environment)
  deliver(() => vm.runInContext(code, sandbox, { filename: 'module.js' }))
  deliver(() => hooks.signal('panels', JSON.stringify(open)))

  const tree = () => replay(taken)
  const running = () => {
    if (paused !== null) {
      throw new Error(`The module is paused, as Bifrost refused one of its batches: ${paused}`)
    }
  }
  // The node as it's on screen now, as the one a test holds can be from an earlier tree.
  const onScreen = (node: ShownNode): ShownNode => {
    const found = first(tree(), each => each.id === node.id)
    if (found === null) throw new Error(`${node.type} node ${node.id} isn't on screen`)
    return found
  }
  const handlerOf = (node: ShownNode, prop: string): number => {
    const value = node.props[prop]
    const handler = isObject(value) ? value.$fn : undefined
    if (typeof handler !== 'number') {
      throw new Error(`${node.type} node ${node.id} has no ${prop} handler`)
    }
    if (node.props.disabled === true) {
      throw new Error(`${node.type} node ${node.id} is disabled, so it can't be used`)
    }
    return handler
  }

  return {
    batches,
    calls,
    logs,
    refusals,
    tree,
    find(type, match) {
      const wanted = (node: ShownNode) =>
        node.type === type && (match === undefined || holds(node, match))
      const found = first(tree(), wanted)
      if (found !== null) return found
      const holding = match === undefined ? '' : ` holding ${JSON.stringify(match)}`
      throw new Error(`There's no ${type}${holding} on screen`)
    },
    press(node, prop = 'onPress', value = null) {
      running()
      const handler = handlerOf(onScreen(node), prop)
      deliver(() => hooks.event(handler, JSON.stringify(value)))
    },
    // The text goes as it is, where Bifrost would cut it to the field's maxLength first, so a test
    // that types past it sees more than a user could.
    edit(field, text) {
      running()
      const now = onScreen(field)
      if (now.type !== 'TextField') throw new Error(`${now.type} node ${now.id} isn't a TextField`)
      const handler = handlerOf(now, 'onChange')
      const seq = (seqs.get(now.id) ?? 0) + 1
      seqs.set(now.id, seq)
      deliver(() => hooks.event(handler, JSON.stringify(text), seq))
    },
    signal(name, value) {
      running()
      deliver(() => hooks.signal(name, JSON.stringify(value)))
    },
    async settle() {
      const end = performance.now() + 5_000
      for (;;) {
        const before = activity
        await new Promise(resolve => setTimeout(resolve, 20))
        if (activity === before) return
        if (performance.now() > end) {
          throw new Error('The module was still busy after 5 seconds, so settle stopped waiting')
        }
      }
    },
  }
}

// The ids of the manifest's panels, in its order. The build checks the rest of the manifest.
function panelsOf(manifest: unknown): string[] {
  const panels = isObject(manifest) ? manifest.panels : undefined
  if (!Array.isArray(panels)) {
    throw new Error("The manifest has no panels list, so runModule can't tell what to open")
  }
  return panels.map((panel: unknown, index) => {
    const id = isObject(panel) ? panel.id : undefined
    if (typeof id !== 'string') throw new Error(`The manifest's panels[${index}] has no id`)
    return id
  })
}

// The ids of the permissions the manifest asks for. An entry without a string id asks for nothing,
// and the build checks the rest.
function permissionsOf(manifest: unknown): string[] {
  const list = isObject(manifest) ? manifest.permissions : undefined
  if (!Array.isArray(list)) return []
  return list.flatMap((entry: unknown) => {
    const id = isObject(entry) ? entry.id : undefined
    return typeof id === 'string' ? [id] : []
  })
}

function openOf(panels: readonly string[], open: readonly string[] | undefined): string[] {
  if (open === undefined) return [...panels]
  for (const id of open) {
    if (!panels.includes(id)) {
      throw new Error(`openPanels names ${JSON.stringify(id)}, which the manifest doesn't have`)
    }
  }
  return panels.filter(id => open.includes(id))
}

// What a refusal sends back to the module: the code and message of what the answer threw.
function refusalOf(error: unknown): { code: string; message: string } {
  const fields: Record<string, unknown> = isObject(error) ? error : {}
  const { code, message } = fields
  if (typeof code === 'string') return { code, message: typeof message === 'string' ? message : '' }
  return { code: 'call-failed', message: error instanceof Error ? error.message : String(error) }
}

// The first node of the tree, going down it in order, that matches.
function first(shown: readonly Shown[], matches: (node: ShownNode) => boolean): ShownNode | null {
  for (const item of shown) {
    if (typeof item === 'string') continue
    if (matches(item)) return item
    const below = first(item.children, matches)
    if (below !== null) return below
  }
  return null
}

// True when a text prop of the node, or the text under it, holds match.
function holds(node: ShownNode, match: string): boolean {
  const inProp = (value: Json) => typeof value === 'string' && value.includes(match)
  return Object.values(node.props).some(inProp) || textOf(node.children).includes(match)
}

function textOf(shown: readonly Shown[]): string {
  return shown.map(item => (typeof item === 'string' ? item : textOf(item.children))).join('')
}
