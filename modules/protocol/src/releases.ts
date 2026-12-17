// The release table, releases.json beside the specs, which the generator owns. It holds the
// framework 1 baseline, the capability revisions every supported host has, and a row for each
// Bifrost release that bundles the module host, with the core's and each capability's revision as
// that release's wire.lock.json has them. Rows only ever come from --record-release, which reads
// the tag's lock with git, and a row on the base never changes. The baseline is set by hand and
// reviewed, like the lock's seed, as it's what the first release with the module host really
// ships (user decision, 2026-12-17): it can change while the base has no row, never goes above the
// lock, has to match the first row once there is one and stays as it is from then on. A tag
// whose tree has no wire.lock.json came before the lock, when no Release build bundled the host,
// so it needs no row.
import { existsSync, readFileSync } from 'node:fs'
import { join, relative } from 'node:path'

import { fileAt, isShallow, tagCommit, tags } from './base.ts'
import { pathText, SpecError } from './check.ts'
import type { Problem } from './check.ts'
import { readLock } from './lock.ts'
import type { Lock } from './lock.ts'

export interface ReleaseRow {
  // The release's version, such as 1.8.0, whose tag is v1.8.0.
  bifrost: string
  core: number
  capabilities: Record<string, number>
}

export interface Releases {
  // The revisions every supported host of a framework has, by framework, which is only 1 so far.
  baselines: Record<string, Record<string, number>>
  // Oldest first.
  releases: ReleaseRow[]
}

export const releasesName = 'releases.json'

// The one framework there is, the only one with a baseline.
export const framework = '1'

// --record-release or --check-release couldn't do what it was asked, such as a tag that isn't
// there.
export class ReleaseError extends Error {}

const versionPattern = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/
const namePattern = /^[a-z][a-z0-9-]{1,39}$/

const isObject = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value)
const isRevision = (value: unknown) => Number.isSafeInteger(value) && (value as number) >= 1

// A revision a record has under its own name, so a name such as constructor can't read one from
// Object's prototype.
const own = (revisions: Record<string, number>, name: string): number | undefined =>
  (Object.hasOwn(revisions, name) ? revisions[name] : undefined)

// Reads releases.json, or throws a SpecError with every problem it has, each by its key path.
export function readReleases(text: string, file = releasesName): Releases {
  const problems: Problem[] = []
  const fail = (path: (string | number)[], message: string) => {
    problems.push({ file, path: pathText(path), message })
  }
  let value: unknown
  try {
    value = JSON.parse(text)
  } catch (error) {
    throw new SpecError([{ file, path: '', message: `isn't JSON: ${(error as Error).message}` }])
  }
  const keys = (at: (string | number)[], object: Record<string, unknown>, allowed: string[]) => {
    for (const key of Object.keys(object).filter(each => !allowed.includes(each))) {
      fail([...at, key], `isn't a key ${at.length === 0 ? file : pathText(at)} takes`)
    }
    for (const key of allowed.filter(each => !Object.hasOwn(object, each))) {
      fail(at, `needs ${key}`)
    }
  }
  const revisions = (at: (string | number)[], given: unknown) => {
    if (!isObject(given)) {
      fail(at, 'needs to be an object of revisions by capability')
      return
    }
    for (const [name, revision] of Object.entries(given)) {
      if (!namePattern.test(name)) fail([...at, name], 'isn\'t a capability\'s name')
      else if (!isRevision(revision)) fail([...at, name], 'needs to be a whole number from 1')
    }
  }
  if (!isObject(value)) {
    fail([], 'needs to be an object with baselines and releases')
  } else {
    keys([], value, ['baselines', 'releases'])
    const { baselines, releases } = value
    if (isObject(baselines)) {
      for (const [name, baseline] of Object.entries(baselines)) {
        if (name !== framework) {
          fail(['baselines', name], 'isn\'t a framework, as 1 is the only one')
        } else {
          revisions(['baselines', name], baseline)
        }
      }
      if (!Object.hasOwn(baselines, framework)) fail(['baselines'], 'needs framework 1\'s')
    } else if (baselines !== undefined) {
      fail(['baselines'], 'needs to be an object of baselines by framework')
    }
    if (Array.isArray(releases)) {
      releases.forEach((row: unknown, place) => {
        const at = ['releases', place]
        if (!isObject(row)) {
          fail(at, 'needs to be a row with bifrost, core and capabilities')
          return
        }
        keys(at, row, ['bifrost', 'core', 'capabilities'])
        if (Object.hasOwn(row, 'bifrost') &&
          (typeof row.bifrost !== 'string' || !versionPattern.test(row.bifrost))) {
          fail([...at, 'bifrost'], 'needs to be a version such as 1.8.0')
        }
        if (Object.hasOwn(row, 'core') && !isRevision(row.core)) {
          fail([...at, 'core'], 'needs to be a whole number from 1')
        }
        if (Object.hasOwn(row, 'capabilities')) revisions([...at, 'capabilities'], row.capabilities)
      })
    } else if (releases !== undefined) {
      fail(['releases'], 'needs to be a list of rows, oldest first')
    }
  }
  if (problems.length > 0) throw new SpecError(problems)
  return value as unknown as Releases
}

