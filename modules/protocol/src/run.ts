// What node modules/protocol/generate.ts does, as a function a test can point at a folder of its
// own. The plan goes first: plan.ts works out the next lock from the base's lock and the specs, and
// a change that narrows what installed modules rely on writes nothing at all, with --check or
// without, so a red check can't be turned green by running the generator. Otherwise every output is
// made and checked as a set before anything is written, the lock included, which has to read back.
// Then --check writes nothing and lists each file that's stale, while the plain run writes each
// stale file through a temporary file beside it that's renamed into place once they're all written,
// and removes any file in a generated folder the outputs no longer list. The docs' tables are read
// from and written back into docs/behaviour/modules.md, whose other text stays. What shipped comes
// from the release tags here and from released/, which has the contracts the lock has moved past. A
// change is refused for taking away what either has, opening an enum it has closed or growing its
// ui where a build can't see it. One that moves the lock past what a tag has files that contract in
// released/ with everything else it writes, so it needs the tags here, and CI always does.
//
// The base is wire.lock.json at a base commit, which the change can't rewrite, and the checkout's
// lock is then just another output. Only the commit that brings the lock in has a base without
// one, and that run, like one with no base at all, takes the checkout's lock as its base. It only
// does that when the base's tree has no protocol at all, no wire.lock.json anywhere and no
// core.json beside a capabilities folder, and the checkout's lock is byte for byte the reviewed
// seed. The seed's digest alone can't show a base is from before the lock, so a base that's
// missing the lock for any other reason, such as a change that moves the protocol folder or a
// base that lost the lock, can't turn into a second bootstrap: a move names where the base had
// the lock with baseLock instead.
import { createHash } from 'node:crypto'
import {
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { basename, dirname, join, relative } from 'node:path'
import { isDeepStrictEqual } from 'node:util'

import { BaseError, fileAt, filesAt, protocolIn, readBase } from './base.ts'
import { loadSpecs, SpecError } from './check.ts'
import type { OldClient } from './client.ts'
import { clientChanges, readOldClient } from './client.ts'
import { docsPath } from './emit-docs.ts'
import { handEdits } from './hand-edits.ts'
import type { Lock } from './lock.ts'
import { lockText, readLock } from './lock.ts'
import { checkOutput, generatedFolders, OutputError, outputs } from './outputs.ts'
import type { EntryPlan } from './plan.ts'
import { planLock, specFile } from './plan.ts'
import {
  hasBlobId,
  loadSnapshots,
  nothingReleased,
  readReleased,
  releasedByTags,
  releasedFolder,
  shippedBy,
  snapshotsUnlikeBase,
  unfiled,
} from './released.ts'
import type { Baselines } from './releases.ts'
import {
  baselinesName,
  baselineUnlikeFirst,
  hostedReleases,
  loadBaselines,
  noTags,
  readBaselines,
} from './releases.ts'

export interface RunOptions {
  // The repo has no modules.md, as a test's own repo often hasn't, so the run writes no tables.
  // Without it a missing doc is an error, so the real repo's tables can't go unchecked.
  noDocs?: boolean
  // A git ref in repo whose wire.lock.json the specs are checked against.
  base?: string
  // Where the base commit has the lock, by path from the repo's root, when it isn't where the
  // checkout has it, as after a change that moves the protocol folder. It has to be there.
  baseLock?: string
  // The SHA-256 the checkout's lock has to have for a base without a lock to count as the lock's
  // first commit. A test's own fixture has a seed of its own; the real one is seedSha256.
  seed?: string
  // CI's rule for release tags: there have to be some, and each one here counts. Without it only a
  // change to a contract needs them, and only the ones in this branch's history count.
  everyTag?: boolean
}

// The SHA-256 of wire.lock.json as the commit that brings it in has it, the reviewed lock whose
// digest and history the README records.
export const seedSha256 = '7887afd39f1c3dc19b2e285479a7176d1c0d8e236f829dd964aa5fd5723339da'

export interface RunResult {
  // How many specs core.json lists.
  specs: number
  // The base commit the specs were checked against and whether it had a lock, or undefined when
  // there was no base, in which case, as with a base without a lock, the checkout's lock was used.
  // movedFrom is where the base had the lock, when baseLock named it.
  base?: { ref: string; commit: string; hadLock: boolean; movedFrom?: string }
  // What the plan does to the core and each capability, against the base.
  plan: EntryPlan[]
  // Each way the specs narrow what installed modules rely on. When there's any, nothing was
  // written.
  breaches: string[]
  // Each way the baseline, a snapshot or a tag breaks its rules, or the tags a change needs aren't
  // here. When there's any, nothing was written either.
  releaseRefusals: string[]
  // The files a new call or capability still needs changed by hand, as lines to end the run with
  // (handEdits).
  byHand: string[]
  // The outputs that aren't on disk as the specs make them, and the generated files nothing
  // makes any more, by path from the repo's root.
  stale: string[]
  // What the plain run wrote and removed.
  written: string[]
  removed: string[]
}

// Runs the generator for the protocol folder, whose outputs land under repo. Throws SpecError for
// a spec that doesn't pass, or a base lock or a baseline that's missing or broken, BaseError for a
// base git can't read or one without a lock that the seed can't stand in for, and OutputError for
// an output that doesn't fit or a modules.md that isn't there.
export function run(
  protocol: string,
  repo: string,
  check: boolean,
  options: RunOptions = {},
): RunResult {
  const specs = loadSpecs(protocol)
  const lockPath = join(protocol, 'wire.lock.json')
  const lockFile = relative(repo, lockPath)
  const folder = relative(repo, protocol)
  let base: RunResult['base']
  let baseLock: Lock | undefined
  let baseBaselines: Baselines | undefined
  let baseSnapshots: Map<string, string> | undefined
  // A capability's spec as the base has it, or undefined where it has none or has this very text,
  // which leaves nothing to compare.
  let baseSpec: (name: string) => OldClient | undefined = () => undefined
  const moved =
    options.baseLock !== undefined && options.baseLock !== lockFile ? options.baseLock : undefined
  if (options.base !== undefined) {
    const found = readBase(repo, options.base, moved ?? lockFile)
    const short = found.commit.slice(0, 12)
    base = {
      ref: found.ref,
      commit: found.commit,
      hadLock: found.lock !== undefined,
      ...(moved === undefined ? {} : { movedFrom: moved }),
    }
    if (found.lock !== undefined) {
      baseLock = readLock(found.lock, `${moved ?? lockFile} at ${short}`)
      const at = moved === undefined ? folder : dirname(moved)
      const baselinesFile = join(at, baselinesName)
      const text = fileAt(repo, found.commit, baselinesFile, '--base')
      if (text !== undefined) baseBaselines = readBaselines(text, `${baselinesFile} at ${short}`)
      baseSnapshots = filesAt(repo, found.commit, join(at, releasedFolder), '--base')
      const specsFolder = dirname(specFile('any'))
      const baseSpecs = filesAt(repo, found.commit, join(at, specsFolder), '--base')
      baseSpec = name => {
        const id = baseSpecs.get(`${name}.json`)
        const now = readFileSync(join(protocol, specFile(name)), 'utf8')
        if (id === undefined || hasBlobId(now, id)) return undefined
        const file = join(at, specFile(name))
        const text = fileAt(repo, found.commit, file, '--base')
        return text === undefined ? undefined : readOldClient(text, `${file} at ${short}`)
      }
    } else if (moved !== undefined) {
      throw new BaseError(`--base-lock: ${moved} isn't at ${short}.`)
    } else {
      // Only a base from before the lock can go without one.
      const trace = protocolIn(repo, base.commit)
      if (trace?.endsWith('wire.lock.json')) {
        throw new BaseError(
          `--base: ${short} has ${trace}. If the protocol folder moved, pass ` +
            `--base-lock ${trace}.`,
        )
      }
      if (trace !== undefined) {
        throw new BaseError(
          `--base: ${short} has ${trace} but no wire.lock.json, so it isn't ` +
            'a base from before the lock. Use a base that has the lock.',
        )
      }
    }
  }
  if (baseLock === undefined) {
    // A missing lock isn't an empty one, or deleting it would let any change through.
    if (!existsSync(lockPath)) {
      throw new SpecError([
        {
          file: 'wire.lock.json',
          path: '',
          message:
            "isn't there, so put " + 'back the committed one rather than starting a new lock',
        },
      ])
    }
    const text = readFileSync(lockPath, 'utf8')
    // Only the reviewed seed can stand in for a base's lock, as anything else could be a lock
    // rewritten to match a narrowing. Planning against the seed still refuses a narrowing.
    if (
      base !== undefined &&
      createHash('sha256').update(text).digest('hex') !== (options.seed ?? seedSha256)
    ) {
      throw new BaseError(
        `--base: ${base.commit.slice(0, 12)} has no wire.lock.json and ` +
          `${lockFile} isn't the reviewed seed (seedSha256).`,
      )
    }
    baseLock = readLock(text)
  }
  const baselines = loadBaselines(protocol)
  const snapshots = loadSnapshots(protocol)
  const { hosted, problems } = hostedReleases(repo, lockFile, options.everyTag === true)
  const tagged = releasedByTags(hosted.map(each => [each.version, each.lock]))
  const shipped = readReleased(snapshots, tagged)
  const plan = planLock(baseLock, specs, shipped.released)
  const result: RunResult = {
    specs: specs.specs.length,
    base,
    plan: plan.entries,
    breaches: plan.breaches,
    releaseRefusals: [],
    byHand: [],
    stale: [],
    written: [],
    removed: [],
  }
  if (result.breaches.length > 0) return result
  for (const spec of specs.specs) {
    const [name, list] = [spec.capability, shippedBy(shipped.released, spec.capability)]
    const old = list.length === 0 ? undefined : baseSpec(name)
    const entry = plan.entries.find(each => each.name === name)
    if (old !== undefined) entry?.review.push(...clientChanges(old, spec, list))
  }
  result.byHand = handEdits(specs, plan.lock, plan.entries)
  // Only the tags say whether what the base's lock has was shipped, so a change to the lock needs
  // them. CI needs them for anything, as its checkout has none until it fetches them.
  const moves = base !== undefined && lockText(plan.lock) !== lockText(baseLock)
  const needsTags = options.everyTag === true || moves
  result.releaseRefusals = [
    ...problems,
    ...(needsTags && hosted.length === 0 ? [noTags] : []),
    // A clone may only have some of the tags, so the first one here only counts in CI.
    ...(options.everyTag === true ? baselineUnlikeFirst(baselines, hosted) : []),
    ...(baseBaselines === undefined || isDeepStrictEqual(baselines, baseBaselines)
      ? []
      : [`${baselinesName}: the baseline never changes, so put it back as the base has it`]),
    ...shipped.problems,
    ...(baseSnapshots === undefined ? [] : snapshotsUnlikeBase(snapshots, baseSnapshots, hosted)),
  ]
  if (result.releaseRefusals.length > 0) return result
  const added = unfiled(snapshots, hosted, plan.lock)
  for (const [path, text] of added) snapshots.set(path, text)

  const docsFile = join(repo, docsPath)
  if (options.noDocs !== true && !existsSync(docsFile)) {
    throw new OutputError(
      `${docsPath}: isn't there, so put it back, as the generator writes ` + 'its tables into it',
    )
  }
  const docs = options.noDocs === true ? undefined : readFileSync(docsFile, 'utf8')
  // Made from the snapshots alone, so a checkout makes the same files with the tags or without.
  const { released } = readReleased(snapshots, nothingReleased)
  const files = outputs(specs, plan.lock, baselines, released, docs)
  const text = lockText(plan.lock)
  checkOutput(lockFile, text)
  readLock(text, lockFile)
  files.set(lockFile, text)
  for (const [path, snapshot] of added) {
    const file = join(folder, releasedFolder, path)
    checkOutput(file, snapshot)
    files.set(file, snapshot)
  }

  for (const [path, content] of files) {
    const full = join(repo, path)
    if (!existsSync(full) || readFileSync(full, 'utf8') !== content) result.stale.push(path)
  }
  const orphans = generatedFolders.flatMap(({ folder, isGenerated }) => {
    const full = join(repo, folder)
    if (!existsSync(full)) return []
    return readdirSync(full)
      .filter(name => isGenerated(name) && !files.has(`${folder}/${name}`))
      .map(name => `${folder}/${name}`)
  })
  result.stale.push(...orphans)
  result.stale.sort()
  if (check) return result

  const writes = result.stale.flatMap(path => {
    const content = files.get(path)
    return content === undefined ? [] : [[path, content] as const]
  })
  writeAll(repo, writes)
  result.written.push(...writes.map(([path]) => path))
  for (const path of result.stale.filter(each => !files.has(each))) {
    rmSync(join(repo, path))
    result.removed.push(path)
  }
  return result
}

// Writes each file to a temporary file beside it, then renames them all into place. A rename
// swaps a whole file in, so a run that fails partway leaves each file whole, either as it was or
// as it should be, and takes its temporary files away with it. A write that fails changes
// nothing, while a rename that fails after others went through says how many were written, as
// running the generator again writes the rest.
export function writeAll(repo: string, files: readonly (readonly [string, string])[]): void {
  const temps: { temp: string; full: string; path: string }[] = []
  const removeTemps = () => {
    for (const { temp } of temps) rmSync(temp, { force: true })
  }
  try {
    for (const [path, content] of files) {
      const full = join(repo, path)
      mkdirSync(dirname(full), { recursive: true })
      const temp = join(dirname(full), `.${basename(full)}.${process.pid}.tmp`)
      temps.push({ temp, full, path })
      writeFileSync(temp, content)
    }
  } catch (error) {
    removeTemps()
    throw error
  }
  temps.forEach(({ temp, full, path }, place) => {
    try {
      renameSync(temp, full)
    } catch (error) {
      removeTemps()
      throw new OutputError(
        `${path}: couldn't rename it into place ` +
          `(${(error as Error).message}). ${place} of ${temps.length} files written. Remaining ` +
          'files unchanged. Run the generator again.',
      )
    }
  })
}
