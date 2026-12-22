// The release table, releases.json beside the specs, which the generator owns. It says which
// revisions each release shipped, and released/ beside it holds what each of those was
// (released.ts). It holds the framework 1 baseline, the capability revisions every supported host
// has, and a row for each Bifrost release that bundles the module host, with the core's and each
// capability's revision as that release's wire.lock.json has them. Rows only ever come from
// --record-release, which reads the tag's lock with git and puts the row in release order, so a
// release that was missed can still get its row, and a row on the base never changes. The baseline
// is set by hand and reviewed, like the lock's seed, as it's what the first release with the module
// host really ships (user decision, 2026-12-17): it can change while the base has no row, never
// goes above the lock, has to match the first row once there is one and stays as it is from then
// on. A tag whose tree has no wire.lock.json anywhere came before the lock, when no Release build
// bundled the host, so it needs no row, but only before the first release that has one: a later one
// without a lock is something to look into. The table is for the CLI and the docs, as a build only
// knows the releases before it, so the app never names one (user decision, 2026-12-17).
import { existsSync, readFileSync } from 'node:fs'
import { dirname, join, relative } from 'node:path'

import { fileAt, isShallow, protocolLocks, tagCommit, tags } from './base.ts'
import type { Problem } from './check.ts'
import { pathText, SpecError } from './check.ts'
import type { Lock } from './lock.ts'
import { readLock } from './lock.ts'
import { laterUI } from './model.ts'
import { specFile } from './plan.ts'
import type { Snapshots } from './released.ts'
import {
  loadSnapshots,
  readReleased,
  releasedBreaches,
  releasedByTags,
  snapshotsOf,
  snapshotsUnlikeTag,
} from './released.ts'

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
  Object.hasOwn(revisions, name) ? revisions[name] : undefined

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
      if (!namePattern.test(name)) fail([...at, name], "isn't a capability's name")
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
          fail(['baselines', name], "isn't a framework, as 1 is the only one")
        } else {
          revisions(['baselines', name], baseline)
        }
      }
      if (!Object.hasOwn(baselines, framework)) {
        fail(['baselines'], "needs framework 1's baseline")
      }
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
        if (
          Object.hasOwn(row, 'bifrost') &&
          (typeof row.bifrost !== 'string' || !versionPattern.test(row.bifrost))
        ) {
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
    throw new SpecError([
      { file: releasesName, path: '', message: "isn't there, so put back " + 'the committed one' },
    ])
  }
  return readReleases(readFileSync(path, 'utf8'))
}

