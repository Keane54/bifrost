// Tests the wire lock: what it lets through, what it refuses at any version and what needs a new
// one, and that a breach stops the generator writing anything, with --check or without. Each case
// changes a copy of the good fixture's loaded specs, so it tests the lock's rules rather than the
// checker's. Node runs this file as it is: node --test 'test/*.test.ts'
import assert from 'node:assert/strict'
import { cpSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, relative } from 'node:path'
import { after, test } from 'node:test'

import { loadSpecs, SpecError } from '../src/check.ts'
import { checkLock, fingerprint, lockText, nextLock, readLock } from '../src/lock.ts'
import type { Lock } from '../src/lock.ts'
import { run } from '../src/run.ts'
import type { RunOptions } from '../src/run.ts'
import type { Spec, Specs } from '../src/spec.ts'

const good = join(import.meta.dirname, 'fixtures', 'good')
const scratch = mkdtempSync(join(tmpdir(), 'bifrost-protocol-lock-'))
after(() => rmSync(scratch, { recursive: true, force: true }))

// A test's own repo has no modules.md, so its runs write no tables.
const noDocs: RunOptions = { noDocs: true }

const fresh = (): Specs => loadSpecs(good)
const empty: Lock = { capabilities: {} }
// The lock as the fixture leaves it, which every case changes the specs against.
const locked = nextLock(fresh())

// A copy of the fixture's specs with one changed, and optionally its version bumped by one.
function changed(name: string, change: (spec: any) => void, bump = false): Specs {
  const specs = structuredClone(fresh())
  const spec = specs.specs.find(each => each.capability === name) as Spec
  change(spec)
  if (bump) spec.version += 1
  return specs
}

test('aNewSpecStartsAt1', () => {
  const atOne = structuredClone(fresh())
  atOne.specs = atOne.specs.filter(spec => spec.version === 1)
  assert.deepEqual(checkLock(empty, atOne), [])
  // notes is at version 2 in the fixture, as it says since, so a lock without it refuses it.
  const lock = structuredClone(locked)
  delete lock.capabilities.notes
  assert.deepEqual(checkLock(lock, fresh()), ['notes: a new spec starts at version 1, not 2'])
})

test('aWireChangeWithoutANewVersionIsRefused', () => {
  const slower = (spec: any) => {
    spec.limits.storageWriteEvery.seconds = 2
  }
  assert.deepEqual(checkLock(locked, changed('storage', slower)), [
    'storage: its wire changed, so its version needs to go from 1 to 2',
  ])
  assert.deepEqual(checkLock(locked, changed('storage', slower, true)), [])
  // A version that jumps, or one that moves with no change, is refused too.
  assert.deepEqual(checkLock(locked, changed('storage', spec => {
    slower(spec)
    spec.version = 3
  })), ['storage: its version went from 1 to 3, where it can only go up by one'])
  assert.deepEqual(checkLock(locked, changed('storage', () => {}, true)), [
    'storage: its version went from 1 to 2, but its wire didn\'t change',
  ])
})

test('aDocChangeLeavesTheFingerprint', () => {
  const before = fresh().specs.map(spec => fingerprint(spec, fresh().core))
  const specs = structuredClone(fresh())
  for (const spec of specs.specs) {
    spec.doc = ['Another doc.']
    spec.examples = spec.examples.slice(0, 1)
    for (const call of Object.values(spec.calls)) {
      call.doc = ['Another doc.']
      call.client = call.client.replace(/^[a-z]+/, 'renamed')
    }
    for (const type of Object.values(spec.types)) {
      type.doc = ['Another doc.']
      delete type.swift
    }
    for (const permission of Object.values(spec.permissions)) permission.title = 'Another title'
  }
  assert.deepEqual(specs.specs.map(spec => fingerprint(spec, specs.core)), before)
  assert.deepEqual(checkLock(locked, specs), [])
})

// Each narrowing case is refused both at the same version and with the version bumped.
function refusedEitherWay(name: string, change: (spec: any) => void, wanted: string[]) {
  const versioned = (spec: Spec) => `${name}: its wire changed, so its version needs to go from ` +
    `${spec.version} to ${spec.version + 1}`
  const same = checkLock(locked, changed(name, change))
  const spec = fresh().specs.find(each => each.capability === name) as Spec
  assert.deepEqual(same, [...wanted.map(line => `${name}: ${line}`), versioned(spec)])
  assert.deepEqual(checkLock(locked, changed(name, change, true)),
    wanted.map(line => `${name}: ${line}`))
}

