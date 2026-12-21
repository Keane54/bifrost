// bifrost-module dev: builds the module, then builds it again after every edit, for as long as it
// runs, so Bifrost Dev reloads it each time. Each build is the build command's own, through the one
// build path in module-build.ts, so it reads, checks, bundles, refuses and publishes exactly as
// `bifrost-module build` does. What the session changes is only where the type check runs, in a
// worker of its own that keeps the compiler loaded (check-worker.ts), so the bundle runs beside it,
// and the lock on the out folder, which it takes once and holds until it stops, so it never waits
// on itself between edits and a build run beside it waits or refuses as it would for any writer.
//
// Every change the watcher reports (watch.ts) is a new generation, and a build that a newer one
// overtakes is outdated: it stops at its next check, before it bundles or before it publishes, and
// only the newest generation's build goes on to the out folder. A change while a build runs gives
// exactly one more build once it's done, however many changes there were, and a burst of changes
// waits for 20 ms of quiet before it starts one. After each build the watcher takes in the files
// that build read, the input record, as well as the source folders, the manifest, the sample data
// and the config files it always watches, and never the out folder.
//
// Each build starts from the environment the session started with. Vite sets NODE_ENV to
// production in the process it builds in, so the session puts it back after every build rather
// than have the next one, or the check's worker, take Vite's value by accident. What the session
// reports, it reports as data, and the command decides how each outcome reads.
import { realpathSync } from 'node:fs'
import { join, relative, resolve, sep } from 'node:path'

import type { BuiltWithInputs } from '../build/module-build.ts'
import { buildModuleWithInputs, buildOutFolder, OutdatedBuild } from '../build/module-build.ts'
import type { HeldLock } from '../build/publish.ts'
import { holdLock } from '../build/publish.ts'
import { CheckWorker } from './check-worker.ts'
import type { WatchOptions, WatchSet } from './watch.ts'
import { watchModule } from './watch.ts'

export interface DevOptions {
  // The module's folder.
  readonly root: string
  // Lets files the type check can't look at through, as the build's --allow-unchecked does.
  readonly allowUnchecked?: boolean
  // Where each build's outcome goes, in the order they finish.
  readonly report: (event: DevEvent) => void
  // For the tests: which watch sources run and how often the poll looks, how long the session waits
  // for another writer's lock, how long a burst of changes has to be quiet, and a pause a build
  // takes once its check is done, so a test can change a file while it runs.
  readonly watch?: WatchOptions
  readonly lockWait?: number
  readonly quiet?: number
  readonly hold?: (generation: number) => Promise<void>
}

// One build's outcome. generation counts the session's builds as they were asked for, the first at
// start-up. seenAt is when the first change it builds was seen and startedAt when it started, both
// in milliseconds on the wall clock, so the time from a save to its build can be read from them.
export type DevEvent = {
  readonly generation: number
  readonly seenAt: number
  readonly startedAt: number
} & (
  | { readonly outcome: 'built'; readonly built: BuiltWithInputs }
  | { readonly outcome: 'outdated' }
  | { readonly outcome: 'stopped'; readonly error: unknown }
)

export interface DevSession {
  // Stops watching, lets a build that's publishing finish and drops any other, then lets the lock
  // and the check's worker go.
  close(): Promise<void>
}

// The files every session watches besides what the build read: the manifest, the sample data, the
// tsconfig and what an install changes.
const alwaysWatched = [
  'bifrost-module.json',
  'sample-data.json',
  'tsconfig.json',
  'package.json',
  'pnpm-lock.yaml',
  'pnpm-workspace.yaml',
  'node_modules/.modules.yaml',
]

const entry = 'src/module.tsx'

export async function startDev(options: DevOptions): Promise<DevSession> {
  const root = realpathSync.native(resolve(options.root))
  const build = { root, allowUnchecked: options.allowUnchecked === true }
  const out = buildOutFolder(build)
  const folder = relative(root, out).split(sep).join('/')
  const quiet = options.quiet ?? 20
  // The environment the session started with, which every build and the worker start from.
  const env = { ...process.env }
  const lock: HeldLock = await holdLock(out, {
    folder,
    ...(options.lockWait === undefined ? {} : { lockWait: options.lockWait }),
  })
  const worker = new CheckWorker(env)

  let wanted = 1
  let seenAt: number | null = Date.now()
  let timer: ReturnType<typeof setTimeout> | null = null
  let running: Promise<void> | null = null
  let closed = false

  const changed = () => {
    if (closed) return
    // Whatever runs now is for an older generation from here on.
    wanted += 1
    seenAt ??= Date.now()
    if (timer !== null) clearTimeout(timer)
    timer = setTimeout(() => {
      timer = null
      start()
    }, quiet)
  }
  const watcher = watchModule(watchSet(root, out, {}), changed, options.watch)

  const restoreEnv = () => {
    if (env.NODE_ENV === undefined) Reflect.deleteProperty(process.env, 'NODE_ENV')
    else process.env.NODE_ENV = env.NODE_ENV
  }

  const buildOnce = async (generation: number) => {
    const startedAt = Date.now()
    const seen = seenAt ?? startedAt
    seenAt = null
    const stamp = { generation, seenAt: seen, startedAt }
    // Looking again before each of the build's checks finds a change kqueue hasn't told of yet, so
    // the build stops rather than publish what it read before the change.
    const current = () => {
      watcher.look()
      return !closed && generation === wanted
    }
    const diagnose = async (module: Parameters<CheckWorker['diagnose']>[0]) => {
      const found = await worker.diagnose(module)
      await options.hold?.(generation)
      return found
    }
    try {
      const built = await buildModuleWithInputs(build, { diagnose, lock, current })
      options.report({ ...stamp, outcome: 'built', built })
      watcher.watch(watchSet(root, out, built.inputs), startedAt)
    } catch (error) {
      if (error instanceof OutdatedBuild) options.report({ ...stamp, outcome: 'outdated' })
      else options.report({ ...stamp, outcome: 'stopped', error })
    } finally {
      restoreEnv()
    }
  }

  // Builds the newest generation, and again while a newer one came during the build and nothing's
  // waiting for quiet, which then starts the next build itself.
  const loop = async () => {
    let built = 0
    while (!closed && built !== wanted && timer === null) {
      built = wanted
      await buildOnce(built)
    }
  }
  const start = () => {
    if (running !== null || closed) return
    running = loop().finally(() => {
      running = null
    })
  }

  start()

  let stopping: Promise<void> | null = null
  return {
    close() {
      stopping ??= (async () => {
        closed = true
        if (timer !== null) clearTimeout(timer)
        timer = null
        watcher.close()
        await running
        lock.release()
        await worker.close()
      })()
      return stopping
    },
  }
}

// What the session watches after a build that read these inputs, by their paths from the module's
// folder, null owning the module's own: every one of them, the files it always watches, and the
// folders the module's own files are in at the top of the module, src always among them.
function watchSet(root: string, out: string, inputs: Readonly<Record<string, unknown>>): WatchSet {
  const files = new Set(
    [...alwaysWatched, entry, ...Object.keys(inputs)].map(path => resolve(root, path)),
  )
  const folders = new Set([join(root, 'src')])
  for (const [path, owner] of Object.entries(inputs)) {
    const [top, ...rest] = path.split('/')
    if (owner !== null || rest.length === 0 || top === undefined) continue
    if (top === '..' || top === 'node_modules' || top.startsWith('.')) continue
    const folder = join(root, top)
    if (folder !== out) folders.add(folder)
  }
  return { files: [...files], folders: [...folders], never: [out] }
}