// The protocol folder's releases.json. A missing table is an error rather than an empty one, or
// deleting it would take every row with it.
export function loadReleases(protocol: string): Releases {
  const path = join(protocol, releasesName)
  if (!existsSync(path)) {
    throw new SpecError([{ file: releasesName, path: '', message: 'isn\'t there, so put back ' +
      'the committed one' }])
  }
  return readReleases(readFileSync(path, 'utf8'))
}

// releases.json as the generator writes it, with each row's keys in one order.
export function releasesText(table: Releases): string {
  const written = {
    baselines: table.baselines,
    releases: table.releases.map(({ bifrost, core, capabilities }) =>
      ({ bifrost, core, capabilities })),
  }
  return `${JSON.stringify(written, null, 2)}\n`
}

// Below zero when version a came before b, above when after, and zero for the same release.
export function compareVersions(a: string, b: string): number {
  const parts = (version: string) => version.split('.').map(Number)
  const [first, second] = [parts(a), parts(b)]
  for (let place = 0; place < 3; place += 1) {
    if (first[place] !== second[place]) return first[place] - second[place]
  }
  return 0
}

export const tagOf = (version: string) => `v${version}`

// The version a release tag names, such as 1.8.0 for v1.8.0, or undefined for any other tag.
export function versionOf(tag: string): string | undefined {
  const version = tag.startsWith('v') ? tag.slice(1) : undefined
  return version !== undefined && versionPattern.test(version) ? version : undefined
}

// The row a release's lock gives, reading only the revisions, so a lock in a later form still
// reads. where says which lock it is, for the error.
export function rowFromLock(version: string, text: string, where: string): ReleaseRow {
  const unreadable = (why: string) => new ReleaseError(`${where} can't be read: ${why}`)
  let lock: unknown
  try {
    lock = JSON.parse(text)
  } catch (error) {
    throw unreadable((error as Error).message)
  }
  const core = isObject(lock) && isObject(lock.core) ? lock.core.revision : undefined
  if (!isRevision(core)) throw unreadable('core.revision isn\'t a whole number from 1')
  const entries = isObject(lock) && isObject(lock.capabilities) ? lock.capabilities : undefined
  if (entries === undefined) throw unreadable('it has no capabilities')
  const capabilities: Record<string, number> = {}
  for (const [name, entry] of Object.entries(entries)) {
    const revision = isObject(entry) ? entry.revision : undefined
    if (!isRevision(revision)) {
      throw unreadable(`capabilities.${name}.revision isn't a whole number from 1`)
    }
    capabilities[name] = revision as number
  }
  return { bifrost: version, core: core as number, capabilities }
}

// What a local tag says of a release: undefined when there's no such tag here, null when its tree
// has no lock, so the release needs no row, and otherwise the row its lock gives.
export type AtTag = (version: string) => ReleaseRow | null | undefined

// Reads each release's tag here, with its lock at lockFile, a path from the repo's root. flag
// starts any error git gives reading it, naming what asked.
export function tagReader(repo: string, lockFile: string, flag: string): AtTag {
  return version => {
    const tag = tagOf(version)
    const commit = tagCommit(repo, tag)
    if (commit === undefined) return undefined
    const text = fileAt(repo, commit, lockFile, flag)
    return text === undefined ? null : rowFromLock(version, text, `${lockFile} at ${tag}`)
  }
}

