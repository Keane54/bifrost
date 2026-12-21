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
// A path a build looked for and didn't find, such as a local import that isn't there yet, has no
// file to watch, so it's watched through the nearest folder above it that's there: the names in
// that one folder that could be the path, or the first missing folder on the way to it, as they are
// or with an extension, stand in for it, and that folder gets an FSEvents watch of its own, which
// only tells of names directly in it. Nothing below it is walked, so a missing import never has the
// watcher look through the workspace or node_modules.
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
import { basename, dirname, join, relative, sep } from 'node:path'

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
  // Paths a build looked for and didn't find, which can be without an extension, as
  // ../shared/labels can be for labels.ts. One appearing, or a folder on the way to it, is a
  // change.
  readonly missing?: readonly string[]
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

// True when a file's change time says it may have changed since the build's start, since, in
// milliseconds. A volume with whole-second times (HFS+) gives an edit in the start's own second a
// time before the start, and one with two-second times (FAT) one from the second before, so a time
// with no part of a second counts from the start rounded down to an even second. That can only
// ever give one build more, never miss an edit, and a file that joined never joins again. A time
// with a part of a second, as APFS keeps, counts from the start's millisecond.
export function changedSince(ctimeNs: bigint, since: number): boolean {
  const start = BigInt(Math.floor(since))
  const ctime = ctimeNs / 1_000_000n
  if (ctimeNs % 1_000_000_000n !== 0n) return ctime >= start
  return ctime >= start - (start % 2_000n)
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

// Where a missing path would appear: the nearest folder above it that's there, and the first name
// under that folder on the way to the path, less its extension.
function nearest(path: string): { readonly folder: string; readonly stem: string } {
  let name = basename(path)
  let folder = dirname(path)
  while (folderIdentity(folder) === null && dirname(folder) !== folder) {
    name = basename(folder)
    folder = dirname(folder)
  }
  return { folder, stem: name.replace(/(?<=.)\.[^.]*$/, '') }
}

// The names in the folder that could be the path or the folder on the way to it: the stem itself,
// or the stem with an extension, in code point order.
function standIns(folder: string, stem: string, names: (folder: string) => string[]): string[] {
  return names(folder)
    .filter(name => name === stem || name.startsWith(`${stem}.`))
    .sort()
    .map(name => join(folder, name))
}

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

const missingOf = (set: WatchSet): readonly string[] => set.missing ?? []

// How the set watches a path: as a file, as a file in one of its folders, as a missing path when
// it's only that, or not at all.
function kindOf(set: WatchSet, path: string): 'file' | 'missing' | null {
  if (set.files.includes(path) || set.folders.some(folder => within(folder, path))) return 'file'
  return missingOf(set).includes(path) ? 'missing' : null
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
  // The last snapshot of every watched path, a missing one's as its stand-ins' signatures.
  const snapshot = new Map<string, string | null>()
  // Files and folders taken in since the last look, with the time a change has to come after to
  // count.
  const joining = new Map<string, number | undefined>()
  const armed = new Map<string, Armed>()
  const streams = new Map<string, { identity: string | null; watcher: FSWatcher | null }>()
  // The FSEvents watch on the nearest folder above each missing path, by the folder.
  const nearby = new Map<string, { identity: string | null; watcher: FSWatcher | null }>()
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

  // The folder's FSEvents stream, made again when the folder is a new one, into its subfolders for
  // a source folder, and for the folder above a missing path, only of the names directly in it.
  const stream = (folder: string, recursive = true) => {
    const kept = recursive ? streams : nearby
    const identity = folderIdentity(folder)
    const known = kept.get(folder)
    if (known !== undefined && known.identity === identity) return
    known?.watcher?.close()
    let watcher: FSWatcher | null = null
    if (sources.fsevents && identity !== null) {
      try {
        watcher = watch(folder, { persistent: true, recursive }, () => hint())
        watcher.on('error', () => {
          watcher?.close()
          kept.set(folder, { identity: null, watcher: null })
          hint()
        })
      } catch {
        watcher = null
      }
    }
    kept.set(folder, { identity, watcher })
  }

  // What stands in for a missing path in a look: the names that could be it, and their state,
  // with the folder they're in, so a stand-in coming, going or changing changes the path's state.
  const missingState = (path: string, names: (folder: string) => string[]) => {
    const { folder, stem } = nearest(path)
    const found = standIns(folder, stem, names)
    const state = JSON.stringify([folder, ...found.map(each => [each, signature(each)])])
    return { folder, found, state }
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
    // Each missing path the set doesn't already watch as a file, or in one of its folders, which
    // would find it coming, through the nearest folder above it.
    const listed = new Map<string, string[]>()
    const names = (folder: string) => {
      let found = listed.get(folder)
      if (found === undefined) {
        try {
          found = readdirSync(folder).filter(name => !skipped(name))
        } catch {
          found = []
        }
        listed.set(folder, found)
      }
      return found
    }
    const lookedFor = new Map<string, readonly string[]>()
    for (const path of missingOf(set)) {
      if (inNever(path) || kindOf(set, path) !== 'missing') continue
      const { folder, found, state } = missingState(path, names)
      lookedFor.set(path, found)
      now.set(path, state)
      stream(folder, false)
    }
    for (const [folder, known] of [...nearby]) {
      if (listed.has(folder)) continue
      known.watcher?.close()
      nearby.delete(folder)
    }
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
      // A missing path counts as changed since then when one of its stand-ins does.
      const since = joined[1]
      if (since === undefined) continue
      const found = (lookedFor.get(path) ?? [path]).map(each => lookAt(each))
      if (found.some(each => each !== null && changedSince(each.ctimeNs, since))) {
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
    const before = set
    const files = new Set(set.files)
    const folders = new Set(set.folders)
    set = {
      files: [...next.files],
      folders: [...next.folders],
      never: [...next.never],
      missing: [...missingOf(next)],
    }
    never = new Set(next.never)
    for (const file of set.files) if (!files.has(file)) joining.set(file, since)
    for (const folder of set.folders) if (!folders.has(folder)) joining.set(folder, since)
    // A path that's missing now, or that was and is now a file, joins afresh, as its snapshot is of
    // the other kind.
    for (const path of new Set([...missingOf(before), ...missingOf(set)])) {
      if (kindOf(before, path) !== kindOf(set, path)) {
        snapshot.delete(path)
        joining.set(path, since)
      }
    }
    // What the set no longer has leaves the snapshot without being reported.
    for (const path of [...snapshot.keys()]) {
      if (inNever(path) || kindOf(set, path) === null) snapshot.delete(path)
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
      for (const { watcher } of [...streams.values(), ...nearby.values()]) watcher?.close()
      streams.clear()
      nearby.clear()
    },
    counts,
    kqueueWatched: () => [...armed.keys()].sort(),
  }
}