test('aCallArgFieldOrCodeThatGoesIsRefused', () => {
  refusedEitherWay('slack', spec => {
    delete spec.calls['slack.user']
  }, ['the call slack.user is gone'])
  refusedEitherWay('slack', spec => {
    delete spec.calls['slack.history'].args.limit
  }, ['slack.history\'s arg limit is gone'])
  refusedEitherWay('slack', spec => {
    delete spec.types.SlackMessage.fields.edited
  }, ['SlackMessage\'s field edited is gone'])
  refusedEitherWay('slack', spec => {
    delete spec.refusals['slack-not-connected']
  }, ['the refusal slack-not-connected is gone'])
  refusedEitherWay('notes', spec => {
    spec.enums.NoteState = ['draft', 'done']
  }, ['the enum NoteState lost the value needs-you'])
  refusedEitherWay('notes', spec => {
    delete spec.permissions['notes-tidy']
    spec.calls['notes.tidy'].permission = 'notes-read'
  }, ['the permission notes-tidy is gone', 'notes.tidy needs notes-read now, not notes-tidy'])
  refusedEitherWay('slack', spec => {
    delete spec.types.SlackUser
    spec.calls['slack.user'].answer = 'json'
  }, ['the type SlackUser is gone', 'slack.user\'s answer has another shape now'])
})

test('anArgTurnedRequiredIsRefused', () => {
  refusedEitherWay('slack', spec => {
    delete spec.calls['slack.history'].args.limit.default
  }, ['slack.history\'s arg limit is needed now, where it could be left out'])
  refusedEitherWay('notes', spec => {
    spec.calls['notes.write'].args.colour = 'string'
  }, ['notes.write\'s new arg colour is needed, so old calls fail'])
  // A new field in a type an arg takes would refuse what modules send without it.
  refusedEitherWay('notes', spec => {
    spec.types.NoteCard.fields.colour = 'string'
  }, ['NoteCard\'s new field colour would refuse what modules send without it'])
})

test('aSmallerRangeOrTextCapIsRefused', () => {
  refusedEitherWay('slack', spec => {
    spec.limits.slackHistory.range = [1, 40]
  }, ['slack.history\'s arg limit takes less than it did'])
  refusedEitherWay('notes', spec => {
    spec.limits.noteTitle.value = 60
  }, ['notes.write\'s arg title takes less than it did'])
  refusedEitherWay('notes', spec => {
    spec.calls['notes.write'].args.body.min = 1
  }, ['notes.write\'s arg body takes less than it did'])
  refusedEitherWay('notes', spec => {
    spec.limits.noteCards.value = 4
  }, ['notes.write\'s arg cards takes less than it did'])
  refusedEitherWay('slack', spec => {
    spec.calls['slack.history'].args.limit.default = 20
  }, ['slack.history\'s arg limit has another default'])
  // An answer field of another shape, nullable included, is refused too.
  refusedEitherWay('slack', spec => {
    spec.types.SlackMessage.fields.ts = { nullable: 'ts' }
  }, ['SlackMessage\'s field ts has another shape now'])
})

// A cap a module's arg meets through a type is still the arg's cap, so lowering it narrows the
// call however the arg names the type.
test('aSmallerCapInATypeAnArgTakesIsRefused', () => {
  refusedEitherWay('notes', spec => {
    spec.limits.noteLabel.value = 30
  }, ['NoteCard\'s field label takes less than it did'])
  // Raising it only takes more, so it passes with the next version.
  assert.deepEqual(checkLock(locked, changed('notes', spec => {
    spec.limits.noteLabel.value = 60
  }, true)), [])
})

// A module reads an answer as it is, so any change to a cap an answer names, or a type only an
// answer reaches, is another shape, whichever way the cap moves.
test('aCapAnAnswerNamesKeepsItsValue', () => {
  refusedEitherWay('notes', spec => {
    spec.limits.noteRows.value = 100
  }, ['notes.list\'s answer has another shape now'])
  refusedEitherWay('notes', spec => {
    spec.limits.noteRows.value = 300
  }, ['notes.list\'s answer has another shape now'])
})

test('aCapInATypeOnlyAnAnswerReachesKeepsItsValue', () => {
  refusedEitherWay('notes', spec => {
    spec.limits.noteViews.range = [0, 2000000]
  }, ['Note\'s field views has another shape now'])
})

