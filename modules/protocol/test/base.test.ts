// Tests planning the specs against the lock a base commit has, which the change being checked can't
// rewrite, and the base a plain local run picks for itself. Each case makes a git repo of its own
// with the good fixture, and its lock, as its protocol package, generated and committed as the
// base, and goes from there the way branches do. Vitest runs this file as it is:
// pnpm exec vitest run protocol/test/base.test.ts, from modules/.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { afterAll, test } from 'vitest'

import { BaseError, chosenBase, defaultBase } from '../src/base.ts'
import { loadSpecs, SpecError } from '../src/check.ts'
import type { Lock } from '../src/lock.ts'
import { lockText, readLock } from '../src/lock.ts'
import { planLock } from '../src/plan.ts'
import { nothingReleased } from '../src/released.ts'
import { releasesText } from '../src/releases.ts'
import type { RunOptions, RunResult } from '../src/run.ts'
import { run } from '../src/run.ts'
import type { Spec } from '../src/spec.ts'

const good = join(import.meta.dirname, 'fixtures', 'good')
const scratch = mkdtempSync(join(tmpdir(), 'bifrost-protocol-base-'))
afterAll(() => rmSync(scratch, { recursive: true, force: true }))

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

const lockPath = (protocol: string) => join(protocol, 'wire.lock.json')
const readCheckoutLock = (protocol: string): Lock =>
  readLock(readFileSync(lockPath(protocol), 'utf8'))
// The SHA-256 of the checkout's lock, the seed a test's own first lock stands for.
const seedOf = (protocol: string): string =>
  createHash('sha256')
    .update(readFileSync(lockPath(protocol), 'utf8'))
    .digest('hex')

// Rewrites the checkout's lock so the specs pass against it as they are, as a hand edit could:
// the capability's entry goes, so the specs make it again as if it were new.
function rewriteLockToMatch(protocol: string, name: string) {
  const lock = readCheckoutLock(protocol)
  delete lock.capabilities[name]
  writeFileSync(
    lockPath(protocol),
    lockText(planLock(lock, loadSpecs(protocol), nothingReleased).lock),
  )
}

// Puts the good fixture in the repo as its protocol package, generated, and commits it. Its table
// has two releases, whose snapshots hold a change without any base, so a case about the base itself
// takes them out, leaving only v1.7.0, a release from before the module host.
function addProtocol(root: string, shipped = true): { protocol: string; base: string } {
  const protocol = join(root, 'modules', 'protocol')
  cpSync(good, protocol, { recursive: true })
  if (!shipped) {
    rmSync(join(protocol, 'released'), { recursive: true })
    const table = JSON.parse(readFileSync(join(protocol, 'releases.json'), 'utf8'))
    writeFileSync(join(protocol, 'releases.json'), releasesText({ ...table, releases: [] }))
    const empty = git(root, 'hash-object', '-t', 'tree', '-w', '/dev/null')
    git(root, 'tag', 'v1.7.0', git(root, 'commit-tree', empty, '-m', 'before the lock'))
  }
  assert.deepEqual(run(protocol, root, false, noDocs).breaches, [])
  return { protocol, base: commit(root, 'the protocol with its lock') }
}

