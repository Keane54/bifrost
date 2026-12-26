// The harness for testing a module without Bifrost. runModule runs a module's bundle as Bifrost's
// module host does, in a node:vm context with only the host's globals, and checks every batch it
// sends the way Heimdall does, so a test sees what Bifrost would show and hears about anything
// Bifrost would refuse. openModule does that for the module in a folder in one line. sampleAnswers
// answers its calls from its sample data, replay plays raw batches into a tree, and BatchChecker
// checks raw ops against Heimdall's rules.
//
// A few things differ from Bifrost. The clock's local time is the test process's own, as one Node
// process has one time zone, so timeZone only reaches __bifrostEnvironment. A promise the module
// rejects and never handles fails the test, where Bifrost would only drop it, so a module should
// catch what its calls can refuse, as the hooks do. Bifrost's caps on how fast a module calls and
// changes its panels aren't kept here, and nor is a text field's maxLength when a test edits it.
// A call whose permission the module doesn't have is turned down with not-allowed before anything
// answers it, as Bifrost does with sample data or without. The run plays a user who allows every
// permission the manifest asks for, optional or not, apart from the ones it names as denied.
//
// A run starts with its panels open and ends when the last of them closes, as Bifrost only runs a
// module while one of its panels is open.
//
// A run plays one Bifrost, by the host inventory its code line hands the module: the framework's
// own unless the test names another, such as an older one from inventoryAt. It answers only the
// calls that inventory lists and holds the module's requires, and the permissions it needs, to it
// before any code runs, as Heimdall does.
import vm from 'node:vm'
import type { BlockType } from '../blocks/schema.ts'
import { maxWireID } from '../blocks/schema.ts'
import type { PermissionId, RequestedPermission } from '../build/manifest.ts'
import { checkPermissions, checkRequires, ManifestError } from '../build/manifest.ts'
import type { Json } from '../client/calls.ts'
import type { CatalogueInventory } from '../client/generated/catalogue.ts'
import type { SignalName } from '../client/signals.ts'
import type { Op } from '../renderer/tree.ts'
import { channelOf, readCall } from './call-args.ts'
import { checkedAnswer, checkRefusal } from './check-answer.ts'
import { BatchChecker, undefinedBlock } from './check-batch.ts'
import {
  datePrelude,
  losePatience,
  pause,
  RunClock,
  refuseFakeTimers,
  startWaiting,
  turn,
} from './clock.ts'
import { hostInventory } from './generated/index.ts'
import { checkCall, isUsableLocale, isWellFormed, prelude } from './host.ts'
import type { PlayedHost } from './inventory.ts'
import {
  answerHost,
  incompatibleLine,
  neverSent,
  playedHost,
  unknownTo,
  unmetOf,
} from './inventory.ts'
import type { Shown, ShownNode } from './replay.ts'
import { replay } from './replay.ts'
import type { Answer, AnswerContext } from './sample.ts'
import { permissionFor, refusalTexts, sampleAnswers } from './sample.ts'
import { mayRead } from './samples/slack.ts'

export type { Json } from '../client/calls.ts'
export type { SignalName } from '../client/signals.ts'
export type { Op } from '../renderer/tree.ts'
export { BatchChecker } from './check-batch.ts'
export type { AnswerHost } from './inventory.ts'
export { inventoryAt } from './inventory.ts'
export type { CallAnswer, OpenOptions } from './open-module.ts'
export { openModule } from './open-module.ts'
export type { Shown, ShownNode } from './replay.ts'
export { replay } from './replay.ts'
export type { Answer, AnswerContext } from './sample.ts'
export { refusalTexts, refuse, sampleAnswers } from './sample.ts'

