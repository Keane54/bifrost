// Holds what a test's answer gives to what Bifrost could, so a made-up field or state fails the
// test rather than passing for a real one. The generated readers decide, the same ones a sample is
// read with, and what the module gets is what they read, with names and text cleaned and cut as
// Bifrost's are. A Slack page and a user have no reader of their own, as the sample file holds
// neither, so the few fields round what the readers do read are checked here.
import type { Json } from '../client/calls.ts'
import type { ServiceStatus, Session, Usage } from '../client/generated/bifrost-data.ts'
import { refusalCodes } from '../client/generated/index.ts'
import type { SlackChannel, SlackPage, SlackUser } from '../client/generated/slack.ts'
import { fittedSessions } from './fit.ts'
import { checkBifrostDataSample } from './generated/bifrost-data.ts'
import type { ParsedCall } from './generated/index.ts'
import { checkSlackSample, slackFormats } from './generated/slack.ts'
import type { AnswerHost } from './inventory.ts'

type Fields = Record<string, unknown>
// Reads a value as Bifrost gives it, or gives null for one it never would.
type Read = (value: unknown) => { readonly value: unknown } | null

const isObject = (value: unknown): value is Fields =>
  typeof value === 'object' && value !== null && !Array.isArray(value)

// An answer of each shape that's right, for finding what's wrong with one that isn't. The readers
// say whether an answer will do but not always where it won't, so each part of it is tried in place
// of the same part of one of these.
const session: Session = { name: '', state: 'idle', folder: '', branch: null }
const usage: Usage = {
  source: 'account',
  updatedAt: 0,
  fiveHour: { usedPercent: 0, resetsAt: null },
  sevenDay: { usedPercent: 0, resetsAt: null },
}
const service: ServiceStatus = {
  id: '',
  name: '',
  level: 'none',
  since: null,
  checkedAt: null,
  incidents: [{ name: '', impact: 'none', status: '', startedAt: null }],
}
const channel: SlackChannel = { id: 'C00000000', name: 'a' }
const user: SlackUser = { id: 'U00000000', name: 'a' }
const page: SlackPage = {
  fetchedAt: null,
  messages: [
    {
      ts: '0000000000.000000',
      user: null,
      text: '',
      threadTs: null,
      replies: 0,
      edited: false,
    },
  ],
  pending: false,
}

// The values of each list a later Bifrost can add to, by the call and the field that hold one. The
// readers take any text there, as Bifrost and a sample may be newer than this SDK, and only the
// types have the values, so they're written out here and a test holds them to the specs.
export const openValues = {
  'sessions.list': ['state', ['working', 'needs-you', 'error', 'idle', 'parked']],
  'usage.get': ['source', ['account', 'session']],
} as const satisfies Readonly<Record<string, readonly [string, readonly string[]]>>

// The page with its messages as Bifrost reads them, whichever of the two calls asked.
function readPage(value: unknown, revision?: number): ReturnType<Read> {
  if (!isObject(value)) return null
  const { fetchedAt, messages, pending, ...rest } = value
  const isTime = Number.isSafeInteger(fetchedAt) && Number(fetchedAt) >= 0
  if (Object.keys(rest).length > 0 || !(fetchedAt === null || isTime)) return null
  if (typeof pending !== 'boolean') return null
  const read = checkSlackSample('slack.history', { [channel.id]: messages }, revision)
  if (read === null) return null
  return { value: { fetchedAt, messages: (read.value as Fields)[channel.id], pending } }
}

function readUser(value: unknown, revision?: number): ReturnType<Read> {
  if (value === null) return { value }
  if (!isObject(value)) return null
  const { id, name, ...rest } = value
  if (Object.keys(rest).length > 0 || !slackFormats.isUser(id)) return null
  const read = checkSlackSample('slack.user', { [id]: name }, revision)
  return read === null ? null : { value: { id, name: (read.value as Fields)[id] } }
}

