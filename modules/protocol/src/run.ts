// What node modules/protocol/generate.ts does, as a function a test can point at a folder of its
// own. The lock goes first: a change that breaks it writes nothing at all, with --check or
// without, so a red check can't be turned green by running the generator. Otherwise the plain run
// writes every output that's stale, and the lock, and removes any file in a generated folder the
// outputs no longer list, while --check writes nothing and lists each file that's stale. The docs'
// tables are read from and written back into docs/behaviour/modules.md, whose other text stays.
//
// Given a base commit, the specs are checked against the lock that commit has, which the change
// can't rewrite, and the checkout's lock only has to read and be what the specs make. When the
// base has no lock, or there's no base, they're checked against the checkout's lock.
import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join, relative } from 'node:path'

import { readBase } from './base.ts'
import { loadSpecs, SpecError } from './check.ts'
import { docsPath } from './emit-docs.ts'
import { checkLock, lockText, nextLock, readLock } from './lock.ts'
import { checkOutput, generatedFolders, OutputError, outputs } from './outputs.ts'

export interface RunOptions {
  // The repo has no modules.md, as a test's own repo often hasn't, so the run writes no tables.
  // Without it a missing doc is an error, so the real repo's tables can't go unchecked.
  noDocs?: boolean
  // A git ref in repo whose wire.lock.json the specs are checked against.
  base?: string
}

export interface RunResult {
  // How many specs core.json lists.
  specs: number
  // The base commit the specs were checked against and whether it had a lock, or undefined when
  // there was no base, in which case, as with a base without a lock, the checkout's lock was used.
  base?: { ref: string; commit: string; hadLock: boolean }
  // Each way the specs break the lock. When there's any, nothing was written.
  breaches: string[]
  // The outputs that aren't on disk as the specs make them, and the generated files nothing
  // makes any more, by path from the repo's root.
  stale: string[]
  // What the plain run wrote and removed.
  written: string[]
  removed: string[]
}

// Runs the generator for the protocol folder, whose outputs land under repo. Throws SpecError for
// a spec that doesn't pass or a lock that's missing or broken, the base's included, BaseError for
// a base git can't find, and OutputError for an output that doesn't fit or a modules.md that isn't
// there.
export function run(
  protocol: string,
  repo: string,
  check: boolean,
  options: RunOptions = {},
): RunResult {
  const specs = loadSpecs(protocol)
  const lockPath = join(protocol, 'wire.lock.json')
  // A missing lock isn't an empty one, or deleting it would let any change through.
  if (!existsSync(lockPath)) {
    throw new SpecError([{ file: 'wire.lock.json', path: '', message: 'isn\'t there, so put ' +
      'back the committed one rather than starting a new lock' }])
  }
  const lockFile = relative(repo, lockPath)
  let lock = readLock(readFileSync(lockPath, 'utf8'))
  let base: RunResult['base']
  if (options.base !== undefined) {
    const found = readBase(repo, options.base, lockFile)
    base = { ref: found.ref, commit: found.commit, hadLock: found.lock !== undefined }
    if (found.lock !== undefined) {
      lock = readLock(found.lock, `${lockFile} at ${found.commit.slice(0, 12)}`)
    }
  }
  const result: RunResult = {
    specs: specs.specs.length,
    base,
    breaches: checkLock(lock, specs),
    stale: [],
    written: [],
    removed: [],
  }
  if (result.breaches.length > 0) return result

  const docsFile = join(repo, docsPath)
  if (options.noDocs !== true && !existsSync(docsFile)) {
    throw new OutputError(`${docsPath}: isn't there, so put it back, as the generator writes ` +
      'its tables into it')
  }
  const files = outputs(specs, options.noDocs === true ? undefined : readFileSync(docsFile, 'utf8'))
  const text = lockText(nextLock(specs))
  checkOutput(lockFile, text)
  files.set(lockFile, text)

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

  for (const path of result.stale) {
    const full = join(repo, path)
    const content = files.get(path)
    if (content === undefined) {
      rmSync(full)
      result.removed.push(path)
    } else {
      mkdirSync(dirname(full), { recursive: true })
      writeFileSync(full, content)
      result.written.push(path)
    }
  }
  return result
}
