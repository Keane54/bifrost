// What the tests that need a git repo share. Each case gets a repo of its own with the good fixture
// as its protocol package and tags of its own, so no tag is ever made in the real repo.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { cpSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { afterAll, onTestFinished } from 'vitest'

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

// The fixture's lock, which has the core at 1 and notes at 2, as a baseline.
export const shipped = { storage: 1, notes: 2, slack: 1, board: 1 }

export const writeBaseline = (protocol: string, baseline: Record<string, number>) =>
  writeFileSync(join(protocol, 'baselines.json'), `${JSON.stringify({ 1: baseline }, null, 2)}\n`)

// A repo whose first commit is from before the lock, tagged v1.7.0, and whose second adds the
// good fixture as its protocol package with nothing released, generated.
function newProtocol(): Repo {
  const root = newRepo()
  writeFileSync(join(root, 'README.md'), 'Before the lock.\n')
  save(root, 'before the lock')
  git(root, 'tag', 'v1.7.0')
  const protocol = join(root, 'modules', 'protocol')
  cpSync(good, protocol, { recursive: true })
  writeBaseline(protocol, shipped)
  rmSync(join(protocol, 'released'), { recursive: true })
  const made = run(protocol, root, false, noDocs)
  assert.deepEqual([made.breaches, made.releaseRefusals], [[], []])
  return { root, protocol, base: commit(root, 'the protocol with its lock') }
}
export const repo = copies(newProtocol)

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

// The repo above with v1.8.0 tagged at the fixture's lock, so slack 1, notes 2 and the rest have
// shipped, which is all a release leaves behind.
export const shippedRepo = copies(() => {
  const at = repo()
  git(at.root, 'tag', 'v1.8.0')
  return at
})