// Each line where subject's revisions differ from other's, such as "1.8.0 has slack at 1, but the
// lock at v1.8.0 has 2".
function differences(subject: string, other: string, mine: Record<string, number>,
  theirs: Record<string, number>): string[] {
  const names = [...new Set([...Object.keys(mine), ...Object.keys(theirs)])]
  return names.flatMap(name => {
    const [have, want] = [own(mine, name), own(theirs, name)]
    if (have === want) return []
    if (want === undefined) {
      return [`${subject} has ${name} at ${have}, which ${other} doesn't have`]
    }
    if (have === undefined) return [`${subject} has no ${name}, but ${other} has it at ${want}`]
    return [`${subject} has ${name} at ${have}, but ${other} has ${want}`]
  })
}

const sameRow = (a: ReleaseRow, b: ReleaseRow) => a.bifrost === b.bifrost && a.core === b.core &&
  differences('', '', a.capabilities, b.capabilities).length === 0

const baselineName = `the framework ${framework} baseline`

// Each way the table breaks its rules against the lock the generator writes, by releases.json:
// rows out of release order, a revision above the lock, a baseline that isn't what the first row
// ships, a row or a frozen baseline that differs from the base's, and a row that isn't what its
// tag's lock says, where the tag is here. base is the table at the base commit, if it has one.
export function tableProblems(table: Releases, lock: Lock, base: Releases | undefined,
  atTag: AtTag, lockFile: string): string[] {
  const problems: string[] = []
  const rows = table.releases
  rows.forEach((row, place) => {
    const before = rows[place - 1]
    if (before === undefined) return
    const order = compareVersions(before.bifrost, row.bifrost)
    if (order === 0) problems.push(`${row.bifrost} has two rows`)
    else if (order > 0) problems.push(`${row.bifrost} comes after ${before.bifrost}, out of order`)
  })

  const locked = Object.fromEntries(Object.entries(lock.capabilities).map(([name, entry]) =>
    [name, entry.revision]))
  const aboveLock = (subject: string, revisions: Record<string, number>) => {
    for (const [name, revision] of Object.entries(revisions)) {
      const has = own(locked, name)
      if (has === undefined) problems.push(`${subject} has ${name}, which the lock doesn't have`)
      else if (revision > has) {
        problems.push(`${subject} has ${name} at ${revision}, above the lock's ${has}`)
      }
    }
  }
  const baseline = table.baselines[framework]
  aboveLock(baselineName, baseline)
  for (const row of rows) {
    if (row.core > lock.core.revision) {
      problems.push(`${row.bifrost} has core at ${row.core}, above the lock's ` +
        `${lock.core.revision}`)
    }
    aboveLock(row.bifrost, row.capabilities)
  }

  const first = rows[0]
  if (first !== undefined) {
    problems.push(...differences(baselineName, `${first.bifrost}, the first release with the ` +
      'module host,', baseline, first.capabilities))
  }

  if (base !== undefined) {
    for (const was of base.releases) {
      const now = rows.find(row => row.bifrost === was.bifrost)
      if (now === undefined) problems.push(`the row for ${was.bifrost} is gone`)
      else if (!sameRow(now, was)) problems.push(`the row for ${was.bifrost} changed`)
    }
    const frozen = base.releases.length > 0
    if (frozen && differences('', '', baseline, base.baselines[framework]).length > 0) {
      problems.push(`${baselineName} changed after the first row froze it`)
    }
  }

  for (const row of rows) {
    const tagged = atTag(row.bifrost)
    const tag = tagOf(row.bifrost)
    if (tagged === null) {
      problems.push(`${tag} has no ${lockFile}, so ${row.bifrost} needs no row`)
    } else if (tagged !== undefined) {
      const other = `the lock at ${tag}`
      if (tagged.core !== row.core) {
        problems.push(`${row.bifrost} has core at ${row.core}, but ${other} has ${tagged.core}`)
      }
      problems.push(...differences(row.bifrost, other, row.capabilities, tagged.capabilities))
    }
  }
  return problems.map(line => `${releasesName}: ${line}`)
}

