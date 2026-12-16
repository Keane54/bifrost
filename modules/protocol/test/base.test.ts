// Tests checking the specs against the lock a base commit has, which the change being checked
// can't rewrite, and the base a plain local run picks for itself. Each case makes a git repo of its
// own with the good fixture as its protocol package, generated and committed as the base. Node
// runs this file as it is: node --test 'test/*.test.ts'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { after, test } from 'node:test'

import { BaseError, defaultBase } from '../src/base.ts'
import { loadSpecs, SpecError } from '../src/check.ts'
import { lockText, nextLock } from '../src/lock.ts'
import type { Lock } from '../src/lock.ts'
import { run } from '../src/run.ts'
import type { RunOptions } from '../src/run.ts'

const good = join(import.meta.dirname, 'fixtures', 'good')
const scratch = mkdtempSync(join(tmpdir(), 'bifrost-protocol-base-'))
after(() => rmSync(scratch, { recursive: true, force: true }))

// A test's own repo has no modules.md, so its runs write no tables.
const noDocs: RunOptions = { noDocs: true }
const withBase = (base: string): RunOptions => ({ ...noDocs, base })

// The test's git, with no config but the repo's own and none of the GIT_ variables it was started
// with, so nothing of the user's, such as a hook or a template, reaches the test's repo.
const gitEnv = {
  ...Object.fromEntries(Object.entries(process.env).filter(([name]) => !name.startsWith('GIT_'))),
  GIT_CONFIG_GLOBAL: '/dev/null',
  GIT_CONFIG_NOSYSTEM: '1',
  GIT_AUTHOR_NAME: 'Test',
  GIT_AUTHOR_EMAIL: 'test@example.invalid',
  GIT_COMMITTER_NAME: 'Test',
  GIT_COMMITTER_EMAIL: 'test@example.invalid',
}

function git(root: string, ...args: string[]): string {
  return execFileSync('git', args, { cwd: root, env: gitEnv, encoding: 'utf8' }).trim()
}

// Commits everything in the repo and gives the commit.
function commit(root: string, message: string): string {
  git(root, 'add', '-A')
  git(root, 'commit', '-q', '--no-verify', '-m', message)
  return git(root, 'rev-parse', 'HEAD')
}

function newRepo(): string {
  const root = mkdtempSync(join(scratch, 'repo-'))
  git(root, 'init', '-q', '-b', 'main')
  return root
}

// Writes the lock the specs in protocol make, after an optional change, as a hand edit could.
function writeLock(protocol: string, change: (lock: Lock) => void = () => {}) {
  const lock = nextLock(loadSpecs(protocol))
  change(lock)
  writeFileSync(join(protocol, 'wire.lock.json'), lockText(lock))
}

// Puts the good fixture in the repo as its protocol package, generated, and commits it.
function addProtocol(root: string): { protocol: string; base: string } {
  const protocol = join(root, 'modules', 'protocol')
  cpSync(good, protocol, { recursive: true })
  writeLock(protocol)
  assert.deepEqual(run(protocol, root, false, noDocs).breaches, [])
  return { protocol, base: commit(root, 'the protocol with its lock') }
}

// Changes one spec file in the copy, writing it back as ASCII as a spec has to be.
function edit(protocol: string, name: string, change: (spec: any) => void) {
  const path = join(protocol, 'capabilities', `${name}.json`)
  const spec = JSON.parse(readFileSync(path, 'utf8'))
  change(spec)
  writeFileSync(path, JSON.stringify(spec, null, 2).replace(/[^\x00-\x7f]/g, char =>
    `\\u${char.charCodeAt(0).toString(16).padStart(4, '0')}`))
}

// Drops slack.user with its sample and examples, which takes a call away from installed modules.
function dropSlackUser(spec: any) {
  delete spec.calls['slack.user']
  delete spec.samples.demo['slack.user']
  spec.examples = spec.examples.filter((example: { call: string }) => example.call !== 'slack.user')
}

test('aNarrowingCommittedWithARewrittenLockFailsAgainstTheBase', () => {
  const root = newRepo()
  const { protocol, base } = addProtocol(root)
  edit(protocol, 'slack', spec => {
    dropSlackUser(spec)
    spec.version = 2
  })
  writeLock(protocol)
  commit(root, 'drop slack.user with a lock to match')
  // The checkout's own lock vouches for the change, which is why the base has to be read.
  assert.deepEqual(run(protocol, root, true, noDocs).breaches, [])
  const result = run(protocol, root, true, withBase(base))
  assert.deepEqual(result.base, { ref: base, commit: base, hadLock: true })
  assert.deepEqual(result.breaches, ['slack: the call slack.user is gone'])
  // A plain run against the base writes nothing either.
  assert.deepEqual(run(protocol, root, false, withBase(base)).written, [])
})

test('aDeletedLockEntryFailsAgainstTheBase', () => {
  const root = newRepo()
  const { protocol, base } = addProtocol(root)
  // slack is at version 1, so with its entry gone the checkout's lock takes it as a new spec.
  edit(protocol, 'slack', dropSlackUser)
  writeLock(protocol, lock => {
    delete lock.capabilities.slack
  })
  commit(root, 'drop slack.user and its lock entry')
  assert.deepEqual(run(protocol, root, true, noDocs).breaches, [])
  assert.deepEqual(run(protocol, root, true, withBase('HEAD~1')).breaches, [
    'slack: the call slack.user is gone',
    'slack: its wire changed, so its version needs to go from 1 to 2',
  ])
  assert.equal(run(protocol, root, true, withBase('HEAD~1')).base?.commit, base)
})

