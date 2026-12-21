// What the dev command watches, and how it decides what changed: the same rules as Bifrost's own
// reconciler behind FolderWatcher, written again for Node. Every event, from any source, only says
// "look", and a look compares each watched file's lstat with the last snapshot of it (device,
// inode, mode, size, and mtime and ctime to the nanosecond), so a duplicate or a late event finds
// nothing new and a missed one is found by the next look, whatever starts it.
//
// The sources, none of which is trusted to see everything:
// - kqueue, the fast path: fs.watch on each watched file that's there, which Node does with kqueue
//   on a Mac. An editor's safe save renames a new file over the name, so a look that finds a new
//   inode moves the watch to it before it takes the file's snapshot. Node only hands a new watch to
//   the kernel the next time its event loop polls, so a look that moved a watch looks once more
//   after that: a change before then is in that look's snapshot, and one after it fires the watch.
// - FSEvents, only a hint: fs.watch on a folder goes through FSEvents in Node, which on a busy Mac
//   can be minutes late or lose events, so it only ever asks for a look.
// - The poll, once a second for as long as the watcher runs, which finds what both miss, new files
//   in the source folders among them, as Node has no kqueue watch on a folder.
//
// Looks coalesce: a hint while one is waiting adds nothing, and the look clears it as it starts, so
// a hint while it runs gives exactly one more. A file that joins the watched set gets a first
// snapshot that reports nothing, unless it changed after the build that read it began. The out
// folder is never looked into or watched, so a publication never looks like an edit.
//
// A look costs an lstat a file on the main thread, and each file holds a kqueue descriptor.
// Measured under --bench, 35 files take 1.4 ms a look and 2,000 files 12.7 ms, about 31 ms of CPU
// a second while idle, with 2,013 descriptors open.
import type { FSWatcher } from 'node:fs'
import { lstatSync, readdirSync, statSync, watch } from 'node:fs'
import { join, relative, sep } from 'node:path'

// What the watcher watches, every path in full.
export interface WatchSet {
  // Files watched whether they're there or not, so one appearing or going is a change too.
  readonly files: readonly string[]
  // Folders whose files are all watched, in their subfolders too, found again at every look, so a
  // new file in one is a change. Dot files and names ending in ~, as editors' swap and backup files
  // are, are left out.
  readonly folders: readonly string[]
  // Folders never looked into or watched, however the set reaches them: the out folder, and
  // node_modules inside a source folder.
  readonly never: readonly string[]
}

export interface WatchOptions {
  // Which sources run, all of them unless a test holds one back.
  readonly sources?: {
    readonly kqueue?: boolean
    readonly fsevents?: boolean
    readonly poll?: boolean
  }
  // How often the poll asks for a look, in milliseconds.
  readonly pollInterval?: number
  // For the tests: called in each look once every snapshot is taken and before they're compared.
  readonly duringLook?: () => void
}

export interface ModuleWatcher {
  // Watches this set from now on. What it newly takes in gets a first snapshot that reports
  // nothing, unless its ctime is at or after since, in milliseconds on the wall clock, which the
  // dev command sets to when the build that read it began.
  watch(set: WatchSet, since?: number): void
  // Looks now, reports what changed and gives it back, as the dev command does before it publishes.
  look(): readonly string[]
  // Asks for a look soon, as each source does.
  hint(): void
  close(): void
  // For the tests: how many looks and hints there have been, and the files kqueue is watching.
  readonly counts: { readonly looks: number; readonly hints: number }
  kqueueWatched(): readonly string[]
}

type Sources = Required<NonNullable<WatchOptions['sources']>>

interface Armed {
  readonly watcher: FSWatcher
  readonly ino: bigint
}

// A file's identity and state as lstat gives it, or null when there's nothing there.
function signature(path: string): string | null {
  try {
    const found = lstatSync(path, { bigint: true })
    return [found.dev, found.ino, found.mode, found.size, found.mtimeNs, found.ctimeNs].join(':')
  } catch {
    return null
  }
}

// What's there, for the decisions a look makes beyond the signature: whether to arm a watch on it
// and whether it changed after a time.
function lookAt(path: string) {
  try {
    return lstatSync(path, { bigint: true })
  } catch {
    return null
  }
}

// A folder's own identity, through a link if it's one, or null when it isn't a folder.
function folderIdentity(path: string): string | null {
  try {
    const found = statSync(path, { bigint: true })
    return found.isDirectory() ? `${found.dev}:${found.ino}` : null
  } catch {
    return null
  }
}

const skipped = (name: string) => name.startsWith('.') || name.endsWith('~')

// Every file in the folder and its subfolders, less what's skipped and the folders never looked in.
function filesIn(folder: string, never: ReadonlySet<string>): string[] {
  const found: string[] = []
  const walk = (at: string) => {
    let entries: import('node:fs').Dirent[]
    try {
      entries = readdirSync(at, { withFileTypes: true })
    } catch {
      return
    }
    for (const entry of entries) {
      if (skipped(entry.name)) continue
      const path = join(at, entry.name)
      if (entry.isDirectory()) {
        if (entry.name !== 'node_modules' && !never.has(path)) walk(path)
      } else {
        found.push(path)
      }
    }
  }
  if (!never.has(folder)) walk(folder)
  return found
}

// Whether the path is the folder or inside it.
function within(folder: string, path: string): boolean {
  const inside = relative(folder, path)
  return (
    inside === '' || (inside !== '..' && !inside.startsWith(`..${sep}`) && !inside.startsWith(sep))
  )
}