// How to read a call's answer, and one that's right to compare it with.
function shapeOf(call: ParsedCall, host: AnswerHost): { read: Read; right: unknown } | null {
  const data = host.revision('bifrost-data')
  const slack = host.revision('slack')
  switch (call.name) {
    // Whatever the module stored, and nothing back at all from the ones that only do something.
    case 'storage.get':
    case 'storage.set':
    case 'notify':
    case 'discuss.request':
      return null
    case 'sessions.list':
      return { read: value => checkBifrostDataSample(call.name, value, data), right: [session] }
    case 'usage.get':
      return { read: value => checkBifrostDataSample(call.name, value, data), right: usage }
    case 'serviceStatus.get':
      return { read: value => checkBifrostDataSample(call.name, value, data), right: [service] }
    case 'slack.channels':
      return { read: value => checkSlackSample(call.name, value, slack), right: [channel] }
    case 'slack.history':
    case 'slack.thread':
      return { read: value => readPage(value, slack), right: page }
    case 'slack.user':
      return { read: value => readUser(value, slack), right: user }
    case 'llm.job': {
      const kind = call.json ? 'json' : 'text'
      const read: Read = value => {
        if (!isObject(value) || Object.keys(value).join() !== kind) return null
        return call.json || typeof value.text === 'string' ? { value } : null
      }
      return { read, right: { [kind]: '' } }
    }
  }
}

// The answer to a call as the module gets it from the Bifrost given. It throws for one Bifrost
// could never give, naming the call and the part at fault. later is the values an open list may
// hold here that this SDK doesn't know.
export function checkedAnswer(
  call: ParsedCall,
  answer: Json,
  host: AnswerHost,
  later: readonly string[],
): Json {
  const shape = shapeOf(call, host)
  if (shape === null) return call.name === 'storage.get' ? answer : null
  const { read, right } = shape
  const found = read(answer)
  if (found === null) throw wrong(call.name, faultIn(answer, right, read, ''))
  if (call.name === 'sessions.list' || call.name === 'usage.get') {
    const [field, values] = openValues[call.name]
    const list = call.name === 'sessions.list'
    const items = (list ? found.value : found.value === null ? [] : [found.value]) as Fields[]
    for (const [index, item] of items.entries()) {
      const value = String(item[field])
      if (([...values, ...later] as string[]).includes(value)) continue
      const why =
        `${at(list ? `[${index}]` : '', field)} can't be ${shown(value)}. The values are ` +
        `${listed(values)}. To try one a later Bifrost may add, name it in laterValues.`
      throw wrong(call.name, why)
    }
  }
  if (call.name === 'sessions.list') return fittedSessions(found.value as Json[])
  return found.value as Json
}

// Throws when the code an answer refused a call with isn't one Bifrost gives, unless the test says
// it's a later one.
export function checkRefusal(name: string, code: string, later: readonly string[]) {
  if ((refusalCodes as readonly string[]).includes(code) || later.includes(code)) return
  throw new Error(
    `The test's answer to ${name} refused it with ${shown(code)}, which isn't a code Bifrost ` +
      'gives. refusalTexts has the ones it does. To try one a later Bifrost may add, name it in ' +
      'laterValues.',
  )
}

const wrong = (name: string, why: string) =>
  new Error(`The test's answer to ${name} isn't one Bifrost could give: ${why}`)

const at = (path: string, key: string) => (path === '' ? key : `${path}.${key}`)

// The start of the value as JSON, so a long one doesn't bury what's wrong with it.
function shown(value: unknown): string {
  const json = JSON.stringify(value) ?? String(value)
  return json.length > 50 ? `${json.slice(0, 49)}\u{2026}` : json
}

export const listed = (names: readonly string[]) =>
  names.length === 1 ? names[0] : `${names.slice(0, -1).join(', ')} and ${names.at(-1)}`

// What's wrong with a value read turns down, and where, found by reading each of its parts in place
// of the right one's.
function faultIn(value: unknown, right: unknown, read: Read, path: string): string {
  const it = path === '' ? 'it' : path
  if (Array.isArray(right)) {
    if (!Array.isArray(value)) return `${it} has to be a list, not ${shown(value)}.`
    for (const [index, item] of value.entries()) {
      const one: Read = each => read([each])
      if (one(item) === null) return faultIn(item, right[0], one, `${path}[${index}]`)
    }
    return `${it} has too many items, or two that are the same.`
  }
  if (!isObject(right)) return `${it} can't be ${shown(value)}.`
  if (!isObject(value)) return `${it} has to be an object, not ${shown(value)}.`
  const keys = Object.keys(right)
  const fields =
    keys.length === 1 ? `The only field is ${keys[0]}` : `The fields are ${listed(keys)}`
  for (const key of Object.keys(value)) {
    if (keys.includes(key) || read({ ...right, [key]: value[key] }) !== null) continue
    return `${at(path, key)} isn't a field. ${fields}.`
  }
  for (const key of keys) {
    if (!Object.hasOwn(value, key)) return `${at(path, key)} is missing.`
    const one: Read = each => read({ ...right, [key]: each })
    if (one(value[key]) === null) return faultIn(value[key], right[key], one, at(path, key))
  }
  return `${it} can't be ${shown(value)}.`
}
