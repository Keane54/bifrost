// What the tests that need a git repo share. Each case gets a repo of its own with the good fixture
// as its protocol package and tags of its own, so no tag is ever made in the real repo, and here
// are the rows, tables and refusals the release table's cases compare against too.
import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import {
  cpSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { afterAll, onTestFinished } from 'vitest'

import { snapshotsOf } from '../src/released.ts'
import type { ReleaseRow, Releases } from '../src/releases.ts'
import { releasesText } from '../src/releases.ts'
import type { RunOptions } from '../src/run.ts'
import { run } from '../src/run.ts'

export const good = join(import.meta.dirname, 'fixtures', 'good')
export const scratch = mkdtempSync(join(tmpdir(), 'bifrost-protocol-repos-'))
afterAll(() => rmSync(scratch, { recursive: true, force: true }))

// A folder in scratch for the test that's running, which goes when that test ends. Leaving them all
// for the end of the file took longer than a hook may.
export function ownFolder(name: string): string {
  const folder = mkdtempSync(join(scratch, name))
  onTestFinished(() => rmSync(folder, { recursive: true, force: true }))
  return folder
}

export const noDocs: RunOptions = { noDocs: true }
export const withBase = (base: string): RunOptions => ({ ...noDocs, base })

// The test's git, with no config but the repo's own and none of the GIT_ variables it was started
// with, so nothing of the user's reaches the test's repo. Git's own upkeep is off, as each commit
// and fetch would start a process for it.
export const gitEnv = {
  ...Object.fromEntries(Object.entries(process.env).filter(([name]) => !name.startsWith('GIT_'))),
  GIT_CONFIG_GLOBAL: '/dev/null',
  GIT_CONFIG_NOSYSTEM: '1',
  GIT_CONFIG_COUNT: '1',
  GIT_CONFIG_KEY_0: 'maintenance.auto',
  GIT_CONFIG_VALUE_0: 'false',
  GIT_AUTHOR_NAME: 'Test',
  GIT_AUTHOR_EMAIL: 'test@example.invalid',
  GIT_COMMITTER_NAME: 'Test',
  GIT_COMMITTER_EMAIL: 'test@example.invalid',
}

export function git(root: string, ...args: string[]): string {
  return execFileSync('git', args, { cwd: root, env: gitEnv, encoding: 'utf8' }).trim()
}

// Commits everything in the repo, and commit gives the commit too, which is another process.
export function save(root: string, message: string) {
  git(root, 'add', '-A')
  git(root, 'commit', '-q', '--no-verify', '-m', message)
}

export function commit(root: string, message: string): string {
  save(root, message)
  return git(root, 'rev-parse', 'HEAD')
}

export function newRepo(): string {
  const root = ownFolder('repo-')
  // No template, as its sample hooks are only more files to copy and delete.
  git(root, 'init', '-q', '--template=', '-b', 'main')
  return root
}

export type Repo = { root: string; protocol: string; base: string }

// Making a repo starts a dozen git processes or more and copying one starts none, so the first
// test to ask has it made, and it and each one after get a copy of their own.
export function copies(make: () => Repo): () => Repo {
  let first: { root: string; base: string } | undefined
  return () => {
    if (first === undefined) {
      const { root, base } = make()
      // One pack rather than a file for each object, as every test copies it.
      git(root, 'repack', '-q', '-a', '-d')
      // Moved out of the way of the test that made it, which removes its own folders.
      const kept = join(mkdtempSync(join(scratch, 'first-')), 'repo')
      renameSync(root, kept)
      first = { root: kept, base }
    }
    const root = ownFolder('copy-')
    cpSync(first.root, root, { recursive: true })
    return { root, protocol: join(root, 'modules', 'protocol'), base: first.base }
  }
}

// The fixture's lock, which has the core at 1 and notes at 2, as a row would record it, and the
// rows of two later releases with notes at 3.
export const shipped = { storage: 1, notes: 2, slack: 1, board: 1 }
export const row180: ReleaseRow = { bifrost: '1.8.0', core: 1, capabilities: shipped }
export const row190: ReleaseRow = {
  bifrost: '1.9.0',
  core: 1,
  capabilities: { ...shipped, notes: 3 },
}
export const row1100: ReleaseRow = { ...row190, bifrost: '1.10.0' }

// A table with the baseline given and no rows.
export const tableOf = (
  baseline: Record<string, number>,
  releases: ReleaseRow[] = [],
): Releases => ({
  baselines: { 1: baseline },
  releases,
})

// Writes the table by hand, with the snapshot of each contract its rows name, from the row's tag,
// or the checkout's lock for a row with no tag, where either has that revision.
export function writeTable(protocol: string, table: Releases) {
  writeFileSync(join(protocol, 'releases.json'), releasesText(table))
  const folder = join(protocol, 'released')
  rmSync(folder, { recursive: true, force: true })
  const checkout = readFileSync(join(protocol, 'wire.lock.json'), 'utf8')
  for (const { bifrost, core, capabilities } of [...table.releases].reverse()) {
    const files = snapshotsOf(checkout)
    const shown = spawnSync('git', ['show', `v${bifrost}:modules/protocol/wire.lock.json`], {
      cwd: protocol,
      env: gitEnv,
      encoding: 'utf8',
    })
    // There may be no such tag, or no lock there.
    if (shown.status === 0) {
      for (const [path, text] of snapshotsOf(shown.stdout)) files.set(path, text)
    }
    for (const [name, revision] of [['core', core], ...Object.entries(capabilities)]) {
      const text = files.get(`${name}/${revision}.json`)
      if (text === undefined) continue
      mkdirSync(join(folder, String(name)), { recursive: true })
      writeFileSync(join(folder, String(name), `${revision}.json`), text)
    }
  }
}

// A repo whose first commit is from before the lock, tagged v1.7.0, and whose second adds the
// good fixture as its protocol package with the table given, generated.
export function repoWith(table: Releases): Repo {
  const root = newRepo()
  writeFileSync(join(root, 'README.md'), 'Before the lock.\n')
  save(root, 'before the lock')
  git(root, 'tag', 'v1.7.0')
  const protocol = join(root, 'modules', 'protocol')
  cpSync(good, protocol, { recursive: true })
  writeTable(protocol, table)
  const made = run(protocol, root, false, noDocs)
  assert.deepEqual([made.breaches, made.releaseRefusals], [[], []])
  return { root, protocol, base: commit(root, 'the protocol with its lock') }
}
export const repo = copies(() => repoWith(tableOf(shipped)))

// Changes one spec file in the copy, writing it back as ASCII as a spec has to be.
// biome-ignore lint/suspicious/noExplicitAny: a case changes a spec into shapes its type rules out
export function edit(protocol: string, name: string, change: (spec: any) => void) {
  const path = join(protocol, 'capabilities', `${name}.json`)
  const spec = JSON.parse(readFileSync(path, 'utf8'))
  change(spec)
  writeFileSync(
    path,
    JSON.stringify(spec, null, 2).replace(
      /[\x80-\uffff]/g,
      char => `\\u${char.charCodeAt(0).toString(16).padStart(4, '0')}`,
    ),
  )
}

// Gives notes.write another optional arg, which takes notes to 3 against a base with it at 2.
export const pinNotes = (protocol: string) =>
  edit(protocol, 'notes', spec => {
    const write = spec.calls['notes.write']
    write.args.pinned = { type: 'bool', default: false }
    write.client = write.client.replace(' })', ', pinned })')
  })

// The repo above with v1.8.0 tagged at the fixture's lock and recorded on main, so slack 1, notes 2
// and the rest have shipped.
export const shippedRepo = copies(() => {
  const { root, protocol, base } = repo()
  git(root, 'tag', 'v1.8.0')
  const made = run(protocol, root, false, { ...withBase(base), record: 'v1.8.0' })
  assert.deepEqual([made.breaches, made.releaseRefusals], [[], []])
  return { root, protocol, base: commit(root, 'record 1.8.0') }
})

// The repo above with three releases that bundle the module host: v1.8.0 with the fixture's
// lock, then v1.9.0 with notes at 3 and v1.10.0 after it with the same lock. Its table has no
// rows.
export const releasesRepo = copies(() => {
  const { root, protocol } = repo()
  git(root, 'tag', 'v1.8.0')
  pinNotes(protocol)
  run(protocol, root, false, noDocs)
  save(root, 'notes 3')
  git(root, 'tag', 'v1.9.0')
  writeFileSync(join(root, 'README.md'), 'After 1.9.0.\n')
  const base = commit(root, 'after 1.9.0')
  git(root, 'tag', 'v1.10.0')
  return { root, protocol, base }
})

// A commit on top of v1.7.0 whose tree is only a wire.lock.json with no protocol folder around
// it, made without touching the checkout.
export function strayLock(root: string): string {
  const tree = (line: string) =>
    execFileSync('git', ['mktree'], {
      cwd: root,
      env: gitEnv,
      encoding: 'utf8',
      input: line,
    }).trim()
  const blob = git(root, 'hash-object', '-w', join(good, 'wire.lock.json'))
  const folder = tree(`100644 blob ${blob}\twire.lock.json\n`)
  return git(
    root,
    'commit-tree',
    tree(`040000 tree ${folder}\tstray\n`),
    '-p',
    'v1.7.0',
    '-m',
    'a stray lock',
  )
}

export const refusals = (protocol: string, root: string, options: RunOptions) =>
  run(protocol, root, true, options).releaseRefusals

export const missingRow = (tag: string, folder = 'modules/protocol') =>
  `${tag} has no row in ` +
  `${folder}/releases.json. Run node ${folder}/generate.ts --record-release ${tag}, merge what ` +
  'it writes, then release.'