export function watchModule(
  first: WatchSet,
  onChange: (paths: readonly string[]) => void,
  options: WatchOptions = {},
): ModuleWatcher {
  const sources: Sources = { kqueue: true, fsevents: true, poll: true, ...options.sources }
  const counts = { looks: 0, hints: 0 }
  let set: WatchSet = { files: [], folders: [], never: [] }
  let never = new Set<string>()
  // The last snapshot of every watched path.
  const snapshot = new Map<string, string | null>()
  // Files and folders taken in since the last look, with the time a change has to come after to
  // count.
  const joining = new Map<string, number | undefined>()
  const armed = new Map<string, Armed>()
  const streams = new Map<string, { identity: string | null; watcher: FSWatcher | null }>()
  let scheduled = false
  let closed = false

  const hint = () => {
    counts.hints += 1
    if (scheduled || closed) return
    scheduled = true
    setImmediate(() => {
      if (scheduled && !closed) look()
    })
  }

  const disarm = (path: string) => {
    armed.get(path)?.watcher.close()
    armed.delete(path)
  }

  // A kqueue watch on the file, in place of any on an inode it no longer has, which says whether
  // it made one.
  const arm = (path: string, ino: bigint): boolean => {
    disarm(path)
    if (!sources.kqueue) return false
    try {
      const watcher = watch(path, { persistent: true }, () => hint())
      watcher.on('error', () => {
        if (armed.get(path)?.watcher === watcher) disarm(path)
        hint()
      })
      armed.set(path, { watcher, ino })
      return true
    } catch {
      // Gone between the lstat and the watch. The look after the next hint finds out.
      return false
    }
  }

  // The folder's FSEvents stream, made again when the folder is a new one.
  const stream = (folder: string) => {
    const identity = folderIdentity(folder)
    const known = streams.get(folder)
    if (known !== undefined && known.identity === identity) return
    known?.watcher?.close()
    let watcher: FSWatcher | null = null
    if (sources.fsevents && identity !== null) {
      try {
        watcher = watch(folder, { persistent: true, recursive: true }, () => hint())
        watcher.on('error', () => {
          watcher?.close()
          streams.set(folder, { identity: null, watcher: null })
          hint()
        })
      } catch {
        watcher = null
      }
    }
    streams.set(folder, { identity, watcher })
  }

  const look = (): readonly string[] => {
    scheduled = false
    if (closed) return []
    counts.looks += 1
    for (const folder of set.folders) stream(folder)
    const paths = new Set(set.files.filter(path => !inNever(path)))
    for (const folder of set.folders) for (const path of filesIn(folder, never)) paths.add(path)

    // Each file's watch is moved to the inode it has now before its snapshot is taken, so a change
    // after the snapshot fires the watch that's on it.
    const now = new Map<string, string | null>()
    let moved = false
    for (const path of paths) {
      const found = lookAt(path)
      if (found?.isFile() && armed.get(path)?.ino !== found.ino) {
        moved = arm(path, found.ino) || moved
        // Replaced again between the two, so the watch may be on the one before: look once more.
        if (lookAt(path)?.ino !== found.ino) moved = true
      } else if (found === null || !found.isFile()) {
        disarm(path)
      }
      now.set(path, signature(path))
    }
    for (const path of armed.keys()) if (!paths.has(path)) disarm(path)
    options.duringLook?.()

    const changed: string[] = []
    for (const [path, signed] of now) {
      if (snapshot.has(path)) {
        if (snapshot.get(path) !== signed) changed.push(path)
        continue
      }
      // A file taken in with the set, rather than found new in a folder already watched.
      const joined = [...joining].find(([each]) => each === path || within(each, path))
      if (joined === undefined) {
        changed.push(path)
        continue
      }
      const since = joined[1]
      const found = since === undefined ? null : lookAt(path)
      if (found !== null && since !== undefined && found.ctimeMs >= BigInt(Math.floor(since))) {
        changed.push(path)
      }
    }
    for (const path of snapshot.keys()) if (!now.has(path)) changed.push(path)
    snapshot.clear()
    for (const [path, signed] of now) snapshot.set(path, signed)
    joining.clear()
    // Once the kernel has the watches this look made, which is after Node's next poll.
    if (moved) hint()
    if (changed.length > 0) onChange(changed.sort())
    return changed
  }

  const inNever = (path: string) => [...never].some(folder => within(folder, path))

  const watchSet = (next: WatchSet, since?: number) => {
    const files = new Set(set.files)
    const folders = new Set(set.folders)
    set = { files: [...next.files], folders: [...next.folders], never: [...next.never] }
    never = new Set(next.never)
    for (const file of set.files) if (!files.has(file)) joining.set(file, since)
    for (const folder of set.folders) if (!folders.has(folder)) joining.set(folder, since)
    // What the set no longer has leaves the snapshot without being reported.
    for (const path of [...snapshot.keys()]) {
      const kept =
        !inNever(path) &&
        (set.files.includes(path) || set.folders.some(folder => within(folder, path)))
      if (!kept) snapshot.delete(path)
    }
    for (const [folder, known] of [...streams]) {
      if (set.folders.includes(folder)) continue
      known.watcher?.close()
      streams.delete(folder)
    }
    look()
  }

  watchSet(first)
  const poll = sources.poll ? setInterval(hint, options.pollInterval ?? 1000) : null

  return {
    watch: watchSet,
    look,
    hint,
    close() {
      closed = true
      if (poll !== null) clearInterval(poll)
      for (const path of [...armed.keys()]) disarm(path)
      for (const { watcher } of streams.values()) watcher?.close()
      streams.clear()
    },
    counts,
    kqueueWatched: () => [...armed.keys()].sort(),
  }
}