// Changes one spec file in the copy, writing it back as ASCII as a spec has to be.
function edit(protocol: string, name: string, change: (spec: Spec) => void) {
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

// Drops slack.user with its sample and examples, which takes a call away from installed modules.
function dropSlackUser(spec: Spec) {
  delete spec.calls['slack.user']
  delete spec.samples.demo['slack.user']
  spec.examples = spec.examples.filter((example: { call: string }) => example.call !== 'slack.user')
}

// Gives notes.write another optional arg, which installed modules can do without.
const addArg = (name: string) => (spec: Spec) => {
  spec.calls['notes.write'].args[name] = { type: 'bool', default: false }
  spec.calls['notes.write'].client = spec.calls['notes.write'].client.replace(' })', `, ${name} })`)
}

// What a run says a person has to look at, by its entry.
const reviewed = (result: RunResult) =>
  result.plan.flatMap(({ name, review }) => review.map(line => `${name}: ${line}`))
const userGone = 'slack: unreleased: the call slack.user is gone'
const userGoneFrom19 =
  'capabilities/slack.json: the call slack.user is gone (1.9.0 shipped slack 1)'

const notesOf = (protocol: string) => readCheckoutLock(protocol).capabilities.notes

test('aNarrowingCommittedWithARewrittenLockFailsAgainstTheBase', () => {
  const root = newRepo()
  const { protocol, base } = addProtocol(root, false)
  edit(protocol, 'slack', dropSlackUser)
  rewriteLockToMatch(protocol, 'slack')
  commit(root, 'drop slack.user with a lock to match')
  // The checkout's own lock vouches for the change, which is why the base has to be read.
  assert.deepEqual(reviewed(run(protocol, root, true, noDocs)), [])
  const result = run(protocol, root, true, withBase(base))
  assert.deepEqual(result.base, { ref: base, commit: base, hadLock: true })
  assert.deepEqual(reviewed(result), [userGone])
  assert.ok(result.stale.includes('modules/protocol/wire.lock.json'))
})

// What shipped needs no base to be held, so there a rewritten lock doesn't help even on its own.
test('aNarrowingOfWhatShippedFailsWhateverLockItComesWith', () => {
  const root = newRepo()
  const { protocol, base } = addProtocol(root)
  edit(protocol, 'slack', dropSlackUser)
  rewriteLockToMatch(protocol, 'slack')
  commit(root, 'drop slack.user with a lock to match')
  for (const options of [noDocs, withBase(base), withBase('HEAD')]) {
    assert.deepEqual(run(protocol, root, true, options).breaches, [userGoneFrom19])
    // A plain run writes nothing either.
    assert.deepEqual(run(protocol, root, false, options).written, [])
  }
})

test('aDeletedLockEntryFailsAgainstTheBase', () => {
  const root = newRepo()
  const { protocol, base } = addProtocol(root, false)
  edit(protocol, 'slack', dropSlackUser)
  const lock = readCheckoutLock(protocol)
  delete lock.capabilities.slack
  writeFileSync(lockPath(protocol), lockText(lock))
  commit(root, 'drop slack.user and its lock entry')
  // Against its own lock slack looks new, so nothing is taken from it.
  assert.deepEqual(reviewed(run(protocol, root, true, noDocs)), [])
  const result = run(protocol, root, true, withBase('HEAD~1'))
  assert.deepEqual(reviewed(result), [userGone])
  assert.ok(result.stale.includes('modules/protocol/wire.lock.json'))
  assert.equal(result.base?.commit, base)
})

test('aCapabilityTheBaseHasAndTheChangeDropsIsRefused', () => {
  const root = newRepo()
  const { protocol, base } = addProtocol(root)
  const core = JSON.parse(readFileSync(join(protocol, 'core.json'), 'utf8'))
  core.capabilities = core.capabilities.filter((name: string) => name !== 'board')
  writeFileSync(join(protocol, 'core.json'), JSON.stringify(core, null, 2))
  rmSync(join(protocol, 'capabilities', 'board.json'))
  const lock = readCheckoutLock(protocol)
  delete lock.capabilities.board
  writeFileSync(lockPath(protocol), lockText(lock))
  for (const options of [noDocs, withBase(base)]) {
    assert.deepEqual(run(protocol, root, true, options).breaches, [
      'core.json: the capability board is gone (1.9.0 shipped board 1)',
    ])
  }
})

// A branch that makes several changes to one capability, in several commits and several runs,
// takes it up by one from the base, where its own lock alone would count each run.
test('manyEditsOnOneBranchTakeOneRevision', () => {
  const root = newRepo()
  const { protocol, base } = addProtocol(root)
  edit(protocol, 'notes', addArg('pinned'))
  assert.deepEqual(run(protocol, root, false, withBase(base)).breaches, [])
  assert.equal(notesOf(protocol).revision, 3)
  commit(root, 'pin notes')
  edit(protocol, 'notes', addArg('colour'))
  // The checkout's lock has notes at 3 already, so on its own it would make it 4.
  const alone = run(protocol, root, true, noDocs).plan.find(entry => entry.name === 'notes')
  assert.deepEqual([alone?.from, alone?.to], [3, 4])
  for (let again = 0; again < 3; again += 1) {
    assert.deepEqual(run(protocol, root, false, withBase(base)).breaches, [])
  }
  const notes = notesOf(protocol)
  assert.equal(notes.revision, 3)
  assert.deepEqual(notes.introduced.args['notes.write'], {
    title: 1,
    body: 1,
    cards: 1,
    parent: 1,
    topic: 1,
    pinned: 3,
    colour: 3,
  })
  assert.equal(notes.introduced.calls['notes.list'], 2)
  assert.deepEqual(run(protocol, root, true, withBase(base)).stale, [])
})

test('takingTheWholeChangeBackGivesTheBaseLockBack', () => {
  const root = newRepo()
  const { protocol, base } = addProtocol(root)
  edit(protocol, 'notes', addArg('pinned'))
  run(protocol, root, false, withBase(base))
  commit(root, 'pin notes')
  git(root, 'checkout', base, '--', 'modules/protocol/capabilities/notes.json')
  assert.deepEqual(run(protocol, root, false, withBase(base)).breaches, [])
  assert.equal(notesOf(protocol).revision, 2)
  assert.equal(git(root, 'diff', base, '--', 'modules/protocol/wire.lock.json'), '')
})

// Two branches from the same main each add to notes and each get notes 3. Once the first lands,
// the second, brought up to date, is planned against the new main: what landed keeps 3, and its
// own addition moves to 4. Its old lock, picked to settle the conflict, is stale there.
test('twoBranchesLandingInTurnGetTheirOwnRevisions', () => {
  const root = newRepo()
  const { protocol, base } = addProtocol(root)
  git(root, 'checkout', '-q', '-b', 'first')
  edit(protocol, 'notes', addArg('pinned'))
  run(protocol, root, false, withBase(base))
  const first = commit(root, 'pin notes')
  git(root, 'checkout', '-q', '-b', 'second', base)
  edit(protocol, 'notes', addArg('colour'))
  run(protocol, root, false, withBase(base))
  assert.equal(notesOf(protocol).introduced.args['notes.write'].colour, 3)
  const secondLock = readFileSync(lockPath(protocol), 'utf8')
  commit(root, 'colour notes')

  // The first lands, and the second is brought up to date with it.
  git(root, 'update-ref', 'refs/heads/main', first)
  git(root, 'checkout', '-q', '-b', 'second-updated', 'main')
  edit(protocol, 'notes', addArg('colour'))
  writeFileSync(lockPath(protocol), secondLock)
  assert.ok(
    run(protocol, root, true, withBase('main')).stale.includes('modules/protocol/wire.lock.json'),
  )
  assert.deepEqual(run(protocol, root, false, withBase('main')).breaches, [])
  const notes = notesOf(protocol)
  assert.equal(notes.revision, 4)
  assert.equal(notes.introduced.args['notes.write'].pinned, 3)
  assert.equal(notes.introduced.args['notes.write'].colour, 4)
})

// README.md's steps for a merge that stopped on a conflict. HEAD is still the branch's own commit
// then, so planning against the main the branch left would give its addition the revision main has
// used. A run with no base takes the main being merged in, MERGE_HEAD, and once the merge is
// committed it finds that main by itself and has nothing left to write.
test('duringAConflictedMergeTheBaseIsMergeHead', () => {
  const root = newRepo()
  const { protocol, base } = addProtocol(root)
  edit(protocol, 'notes', addArg('pinned'))
  run(protocol, root, false, withBase(base))
  const main = commit(root, 'pin notes')
  git(root, 'update-ref', 'refs/remotes/origin/main', main)
  git(root, 'checkout', '-q', '-b', 'mine', base)
  edit(protocol, 'notes', addArg('colour'))
  run(protocol, root, false, withBase(base))
  commit(root, 'colour notes')

  assert.throws(() => git(root, 'merge', '-q', 'origin/main'))
  const conflicted = git(root, 'diff', '--name-only', '--diff-filter=U').split('\n')
  assert.ok(conflicted.includes('modules/protocol/wire.lock.json'))
  git(root, 'checkout', '-q', '--theirs', '--', ...conflicted)
  edit(protocol, 'notes', addArg('colour'))
  assert.equal(defaultBase(root), main)
  run(protocol, root, false, withBase(main))
  const notes = notesOf(protocol)
  assert.equal(notes.revision, 4)
  const { pinned, colour } = notes.introduced.args['notes.write']
  assert.deepEqual([pinned, colour], [3, 4])

  commit(root, 'merge main')
  assert.equal(defaultBase(root), main)
  assert.deepEqual(run(protocol, root, true, withBase(main)).stale, [])
})

// Merging another branch, or main as someone else has it, says nothing about what main has used.
test('mergingAnythingButMainLeavesTheBaseAlone', () => {
  const root = newRepo()
  const { base } = addProtocol(root)
  git(root, 'update-ref', 'refs/remotes/origin/main', base)
  const both = join(root, 'README.md')
  git(root, 'checkout', '-q', '-b', 'theirs')
  writeFileSync(both, 'Theirs.\n')
  commit(root, 'theirs')
  git(root, 'checkout', '-q', '-b', 'mine', base)
  writeFileSync(both, 'Mine.\n')
  commit(root, 'mine')
  assert.throws(() => git(root, 'merge', '-q', 'theirs'))
  assert.equal(defaultBase(root), base)
})

// The history the base has is the one that counts, so a marker taken out of the checkout's lock
// only makes that lock stale, and the plain run puts it back.
test('aMarkerTakenOutOfTheCheckoutsLockIsPutBack', () => {
  const root = newRepo()
  const { protocol, base } = addProtocol(root)
  const lock = JSON.parse(readFileSync(lockPath(protocol), 'utf8'))
  delete lock.capabilities.notes.introduced.refusals['note-locked']
  writeFileSync(lockPath(protocol), `${JSON.stringify(lock, null, 2)}\n`)
  assert.deepEqual(run(protocol, root, true, withBase(base)).stale, [
    'modules/protocol/wire.lock.json',
  ])
  run(protocol, root, false, withBase(base))
  assert.equal(notesOf(protocol).introduced.refusals['note-locked'], 2)
})

// Only the commit that brings the lock in should see this, and it plans against the checkout's
// lock, which has to be the seed, so a narrowing against the seed still shows.
test('aBaseWithNoLockFallsBackToTheCheckoutsLock', () => {
  const root = newRepo()
  writeFileSync(join(root, 'README.md'), 'Before the lock.\n')
  const base = commit(root, 'before the lock')
  const { protocol } = addProtocol(root, false)
  const seed = seedOf(protocol)
  edit(protocol, 'slack', dropSlackUser)
  const result = run(protocol, root, true, { ...withBase(base), seed })
  assert.deepEqual(result.base, { ref: base, commit: base, hadLock: false })
  assert.deepEqual(reviewed(result), [userGone])
})

const notSeed = (lockFile: string, base: string) => (error: unknown) =>
  error instanceof BaseError &&
  error.message ===
    `--base: ${base.slice(0, 12)} has no ` +
      `wire.lock.json and ${lockFile} isn't the reviewed seed (seedSha256).`
const hasLock = (path: string, base: string) => (error: unknown) =>
  error instanceof BaseError &&
  error.message ===
    `--base: ${base.slice(0, 12)} has ${path}. ` +
      `If the protocol folder moved, pass --base-lock ${path}.`
const hasSpecs = (path: string, base: string) => (error: unknown) =>
  error instanceof BaseError &&
  error.message ===
    `--base: ${base.slice(0, 12)} has ${path} but ` +
      "no wire.lock.json, so it isn't a base from before the lock. Use a base that has the lock."

// A lock rewritten to match a narrowing can't pass as the first one, or the bootstrap would let
// anything through, and nor can the fixture's own lock when the seed is the real one.
test('theFirstLockHasToBeTheReviewedSeed', () => {
  const root = newRepo()
  writeFileSync(join(root, 'README.md'), 'Before the lock.\n')
  const base = commit(root, 'before the lock')
  const { protocol } = addProtocol(root)
  const seed = seedOf(protocol)
  assert.throws(
    () => run(protocol, root, true, withBase(base)),
    notSeed('modules/protocol/wire.lock.json', base),
  )
  edit(protocol, 'slack', dropSlackUser)
  rewriteLockToMatch(protocol, 'slack')
  assert.throws(
    () => run(protocol, root, true, { ...withBase(base), seed }),
    notSeed('modules/protocol/wire.lock.json', base),
  )
})

// Moves the protocol folder to tools/protocol, as a change could, and gives its new path.
function moveProtocol(root: string): string {
  mkdirSync(join(root, 'tools'))
  git(root, 'mv', 'modules/protocol', 'tools')
  return join(root, 'tools', 'protocol')
}

// A move leaves the base's lock where it was, so the run reads it from there when told to, and
// without that it's an error rather than a second bootstrap, even with the checkout's lock still
// byte for byte the seed, as the base's tree shows it isn't from before the lock.
test('aMovedProtocolFolderIsCheckedAgainstTheLockWhereTheBaseHadIt', () => {
  const root = newRepo()
  const { protocol, base } = addProtocol(root, false)
  const seed = seedOf(protocol)
  const moved = moveProtocol(root)
  const from = { ...withBase(base), baseLock: 'modules/protocol/wire.lock.json' }
  const result = run(moved, root, true, from)
  assert.deepEqual(result.base, {
    ref: base,
    commit: base,
    hadLock: true,
    movedFrom: 'modules/protocol/wire.lock.json',
  })
  assert.deepEqual([result.breaches, result.stale], [[], []])
  assert.throws(
    () => run(moved, root, true, { ...withBase(base), seed }),
    hasLock('modules/protocol/wire.lock.json', base),
  )
  // The same move with a narrowing and a lock rewritten to match it shows against the base's lock,
  // and without --base-lock it can't fall back to the checkout's.
  edit(moved, 'slack', dropSlackUser)
  rewriteLockToMatch(moved, 'slack')
  const narrowed = run(moved, root, true, from)
  assert.deepEqual(reviewed(narrowed), [userGone])
  assert.ok(narrowed.stale.includes('tools/protocol/wire.lock.json'))
  assert.throws(
    () => run(moved, root, true, withBase(base)),
    hasLock('modules/protocol/wire.lock.json', base),
  )
  // --base-lock has to name a lock the base has.
  assert.throws(
    () => run(moved, root, true, { ...withBase(base), baseLock: 'nowhere.json' }),
    (error: unknown) =>
      error instanceof BaseError &&
      error.message === `--base-lock: nowhere.json isn't at ${base.slice(0, 12)}.`,
  )
})

// A base from after the lock came in that has lost it, as a bad merge could leave main, still has
// the specs, so it isn't taken for one from before the lock, even when the checkout's lock is the
// seed. A copy of a lock anywhere else in the base, such as a test's, shows the same.
test('aLockTheBaseLostLaterIsAnError', () => {
  const root = newRepo()
  const { protocol } = addProtocol(root)
  const seed = seedOf(protocol)
  const kept = readFileSync(lockPath(protocol), 'utf8')
  rmSync(lockPath(protocol))
  const lost = commit(root, 'the lock goes missing')
  writeFileSync(lockPath(protocol), kept)
  assert.throws(
    () => run(protocol, root, true, { ...withBase(lost), seed }),
    hasSpecs('modules/protocol/core.json', lost),
  )
  mkdirSync(join(root, 'elsewhere'))
  writeFileSync(join(root, 'elsewhere', 'wire.lock.json'), kept)
  rmSync(lockPath(protocol))
  const copied = commit(root, 'a copy of the lock elsewhere')
  writeFileSync(lockPath(protocol), kept)
  assert.throws(
    () => run(protocol, root, true, { ...withBase(copied), seed }),
    hasLock('elsewhere/wire.lock.json', copied),
  )
})

test('aBaseGitCantReadIsAnError', () => {
  const root = newRepo()
  const { protocol } = addProtocol(root)
  for (const ref of ['no-such-ref', '--output=x']) {
    assert.throws(
      () => run(protocol, root, true, withBase(ref)),
      (error: unknown) =>
        error instanceof BaseError &&
        error.message === `--base: "${ref}" isn't a commit git can find here, so fetch it first`,
    )
  }
  // A folder that isn't a repo can't have the base either.
  const folder = mkdtempSync(join(scratch, 'plain-'))
  cpSync(good, join(folder, 'modules', 'protocol'), { recursive: true })
  assert.throws(
    () => run(join(folder, 'modules', 'protocol'), folder, true, withBase('HEAD')),
    BaseError,
  )
  // A broken lock at the base is an error naming where it came from, never an empty lock.
  const fine = readFileSync(lockPath(protocol), 'utf8')
  writeFileSync(lockPath(protocol), '{"capabilities": {}}')
  const broken = commit(root, 'a broken lock')
  writeFileSync(lockPath(protocol), fine)
  assert.throws(
    () => run(protocol, root, true, withBase(broken)),
    (error: unknown) =>
      error instanceof SpecError &&
      error.message ===
        `modules/protocol/wire.lock.json at ${broken.slice(0, 12)}: lockVersion: needs to be 3, ` +
          'the form of the lock this generator reads',
  )
})

// git failing to read the base is an error, never a base without a lock, which would plan
// against the checkout's own lock.
test('aBaseWhoseTreeGitCantReadIsAnErrorNotABaseWithoutALock', () => {
  const root = newRepo()
  const { protocol, base } = addProtocol(root)
  writeFileSync(join(root, 'README.md'), 'After.\n')
  commit(root, 'after the protocol')
  const tree = git(root, 'rev-parse', `${base}^{tree}`)
  rmSync(join(root, '.git', 'objects', tree.slice(0, 2), tree.slice(2)))
  assert.throws(
    () => run(protocol, root, true, withBase(base)),
    (error: unknown) =>
      error instanceof BaseError &&
      error.message.startsWith(
        "--base: git couldn't read " + `modules/protocol/wire.lock.json at ${base.slice(0, 12)}`,
      ),
  )
})

// The tree can be fine and the lock's own blob missing, as a fetch that left objects out could
// do, and that's an error too, never a base without a lock.
test('aBaseWhoseLockGitCantReadIsAnErrorNotABaseWithoutALock', () => {
  const root = newRepo()
  const { protocol, base } = addProtocol(root)
  const blob = git(root, 'rev-parse', `${base}:modules/protocol/wire.lock.json`)
  rmSync(join(root, '.git', 'objects', blob.slice(0, 2), blob.slice(2)))
  assert.throws(
    () => run(protocol, root, true, withBase(base)),
    (error: unknown) =>
      error instanceof BaseError &&
      error.message.startsWith(
        '--base: modules/protocol/' +
          `wire.lock.json is at ${base.slice(0, 12)}, but git couldn't read it`,
      ),
  )
})

// CI has to name its base, so a run there never falls back to one it picked for itself, which
// could be the change's own lock. Locally the default is origin/main where the branch left it.
test('inCIARunWithoutABaseIsAnError', () => {
  const root = newRepo()
  writeFileSync(join(root, 'README.md'), 'One.\n')
  const first = commit(root, 'one')
  git(root, 'update-ref', 'refs/remotes/origin/main', first)
  assert.equal(chosenBase(root, 'HEAD', true), 'HEAD')
  assert.equal(chosenBase(root, undefined, false), first)
  assert.throws(
    () => chosenBase(root, undefined, true),
    (error: unknown) =>
      error instanceof BaseError &&
      error.message ===
        '--base: CI has to name the commit whose wire.lock.json the specs are checked against, ' +
          'as check.sh does with BIFROST_PROTOCOL_BASE',
  )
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
