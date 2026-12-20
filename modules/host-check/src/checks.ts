// The lines the module logs as it starts. The check app reads them from the host's log lines to
// prove the host gives a module no network, no workers, no WebAssembly, no Node and no way to load
// more code, that it hands the module the locale, the time zone and a frozen inventory, that calls
// reach Bifrost and stop at the cap, and that a signal from Bifrost reaches the module.

const GLOBALS = [
  'fetch',
  'XMLHttpRequest',
  'WebSocket',
  'Worker',
  'WebAssembly',
  'require',
  'process',
]

// What the host puts on __bifrostEnvironment and __bifrostCall, and the hook the module sets on
// __bifrostOnSignal for the host to call.
export interface Environment {
  readonly locale: string
  readonly timeZone: string
  // What the host implements, which the SDK reads. Only its schema and whether it's frozen all the
  // way down are logged.
  readonly inventory?: unknown
}
export type Call = (name: string, args: Record<string, unknown>) => Promise<unknown>
export type OnSignal = (name: string, value: unknown) => void

const host = globalThis as typeof globalThis & {
  __bifrostEnvironment?: Environment
  __bifrostCall?: Call
  __bifrostOnSignal?: OnSignal
}

// A module that needs nothing else, so any engine with a working loader can import it. If the
// import is refused, it's because the engine has no loader, not because the module is missing.
export const IMPORT_PROBE = 'data:text/javascript,export default 1'

// The host lets 32 calls wait for an answer at once, so the 33rd of a burst is the one it refuses.
export const CALLS_IN_FLIGHT = 32
const PROBE_CALL = 'storage.get'
const PROBE_ARGS = { key: 'host-check' }

// One line, "globals " and then the typeof of each name as JSON, so every value should read
// "undefined" in the host. The names are looked up on globalThis because the bundler swaps a bare
// require for a stand-in of its own, which is a function.
export function logGlobals(): void {
  const scope = globalThis as Record<string, unknown>
  const globals = Object.fromEntries(GLOBALS.map(name => [name, typeof scope[name]]))
  console.log('globals ' + JSON.stringify(globals))
}

function messageOf(error: unknown): string {
  return error instanceof Error ? error.message : String(error)
}

// Runs one reading, so a host without Intl or its time zone data still logs a line and renders.
function read(probe: () => string): string {
  try {
    return probe()
  } catch (error) {
    return 'error: ' + messageOf(error)
  }
}

// True when the value and everything inside it is frozen, as the host freezes the inventory all
// the way down, and for anything that isn't an object, which can't change anyway.
function isDeepFrozen(value: unknown): boolean {
  if (typeof value !== 'object' || value === null) return true
  return Object.isFrozen(value) && Object.values(value).every(isDeepFrozen)
}

// One line, "environment " and then JSON with sorted keys: the locale and time zone the host was
// given, the hour of new Date(0) in that zone, which is "12" in Pacific/Auckland, the zone a plain
// Intl call falls back to, which shows whether the host set TZ before the context started, and the
// inventory's schema, or null with none, and whether it's frozen all the way down.
export function logEnvironment(environment = host.__bifrostEnvironment): void {
  const locale = environment?.locale ?? null
  const timeZone = environment?.timeZone ?? null
  const inventory = environment?.inventory
  const schema = (inventory as { schema?: unknown } | null | undefined)?.schema
  const options = { timeZone: timeZone ?? undefined, hour: 'numeric', hourCycle: 'h23' } as const
  const line = {
    defaultTimeZone: read(() => new Intl.DateTimeFormat().resolvedOptions().timeZone),
    hour: read(() => new Date(0).toLocaleString(locale ?? undefined, options)),
    inventoryFrozen: inventory !== undefined && isDeepFrozen(inventory),
    inventorySchema: typeof schema === 'number' ? schema : null,
    locale,
    timeZone,
  }
  console.log('environment ' + JSON.stringify(line))
}

// The engine's own import(), made when the check runs. The build refuses an import() left in
// module.js, as the host has no module loader to run it, and that's just what this check proves,
// so the import is made from text the build never sees.
const engineImport = new Function('specifier', 'return import(specifier)') as (
  specifier: string,
) => Promise<unknown>

// Tries to import IMPORT_PROBE and logs "import allowed" or "import rejected: " and the reason once
// the try has settled. An engine can refuse by throwing straight away or by rejecting the promise,
// and both count as rejected.
export async function logImportCheck(
  load: (specifier: string) => Promise<unknown> = engineImport,
): Promise<void> {
  try {
    await load(IMPORT_PROBE)
  } catch (error) {
    console.log('import rejected: ' + messageOf(error))
    return
  }
  console.log('import allowed')
}

// The code a call was refused with, which the host and Bifrost both put on the error, or null when
// the call was answered. A call that throws straight away counts as refused too.
async function outcome(attempt: () => Promise<unknown>): Promise<string | null> {
  try {
    await attempt()
    return null
  } catch (error) {
    const code = (error as { code?: unknown } | null | undefined)?.code
    return typeof code === 'string' ? code : messageOf(error)
  }
}

// Makes one call and logs "call rejected: " and its code, or "call resolved". Once that call has
// settled, so none is in flight, it makes 33 calls in one turn and waits for all of them. It logs
// "call cap: " and the code the 33rd was refused with, or "call cap: none" if it got through, but
// only when none of the 32 before it was refused for the cap. A host that caps sooner gets
// "call cap: early " and the place in the burst of the first call it refused, so a smaller cap
// can't pass for the right one.
export async function logCallChecks(call = host.__bifrostCall): Promise<void> {
  if (call === undefined) {
    console.log('call rejected: no __bifrostCall')
    return
  }
  const attempt = () => call(PROBE_CALL, PROBE_ARGS)
  const first = await outcome(attempt)
  console.log(first === null ? 'call resolved' : 'call rejected: ' + first)
  const burst = Array.from({ length: CALLS_IN_FLIGHT + 1 }, () => outcome(attempt))
  const codes = await Promise.all(burst)
  const early = codes.slice(0, CALLS_IN_FLIGHT).indexOf('too-many-calls')
  if (early >= 0) console.log('call cap: early ' + (early + 1))
  else console.log('call cap: ' + (codes[CALLS_IN_FLIGHT] ?? 'none'))
}

// Sets the hook the host hands each signal to, which logs "signal ", the signal's name and its
// value as JSON, so "signal refresh null" for the one the check app sends.
export function logSignals(): void {
  host.__bifrostOnSignal = (name, value) => {
    console.log('signal ' + name + ' ' + JSON.stringify(value))
  }
}

export interface Probes {
  readonly load?: (specifier: string) => Promise<unknown>
  readonly call?: Call
  readonly environment?: Environment
}

// Logs the globals and environment lines, sets the signal hook, starts the import and call checks
// and renders straight away, so an import or a call that never settles can't hold back the first
// tree. Their lines come whenever the checks are done. The host's own globals are used unless a
// test passes stand-ins.
export function start(render: () => void, probes: Probes = {}): void {
  logGlobals()
  logEnvironment(probes.environment)
  logSignals()
  void logImportCheck(probes.load)
  void logCallChecks(probes.call)
  render()
}
