// What each release shipped, read from its tag, which has the wire.lock.json the release was made
// from. A ruleset on GitHub lets nobody move or delete a release tag, so the tags are the only
// record there is. A change is held to the contracts they have, the snapshots in released/ are
// copied from them (released.ts), and a packed SDK gets its list of releases from them.
//
// baselines.json beside the specs has the framework 1 baseline, the capability revisions every
// supported host has, which is what 2.0.0, the first release with the module host, shipped. The
// client is made against it in every checkout, and it never changes.
//
// A tag with no wire.lock.json came before the lock, when no Release build bundled the host. After
// the first tag that has one, a tag without is something to look into.
import { existsSync, readFileSync } from 'node:fs'
import { dirname, join, relative } from 'node:path'
import { isDeepStrictEqual } from 'node:util'

import { fileAt, protocolLocks, tagCommit, tags } from './base.ts'
import type { Problem } from './check.ts'
import { SpecError } from './check.ts'
import type { Lock } from './lock.ts'
import { readLock } from './lock.ts'

// A release with the module host and the revisions it shipped, as an SDK lists it.
export interface Release {
  // Its version, such as 1.8.0, whose tag is v1.8.0.
  bifrost: string
  core: number
  capabilities: Record<string, number>
}

// The revisions every supported host of a framework has, by framework, which is only 1 so far.
export type Baselines = Readonly<Record<string, Readonly<Record<string, number>>>>

export const baselinesName = 'baselines.json'

// The one framework there is, the only one with a baseline.
export const framework = '1'

const versionPattern = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/

const isObject = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value)
const isRevision = (value: unknown) => Number.isSafeInteger(value) && (value as number) >= 1

// Reads baselines.json, or throws a SpecError saying what it has to be.
export function readBaselines(text: string, file = baselinesName): Baselines {
  const problems: Problem[] = []
  let value: unknown
  try {
    value = JSON.parse(text)
  } catch (error) {
    throw new SpecError([{ file, path: '', message: `isn't JSON: ${(error as Error).message}` }])
  }
  const only = isObject(value) && Object.keys(value).join() === framework ? value[framework] : null
  if (!isObject(only)) {
    problems.push({
      file,
      path: '',
      message: `needs framework ${framework}'s baseline, and no more`,
    })
  } else {
    for (const [name, revision] of Object.entries(only)) {
      if (isRevision(revision)) continue
      problems.push({ file, path: name, message: 'needs to be a whole number from 1' })
    }
  }
  if (problems.length > 0) throw new SpecError(problems)
  return value as Baselines
}

export function loadBaselines(protocol: string): Baselines {
  const path = join(protocol, baselinesName)
  if (existsSync(path)) return readBaselines(readFileSync(path, 'utf8'))
  throw new SpecError([
    { file: baselinesName, path: '', message: "isn't there, so put back the committed one" },
  ])
}

// Below zero when version a came before b, above when after, and zero for the same release.
export function compareVersions(a: string, b: string): number {
  const [first, second] = [a, b].map(version => version.split('.').map(Number))
  const place = first.findIndex((part, at) => part !== second[at])
  return place === -1 ? 0 : first[place] - second[place]
}

export const tagOf = (version: string) => `v${version}`

// The version a release tag names, such as 1.8.0 for v1.8.0, or undefined for any other tag.
function versionOf(tag: string): string | undefined {
  const version = tag.startsWith('v') ? tag.slice(1) : undefined
  return version !== undefined && versionPattern.test(version) ? version : undefined
}

// A release with the module host, and its lock as its tag has it.
export interface Hosted {
  readonly version: string
  readonly text: string
  readonly lock: Lock
}

// Every release with the module host whose tag is here, oldest first, and a problem for each tag
// that can't say what it shipped. lockFile is the lock's path from the repo's root, and a tag from
// before the folder moved is read where its own tree had it. every counts each tag there is, as CI
// does. Otherwise it's only those in this branch's history, as a branch that's behind main isn't
// held to a release it hasn't got yet.
export function hostedReleases(
  repo: string,
  lockFile: string,
  every: boolean,
): { hosted: Hosted[]; problems: string[] } {
  const hosted: Hosted[] = []
  const problems: string[] = []
  const versions = tags(repo, every)
    .flatMap(tag => versionOf(tag) ?? [])
    .sort(compareVersions)
  for (const version of versions) {
    const tag = tagOf(version)
    const commit = tagCommit(repo, tag)
    if (commit === undefined) {
      problems.push(`${tag} isn't a commit git can read here, so fetch the tags again.`)
      continue
    }
    let path = lockFile
    let text = fileAt(repo, commit, path, tag)
    if (text === undefined) {
      const { locks, folders } = protocolLocks(repo, commit, tag)
      if (folders.length === 1) {
        path = folders[0]
        text = fileAt(repo, commit, path, tag)
      } else if (locks.length > 0 || hosted.length > 0) {
        const where =
          folders.length > 1 ? `more than one: ${folders.map(dirname).join(', ')}` : 'none'
        problems.push(
          `${tag} needs one protocol folder with a wire.lock.json and has ${where}. Look into ` +
            'what it shipped first.',
        )
      }
    }
    if (text !== undefined) {
      hosted.push({ version, text, lock: readLock(text, `${path} at ${tag}`) })
    }
  }
  return { hosted, problems }
}

// Why the baseline isn't the one it has to be, what the first of these releases shipped.
export function baselineUnlikeFirst(baselines: Baselines, [first]: readonly Hosted[]): string[] {
  if (first === undefined) return []
  const { capabilities } = releaseOf(first.version, first.lock)
  if (isDeepStrictEqual(baselines[framework], capabilities)) return []
  return [
    `${baselinesName}: isn't what ${tagOf(first.version)}, the first release with the module ` +
      'host, shipped, so put it back',
  ]
}

const releaseOf = (bifrost: string, lock: Lock): Release => ({
  bifrost,
  core: lock.core.revision,
  capabilities: Object.fromEntries(
    Object.entries(lock.capabilities).map(([name, { revision }]) => [name, revision]),
  ),
})

// The releases a packed SDK knows: every one before the version it's packed for, and that one,
// which has no tag yet, with what this checkout's lock has. Packing the same version again later
// gives the same list. The Release workflow writes it into the package, so nothing in the repo
// holds a list that goes out of date.
export function releasesUpTo(protocol: string, repo: string, version: string): Release[] {
  if (!versionPattern.test(version)) throw new ReleaseError(`"${version}" isn't a version`)
  const lockPath = join(protocol, 'wire.lock.json')
  const { hosted, problems } = hostedReleases(repo, relative(repo, lockPath), true)
  if (problems.length > 0) throw new ReleaseError(problems.join('\n'))
  if (hosted.length === 0) throw new ReleaseError(noTags)
  const before = hosted
    .filter(each => compareVersions(each.version, version) < 0)
    .map(each => releaseOf(each.version, each.lock))
  return [...before, releaseOf(version, readLock(readFileSync(lockPath, 'utf8')))]
}

// The tags here can't say what shipped.
export class ReleaseError extends Error {}

export const noTags =
  "There's no release tag here, so this can't tell what has shipped. Run git fetch --tags " +
  'origin, then this again.'
