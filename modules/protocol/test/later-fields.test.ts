// An answer's field that came after the framework baseline, which a Bifrost from before it leaves
// out: the client's type says so, and the readers on both sides give it the value its type's
// "sample" has when a sample-data.json from before it doesn't. No real answer has one yet, so the
// cases read the fixture a step on (later.ts), whose SlackMessage has reactions from slack 2, and
// run the TypeScript the generator writes for it. Vitest runs this file as it is: pnpm exec vitest
// run protocol/test/later-fields.test.ts, from modules/.
import assert from 'node:assert/strict'
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

import { afterAll, beforeAll, describe, test } from 'vitest'

import { contractSha, readLock } from '../src/lock.ts'
import { outputs } from '../src/outputs.ts'
import { planLock } from '../src/plan.ts'
import { nothingReleased } from '../src/released.ts'
import { readBaselines } from '../src/releases.ts'
import type { Specs } from '../src/spec.ts'
import { laterFixture } from './later.ts'

const good = join(import.meta.dirname, 'fixtures', 'good')
const baselines = readBaselines(readFileSync(join(good, 'baselines.json'), 'utf8'))
const atOne = { ...baselines[1], slack: 1 }
const later = laterFixture()
const files = outputs(later.specs, later.lock, baselines, nothingReleased, undefined, atOne)
const atTwo = outputs(later.specs, later.lock, baselines, nothingReleased, undefined, {
  ...atOne,
  slack: 2,
})
const text = (path: string) => files.get(path) ?? ''
const client = 'modules/framework/src/client/generated/slack.ts'
const testing = 'modules/framework/src/testing/generated/slack.ts'
const swift = 'Packages/Bifrost/Sources/Heimdall/Model/Capabilities/Slack.generated.swift'

const scratch = mkdtempSync(join(tmpdir(), 'bifrost-protocol-later-fields-'))
afterAll(() => rmSync(scratch, { recursive: true, force: true }))

const channel = 'C0123ABCD'
const old = { ts: '1700000000.000001', user: null, text: 'Hi', threadTs: null, replies: 0 }
const before = { ...old, edited: false }
const newer = { ...before, reactions: 3 }

type Read = { readonly value: unknown } | null
type Check = (
  key: string,
  value: unknown,
  revision?: number,
  fault?: (field: string) => void,
) => Read

// The generated reader itself, in a copy of the framework's source.
let check: Check
beforeAll(async () => {
  cpSync(join(import.meta.dirname, '..', '..', 'framework', 'src'), join(scratch, 'src'), {
    recursive: true,
  })
  writeFileSync(join(scratch, 'package.json'), '{ "type": "module" }\n')
  for (const path of [client, testing]) {
    const to = join(scratch, path.slice('modules/framework/'.length))
    mkdirSync(join(to, '..'), { recursive: true })
    writeFileSync(to, text(path))
  }
  const from = join(scratch, 'src', 'testing', 'generated', 'slack.ts')
  check = (await import(pathToFileURL(from).href)).checkSlackSample
})

const history = (message: object, revision?: number) => {
  const read = check('slack.history', { [channel]: [message] }, revision)
  return read === null ? null : (read.value as Record<string, object[]>)[channel][0]
}

test('aLaterFieldIsLeftOutOnAnOlderHost', () => {
  assert.deepEqual(history(newer), newer)
  assert.deepEqual(history(newer, 2), newer)
  assert.deepEqual(history(newer, 3), newer)
  assert.deepEqual(history(newer, 1), before)
})

test('aSampleWithoutALaterFieldStillLoads', () => {
  assert.deepEqual(history(before), { ...before, reactions: 0 })
  assert.deepEqual(history(before, 1), before)
})

// Only a later field can be left out, and one that's there still has to be its shape, whichever
// Bifrost is played, so an author hears about a mistake either way.
test('nothingElseGetsALooserRead', () => {
  for (const revision of [undefined, 1]) {
    assert.equal(history(old, revision), null)
    assert.equal(history({ ...newer, reactions: 'three' }, revision), null)
    assert.equal(history({ ...newer, reaction: 3 }, revision), null)
  }
})