test('aChangedFormatIsRefused', () => {
  refusedEitherWay('slack', spec => {
    spec.formats.user = '[U][A-Z0-9]{8,12}'
  }, ['the format user\'s pattern changed'])
  refusedEitherWay('storage', spec => {
    spec.limits.storageKey.range = [1, 32]
  }, ['the format key\'s pattern changed'])
  refusedEitherWay('slack', spec => {
    delete spec.formats.user
    spec.types.SlackMessage.fields.user = { nullable: 'ts' }
    spec.types.SlackUser.fields.id = 'ts'
    spec.calls['slack.user'].args.id = 'ts'
  }, [
    'the format user is gone',
    'SlackMessage\'s field user has another shape now',
    'SlackUser\'s field id has another shape now',
    'slack.user\'s arg id takes less than it did',
  ])
})

test('aNewCallWithTheNextVersionPasses', () => {
  const add = (spec: any) => {
    spec.calls['slack.team'] = {
      client: 'team()', args: {}, answer: 'string', doc: ['The workspace\'s name.'],
    }
  }
  assert.deepEqual(checkLock(locked, changed('slack', add)), [
    'slack: its wire changed, so its version needs to go from 1 to 2',
  ])
  assert.deepEqual(checkLock(locked, changed('slack', add, true)), [])
  // So do an optional arg, a field in an answer's type and a wider range, each with a new version.
  assert.deepEqual(checkLock(locked, changed('slack', spec => {
    spec.calls['slack.thread'].args.limit = { int: 'slackHistory', optional: true }
    spec.types.SlackMessage.fields.pinned = 'bool'
    spec.limits.slackHistory.range = [1, 100]
  }, true)), [])
})

test('aWiderArgPasses', () => {
  // A format that gives way to any string, or any form to json, takes everything it did.
  assert.deepEqual(checkLock(locked, changed('slack', spec => {
    spec.calls['slack.user'].args.id = 'string'
    spec.calls['slack.history'].args.channel = { type: 'json', target: 'slack-read' }
  }, true)), [])
})

test('aRefusalTextChangeNeedsANewVersion', () => {
  const reword = (spec: any) => {
    spec.refusals['channel-not-chosen'].message = 'The user didn\'t choose this channel.'
  }
  assert.deepEqual(checkLock(locked, changed('slack', reword)), [
    'slack: its wire changed, so its version needs to go from 1 to 2',
  ])
  assert.deepEqual(checkLock(locked, changed('slack', reword, true)), [])
})

test('theSecretFilterIsInTheFingerprint', () => {
  const specs = changed('storage', spec => {
    delete spec.calls['storage.get'].filterAnswer
  })
  assert.notEqual(fingerprint(specs.specs[0], specs.core), locked.capabilities.storage.sha256)
})

test('aSpecThatGoesIsRefused', () => {
  const specs = structuredClone(fresh())
  specs.specs = specs.specs.filter(spec => spec.capability !== 'board')
  specs.core.capabilities = specs.core.capabilities.filter(name => name !== 'board')
  assert.deepEqual(checkLock(locked, specs), [
    'board: core.json doesn\'t list it any more, so every call it had is gone',
  ])
})