test('aCapabilityTheBaseHasAndTheChangeDropsIsRefused', () => {
  const root = newRepo()
  const { protocol, base } = addProtocol(root)
  const core = JSON.parse(readFileSync(join(protocol, 'core.json'), 'utf8'))
  core.capabilities = core.capabilities.filter((name: string) => name !== 'board')
  writeFileSync(join(protocol, 'core.json'), JSON.stringify(core, null, 2))
  rmSync(join(protocol, 'capabilities', 'board.json'))
  writeLock(protocol)
  assert.deepEqual(run(protocol, root, true, noDocs).breaches, [])
  assert.deepEqual(run(protocol, root, true, withBase(base)).breaches, [
    'board: core.json doesn\'t list it any more, so every call it had is gone',
  ])
})

test('twoAdditionsOnOneBranchNeedOneBump', () => {
  const root = newRepo()
  const { protocol, base } = addProtocol(root)
  // notes is at version 2 at the base.
  edit(protocol, 'notes', spec => {
    spec.enums.NoteState.push('archived')
    spec.version = 3
  })
  assert.deepEqual(run(protocol, root, false, withBase(base)).breaches, [])
  commit(root, 'archive notes')
  edit(protocol, 'notes', spec => {
    spec.enums.NoteState.push('pinned')
  })
  // The checkout's lock has notes at 3 already, so on its own it would ask for 4.
  assert.deepEqual(run(protocol, root, true, noDocs).breaches, [
    'notes: its wire changed, so its version needs to go from 3 to 4',
  ])
  assert.deepEqual(run(protocol, root, false, withBase(base)).breaches, [])
  assert.equal(JSON.parse(readFileSync(join(protocol, 'wire.lock.json'), 'utf8'))
    .capabilities.notes.version, 3)
  edit(protocol, 'notes', spec => {
    spec.version = 4
  })
  assert.deepEqual(run(protocol, root, true, withBase(base)).breaches, [
    'notes: its version went from 2 to 4, where it can only go up by one',
  ])
})

// Only the commit that brings the lock in should see this, and it still checks against the
// checkout's lock.
test('aBaseWithNoLockFallsBackToTheCheckoutsLock', () => {
  const root = newRepo()
  writeFileSync(join(root, 'README.md'), 'Before the lock.\n')
  const base = commit(root, 'before the lock')
  const { protocol } = addProtocol(root)
  edit(protocol, 'slack', spec => {
    dropSlackUser(spec)
    spec.version = 2
  })
  const result = run(protocol, root, true, withBase(base))
  assert.deepEqual(result.base, { ref: base, commit: base, hadLock: false })
  assert.deepEqual(result.breaches, ['slack: the call slack.user is gone'])
})

test('aBaseGitCantReadIsAnError', () => {
  const root = newRepo()
  const { protocol } = addProtocol(root)
  for (const ref of ['no-such-ref', '--output=x']) {
    assert.throws(() => run(protocol, root, true, withBase(ref)), (error: unknown) =>
      error instanceof BaseError &&
      error.message === `--base: "${ref}" isn't a commit git can find here, so fetch it first`)
  }
  // A folder that isn't a repo can't have the base either.
  const folder = mkdtempSync(join(scratch, 'plain-'))
  cpSync(good, join(folder, 'modules', 'protocol'), { recursive: true })
  writeLock(join(folder, 'modules', 'protocol'))
  assert.throws(() => run(join(folder, 'modules', 'protocol'), folder, true, withBase('HEAD')),
    BaseError)
  // A broken lock at the base is an error naming where it came from, never an empty lock.
  writeFileSync(join(protocol, 'wire.lock.json'), '{"capabilities": {}}')
  const broken = commit(root, 'a broken lock')
  writeLock(protocol)
  assert.throws(() => run(protocol, root, true, withBase(broken)), (error: unknown) =>
    error instanceof SpecError && error.message ===
      `modules/protocol/wire.lock.json at ${broken.slice(0, 12)}: lockVersion: needs to be 1, ` +
      'the only form of the lock this generator reads')
})

test('aPlainRunComparesWithOriginMainWhereTheBranchLeftIt', () => {
  const root = newRepo()
  writeFileSync(join(root, 'README.md'), 'One.\n')
  const first = commit(root, 'one')
  writeFileSync(join(root, 'README.md'), 'Two.\n')
  const second = commit(root, 'two')
  assert.equal(defaultBase(root), undefined)
  git(root, 'update-ref', 'refs/remotes/origin/main', second)
  assert.equal(defaultBase(root), second)
  // A branch that's behind main compares with where it left it, not with what main added since.
  git(root, 'checkout', '-q', '-b', 'behind', first)
  assert.equal(defaultBase(root), first)
  // With no history in common it falls back to origin/main itself.
  const orphan = git(root, 'commit-tree', `${first}^{tree}`, '-m', 'unrelated')
  git(root, 'update-ref', 'refs/remotes/origin/main', orphan)
  assert.equal(defaultBase(root), orphan)
  assert.equal(defaultBase(mkdtempSync(join(scratch, 'plain-'))), undefined)
})
