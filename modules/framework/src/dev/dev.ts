// bifrost-module dev: builds the module, then builds it again after every edit, for as long as it
// runs, so Bifrost reloads it each time. Each build is the build command's own, through the one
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
// waits for 20 ms of quiet before it starts one. A build whose check's worker stopped under it is
// built once more with a new worker, rather than wait for the next edit.
//
// Before each of a build's checks, and after it, the watcher takes in what that build read: the
// files the type check read, leaving out anything in node_modules, as an install shows up in the
// lockfile and node_modules/.modules.yaml, and the bundle's input record, with the top folders of
// the module's own files among them as source folders. That's as well as src, the manifest, the
// sample data and the config files it always watches, and never the out folder, apart from whether
// its record is still there, so deleting the folder gives a build. In a pnpm workspace
// an install writes at the workspace's root, so the files there that it changes are watched as
// well. A local import the check looked for and didn't find is watched for too, so making it is
// enough to build again. A file that joins counts as changed when it changed after the build began,
// or when it's gone, so the build that read it is outdated before it can publish. That rests on
// every file the session adds after it starts being one a build read, never one that was always
// missing, such as the sample data, which it watches from the start. A refused build only ever adds
// to what's watched, as the files it read are the ones its fix will be in, and a build that went
// ahead sets it afresh.
//
// Each build starts from the environment the session started with. Vite sets NODE_ENV to
// production in the process it builds in, so the session puts it back after every build rather
// than have the next one, or the check's worker, take Vite's value by accident. What the session
// reports, it reports as data, and the command decides how each outcome reads.
//
// The session keeps the build code, Vite and the compiler it started with for its whole life, as
// Node can't load a module again, so after the SDK is updated it has to be started again.
import { existsSync, realpathSync } from 'node:fs'
import { dirname, join, relative, resolve, sep } from 'node:path'

import type { BuildModuleOptions, BuiltWithInputs } from '../build/module-build.ts'
import {
  buildFiles,
  buildModuleWithInputs,
  buildOutFolder,
  OutdatedBuild,
} from '../build/module-build.ts'
import type { HeldLock } from '../build/publish.ts'
import { holdLock, publicationNames } from '../build/publish.ts'
import { CheckWorker, CheckWorkerStopped } from './check-worker.ts'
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
  // takes once its check is done, so a test can change a file while it runs. The pause is given a
  // promise that settles once the build's bundle has read what it reads, for a test that changes a
  // file the bundle reads too.
  readonly watch?: WatchOptions
  readonly lockWait?: number
  readonly quiet?: number
  readonly hold?: (generation: number, bundled: Promise<void>) => Promise<void>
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

// What an install changes, which every session watches beside the files a build reads.
const installFiles = [
  'package.json',
  'pnpm-lock.yaml',
  'pnpm-workspace.yaml',
  'node_modules/.modules.yaml',
]

// The folder pnpm installs the module from: the nearest one from the module's up that has a
// pnpm-workspace.yaml, as pnpm looks for it, or the module's own when there's none. It's found
// once, as the session starts.
function workspaceOf(root: string): string {
  for (let folder = root; ; folder = dirname(folder)) {
    if (existsSync(join(folder, 'pnpm-workspace.yaml'))) return folder
    if (dirname(folder) === folder) return root
  }
}

