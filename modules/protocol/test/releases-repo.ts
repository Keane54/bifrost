// What the release table's tests share. Each case makes a git repo of its own with the good fixture
// as its protocol package and tags of its own, as base.test.ts does, so no tag is ever made in the
// real repo, and the rows, tables and refusals the cases compare against.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { afterAll } from 'vitest'

import type { ReleaseRow, Releases } from '../src/releases.ts'
import { releasesText } from '../src/releases.ts'
import type { RunOptions } from '../src/run.ts'
import { run } from '../src/run.ts'

export const good = join(import.meta.dirname, 'fixtures', 'good')
export const scratch = mkdtempSync(join(tmpdir(), 'bifrost-protocol-releases-'))
afterAll(() => rmSync(scratch, { recursive: true, force: true }))

export const noDocs: RunOptions = { noDocs: true }
export const withBase = (base: string): RunOptions => ({ ...noDocs, base })

// The test's git, with no config but the repo's own and none of the GIT_ variables it was started
// with, so nothing of the user's reaches the test's repo.
export const gitEnv = {
  ...Object.fromEntries(Object.entries(process.env).filter(([name]) => !name.startsWith('GIT_'))),
  GIT_CONFIG_GLOBAL: '/dev/null',
  GIT_CONFIG_NOSYSTEM: '1',
  GIT_AUTHOR_NAME: 'Test',
  GIT_AUTHOR_EMAIL: 'test@example.invalid',
  GIT_COMMITTER_NAME: 'Test',
  GIT_COMMITTER_EMAIL: 'test@example.invalid',
}

export function git(root: string, ...args: string[]): string {
  return execFileSync('git', args, { cwd: root, env: gitEnv, encoding: 'utf8' }).trim()
}

export function commit(root: string, message: string): string {
  git(root, 'add', '-A')
  git(root, 'commit', '-q', '--no-verify', '-m', message)
  return git(root, 'rev-parse', 'HEAD')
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

export const writeTable = (protocol: string, table: Releases) =>
  writeFileSync(join(protocol, 'releases.json'), releasesText(table))

// A repo whose first commit is from before the lock, tagged v1.7.0, and whose second adds the
// good fixture as its protocol package with the table given, generated.
export function repo(table = tableOf(shipped)): { root: string; protocol: string; base: string } {
  const root = mkdtempSync(join(scratch, 'repo-'))
  git(root, 'init', '-q', '-b', 'main')
  writeFileSync(join(root, 'README.md'), 'Before the lock.\n')
  commit(root, 'before the lock')
  git(root, 'tag', 'v1.7.0')
  const protocol = join(root, 'modules', 'protocol')
  cpSync(good, protocol, { recursive: true })
  writeTable(protocol, table)
  const made = run(protocol, root, false, noDocs)
  assert.deepEqual([made.breaches, made.releaseRefusals], [[], []])
  return { root, protocol, base: commit(root, 'the protocol with its lock') }
}

// Gives notes.write another optional arg, which takes notes to 3 against a base with it at 2.
export function pinNotes(protocol: string) {
  const path = join(protocol, 'capabilities', 'notes.json')
  const spec = JSON.parse(readFileSync(path, 'utf8'))
  spec.calls['notes.write'].args.pinned = { type: 'bool', default: false }
  spec.calls['notes.write'].client = spec.calls['notes.write'].client.replace(' })', ', pinned })')
  writeFileSync(
    path,
    JSON.stringify(spec, null, 2).replace(
      /[\x80-\uffff]/g,
      char => `\\u${char.charCodeAt(0).toString(16).padStart(4, '0')}`,
    ),
  )
}

// The repo above with three releases that bundle the module host: v1.8.0 with the fixture's
// lock, then v1.9.0 with notes at 3 and v1.10.0 after it with the same lock. Its table has no
// rows.
export function releasesRepo(): { root: string; protocol: string } {
  const { root, protocol } = repo()
  git(root, 'tag', 'v1.8.0')
  pinNotes(protocol)
  run(protocol, root, false, noDocs)
  commit(root, 'notes 3')
  git(root, 'tag', 'v1.9.0')
  writeFileSync(join(root, 'README.md'), 'After 1.9.0.\n')
  commit(root, 'after 1.9.0')
  git(root, 'tag', 'v1.10.0')
  return { root, protocol }
}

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