// The code of each refusal the host makes before a call goes to Bifrost, as its prelude has it.
const hostCodes = new Map(
  [...prelude.matchAll(/\[(-\d), \['([a-z-]+)'/g)].map(([, id, code]) => [Number(id), code]),
)

// JSON that's only read, such as the generated hostInventory, which is readonly all the way down.
type ReadonlyJson =
  | null
  | boolean
  | number
  | string
  | readonly ReadonlyJson[]
  | { readonly [key: string]: ReadonlyJson }

/** What `runModule` needs: the module's manifest, and how its Bifrost and its user behave. */
export interface RunOptions {
  /**
   * The module's bifrost-module.json, as `JSON.parse` gives it. A call whose permission it doesn't
   * ask for is refused with `not-allowed`, as in Bifrost.
   */
  // Only its panel ids, its permissions and its requires are read, with its id and version for the
  // Event log line when that Bifrost can't run it. Permissions or a requires that the build would
  // refuse throw a ManifestError with Bifrost's text, as the build does.
  manifest: unknown
  /**
   * Bifrost's side of the module's calls, `sampleAnswers` of an empty sample when left out. What it
   * gives has to be something Bifrost could: a field Bifrost doesn't have, one that's missing, a
   * value of the wrong kind or a refusal with a made-up code stops the run, and `settle` and the
   * rest throw, naming the call and what's wrong.
   */
  answer?: Answer
  /**
   * Values this Bifrost doesn't give that the answers give on purpose, to see what the module does
   * with one a later Bifrost adds: a session's `state`, a usage's `source` or a refusal's `code`.
   */
  laterValues?: readonly string[]
  /**
   * The panels Bifrost has open, every one in the manifest when left out. They go to the module
   * in the manifest's order, as Bifrost sends them. An empty list throws, as Bifrost only runs a
   * module while one of its panels is open, minimised ones and back tabs included.
   */
  openPanels?: readonly string[]
  /**
   * The user's language and region, en-GB when left out, which dates, numbers and sorting go by
   * when the module names none.
   */
  locale?: string
  /**
   * What `__bifrostEnvironment.timeZone` says, UTC when left out. The module's dates still use the
   * test process's own time zone.
   */
  timeZone?: string
  /**
   * The Bifrost the run plays: the framework's own when left out, an older one from `inventoryAt`,
   * or 'none' for one from before host inventories. A call it hasn't got isn't on `bifrost`. A
   * module that needs more than it has never starts, and `logs` says why.
   */
  // That Bifrost answers only the calls its inventory lists, so any other gets unknown-call and an
  // arg key it doesn't list for the call gets bad-input, as does an arg over that Bifrost's own
  // limit, though one it takes above this framework's still gets bad-input here. An optional
  // permission it doesn't know doesn't stop the module. A listed call the framework doesn't know
  // goes to the answer unchecked.
  //
  // With 'none' the module gets no inventory and every call the framework knows is answered, but
  // that Bifrost doesn't know the requires key either, or optional on a permission, so a module
  // whose manifest has one never starts, and logs holds the text its Load turns the manifest down
  // with. An object that isn't schema 1, such as one a test hands the SDK to see it fall back, goes
  // to the module as it is, every call the framework knows is answered and neither requires nor the
  // permissions are held to it.
  inventory?: 'none' | CatalogueInventory | { readonly [key: string]: ReadonlyJson }
  /**
   * The permissions the user said no to, out of the ones the manifest asks for, such as
   * `['notify']`. Each call that needs one is refused with `not-allowed`. Left out, the user
   * allowed them all. One the manifest doesn't ask for throws.
   */
  // Their calls are still on bifrost where that Bifrost has them, as its inventory never says what
  // the user allowed. Turning off llm-jobs-auto shows nothing here, as the harness never asks
  // before a job.
  denied?: readonly PermissionId[]
  /**
   * The ids of the Slack channels the user chose for the module. A call for any other is refused
   * with `channel-not-chosen`, and so is a direct or a group message, which nobody can choose. Left
   * out, `sampleAnswers` takes the ones its sample lists, and an answer of your own hears every
   * channel.
   */
  slackChannels?: readonly string[]
}

/** A module that's running in a test: what it shows, what it did, and ways to act as the user. */
export interface ModuleRun {
  /** Every update of the screen the module sent. `tree()` is easier to test. */
  readonly batches: readonly Op[][]
  /**
   * Every call the module made, in order, refused ones included, by Bifrost's own names, such as
   * `{ name: 'sessions.list', args: {} }`.
   */
  // Only those that got past the host's caps to Bifrost.
  readonly calls: readonly { name: string; args: Json }[]
  /**
   * The module's console lines, with a line for each notification and Discuss request from
   * `sampleAnswers` and each error it didn't catch. For a module that never started it says why.
   */
  readonly logs: readonly string[]
  /**
   * The lines of `logs` for errors the module didn't catch, a render's included, such as
   * `Uncaught ReferenceError: process is not defined`. A module that has one may draw nothing, so
   * check it's empty before you look at the tree.
   */
  readonly errors: readonly string[]
  /**
   * Why Bifrost would refuse what the module drew, in plain words, so expect it to be empty.
   * Bifrost pauses a module at the first one, so the run stops there too: the tree stays as it was
   * and `press`, `edit` and `signal` throw.
   */
  // Later batches aren't checked. The three throw for a module that never started too, and so does
  // find, with why it never started. All of them throw once a module has stopped.
  readonly refusals: readonly string[]
  /** What the user would see: each open panel's `Panel`, with everything in it. */
  // Hidden nodes are left out.
  tree(): Shown[]
  /**
   * The first block of the type on screen that holds the text, in its words or in any text prop:
   * `run.find('Button', 'Save')`. It throws when there isn't one, so it's a check of its own, and
   * names the last call that was refused, as that's often why.
   */
  find(type: BlockType, match?: string): ShownNode
  /**
   * Uses a block as the user would: `run.press(run.find('Button', 'Save'))`. For a `Segmented` or a
   * `Select`, name the handler and the value: `run.press(select, 'onChange', 'C0123ABCD')`. It
   * throws when the block isn't on screen, is disabled or has no such handler. Then
   * `await run.settle()`.
   */
  press(node: ShownNode, prop?: string, value?: Json): void
  /**
   * Types into a `TextField`: `run.edit(run.find('TextField'), 'Buy milk')`. The text takes the
   * place of what's there. For Return, `run.press(field, 'onSubmit', 'Buy milk')`.
   */
  edit(field: ShownNode, text: string): void
  /**
   * Sends one of Bifrost's signals, such as `run.signal('refresh', null)` for the user pressing
   * Refresh or `run.signal('update', { slack: ['C0123ABCD'] })` for a Slack read that's landed. It
   * throws for one that came later than the Bifrost you're playing.
   *
   * `run.signal('panels', [])` is the module's last panel closing, which ends the run as it ends
   * the module in Bifrost: the module isn't told, its timers and waiting calls are dropped, nothing
   * it does after that counts and the tree is empty. `calls` and `logs` keep what came before.
   * Opening a panel again starts the module afresh, so play that as another `runModule`, with what
   * the module had stored.
   */
  signal(name: SignalName, value: Json): void
  /**
   * Waits until the module has nothing left to do for now. Await it after `runModule` and after
   * each press, edit or signal, before you look at the tree. It doesn't wait for a timer that's
   * further off, which `advance` is for, and it throws when the module is still busy after 5
   * seconds. Once the last panel has closed there's nothing left to wait for, so it just returns.
   */
  // That's 20 ms with no batch, call, result or log. An answer that's still running doesn't hold it
  // up, so one that never comes can stand for a call that's still waiting. It also throws once an
  // answer has given something Bifrost never could.
  settle(): Promise<void>
  /**
   * Moves the module's clock on by ms, its timers and its `Date` together, then settles. Each timer
   * that comes due runs at the time it's due, with the calls and renders it sets off, so an hour of
   * a poll runs every one of its reads. An answer that takes real time isn't waited for. It takes
   * the place of `vi.useFakeTimers()`, which can't reach the module's `Date` and throws here.
   *
   * Once the last panel has closed the module's timers are gone too, so this throws, as `press`,
   * `edit`, `find` and `signal` do. A poll always ends there, so a test needn't show it does.
   */
  advance(ms: number): Promise<void>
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

/**
 * Tests a module without Bifrost: it runs the module's bundle, answers its calls and checks what it
 * draws by Bifrost's own rules.
 *
 * `const run = runModule(await bundle({ root }), { manifest, answer: sampleAnswers(sample) })`,
 * then `await run.settle()`, `expect(run.errors).toEqual([])`, `run.press(run.find('Button',
 * 'Save'))` and `expect(run.refusals).toEqual([])`. `bundle` comes from the framework's `/build`.
 * For the module in the folder the tests run in, `openModule` does all of that in one line.
 *
 * Every permission the manifest asks for is allowed unless `denied` names it. To see what the
 * module does with a refusal, give an `answer` of your own that throws one. Use `run.advance(ms)`
 * for its timers, as Vitest's fake timers don't reach them and throw here.
 *
 * It doesn't keep Bifrost's limits on how fast a module calls, make a job wait for Refresh, or show
 * how a panel looks, so try those in Bifrost.
 */
// The panels signal goes straight after the code, as in Bifrost.
export function runModule(code: string, options: RunOptions): ModuleRun {
  refuseFakeTimers()
  const panels = panelsOf(options.manifest)
  const permissions = permissionsOf(options.manifest)
  const granted = grantedOf(permissions, options.denied ?? [])
  const open = openOf(panels, options.openPanels)
  const answer = options.answer ?? sampleAnswers({ version: 1 })
  const inventory = options.inventory ?? hostInventory
  // What the Bifrost the run plays has, or null when it plays one with no inventory to go by.
  const host = inventory === 'none' ? null : playedHost(inventory)
  // Why that Bifrost wouldn't start the module, when it wouldn't.
  const unstarted = whyNotStarted(options.manifest, permissions, inventory, host)
  const about = answerHost(inventory, host)
  // A Bifrost that draws a module at all has the first blocks, whatever its inventory says of them,
  // and a module's own client takes it the same way.
  const ui = about.revision('ui') ?? 1
  const checker = new BatchChecker(panels, about.limits, ui)
  const batches: Op[][] = []
  // The batches Heimdall took, which are what it shows.
  const taken: Op[][] = []
  const calls: { name: string; args: Json }[] = []
  const logs: string[] = []
  const refusals: string[] = []
  // The last call that was refused, with its code, for find to say.
  let refusedCall = ''
  let paused: string | null = null
  // The first answer Bifrost could never have given, which everything throws from then on, as
  // nothing the module does after it says how it would do in Bifrost.
  let wrong: Error | null = null
  // Set once the module's last panel closes, which ends it for good.
  let ended = false
  // The ids of the calls still waiting on a result, the last id given and each field's last seq.
  const waiting = new Set<number>()
  let lastCall = 0
  const seqs = new Map<number, number>()
  // Goes up with each batch, call, result and log, so settle can tell when the module is quiet.
  let activity = 0

  const log = (text: string) => {
    if (ended) return
    logs.push(text.startsWith('Uncaught ') ? text + undefinedBlock(text, ui) : text)
    activity += 1
  }
  // The host's own handler, the prelude and the renderer all start one the same way.
  const uncaught = () => logs.filter(line => line.startsWith('Uncaught '))
  const chosen = options.slackChannels === undefined ? undefined : [...options.slackChannels]
  const context: AnswerContext = {
    log,
    now: () => Math.floor(clock.now()),
    host: about,
    ...(chosen === undefined ? {} : { slackChannels: chosen }),
  }

  // Whatever the module throws back into the host is logged, as the host's exception handler does.
  // Nothing goes to a module that's ended, so its timers never fire and its calls never answer.
  const deliver = (run: () => void) => {
    if (ended) return
    try {
      run()
    } catch (error) {
      log(`Uncaught ${String(error)}`)
    }
  }

  // The host's native hooks, which the prelude takes as arguments, and the four it gives back,
  // which stay undefined for a module that never starts. A module's timers never keep the test
  // process running.
  let hooks: Hooks | undefined
  const clock = new RunClock(id => deliver(() => hooks?.fire(id)))
  const startTimer = clock.start
  const sendBatch = (json: string): boolean => {
    let ops: unknown
    try {
      ops = JSON.parse(json)
    } catch {
      return false
    }
    if (!Array.isArray(ops) || !isWellFormed(ops)) return false
    if (ended) return true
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
    if ('refusal' in checked) {
      refusedCall = `${name} (${hostCodes.get(checked.refusal)})`
      return checked.refusal
    }
    // Ids stay within the protocol's whole numbers, as the host's do.
    lastCall = lastCall === maxWireID ? 1 : lastCall + 1
    const id = lastCall
    const args = checked.args as Json
    if (ended) return id
    waiting.add(id)
    calls.push({ name, args: structuredClone(args) })
    activity += 1
    void answerCall(id, name, args)
    return id
  }

  // A result never comes back before the call has returned, as it has two processes to cross in
  // Bifrost. A call Bifrost's router would turn down is turned down before the answer sees it, in
  // the router's order: a name it doesn't know, then a permission the user hasn't allowed,
  // then args in the wrong shape, then a Slack channel the run doesn't name as chosen. The names
  // Bifrost knows are the ones its inventory lists, and the args it takes for each are the keys
  // listed for it, as well as what the framework's own parse takes within that Bifrost's limits. An
  // answer that throws without a code turns the call down as call-failed, with what it threw as the
  // message, and one that can't be sent as JSON is bad-answer.
  const answerCall = async (id: number, name: string, args: Json) => {
    await turn()
    let outcome: object
    const parsed = readCall(name, args, about.limits)
    const takes = host?.calls.get(name)
    const known = host === null ? parsed !== 'unknown-call' : takes !== undefined
    const needs = permissionFor(name)
    const channel = typeof parsed === 'string' ? null : channelOf(parsed)
    const refused = !known
      ? 'unknown-call'
      : needs !== null && !granted.has(needs)
        ? 'not-allowed'
        : parsed === 'bad-input' || !takesEvery(takes, args)
          ? 'bad-input'
          : channel !== null && !(mayRead(channel) && (chosen?.includes(channel) ?? true))
            ? 'channel-not-chosen'
            : null
    if (refused !== null) {
      outcome = { error: { code: refused, message: refusalTexts[refused] } }
    } else {
      outcome = await outcomeOf(name, args, parsed)
      if (wrong !== null) {
        activity += 1
        return
      }
    }
    if ('error' in outcome) {
      refusedCall = `${name} (${(outcome.error as { readonly code: string }).code})`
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
    deliver(() => hooks?.result(id, json))
  }

  // What the answer gives a call Bifrost took, held to what Bifrost could give. A call only the
  // played Bifrost knows goes unchecked, as there's nothing to hold it to.
  const outcomeOf = async (name: string, args: Json, call: ReturnType<typeof readCall>) => {
    const later = options.laterValues ?? []
    let given: Json
    try {
      given = (await answer(name, args, context)) ?? null
    } catch (error) {
      const refusal = refusalOf(error)
      if (typeof call !== 'string') isRight(() => checkRefusal(name, refusal.code, later))
      return { error: refusal }
    }
    if (typeof call === 'string') return { value: given }
    return { value: isRight(() => checkedAnswer(call, given, about, later)) }
  }
  const isRight = <T>(check: () => T): T | undefined => {
    try {
      return check()
    } catch (error) {
      wrong ??= error as Error
      return undefined
    }
  }

  // node:vm keeps the module apart from Node's globals, but it isn't a sandbox, so it's for testing
  // a module, never for running code you don't trust. V8 gives a new context WebAssembly,
  // SharedArrayBuffer and Atomics. The host turns WebAssembly off, as the check app proves, and a
  // module has no worker to share memory with, so all three go before the prelude runs, and a
  // module that leans on one fails here first. A module Bifrost won't start gets none of this, as
  // Bifrost spawns no host for it, and the line saying why is all the run has.
  if (unstarted === null) {
    const sandbox = vm.createContext({}, { name: 'module' })
    const gone = ['WebAssembly', 'SharedArrayBuffer', 'Atomics']
    vm.runInContext(gone.map(name => `delete globalThis.${name}`).join('; '), sandbox)
    const start = vm.runInContext(prelude, sandbox, { filename: 'bifrost-prelude.js' }) as (
      ...natives: unknown[]
    ) => Hooks
    const environment = [options.locale ?? 'en-GB', options.timeZone ?? 'UTC']
    if (inventory !== 'none') environment.push(JSON.stringify(inventory))
    // The prelude leaves the built-ins alone for a locale it can't use, which is US English in the
    // host but the test machine's own in Node. So the prelude runs once for US English first, and
    // the real run after it puts everything but the built-ins' locale in its place.
    if (!isUsableLocale(environment[0])) start(startTimer, sendBatch, log, sendCall, 'en-US')
    hooks = start(startTimer, sendBatch, log, sendCall, ...environment)
    vm.runInContext(datePrelude, sandbox)(clock.now)
    deliver(() => vm.runInContext(code, sandbox, { filename: 'module.js' }))
    deliver(() => hooks?.signal('panels', JSON.stringify(open)))
  } else {
    log(unstarted.line)
  }

  const tree = () => {
    if (wrong !== null) throw wrong
    return ended ? [] : replay(taken)
  }
  const started = () => {
    if (wrong !== null) throw wrong
    if (unstarted !== null) throw new Error(unstarted.error)
    if (ended) {
      throw new Error(`The module has stopped, as its last panel closed. ${onlyWhileOpen}`)
    }
  }
  const running = () => {
    started()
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

  const settle = async () => {
    refuseFakeTimers()
    const from = startWaiting()
    for (;;) {
      const before = activity
      await pause(20)
      if (wrong !== null) throw wrong
      if (activity === before) return
      losePatience(from, 'settle')
    }
  }
  // Waits for the calls and renders one of the module's timers set off, which takes a few turns of
  // the event loop and no time, so an hour of a poll doesn't take long.
  const idle = async () => {
    for (let quiet = 0; quiet < 3; quiet += 1) {
      const before = activity
      await turn()
      if (wrong !== null) throw wrong
      if (activity !== before) quiet = -1
    }
  }

  return {
    batches,
    calls,
    logs,
    get errors() {
      return uncaught()
    },
    refusals,
    tree,
    find(type, match) {
      started()
      const wanted = (node: ShownNode) =>
        node.type === type && (match === undefined || holds(node, match))
      const found = first(tree(), wanted)
      if (found !== null) return found
      const holding = match === undefined ? '' : ` holding ${JSON.stringify(match)}`
      const [error] = uncaught()
      const why = error === undefined ? '' : `. The module has an error it didn't catch: ${error}`
      const last = refusedCall === '' ? '' : `. The last call Bifrost refused was ${refusedCall}`
      throw new Error(`There's no ${type}${holding} on screen${last}${why}`)
    },
    press(node, prop = 'onPress', value = null) {
      running()
      const handler = handlerOf(onScreen(node), prop)
      deliver(() => hooks?.event(handler, JSON.stringify(value)))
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
      deliver(() => hooks?.event(handler, JSON.stringify(text), seq))
    },
    signal(name, value) {
      running()
      const never = neverSent(host, name, value)
      if (never !== null) throw new Error(never)
      if (name === 'panels' && Array.isArray(value) && value.length === 0) ended = true
      deliver(() => hooks?.signal(name, JSON.stringify(value)))
    },
    settle,
    async advance(ms) {
      refuseFakeTimers()
      running()
      await clock.advance(ms, idle)
      await settle()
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

// The permissions the manifest asks for, held to the build's own check of them.
function permissionsOf(manifest: unknown): RequestedPermission[] {
  if (!isObject(manifest) || !Object.hasOwn(manifest, 'permissions')) return []
  return checkPermissions(manifest.permissions)
}

// The permissions the user allowed: each one the manifest asks for, apart from the denied.
function grantedOf(
  permissions: readonly RequestedPermission[],
  denied: readonly string[],
): ReadonlySet<string> {
  const granted = new Set<string>(permissions.map(({ id }) => id))
  for (const id of new Set(denied)) {
    if (!granted.delete(id)) {
      throw new Error(`denied names ${JSON.stringify(id)}, which the manifest doesn't ask for`)
    }
  }
  return granted
}

// Why Bifrost wouldn't start the module, as the line it writes and the error a run that never
// started throws, or null when it would start it. A Bifrost from before the inventory doesn't know
// the requires key, or optional on a permission, so its Load turns the manifest down. Any other
// reads requires as its Load does, with checkRequires throwing Bifrost's own text for one it would
// refuse, and holds it and the permissions the module needs to its inventory before any of the
// module's code runs, unless the inventory isn't schema 1.
function whyNotStarted(
  manifest: unknown,
  permissions: readonly RequestedPermission[],
  inventory: NonNullable<RunOptions['inventory']>,
  host: PlayedHost | null,
): { readonly line: string; readonly error: string } | null {
  if (!isObject(manifest)) return null
  const requiring = Object.hasOwn(manifest, 'requires')
  if (inventory === 'none') {
    const optional = permissions.findIndex(each => each.optional === true)
    if (!requiring && optional === -1) return null
    const key = requiring ? 'requires' : `permissions[${optional}].optional`
    const line = new ManifestError('unknownKey', key).message
    return { line, error: `Module couldn't start. ${line}` }
  }
  const requires = requiring ? checkRequires(manifest.requires) : {}
  if (host === null) return null
  const unmet = unmetOf(host, requires)
  const unknown = unknownTo(host, permissions)
  if (unmet.length === 0 && unknown.length === 0) return null
  const { id, version } = manifest
  if (typeof id !== 'string' || typeof version !== 'string') {
    throw new Error('The manifest needs an id and version for the Event log.')
  }
  const line = incompatibleLine(id, version, unmet, unknown)
  return { line, error: `Module couldn't start. ${line}` }
}

// True when the host takes every arg key the call has, or when the run plays no inventory, which
// leaves the args to the framework's own parse.
function takesEvery(takes: readonly string[] | undefined, args: Json): boolean {
  return takes === undefined || Object.keys(args as object).every(key => takes.includes(key))
}

// The rule an empty openPanels breaks, and why a run ends with its last panel.
const onlyWhileOpen = 'Bifrost only runs a module while one of its panels is open.'

function openOf(panels: readonly string[], open: readonly string[] | undefined): string[] {
  if (open === undefined) return [...panels]
  if (open.length === 0) throw new Error(`openPanels has no panels in it. ${onlyWhileOpen}`)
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
