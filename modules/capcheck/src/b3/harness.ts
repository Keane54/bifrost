// B3's private stand-in for the inventory harness C2.2 will build: it runs a module's bundle in a
// context of its own, as the host does, with the inventory a host of a given revision sends on
// __bifrostEnvironment and a __bifrostCall that answers as Heimdall would. A call the host doesn't
// have is unknown-call, an arg it doesn't take is bad-input, a module without slack-read gets
// not-allowed and a disconnected Slack slack-not-connected, each checked in that order, so
// availability, permission and connection stay three separate answers. Every call that reaches
// the host is recorded, refused or not.
import { createContext, runInContext } from 'node:vm'

import type { Model } from './emit.ts'

export interface Inventory {
  readonly schema: 1
  readonly capabilities: {
    readonly [name: string]: {
      readonly revision: number
      readonly calls: { readonly [wire: string]: readonly string[] }
    }
  }
}

// The inventory a host sends whose capabilities are at the given revisions, and at the baseline
// for any other, made from the fixture's catalogue.
export function inventoryAt(model: Model, revisions: Readonly<Record<string, number>>): Inventory {
  const capabilities: Record<string, Inventory['capabilities'][string]> = {}
  for (const { name, baseline } of model.capabilities) {
    const revision = revisions[name] ?? baseline
    const calls: Record<string, string[]> = {}
    for (const call of model.calls) {
      if (call.capability !== name || call.since > revision) continue
      calls[call.wire] = call.args.filter(arg => arg.since <= revision).map(arg => arg.name)
    }
    capabilities[name] = { revision, calls }
  }
  return { schema: 1, capabilities }
}

export interface HostOptions {
  // What the host sends: an inventory, nothing on __bifrostEnvironment, or no
  // __bifrostEnvironment at all, as a test runner of an author's own might have.
  readonly inventory: Inventory | 'none' | 'no-environment'
  // What the host itself takes, which is the inventory it sends, or the baseline's for a host
  // that sends none.
  readonly takes: Inventory
  // Whether the user allowed slack-read, true when it's left out.
  readonly slackRead?: boolean
  // Whether Slack is connected, true when it's left out.
  readonly slackConnected?: boolean
}

export interface WireCall {
  readonly name: string
  readonly args: Readonly<Record<string, unknown>>
}

export interface Running {
  // Every call that reached the host, in order.
  readonly calls: WireCall[]
  // Every batch of ops the renderer sent, in order.
  readonly sent: unknown[]
  // What the module put on globalThis.b3 for the test to drive.
  readonly module: Readonly<Record<string, (...args: never[]) => Promise<unknown> | unknown>>
}

const message = Object.freeze({
  ts: '1765101600.000100',
  user: 'U0123ABCD',
  text: 'Hello',
  threadTs: null,
  replies: 0,
  edited: false,
})
const page = Object.freeze({ messages: Object.freeze([message]), fetchedAt: null, pending: false })

function refusal(code: string): Error {
  return Object.assign(new Error(`refused: ${code}`), { code })
}

// Runs the bundle once with the host the options describe.
export function runModule(code: string, options: HostOptions): Running {
  const calls: WireCall[] = []
  const sent: unknown[] = []
  const answer = (name: string, args: Record<string, unknown>): Promise<unknown> => {
    calls.push({ name, args: { ...args } })
    const capability = Object.entries(options.takes.capabilities).find(([, entry]) =>
      Object.hasOwn(entry.calls, name),
    )
    if (capability === undefined) return Promise.reject(refusal('unknown-call'))
    const [capabilityName, entry] = capability
    const known = entry.calls[name] ?? []
    if (!Object.keys(args).every(key => known.includes(key))) {
      return Promise.reject(refusal('bad-input'))
    }
    if (capabilityName === 'slack' && options.slackRead === false) {
      return Promise.reject(refusal('not-allowed'))
    }
    if (capabilityName === 'slack' && options.slackConnected === false) {
      return Promise.reject(refusal('slack-not-connected'))
    }
    return Promise.resolve(name.startsWith('slack.') ? page : null)
  }
  const environment =
    options.inventory === 'no-environment'
      ? {}
      : {
          __bifrostEnvironment: deepFreeze({
            locale: 'en-GB',
            timeZone: 'Europe/London',
            ...(options.inventory === 'none' ? {} : { inventory: options.inventory }),
          }),
        }
  const context = createContext({
    console,
    setTimeout,
    clearTimeout,
    queueMicrotask,
    __bifrostCall: answer,
    __bifrostSend: (ops: unknown) => sent.push(ops),
    ...environment,
  })
  runInContext(code, context)
  const module = (context as { b3?: Running['module'] }).b3
  if (module === undefined) throw new Error('The module put nothing on globalThis.b3.')
  return { calls, sent, module }
}

function deepFreeze<T>(value: T): T {
  if (typeof value === 'object' && value !== null) {
    for (const each of Object.values(value)) deepFreeze(each)
    Object.freeze(value)
  }
  return value
}
