// The contracts that have shipped, in released/ beside the specs: released/<name>/<revision>.json
// for a revision of the core or of a capability, with its entry of the wire lock value for value,
// as the release's own tag has it. They're promises a change is held to, whatever the base says,
// and they're in every checkout, as the SDK's limits are made from them.
//
// What the lock still says needs no snapshot. The change that moves the lock past a contract some
// tag has is the one that files it here, and generate.ts does that by itself, so a release leaves
// nothing to write down. A snapshot only ever comes from a tag's lock, and it never changes. It
// says which form of the lock it was written in, lockVersion, so a later form can read it as it is.
import { createHash } from 'node:crypto'
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { join, relative, sep } from 'node:path'

import type { Problem } from './check.ts'
import { SpecError } from './check.ts'
import { coreNarrowing, entryNarrowing, openedEnums, uiRefused } from './compare.ts'
import type { CoreEntry, Lock, LockEntry } from './lock.ts'
import { contractSha, coreSha, readCoreEntry, readEntry, readLock, sameEntry } from './lock.ts'
import type { Hosted } from './releases.ts'

export const releasedFolder = 'released'

// One contract that shipped, with the releases that had it, oldest first, as far as their tags are
// here.
export interface Shipped<Entry> {
  readonly revision: number
  readonly entry: Entry
  readonly releases: readonly string[]
}

// Every contract that shipped, by its revision from the lowest.
export interface Released {
  readonly core: readonly Shipped<CoreEntry>[]
  readonly capabilities: { readonly [name: string]: readonly Shipped<LockEntry>[] }
}

export const nothingReleased: Released = { core: [], capabilities: {} }

export const shippedBy = (released: Released, name: string): readonly Shipped<LockEntry>[] =>
  Object.hasOwn(released.capabilities, name) ? released.capabilities[name] : []

// The files in released/, each by its path in there, such as slack/1.json, with its text, and with
// none of Finder's.
export type Snapshots = ReadonlyMap<string, string>

const pathOf = (name: string, revision: number) => `${name}/${revision}.json`
const inFolder = (path: string) => `${releasedFolder}/${path}`

export function loadSnapshots(protocol: string): Map<string, string> {
  const root = join(protocol, releasedFolder)
  if (!existsSync(root)) return new Map()
  const files = readdirSync(root, { recursive: true, withFileTypes: true })
    .filter(each => !each.isDirectory() && each.name !== '.DS_Store')
    .map(each => join(each.parentPath, each.name))
    .sort()
  return new Map(
    files.map(file => [relative(root, file).split(sep).join('/'), readFileSync(file, 'utf8')]),
  )
}

// The snapshots a tag's lock gives, one for the core and each of its capabilities. Their entries
// are the lock's own JSON, so nothing here can change what the tag says.
export function snapshotsOf(text: string): Map<string, string> {
  const lock = JSON.parse(text) as Lock
  const written = (name: string, entry: CoreEntry | LockEntry): [string, string] => [
    pathOf(name, entry.revision),
    `${JSON.stringify(
      {
        generatedBy: 'node modules/protocol/generate.ts',
        lockVersion: lock.lockVersion,
        name,
        entry,
      },
      null,
      2,
    )}\n`,
  ]
  return new Map([
    written('core', lock.core),
    ...Object.entries(lock.capabilities).map(([name, entry]) => written(name, entry)),
  ])
}

interface Snapshot {
  name: string
  entry: CoreEntry | LockEntry
}

// Reads one snapshot, or throws a SpecError naming it.
function readSnapshot(path: string, text: string): Snapshot {
  const file = inFolder(path)
  const fail = (message: string): never => {
    throw new SpecError([{ file, path: '', message }])
  }
  let value: unknown
  try {
    value = JSON.parse(text)
  } catch (error) {
    return fail(`isn't JSON: ${(error as Error).message}`)
  }
  if (typeof value !== 'object' || value === null) {
    return fail('needs to be an object with a lockVersion, a name and an entry')
  }
  const { lockVersion, name, entry } = value as Record<string, unknown>
  if (typeof name !== 'string') return fail('needs the name of the contract it holds')
  const version = lockVersion as number
  return {
    name,
    entry: name === 'core' ? readCoreEntry(entry, version, file) : readEntry(entry, version, file),
  }
}

const isCore = (entry: CoreEntry | LockEntry): entry is CoreEntry => !('policy' in entry)

const shaOf = (entry: CoreEntry | LockEntry) =>
  isCore(entry) ? coreSha(entry.surface) : contractSha(entry)