// The table with the row for tag appended, read from that tag's lock at lockFile. Throws
// ReleaseError for a tag that isn't a release's, isn't here, has no lock or already has its row.
export function recordRelease(repo: string, table: Releases, tag: string,
  lockFile: string): { table: Releases; row: ReleaseRow } {
  const flag = '--record-release'
  const version = versionOf(tag)
  if (version === undefined) {
    throw new ReleaseError(`${flag}: "${tag}" isn't a release tag such as v1.8.0`)
  }
  if (table.releases.some(row => row.bifrost === version)) {
    throw new ReleaseError(`${flag}: ${releasesName} already has ${version}`)
  }
  const row = tagReader(repo, lockFile, flag)(version)
  if (row === undefined) {
    throw new ReleaseError(`${flag}: there's no tag ${tag} here, so fetch the tags first`)
  }
  if (row === null) throw new ReleaseError(`${flag}: ${tag} has no ${lockFile}, so it needs no row`)
  return { table: { ...table, releases: [...table.releases, row] }, row }
}

export interface ReleaseCheck {
  // What the check found, when it passes.
  lines: string[]
  // Why a release can't start yet. When there's any, the check fails.
  refused: string[]
}

// The Release workflow's check, run with the full history: the table keeps its rules with every
// row held to its tag, and the newest release tag that needs a row has one, so the table is never
// more than one release behind. With no row yet, the release about to start is the first with the
// module host, so the baseline has to be what it ships. It reads the checkout's lock, which CI
// has already held to the specs, and the checkout's table, and needs no base.
export function releaseCheck(protocol: string, repo: string): ReleaseCheck {
  const flag = '--check-release'
  const lockPath = join(protocol, 'wire.lock.json')
  const lockFile = relative(repo, lockPath)
  const table = loadReleases(protocol)
  if (!existsSync(lockPath)) {
    throw new SpecError([{ file: 'wire.lock.json', path: '', message: 'isn\'t there, so put ' +
      'back the committed one' }])
  }
  const lock = readLock(readFileSync(lockPath, 'utf8'))
  if (isShallow(repo)) {
    return { lines: [], refused: [`${flag}: this clone is shallow, so it can't see every tag. ` +
      'Fetch the full history first, as fetch-depth: 0 does.'] }
  }
  const atTag = tagReader(repo, lockFile, flag)
  const refused = tableProblems(table, lock, undefined, atTag, lockFile)
  for (const row of table.releases) {
    if (atTag(row.bifrost) === undefined) {
      refused.push(`${releasesName}: ${row.bifrost} has no tag ${tagOf(row.bifrost)} here`)
    }
  }
  const lines: string[] = []
  const newest = tags(repo).flatMap(tag => versionOf(tag) ?? [])
    .sort(compareVersions).at(-1)
  if (newest === undefined) {
    lines.push('There\'s no release tag yet, so no row is needed.')
  } else if (atTag(newest) === null) {
    lines.push(`The newest tag, ${tagOf(newest)}, has no ${lockFile}, so it needs no row.`)
  } else if (table.releases.some(row => row.bifrost === newest)) {
    lines.push(`The newest tag, ${tagOf(newest)}, has its row.`)
  } else {
    const file = relative(repo, join(protocol, releasesName))
    refused.push(`${tagOf(newest)} has no row in ${file}. Run node modules/protocol/` +
      `generate.ts --record-release ${tagOf(newest)}, merge what it writes, then release.`)
  }
  if (table.releases.length === 0 && refused.length === 0) {
    const locked = Object.fromEntries(Object.entries(lock.capabilities).map(([name, entry]) =>
      [name, entry.revision]))
    const differ = differences(baselineName, 'this release', table.baselines[framework], locked)
    if (differ.length > 0) {
      refused.push(...differ.map(line => `${releasesName}: ${line}`),
        `This is the first release with the module host, so set ${baselineName} to what it ` +
          'ships.')
    } else {
      lines.push(`With no row yet, this is the first release with the module host, and ` +
        `${baselineName} is what it ships.`)
    }
  }
  return { lines, refused }
}