export async function startDev(options: DevOptions): Promise<DevSession> {
  const root = realpathSync.native(resolve(options.root))
  const build: BuildModuleOptions = { root, allowUnchecked: options.allowUnchecked === true }
  const out = buildOutFolder(build)
  const folder = relative(root, out).split(sep).join('/')
  const quiet = options.quiet ?? 20
  const { entry, manifest, sampleData, tsconfig } = buildFiles(build)
  // The files every session watches, by full path, whatever a build reads.
  const always = [
    ...[entry, manifest, sampleData, tsconfig, ...installFiles].map(name => resolve(root, name)),
    ...installFiles.map(name => join(workspaceOf(root), name)),
  ]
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
  // What the builds so far read, by full path, which the watcher watches beside the files above,
  // and the local imports their checks looked for and didn't find, which it watches for.
  let read = new Set<string>()
  let lookedFor = new Set<string>()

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
  const watcher = watchModule(watchSet(root, out, always, read, lookedFor), changed, options.watch)

  const restoreEnv = () => {
    if (env.NODE_ENV === undefined) Reflect.deleteProperty(process.env, 'NODE_ENV')
    else process.env.NODE_ENV = env.NODE_ENV
  }

  // One build of the generation, which gives back whether its check's worker stopped under it, so
  // it can be built again.
  const buildOnce = async (generation: number, startedAt: number, seen: number) => {
    const stamp = { generation, seenAt: seen, startedAt }
    const reads = new Set<string>()
    const missing = new Set<string>()
    let bundledAll = () => {}
    const bundledRead = new Promise<void>(resolve => {
      bundledAll = resolve
    })
    // Looking again before each of the build's checks finds a change kqueue hasn't told of yet, so
    // the build stops rather than publish what it read before the change. What the build has read
    // so far joins the watch first, with a change since the build began counting, so a file it
    // read for the first time, such as a helper a new import brings in, stops it too when it
    // changed or went after the build began, rather than only start another build once this one's
    // out.
    const current = () => {
      const now = watchSet(root, out, always, union(read, reads), union(lookedFor, missing))
      watcher.watch(now, startedAt)
      return !closed && generation === wanted
    }
    const diagnose = async (module: Parameters<CheckWorker['check']>[0]) => {
      const checked = await worker.check(module)
      for (const file of checked.files) {
        if (!file.split(sep).includes('node_modules')) reads.add(file)
      }
      for (const path of checked.missing) missing.add(path)
      await options.hold?.(generation, bundledRead)
      return checked
    }
    const bundled = (files: readonly string[]) => {
      for (const file of files) reads.add(file)
      bundledAll()
    }
    try {
      const built = await buildModuleWithInputs(build, { diagnose, lock, current, bundled })
      read = reads
      lookedFor = missing
      options.report({ ...stamp, outcome: 'built', built })
    } catch (error) {
      read = union(read, reads)
      lookedFor = union(lookedFor, missing)
      if (closed || error instanceof OutdatedBuild) {
        options.report({ ...stamp, outcome: 'outdated' })
      } else if (error instanceof CheckWorkerStopped) {
        return error
      } else {
        options.report({ ...stamp, outcome: 'stopped', error })
      }
    } finally {
      restoreEnv()
      watcher.watch(watchSet(root, out, always, read, lookedFor), startedAt)
    }
    return null
  }

  // A generation's build, and once more when its check's worker stopped under it, with the
  // failure reported only if the second one's worker stops too.
  const buildGeneration = async (generation: number) => {
    const startedAt = Date.now()
    const seen = seenAt ?? startedAt
    seenAt = null
    const stopped = await buildOnce(generation, startedAt, seen)
    if (stopped === null || closed) return
    const again = await buildOnce(generation, startedAt, seen)
    if (again === null) return
    options.report({ generation, seenAt: seen, startedAt, outcome: 'stopped', error: again })
  }

  // Builds the newest generation, and again while a newer one came during the build and nothing's
  // waiting for quiet, which then starts the next build itself.
  const loop = async () => {
    let built = 0
    while (!closed && built !== wanted && timer === null) {
      built = wanted
      await buildGeneration(built)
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

const union = (one: ReadonlySet<string>, other: ReadonlySet<string>) => new Set([...one, ...other])

// What the session watches: the files it always watches, what the builds so far read, as source
// folders, walked for new files, src and the top folder of every file read from inside the module,
// other than node_modules, dot folders and the out folder, the local imports the checks looked for
// and didn't find, and that the out folder still has its record.
function watchSet(
  root: string,
  out: string,
  always: readonly string[],
  read: ReadonlySet<string>,
  missing: ReadonlySet<string>,
): WatchSet {
  const files = new Set([...always, ...read])
  const folders = new Set([join(root, 'src')])
  for (const path of read) {
    const [top, ...rest] = relative(root, path).split(sep)
    if (rest.length === 0 || top === undefined) continue
    if (top === '..' || top === 'node_modules' || top.startsWith('.') || top === '') continue
    const folder = join(root, top)
    if (folder !== out) folders.add(folder)
  }
  const kept = join(out, publicationNames.record)
  return { files: [...files], folders: [...folders], never: [out], missing: [...missing], kept }
}