// What has shipped, from the files in released/ alone, for something that makes a file from the
// specs outside a run, which would refuse a problem here.
export function loadReleased(protocol: string): Released {
  const { released, problems } = readReleased(loadSnapshots(protocol), nothingReleased)
  if (problems.length > 0) throw new Error(problems.join('\n'))
  return released
}

// What the tags and the snapshots say has shipped, with each way a snapshot doesn't agree with
// itself or with a tag. With no tags it only needs the files, so it holds in any clone. A snapshot
// that doesn't read at all throws, as a promise that can't be read isn't one that can be skipped.
export function readReleased(
  snapshots: Snapshots,
  tagged: Released,
): { released: Released; problems: string[] } {
  const problems: string[] = []
  const problem = (path: string, message: string) => {
    problems.push(`${inFolder(path)}: ${message}`)
  }
  const core = [...tagged.core]
  const capabilities = Object.fromEntries(
    Object.entries(tagged.capabilities).map(([name, list]) => [name, [...list]]),
  )
  const add = <T extends CoreEntry | LockEntry>(list: Shipped<T>[], entry: T, path: string) => {
    if (list.some(each => sameEntry(each.entry, entry))) return
    const other = list.find(each => each.revision === entry.revision)
    if (other !== undefined) {
      const [first] = other.releases
      problem(path, `isn't what v${first} has under that revision, so look into which one shipped`)
    } else list.push({ revision: entry.revision, entry, releases: [] })
  }
  // Two releases that each call something else slack 2, as one cut from an old branch could.
  for (const [name, list] of [['core', core] as const, ...Object.entries(capabilities)]) {
    list.forEach(({ revision, releases }, at) => {
      const [first] = list.slice(0, at).filter(each => each.revision === revision)
      if (first === undefined) return
      problems.push(
        `v${releases[0]} has another ${name} ${revision} than v${first.releases[0]}, so one ` +
          'revision would mean two things. Look into it first.',
      )
    })
  }
  const broken: Problem[] = []
  for (const [path, text] of snapshots) {
    const [, name, number] = /^([a-z][a-z0-9-]*)\/([1-9]\d*)\.json$/.exec(path) ?? []
    if (name === undefined) {
      problem(path, "isn't a snapshot, which is released/<name>/<revision>.json, so take it out")
      continue
    }
    let found: Snapshot
    try {
      found = readSnapshot(path, text)
    } catch (error) {
      if (!(error instanceof SpecError)) throw error
      broken.push(...error.problems)
      continue
    }
    const { entry } = found
    if (found.name !== name || entry.revision !== Number(number)) {
      problem(path, `holds ${found.name} ${entry.revision}, so put it back as it was`)
    } else if (shaOf(entry) !== entry.sha256) {
      problem(path, "its sha256 isn't what its surface and policy give, so put it back as it was")
    } else if (isCore(entry)) add(core, entry, path)
    else {
      capabilities[name] ??= []
      add(capabilities[name], entry, path)
    }
  }
  if (broken.length > 0) throw new SpecError(broken)
  return { released: sorted({ core, capabilities }), problems }
}

const contractsOf = (lock: Lock) =>
  new Map<string, CoreEntry | LockEntry>([
    ['core', lock.core],
    ...Object.entries(lock.capabilities),
  ])

// The snapshot, by its path, of each contract a tag has that the lock has moved past and released/
// hasn't got.
export function unfiled(
  snapshots: Snapshots,
  hosted: readonly Hosted[],
  now: Lock,
): Map<string, string> {
  const files = new Map<string, string>()
  const current = contractsOf(now)
  for (const { text, lock } of hosted) {
    const shipped = contractsOf(lock)
    for (const [path, snapshot] of snapshotsOf(text)) {
      const [name] = path.split('/')
      const [was, is] = [shipped.get(name), current.get(name)]
      const stillThere = was !== undefined && is !== undefined && sameEntry(was, is)
      if (!stillThere && !snapshots.has(path) && !files.has(path)) files.set(path, snapshot)
    }
  }
  return files
}

function sorted({ core, capabilities }: Released): Released {
  const byRevision = <T>(list: readonly Shipped<T>[]) =>
    [...list].sort((a, b) => a.revision - b.revision)
  return {
    core: byRevision(core),
    capabilities: Object.fromEntries(
      Object.entries(capabilities).map(([name, list]) => [name, byRevision(list)]),
    ),
  }
}