// releases.json as the generator writes it, with each row's keys in one order.
export function releasesText(table: Releases): string {
  const written = {
    baselines: table.baselines,
    releases: table.releases.map(({ bifrost, core, capabilities }) => ({
      bifrost,
      core,
      capabilities,
    })),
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
  if (!isRevision(core)) throw unreadable("core.revision isn't a whole number from 1")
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

// What a release's tag says of its lock: its text and the row it gives, with where the tag's tree
// keeps it, which is an older path when the protocol folder has moved since; no wire.lock.json
// anywhere, as before the module host; or locks it can't place, either in more than one protocol
// folder (folders) or outside any.
export type TagLock =
  | { found: 'lock'; row: ReleaseRow; path: string; text: string }
  | { found: 'none' }
  | { found: 'unclear'; paths: string[]; folders: boolean }

// What a local tag says of a release, or undefined when there's no such tag here.
export type AtTag = (version: string) => TagLock | undefined

// Why a tag's lock can't be placed, such as "v1.9.0 has a protocol folder at a and at b".
function unclear(tag: string, found: { paths: string[]; folders: boolean }): string {
  if (found.folders) {
    return `${tag} has a protocol folder at ${found.paths.map(dirname).join(' and at ')}`
  }
  return `${tag} has ${found.paths.join(' and ')} but no protocol folder around it`
}

// Reads each release's tag here, once each: its lock at lockFile, a path from the repo's root,
// or when the tag's tree has none there, the lock in its one protocol folder, wherever that was
// then. flag starts any error git gives reading it, naming what asked.
export function tagReader(repo: string, lockFile: string, flag: string): AtTag {
  const read = (version: string): TagLock | undefined => {
    const tag = tagOf(version)
    const commit = tagCommit(repo, tag)
    if (commit === undefined) return undefined
    const lockAt = (path: string, text: string): TagLock => ({
      found: 'lock',
      row: rowFromLock(version, text, `${path} at ${tag}`),
      path,
      text,
    })
    const text = fileAt(repo, commit, lockFile, flag)
    if (text !== undefined) return lockAt(lockFile, text)
    const { locks, folders } = protocolLocks(repo, commit, flag)
    const [only] = folders
    const moved = folders.length === 1 ? fileAt(repo, commit, only, flag) : undefined
    if (moved !== undefined) return lockAt(only, moved)
    if (folders.length > 1) return { found: 'unclear', paths: folders, folders: true }
    if (locks.length > 0) return { found: 'unclear', paths: locks, folders: false }
    return { found: 'none' }
  }
  const seen = new Map<string, TagLock | undefined>()
  return version => {
    if (!seen.has(version)) seen.set(version, read(version))
    return seen.get(version)
  }
}

// Each line where subject's revisions differ from other's, such as "1.8.0 has slack at 1, but the
// lock at v1.8.0 has 2".
function differences(
  subject: string,
  other: string,
  mine: Record<string, number>,
  theirs: Record<string, number>,
): string[] {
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

const sameRow = (a: ReleaseRow, b: ReleaseRow) =>
  a.bifrost === b.bifrost &&
  a.core === b.core &&
  differences('', '', a.capabilities, b.capabilities).length === 0

const baselineName = `the framework ${framework} baseline`

// A row that's wrong comes out and goes back in from its tag, the only place a row comes from.
const recordAgain = (version: string) =>
  `so take out its row and run --record-release ${tagOf(version)}`

// Each way the table breaks its rules against the lock the generator writes, by releases.json,
// each saying what to do about it: rows out of release order, a revision above the lock, a row or
// a frozen baseline that differs from the base's, a baseline that isn't what the first row ships,
// and a row that isn't what its tag's lock says, where the tag is here. base is the table at the
// base commit, if it has one. A row that tagged picks has to have its tag here too, which is every
// row when recording one or checking a release and each new one otherwise, so a row no tag backs
// can't get in or stay.
export function tableProblems(
  table: Releases,
  lock: Lock,
  base: Releases | undefined,
  atTag: AtTag,
  tagged: (row: ReleaseRow) => boolean = () => false,
): string[] {
  const problems: string[] = []
  const rows = table.releases
  rows.forEach((row, place) => {
    const before = rows[place - 1]
    if (before === undefined) return
    const order = compareVersions(before.bifrost, row.bifrost)
    if (order === 0) problems.push(`${row.bifrost} has two rows, so take one out`)
    else if (order > 0) {
      problems.push(
        `${row.bifrost} comes after ${before.bifrost}, so put the rows in release ` + 'order',
      )
    }
  })

  const locked = Object.fromEntries(
    Object.entries(lock.capabilities).map(([name, entry]) => [name, entry.revision]),
  )
  const aboveLock = (
    subject: string,
    revisions: Record<string, number>,
    action: (has?: number) => string,
  ) => {
    for (const [name, revision] of Object.entries(revisions)) {
      const has = own(locked, name)
      if (has === undefined) {
        problems.push(`${subject} has ${name}, which the lock doesn't have, ${action()}`)
      } else if (revision > has) {
        problems.push(
          `${subject} has ${name} at ${revision}, above the lock's ${has}, ` + action(has),
        )
      }
    }
  }
  const baseline = table.baselines[framework]
  aboveLock(baselineName, baseline, has =>
    has === undefined ? 'so take it out' : `so lower it to ${has}`,
  )
  for (const row of rows) {
    if (row.core > lock.core.revision) {
      problems.push(
        `${row.bifrost} has core at ${row.core}, above the lock's ` +
          `${lock.core.revision}, ${recordAgain(row.bifrost)}`,
      )
    }
    aboveLock(row.bifrost, row.capabilities, () => recordAgain(row.bifrost))
  }

  if (base !== undefined) {
    for (const was of base.releases) {
      const now = rows.find(row => row.bifrost === was.bifrost)
      const put = 'so put it back as the base has it'
      if (now === undefined) problems.push(`the row for ${was.bifrost} is gone, ${put}`)
      else if (!sameRow(now, was)) problems.push(`the row for ${was.bifrost} changed, ${put}`)
    }
  }
  // Once the base has a row, the baseline froze with the first of them.
  const frozen = base !== undefined && base.releases.length > 0 ? base : undefined
  const moved =
    frozen !== undefined && differences('', '', baseline, frozen.baselines[framework]).length > 0
  if (moved) {
    problems.push(`${baselineName} changed after the first row froze it, so put back the base's`)
  }
  const first = rows[0]
  if (first !== undefined && !moved) {
    // Before that it follows the first row, but a release that was missed and comes before the
    // row it froze with can't move it.
    const action =
      frozen === undefined
        ? `so set the baseline to ${first.bifrost}'s`
        : `and the baseline froze with ${frozen.releases[0].bifrost}, so look into it before ` +
          'changing either'
    problems.push(
      ...differences(
        baselineName,
        `${first.bifrost}, the first release with the ` + 'module host,',
        baseline,
        first.capabilities,
      ).map(line => `${line}, ${action}`),
    )
  }

  for (const row of rows) {
    const found = atTag(row.bifrost)
    const tag = tagOf(row.bifrost)
    if (found === undefined) {
      if (tagged(row)) {
        problems.push(
          `${row.bifrost} has no tag ${tag} here, so fetch the tags or take out ` + 'its row',
        )
      }
    } else if (found.found === 'none') {
      problems.push(`${tag} has no wire.lock.json, so take out ${row.bifrost}'s row`)
    } else if (found.found === 'unclear') {
      problems.push(`${unclear(tag, found)}, so look into it before keeping ${row.bifrost}'s row`)
    } else {
      const other = `the lock at ${tag}`
      const unlike = differences(row.bifrost, other, row.capabilities, found.row.capabilities)
      if (found.row.core !== row.core) {
        unlike.unshift(`${row.bifrost} has core at ${row.core}, but ${other} has ${found.row.core}`)
      }
      problems.push(...unlike.map(line => `${line}, ${recordAgain(row.bifrost)}`))
    }
  }
  return problems.map(line => `${releasesName}: ${line}`)
}

// The table with the row for tag in release order, read from that tag's lock, at lockFile or
// wherever the tag's protocol folder was. Every other row stays as it is, and so does the
// baseline, so a release that was missed can get its row later. Throws ReleaseError for a tag
// that isn't a release's, isn't here, has no lock it can read or already has its row. It also gives
// the snapshot of each contract the release is the first to ship, and throws when one of its
// contracts has a revision another release gave to something else.
export function recordRelease(
  repo: string,
  table: Releases,
  tag: string,
  lockFile: string,
  snapshots: Snapshots,
): { table: Releases; row: ReleaseRow; added: Map<string, string> } {
  const flag = '--record-release'
  const version = versionOf(tag)
  if (version === undefined) {
    throw new ReleaseError(`${flag}: "${tag}" isn't a release tag such as v1.8.0`)
  }
  if (table.releases.some(row => row.bifrost === version)) {
    throw new ReleaseError(
      `${flag}: ${releasesName} already has ${version}, so there's ` + 'nothing to record',
    )
  }
  const found = tagReader(repo, lockFile, flag)(version)
  if (found === undefined) {
    throw new ReleaseError(`${flag}: there's no tag ${tag} here, so fetch the tags first`)
  }
  if (found.found === 'none') {
    throw new ReleaseError(`${flag}: ${tag} has no wire.lock.json, so there's no row to record`)
  }
  if (found.found === 'unclear') {
    throw new ReleaseError(
      `${flag}: ${unclear(tag, found)}, so it can't tell which lock to ` + 'record',
    )
  }
  const [another] = snapshotsUnlikeTag(snapshots, version, found.text)
  if (another !== undefined) {
    const { name, revision } = another
    const row = table.releases.find(
      each => (name === 'core' ? each.core : own(each.capabilities, name)) === revision,
    )
    throw new ReleaseError(
      `${flag}: ${tag} has another ${name} ${revision} than ${another.file}` +
        (row === undefined ? '' : `, which ${row.bifrost} shipped`) +
        ', so one revision would mean two things. Look into it before recording either.',
    )
  }
  const added = [...snapshotsOf(found.text)].filter(([path]) => !snapshots.has(path))
  const releases = [...table.releases]
  const after = releases.findIndex(row => compareVersions(row.bifrost, version) > 0)
  releases.splice(after === -1 ? releases.length : after, 0, found.row)
  return { table: { ...table, releases }, row: found.row, added: new Map(added) }
}

// Each snapshot that isn't what its release's tag has, for each row whose tag is here.
export function snapshotProblems(table: Releases, snapshots: Snapshots, atTag: AtTag): string[] {
  const lines = table.releases.flatMap(({ bifrost }) => {
    const found = atTag(bifrost)
    if (found?.found !== 'lock') return []
    return snapshotsUnlikeTag(snapshots, bifrost, found.text).map(
      ({ file, name, revision }) =>
        `${file}: isn't what the lock at ${tagOf(bifrost)} has for ${name} ${revision}, so take ` +
        `out the file and ${bifrost}'s row and run --record-release ${tagOf(bifrost)}`,
    )
  })
  return [...new Set(lines)]
}

// Something is only ever later than what a release shipped, and a module that draws something its
// Bifrost hasn't got is paused, which every release with the module host tells the user about. So
// until one has its row, the baseline goes up with whatever ui gains to draw with, and this is the
// refusal of one that hasn't.
export function baselineBelowUI(table: Releases, lock: Lock): string[] {
  if (table.releases.length > 0) return []
  const has = table.baselines[framework].ui ?? 1
  const { revision } = lock.capabilities.ui ?? {}
  const [first, ...others] = laterUI(lock, has).keys()
  if (first === undefined) return []
  const [and, them] =
    others.length === 0
      ? ['', 'it']
      : [` and ${others.length} other${others.length === 1 ? '' : 's'}`, 'them']
  return [
    `${releasesName}: ${baselineName} has ui at ${has}, but ${first}${and} came after that, and ` +
      `no release is out for ${them} to be later than, so set it to ${revision}`,
  ]
}

// Why a change that takes something away, opens an enum, grows ui while it can't, or touches the
// record itself, can't go ahead yet: a release may have shipped what it changes without its record
// being here. It's proven by the tags, so it needs them, and a clone that hasn't fetched them is
// told how. A tag nobody here has fetched can't show, which is why CI's own step asks the remote
// for them. taking says whether the change does something a release would refuse, for the text.
export function unrecorded(
  protocol: string,
  repo: string,
  table: Releases,
  atTag: AtTag,
  taking: boolean,
): string[] {
  const versions = releaseVersions(repo)
  const newest = table.releases.at(-1)
  const why = taking
    ? `so this can't tell whether a ${newest === undefined ? '' : 'later '}release shipped what ` +
      'the change goes against'
    : "so this can't tell whether every release has its record"
  const how = 'Run git fetch --tags origin, then this again.'
  if (newest === undefined && versions.length === 0) {
    return [`There's no release tag here, ${why}. ${how}`]
  }
  if (newest !== undefined && !versions.includes(newest.bifrost)) {
    return [`The tag ${tagOf(newest.bifrost)} isn't here, ${why}. ${how}`]
  }
  const { file, generator } = paths(protocol, repo)
  return versions
    .filter(version => !table.releases.some(row => row.bifrost === version))
    .flatMap(version => {
      const found = atTag(version)
      const tag = tagOf(version)
      if (found?.found === 'unclear') return [`${unclear(tag, found)}, so look into it first.`]
      if (found?.found !== 'lock') return []
      const what = taking
        ? 'so this change could go against something it shipped'
        : 'so the record would leave it out'
      return [
        `${tag} has the module host and no row in ${file}, ${what}. Run node ${generator} ` +
          `--record-release ${tag} and merge that first.`,
      ]
    })
}

// The versions of the release tags here, oldest first.
const releaseVersions = (repo: string): string[] =>
  tags(repo)
    .flatMap(tag => versionOf(tag) ?? [])
    .sort(compareVersions)

const paths = (protocol: string, repo: string) => ({
  file: relative(repo, join(protocol, releasesName)),
  generator: relative(repo, join(protocol, 'generate.ts')),
})

export interface ReleaseCheck {
  // What the check found, when it passes.
  lines: string[]
  // Why a release can't start yet. When there's any, the check fails.
  refused: string[]
}

// The Release workflow's check, run with the full history. The table keeps its rules with every
// row held to its tag, and every release tag with the protocol's lock, wherever its tree keeps
// it, has its row, so a release with the module host can't go unrecorded, first, last or in the
// middle. Releases with the host start at the first such tag, so a later tag with no lock, or one
// whose lock can't be placed, is refused for someone to look into rather than passed, while a
// tag before it needs no row. With no such tag yet, the release about to start is the first with
// the module host, which can start before it has a tag, and the baseline has to be what it ships.
// It reads the checkout's lock, which CI has already held to the specs, and the checkout's table
// and snapshots, and needs no base. Each snapshot has to be what its tag has, and the checkout's
// lock is held to every tag's own lock too, snapshots or not, so whatever went by before it, a
// release that takes away what another shipped stops here.
export function releaseCheck(protocol: string, repo: string): ReleaseCheck {
  const flag = '--check-release'
  const lockPath = join(protocol, 'wire.lock.json')
  const lockFile = relative(repo, lockPath)
  const table = loadReleases(protocol)
  if (!existsSync(lockPath)) {
    throw new SpecError([
      {
        file: 'wire.lock.json',
        path: '',
        message: "isn't there, so put " + 'back the committed one',
      },
    ])
  }
  const lock = readLock(readFileSync(lockPath, 'utf8'))
  if (isShallow(repo)) {
    return {
      lines: [],
      refused: [
        `${flag}: this clone is shallow, so it can't see every tag. ` +
          'Fetch the full history first, as fetch-depth: 0 does.',
      ],
    }
  }
  const atTag = tagReader(repo, lockFile, flag)
  const snapshots = loadSnapshots(protocol)
  const refused = [
    ...tableProblems(table, lock, undefined, atTag, () => true),
    ...readReleased(snapshots, table).problems,
    ...snapshotProblems(table, snapshots, atTag),
  ]
  const versions = releaseVersions(repo)
  const hosted = versions.filter(version => atTag(version)?.found === 'lock')
  const [first] = hosted
  const { file, generator } = paths(protocol, repo)
  // A tag with a row was held to it above.
  const rowless = versions.filter(each => !table.releases.some(row => row.bifrost === each))
  for (const version of rowless) {
    const found = atTag(version)
    const tag = tagOf(version)
    if (found?.found === 'lock') {
      refused.push(
        `${tag} has no row in ${file}. Run node ${generator} --record-release ${tag}, ` +
          'merge what it writes, then release.',
      )
    } else if (found?.found === 'unclear') {
      refused.push(`${unclear(tag, found)}, so look into it before releasing.`)
    } else if (first !== undefined && compareVersions(version, first) > 0) {
      refused.push(
        `${tag} has no wire.lock.json, though it came after ${tagOf(first)}, the ` +
          'first release with the module host, so look into what it shipped before releasing.',
      )
    }
  }
  const locks = hosted.flatMap(version => {
    const found = atTag(version)
    if (found?.found !== 'lock') return []
    return [[version, readLock(found.text, `${found.path} at ${tagOf(version)}`)] as const]
  })
  refused.push(
    ...releasedBreaches(releasedByTags(locks), lock).map(
      ({ name, line, shipped }) => `${specFile(name)}: ${line} (${shipped})`,
    ),
  )
  if (refused.length > 0) return { lines: [], refused }

  const newest = versions.at(-1)
  const last = hosted.at(-1)
  if (newest === undefined) {
    return firstRelease(table, lock, "There's no release tag yet, so no row is needed.")
  }
  if (first === undefined || last === undefined) {
    return firstRelease(
      table,
      lock,
      `No release tag up to ${tagOf(newest)} has a ` + 'wire.lock.json, so none needs a row.',
    )
  }
  const found =
    hosted.length === 1
      ? `The one release with the module host, ${tagOf(first)}, has its row.`
      : `Each release with the module host, from ${tagOf(first)} to ${tagOf(last)}, has its row.`
  return { lines: [found], refused: [] }
}

// With no release with the module host yet, the one about to start is the first, so the
// baseline has to be what it ships, which is the checkout's lock.
function firstRelease(table: Releases, lock: Lock, found: string): ReleaseCheck {
  const locked = Object.fromEntries(
    Object.entries(lock.capabilities).map(([name, entry]) => [name, entry.revision]),
  )
  const differ = differences(baselineName, 'this release', table.baselines[framework], locked)
  if (differ.length > 0) {
    return {
      lines: [],
      refused: [
        ...differ.map(line => `${releasesName}: ${line}`),
        `This is the first release with the module host, so set ${baselineName} to what it ` +
          'ships.',
      ],
    }
  }
  return {
    lines: [
      found,
      `With no row yet, this is the first release with the module host, ` +
        `and ${baselineName} is what it ships.`,
    ],
    refused: [],
  }
}
