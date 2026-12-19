// B3's fixture: the real generator's own steps make the test-only SDK, the kept copy matches a
// fresh run, cursor and since arrive in successive revisions, and none of it reaches the real
// specs, lock or client.
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'

import { seedSha256 } from '../../protocol/src/run.ts'
import type { Variant } from '../src/b3/fixture.ts'
import { fixtureRoot, generate, generatedFolder, variants } from '../src/b3/fixture.ts'

const framework = join(import.meta.dirname, '..', '..', 'framework')

interface Catalogue {
  readonly calls: Record<
    string,
    { readonly since: number; readonly args: { name: string; since: number }[] }
  >
}

const catalogueOf = (variant: Variant) =>
  JSON.parse(generate(variant).files.get('catalogue.json') ?? '') as Catalogue

test('theKeptGeneratedFilesAreWhatTheGeneratorMakesNow', () => {
  for (const variant of variants) {
    const fresh = generate(variant).files
    const folder = generatedFolder(variant)
    assert.deepEqual(readdirSync(folder).sort(), [...fresh.keys()].sort(), variant)
    for (const [name, text] of fresh) {
      assert.equal(readFileSync(join(folder, name), 'utf8'), text, `${variant}/${name}`)
    }
  }
})

test('cursorThenSinceArriveInSuccessiveRevisions', () => {
  const plans = generate('args').plans.map(({ from, to, added }) => ({ from, to, added }))
  assert.deepEqual(plans, [
    {
      from: 1,
      to: 2,
      added: [
        { item: 'the call slack.search', revision: 2 },
        { item: "slack.history's arg cursor", revision: 2 },
        { item: "slack.search's arg query", revision: 2 },
        { item: 'the limit slackQuery', revision: 2 },
      ],
    },
    { from: 2, to: 3, added: [{ item: "slack.history's arg since", revision: 3 }] },
  ])
  const history = catalogueOf('args').calls['bifrost.slack.history']
  assert.equal(history?.since, 1)
  assert.deepEqual(
    history?.args.map(({ name, since }) => [name, since]),
    [
      ['channel', 1],
      ['limit', 1],
      ['cursor', 2],
      ['since', 3],
    ],
  )
})

test('theSeparateVariantBringsTheSameOptionsAsNewCalls', () => {
  const plans = generate('separate').plans.map(({ to, added }) => [
    to,
    added.filter(({ item }) => item.startsWith('the call')).map(({ item }) => item),
  ])
  assert.deepEqual(plans, [
    [2, ['the call slack.historyPage', 'the call slack.search']],
    [3, ['the call slack.historySince']],
  ])
  // Nothing in the separate variant takes an option after its call came in.
  for (const [path, call] of Object.entries(catalogueOf('separate').calls)) {
    assert.ok(
      call.args.every(arg => arg.since === call.since || arg.since === 1),
      path,
    )
  }
  const history = catalogueOf('separate').calls['bifrost.slack.history']
  assert.deepEqual(
    history?.args.map(arg => arg.name),
    ['channel', 'limit'],
  )
})

test('theFixtureLeavesTheRealSpecsLockAndClientAlone', () => {
  // The base is the reviewed seed, frozen when the fixture was made.
  const base = readFileSync(join(fixtureRoot, 'spec', 'base', 'wire.lock.json'))
  assert.equal(createHash('sha256').update(base).digest('hex'), seedSha256)
  // The framework's own client has none of B3's files and still builds bifrost itself.
  const client = join(framework, 'src', 'client')
  assert.deepEqual(
    readdirSync(client).filter(name => name.startsWith('b3-')),
    [],
  )
  // Its module-client.ts is its own, which the real compiler replaces, not the lab's.
  assert.ok(!readFileSync(join(client, 'module-client.ts'), 'utf8').includes('B3 prototype'))
  assert.ok(!readFileSync(join(client, 'calls.ts'), 'utf8').includes('b3-client'))
  const catalogue = JSON.parse(
    readFileSync(join(client, 'generated', 'catalogue.json'), 'utf8'),
  ) as { calls: Record<string, { args: { name: string }[] }> }
  assert.deepEqual(
    catalogue.calls['bifrost.slack.history']?.args.map(arg => arg.name),
    ['channel', 'limit'],
  )
})