// A lock that's gone or broken is an error, never an empty lock, which would take any change.
test('aMissingOrBrokenLockIsAnError', () => {
  const { root, protocol } = generated()
  const path = join(protocol, 'wire.lock.json')
  const fails = (message: string) => {
    assert.throws(() => run(protocol, root, false, noDocs), (error: unknown) =>
      error instanceof SpecError && error.message === message)
  }
  rmSync(path)
  fails('wire.lock.json: isn\'t there, so put back the committed one rather than starting a ' +
    'new lock')
  writeFileSync(path, '{"capabilities": ')
  assert.throws(() => run(protocol, root, true, noDocs), SpecError)
  writeFileSync(path, '{"generatedBy": "x"}')
  fails('wire.lock.json: needs to be an object with the capabilities it locks')
  const lock = JSON.parse(lockText(locked))
  delete lock.capabilities.notes.sha256
  writeFileSync(path, JSON.stringify(lock))
  fails('wire.lock.json: capabilities.notes.sha256: needs to be a SHA-256 in lower-case hex')
  lock.capabilities.notes = { version: 0, sha256: locked.capabilities.notes.sha256, surface: {} }
  writeFileSync(path, JSON.stringify(lock))
  fails('wire.lock.json: capabilities.notes.version: needs to be a whole number from 1')
  // A surface edited by hand names the member that's wrong, rather than crashing the comparison.
  lock.capabilities.notes.version = 2
  writeFileSync(path, JSON.stringify(lock))
  fails('wire.lock.json: capabilities.notes.surface.calls: needs to be an object of calls, each ' +
    'with its permission, args and answer')
  const surface = JSON.parse(lockText(locked)).capabilities.slack.surface
  delete surface.calls['slack.user'].args.id.form
  lock.capabilities.notes.surface = surface
  writeFileSync(path, JSON.stringify(lock))
  fails('wire.lock.json: capabilities.notes.surface.calls: needs to be an object of calls, each ' +
    'with its permission, args and answer')
  surface.calls = locked.capabilities.slack.surface.calls
  surface.refusals = 'slack-not-connected'
  writeFileSync(path, JSON.stringify(lock))
  fails('wire.lock.json: capabilities.notes.surface.refusals: needs to be a list of codes')
  surface.refusals = []
  surface.limits = { slackHistory: [1] }
  writeFileSync(path, JSON.stringify(lock))
  fails('wire.lock.json: capabilities.notes.surface.limits: needs to be an object of limits, ' +
    'each a number or a range\'s ends')
})

test('theLockFileReadsBackAndFitsTheRepo', () => {
  const text = lockText(locked)
  assert.deepEqual(Object.keys(JSON.parse(text)), ['generatedBy', 'capabilities'])
  assert.deepEqual(readLock(text).capabilities, locked.capabilities)
  for (const line of text.split('\n')) assert.ok(line.length <= 100, line)
})

// A repo folder of its own with the good fixture as its protocol package, generated once.
function generated(): { root: string; protocol: string } {
  const root = mkdtempSync(join(scratch, 'repo-'))
  const protocol = join(root, 'modules', 'protocol')
  cpSync(good, protocol, { recursive: true })
  writeFileSync(join(protocol, 'wire.lock.json'), lockText(locked))
  assert.deepEqual(run(protocol, root, false, noDocs).breaches, [])
  return { root, protocol }
}

function snapshot(root: string): Map<string, string> {
  const found = new Map<string, string>()
  const walk = (folder: string) => {
    for (const entry of readdirSync(folder, { withFileTypes: true })) {
      const full = join(folder, entry.name)
      if (entry.isDirectory()) walk(full)
      else found.set(relative(root, full), readFileSync(full, 'utf8'))
    }
  }
  walk(root)
  return found
}

// Drops slack.user from the copy's slack.json, with its examples, at the next version.
function dropSlackUser(protocol: string) {
  const path = join(protocol, 'capabilities', 'slack.json')
  const spec = JSON.parse(readFileSync(path, 'utf8'))
  delete spec.calls['slack.user']
  delete spec.samples.demo['slack.user']
  spec.examples = spec.examples.filter((example: { call: string }) => example.call !== 'slack.user')
  spec.version = 2
  const ascii = JSON.stringify(spec, null, 2).replace(/[^\x00-\x7f]/g, char =>
    `\\u${char.charCodeAt(0).toString(16).padStart(4, '0')}`)
  writeFileSync(path, ascii)
}

test('checkListsEachBreach', () => {
  const { root, protocol } = generated()
  dropSlackUser(protocol)
  const notes = join(protocol, 'capabilities', 'notes.json')
  writeFileSync(notes, readFileSync(notes, 'utf8').replace('"value": 80', '"value": 60'))
  const before = snapshot(root)
  const result = run(protocol, root, true, noDocs)
  assert.deepEqual(result.breaches, [
    'notes: notes.write\'s arg title takes less than it did',
    'notes: its wire changed, so its version needs to go from 2 to 3',
    'slack: the call slack.user is gone',
  ])
  assert.deepEqual(result.stale, [])
  assert.deepEqual(snapshot(root), before)
})

test('plainGenerateWritesNothingOnABreach', () => {
  const { root, protocol } = generated()
  dropSlackUser(protocol)
  const before = snapshot(root)
  const result = run(protocol, root, false, noDocs)
  assert.deepEqual(result.breaches, ['slack: the call slack.user is gone'])
  assert.deepEqual(result.written, [])
  assert.deepEqual(snapshot(root), before)
})
