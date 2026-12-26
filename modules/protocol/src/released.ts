// The contracts that have shipped, in released/ beside the specs: released/<name>/<revision>.json
// for each revision of the core and of each capability a release has, with its entry of the wire
// lock value for value, as the release's own tag has it. They're the promises a change is held to,
// whatever the base says, and they're in every checkout, so a clone with no history and no network
// holds a change to them too.
//
// releases.json says which release shipped which revision, and the tags stay the proof: a snapshot
// only comes from --record-release, which reads the tag's lock, and it never changes after that.
// One file for each revision rather than each release means a release that changes nothing adds
// nothing. A snapshot says which form of the lock it was written in, lockVersion, so a later form
// can read it as it is and it's never rewritten.
import { createHash } from 'node:crypto'
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { join, relative, sep } from 'node:path'

import type { Problem } from './check.ts'
import { SpecError } from './check.ts'
import { coreNarrowing, entryNarrowing, openedEnums, uiRefused } from './compare.ts'
import type { CoreEntry, Lock, LockEntry } from './lock.ts'
import { contractSha, coreSha, readCoreEntry, readEntry, readLock, sameEntry } from './lock.ts'
import type { Releases } from './releases.ts'

export const releasedFolder = 'released'

// One contract that shipped, with the releases that had it, oldest first.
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
        generatedBy: 'node modules/protocol/generate.ts --record-release',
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

// What has shipped, from the files in released/ and the release table given, for something that
// makes a file from the specs outside a run, which would refuse a problem here.
export function loadReleased(protocol: string, table: Releases): Released {
  const { released, problems } = readReleased(loadSnapshots(protocol), table)
  if (problems.length > 0) throw new Error(problems.join('\n'))
  return released
}

// What the release table and the snapshots say has shipped, with each way the two don't agree or a
// snapshot doesn't agree with itself. It only needs the files, so it holds in any clone. A snapshot
// that doesn't read at all throws, as a promise that can't be read isn't one that can be skipped.
export function readReleased(
  snapshots: Snapshots,
  table: Releases,
): { released: Released; problems: string[] } {
  const problems: string[] = []
  const problem = (path: string, message: string) => {
    problems.push(`${inFolder(path)}: ${message}`)
  }
  const wanted = new Map<string, { name: string; revision: number; releases: string[] }>()
  for (const row of table.releases) {
    for (const [name, revision] of [['core', row.core], ...Object.entries(row.capabilities)]) {
      const at = pathOf(String(name), Number(revision))
      const found = wanted.get(at) ?? {
        name: String(name),
        revision: Number(revision),
        releases: [],
      }
      found.releases.push(row.bifrost)
      wanted.set(at, found)
    }
  }

  const core: Shipped<CoreEntry>[] = []
  const capabilities: Record<string, Shipped<LockEntry>[]> = {}
  const broken: Problem[] = []
  const asWritten = 'so put it back as --record-release wrote it'
  for (const [path, text] of snapshots) {
    const [, name, number] = /^([a-z][a-z0-9-]*)\/([1-9]\d*)\.json$/.exec(path) ?? []
    if (name === undefined) {
      problem(path, "isn't a snapshot, which is released/<name>/<revision>.json, so take it out")
      continue
    }
    const row = wanted.get(path)
    if (row === undefined) {
      problem(path, `no row has ${name} ${number}, so take it out`)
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
      problem(path, `holds ${found.name} ${entry.revision}, not ${name} ${number}, ${asWritten}`)
      continue
    }
    if (shaOf(entry) !== entry.sha256) {
      problem(path, `its sha256 isn't what its surface and policy give, ${asWritten}`)
    }
    const shipped = { revision: entry.revision, releases: row.releases }
    if (isCore(entry)) core.push({ ...shipped, entry })
    else {
      capabilities[name] ??= []
      capabilities[name].push({ ...shipped, entry })
    }
  }
  if (broken.length > 0) throw new SpecError(broken)
  for (const [path, { name, revision, releases }] of wanted) {
    if (snapshots.has(path)) continue
    const [first] = releases
    problem(
      path,
      `isn't there, though ${first} shipped ${name} ${revision}, so put it back, or take out ` +
        `${first}'s row and run --record-release v${first}`,
    )
  }
  return { released: sorted({ core, capabilities }), problems }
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

// Each contract of the lock at a release's tag, whose text is given, that has a snapshot here
// saying something else under the same revision.
export function snapshotsUnlikeTag(
  snapshots: Snapshots,
  release: string,
  text: string,
): { file: string; name: string; revision: number }[] {
  const lock = readLock(text, `wire.lock.json at v${release}`)
  return [['core', lock.core] as const, ...Object.entries(lock.capabilities)].flatMap(
    ([name, entry]) => {
      const path = pathOf(name, entry.revision)
      const have = snapshots.get(path)
      if (have === undefined) return []
      const found = readSnapshot(path, have)
      if (found.name === name && sameEntry(found.entry, entry)) return []
      return [{ file: inFolder(path), name, revision: entry.revision }]
    },
  )
}

// Each snapshot that's gone or different from the base's, whose files are given by path with the id
// git has for each. A snapshot is never edited, only added, so any difference is wrong whatever
// it says.
export function snapshotsUnlikeBase(
  snapshots: Snapshots,
  base: ReadonlyMap<string, string>,
): string[] {
  return [...base].flatMap(([path, id]) => {
    const text = snapshots.get(path)
    if (text === undefined) return [`${inFolder(path)}: is gone, so put it back as the base has it`]
    if (hasBlobId(text, id)) return []
    return [`${inFolder(path)}: changed, so put it back as the base has it`]
  })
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
        return [{ name, line, shipped: `${releases.at(-1)} shipped ${name} ${revision}` }]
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
