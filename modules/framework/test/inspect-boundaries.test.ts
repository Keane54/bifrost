// The boundaries `bifrost-module inspect` answers with, which are the only things it says a module
// can't do. Each has to say where that was settled, in words that are really there, and none can
// name something the SDK has. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/inspect-boundaries.test.ts, from modules/.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import { describe, test } from 'vitest'

import { boundaries } from '../src/reference/boundaries.ts'
import { shippedKnowledge } from '../src/reference/knowledge.ts'
import { resolve } from '../src/reference/lookup.ts'

const repo = join(import.meta.dirname, '..', '..', '..')
const flat = (text: string) => text.replace(/\s+/g, ' ')
const knowledge = shippedKnowledge()

test('theSevenBoundariesAreThere', () => {
  assert.deepEqual(
    boundaries.map(each => each.id),
    [
      'boundary.slack-search',
      'boundary.slack-post',
      'boundary.slack-direct-messages',
      'boundary.network',
      'boundary.session-control',
      'boundary.clipboard',
      'boundary.closed-panels',
    ],
  )
})

describe('eachIsSettledWhereItSays', () => {
  test.each(boundaries)('$id', ({ settled, related, names, summary, instead }) => {
    const text = readFileSync(join(repo, settled.path), 'utf8')
    const start = text.search(new RegExp(`^#+ ${settled.heading}$`, 'm'))
    assert.ok(start !== -1, `${settled.path} has no ${settled.heading}`)
    const level = /^#+/.exec(text.slice(start))?.[0].length ?? 0
    const rest = text.slice(text.indexOf('\n', start))
    const end = rest.search(new RegExp(`^#{1,${level}} `, 'm'))
    const section = flat(end === -1 ? rest : rest.slice(0, end))
    assert.ok(section.includes(settled.says), `${settled.heading} doesn't say it`)
    for (const id of related) assert.ok(knowledge.entries[id] !== undefined, id)
    assert.ok(names.length > 0 && summary !== '' && instead !== '')
  })
})

test('noneNamesSomethingTheSDKHas', () => {
  const sdk = { ...knowledge, entries: { ...knowledge.entries } }
  for (const { id } of boundaries) delete (sdk.entries as Record<string, unknown>)[id]
  for (const { names } of boundaries) {
    for (const name of names) assert.deepEqual(resolve(name, sdk), [], name)
  }
})