// The build says which key is wrong, so a typo is easy to find.
test('theKeyAtFaultIsNamed', () => {
  const faults = (message: object) => {
    const found: string[] = []
    check('slack.history', { [channel]: [message] }, undefined, field => found.push(field))
    return found
  }
  assert.deepEqual(faults({ ...before, reaction: 3 }), ['reaction'])
  assert.deepEqual(faults(old), ['edited'])
  assert.deepEqual(faults(before), [])
})

test('theClientSaysWhenALaterFieldCameIn', () => {
  assert.match(
    text(client),
    /\n {2}\/\*\* Since slack 2, so an older Bifrost leaves it out\. \*\/\n/,
  )
  assert.match(text(client), /\n {2}readonly reactions\?: number\n/)
  assert.match(text(client), /\n {2}readonly edited: boolean\n/)
  // Every Bifrost a later baseline allows has it.
  assert.match(atTwo.get(client) ?? '', /\n {2}readonly reactions: number\n/)
})

// An author's sample file stays as old as it was when the framework's baseline moves on, so both
// readers go on filling the field in.
test('aLaterBaselineStillReadsAnOldSample', () => {
  assert.equal(atTwo.get(testing), text(testing))
  assert.equal(atTwo.get(swift), text(swift))
})

// Bifrost itself always gives the field, so its own type has it, and only its reader of a sample
// file fills it in.
test('theSwiftGivesALaterFieldItsSampleValue', () => {
  assert.match(text(swift), /let reactions: Int\n/)
  assert.match(
    text(swift),
    /wireWhole\(fields\["reactions"\] \?\? \.number\(0\), in: 0\.\.\.1_000\)/,
  )
  assert.match(text(swift), /sampleFields\(wire, /)
})

describe('aLaterFieldHasToGiveASample', () => {
  const without = (change: (specs: Specs) => void) => {
    const specs = structuredClone(later.specs)
    change(specs)
    return specs
  }
  const slackTypes = (specs: Specs) =>
    specs.specs.find(spec => spec.capability === 'slack')?.types ?? {}

  test('refusedWithoutOne', () => {
    const specs = without(each => delete slackTypes(each).SlackMessage.sample)
    for (const slack of [1, 2]) {
      assert.throws(
        () =>
          outputs(specs, later.lock, baselines, nothingReleased, undefined, { ...atOne, slack }),
        new Error(
          'capabilities/slack.json: SlackMessage\nGive "reactions" a value in the type\'s ' +
            '"sample". A sample-data.json from before slack 2 leaves it out.',
        ),
      )
    }
  })

  // The value is only for sample files, so it's no part of what a release promised.
  test('theValueIsNoPartOfTheContract', () => {
    const specs = without(each => {
      slackTypes(each).SlackMessage.sample = { reactions: 5 }
    })
    const { slack } = planLock(later.lock, specs, nothingReleased).lock.capabilities
    assert.equal(slack.revision, later.lock.capabilities.slack.revision)
    assert.equal(contractSha(slack), later.lock.capabilities.slack.sha256)
  })

  // Nothing a type came in with can be missing from it, so a whole new type needs no values.
  test('aNewTypesOwnFieldsNeedNone', () => {
    const base = readLock(readFileSync(join(good, 'wire.lock.json'), 'utf8'))
    const specs = without(each => {
      const types = slackTypes(each)
      types.SlackReaction = { fields: { name: 'string', count: { int: [0, 9] } } }
      types.SlackMessage.fields.first = { nullable: 'SlackReaction' }
      types.SlackMessage.sample = { reactions: 0, first: null }
    })
    const { lock } = planLock(base, specs, nothingReleased)
    const made =
      outputs(specs, lock, baselines, nothingReleased, undefined, atOne).get(client) ?? ''
    assert.match(made, /interface SlackReaction \{\n {2}readonly name: string\n/)
    assert.match(made, /readonly first\?: SlackReaction \| null\n/)
  })
})