// What each of these releases shipped, read from its own lock rather than from the snapshots, given
// oldest first.
export function releasedByTags(locks: readonly (readonly [string, Lock])[]): Released {
  const core: Shipped<CoreEntry>[] = []
  const capabilities: Record<string, Shipped<LockEntry>[]> = {}
  const add = <T extends CoreEntry | LockEntry>(list: Shipped<T>[], entry: T, release: string) => {
    const place = list.findIndex(each => sameEntry(each.entry, entry))
    if (place === -1) list.push({ revision: entry.revision, entry, releases: [release] })
    else list[place] = { ...list[place], releases: [...list[place].releases, release] }
  }
  for (const [release, lock] of locks) {
    add(core, lock.core, release)
    for (const [name, entry] of Object.entries(lock.capabilities)) {
      capabilities[name] ??= []
      add(capabilities[name], entry, release)
    }
  }
  return sorted({ core, capabilities })
}

// Each snapshot that's gone or different from the base's, whose files are given by path with the id
// git has for each, and each new one that isn't, byte for byte, what a tag here gives. A snapshot
// is only ever added from a tag and never edited, so any difference is wrong whatever it says.
export function snapshotsUnlikeBase(
  snapshots: Snapshots,
  base: ReadonlyMap<string, string>,
  hosted: readonly Hosted[],
): string[] {
  const tagged = hosted.map(({ text }) => snapshotsOf(text))
  return [
    ...[...base].flatMap(([path, id]) => {
      const text = snapshots.get(path)
      if (text === undefined) {
        return [`${inFolder(path)}: is gone, so put it back as the base has it`]
      }
      if (hasBlobId(text, id)) return []
      return [`${inFolder(path)}: changed, so put it back as the base has it`]
    }),
    ...[...snapshots]
      .filter(([path, text]) => !base.has(path) && !tagged.some(files => files.get(path) === text))
      .map(([path]) => `${inFolder(path)}: no release tag here has it like this, so take it out`),
  ]
}

// Whether id is the one git gives a file with this text, so a whole folder is compared from one
// listing.
export function hasBlobId(text: string, id: string): boolean {
  const bytes = Buffer.from(text, 'utf8')
  const hash = createHash(id.length === 64 ? 'sha256' : 'sha1')
  return hash.update(`blob ${bytes.length}\0`).update(bytes).digest('hex') === id
}

// One way the contract now takes away something that shipped. name is core or the capability, and
// shipped says which release promised it, as "2.0.0 shipped slack 1".
export interface Breach {
  readonly name: string
  readonly line: string
  readonly shipped: string
}

// A line without the old value it names, so what two releases promised of one thing, each with a
// value of its own, is still one breach.
export const breachKey = (line: string) => line.replace(/ from \S.*? to /g, ' to ')

// Everything the lock now takes away from any contract that shipped, each once, by the newest
// release that had it.
export function releasedBreaches(
  released: Released,
  now: Pick<Lock, 'core' | 'capabilities'>,
): Breach[] {
  const against = <T>(name: string, list: readonly Shipped<T>[], cut: (was: T) => string[]) => {
    const seen = new Set<string>()
    return [...list].reverse().flatMap(({ revision, entry, releases }) =>
      cut(entry).flatMap(line => {
        if (seen.has(breachKey(line))) return []
        seen.add(breachKey(line))
        return [
          { name, line, shipped: `${releases.at(-1) ?? 'a release'} shipped ${name} ${revision}` },
        ]
      }),
    )
  }
  const { capabilities: all } = now
  const newest = Object.fromEntries(
    Object.entries(released.capabilities).flatMap(([name, list]) =>
      list.slice(-1).map(({ entry }) => [name, entry]),
    ),
  )
  return [
    ...against('core', released.core, was => coreNarrowing(was.surface, now.core.surface)),
    ...Object.entries(released.capabilities).flatMap(([name, list]) => {
      const is = Object.hasOwn(now.capabilities, name) ? now.capabilities[name] : undefined
      if (is !== undefined) {
        return [
          ...against(name, list, was => [
            ...entryNarrowing(was, is),
            ...openedEnums(was.surface, is.surface),
          ]),
          // What's new in ui is new to the newest release, whatever the ones before it had.
          ...(name === 'ui' ? against(name, list.slice(-1), () => uiRefused(newest, all)) : []),
        ]
      }
      // It goes from core.json, so that's the file to edit.
      return against(name, list, () => [`the capability ${name} is gone`]).map(each => ({
        ...each,
        name: 'core',
      }))
    }),
  ]
}
