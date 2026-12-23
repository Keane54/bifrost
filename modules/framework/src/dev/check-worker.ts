// The dev command's type check, in a worker thread of its own. The compiler's work is synchronous,
// so on the main thread a check would hold up everything else for as long as it runs: the bundle
// that could run beside it, the watcher's reports and a Ctrl-C. In the worker it runs beside them,
// as the build's own check (check.ts) with a compiler the worker keeps between checks, and what it
// finds goes back as plain data, which the build path judges exactly as it judges a build's check.
//
// This one file is both sides: CheckWorker on the main thread, which starts the worker from this
// same file, and the loop inside the worker, which only runs there.
import { isMainThread, parentPort, Worker, workerData } from 'node:worker_threads'

import type { Diagnose, KeptCheck, ModuleInput } from '../build/check.ts'

// What tells this file it's been started as the check's worker, rather than imported.
const role = 'bifrost-module-check'

interface Request {
  readonly id: number
  readonly module: ModuleInput
}

type Reply =
  ({ readonly id: number } & KeptCheck) | { readonly id: number; readonly failure: Failure }

// An error a check threw, as plain data that crosses to the main thread: its name, its message and
// its own fields, such as a compiler error's toolchain, which the command reads to tell the
// module's problems from the tools' own.
interface Failure {
  readonly name: string
  readonly message: string
  readonly fields: Readonly<Record<string, unknown>>
}

interface Waiting {
  readonly resolve: (checked: KeptCheck) => void
  readonly reject: (error: unknown) => void
}

// A check that never came back, as its worker stopped first, which a crash in the compiler would
// do. It carries the worker's own error's message when it had one, and says it stopped otherwise,
// with the worker's exit code. It's the tools' failure, and the next check gets a new worker.
export class CheckWorkerStopped extends Error {
  readonly exitCode: number

  constructor(exitCode: number, cause: unknown) {
    const reason = cause instanceof Error ? cause.message : ''
    super(reason || `The type check stopped before it finished, with exit code ${exitCode}.`, {
      cause,
    })
    this.name = 'CheckWorkerStopped'
    this.exitCode = exitCode
  }
}

// The main thread's side: one worker, started on the first check and kept for the session, with
// the environment the session started with rather than whatever the process has by then, as Vite
// sets NODE_ENV in the process it builds in. A worker that stops fails the checks it had with a
// CheckWorkerStopped, and is started again for the next one.
export class CheckWorker {
  readonly #env: Readonly<Record<string, string>>
  readonly #waiting = new Map<number, Waiting>()
  #worker: Worker | null = null
  #next = 1

  constructor(env: Readonly<Record<string, string | undefined>>) {
    const set = (entry: [string, string | undefined]): entry is [string, string] =>
      entry[1] !== undefined
    this.#env = Object.fromEntries(Object.entries(env).filter(set))
  }

  // What the check found, every file it read with its sources and configs apart, as the build's
  // own check judges them, and every local import it didn't find.
  check(module: ModuleInput): Promise<KeptCheck> {
    return new Promise((resolve, reject) => {
      const id = this.#next++
      this.#waiting.set(id, { resolve, reject })
      this.#started().postMessage({ id, module } satisfies Request)
    })
  }

  // What the check found and every file it read, as a build's own check gives them.
  readonly diagnose: Diagnose = module => this.check(module)

  async close(): Promise<void> {
    const worker = this.#worker
    this.#worker = null
    await worker?.terminate()
  }

  #started(): Worker {
    if (this.#worker !== null) return this.#worker
    const worker = new Worker(new URL(import.meta.url), {
      workerData: { role },
      env: this.#env,
    })
    worker.on('message', (reply: Reply) => {
      const waiting = this.#waiting.get(reply.id)
      this.#waiting.delete(reply.id)
      if ('failure' in reply) waiting?.reject(rebuilt(reply.failure))
      else {
        const { diagnostics, files, missing, sourceFiles, configFiles } = reply
        waiting?.resolve({ diagnostics, files, missing, sourceFiles, configFiles })
      }
    })
    let failure: unknown = null
    worker.on('error', error => {
      failure = error
    })
    worker.on('exit', code => {
      if (this.#worker === worker) this.#worker = null
      const waiting = [...this.#waiting.values()]
      this.#waiting.clear()
      for (const each of waiting) each.reject(new CheckWorkerStopped(code, failure))
    })
    this.#worker = worker
    return worker
  }
}

// The error a check threw in the worker, as the main thread throws it: an Error with the same name,
// message and fields, so the command reads it as it would the error itself.
function rebuilt({ name, message, fields }: Failure): Error {
  const error = new Error(message)
  error.name = name
  return Object.assign(error, fields)
}

function failureOf(error: unknown): Failure {
  if (!(error instanceof Error)) return { name: 'Error', message: String(error), fields: {} }
  const fields: Record<string, unknown> = {}
  for (const [key, value] of Object.entries(error)) {
    if (isPlain(value)) fields[key] = value
  }
  return { name: error.name, message: error.message, fields }
}

// A value structured cloning carries as it is.
function isPlain(value: unknown): boolean {
  if (value === null || ['string', 'number', 'boolean'].includes(typeof value)) return true
  if (Array.isArray(value)) return value.every(isPlain)
  if (typeof value !== 'object' || Object.getPrototypeOf(value) !== Object.prototype) return false
  return Object.values(value as object).every(isPlain)
}

// Inside the worker: the compiler, loaded once, and a check for each request in the order they
// came, each reply carrying the request's id.
const port = isMainThread ? null : parentPort
if (port !== null && (workerData as { role?: unknown } | null)?.role === role) {
  const { keepCompiler } = await import('../build/check.ts')
  const compiler = await keepCompiler()
  let queue: Promise<void> = Promise.resolve()
  port.on('message', ({ id, module }: Request) => {
    queue = queue.then(async () => {
      try {
        port.postMessage({ id, ...(await compiler.check(module)) } satisfies Reply)
      } catch (error) {
        port.postMessage({ id, failure: failureOf(error) } satisfies Reply)
      }
    })
  })
}
