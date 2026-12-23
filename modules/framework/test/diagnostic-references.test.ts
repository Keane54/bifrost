// Where each diagnostic says to read more: the name bifrost-module inspect takes, in the JSON's
// reference and in the text's last line, and that inspect finds an entry for every one there can
// be. The checks are of real modules against the built SDK, so pnpm build comes first. Vitest runs
// this file as it is: pnpm exec vitest run framework/test/diagnostic-references.test.ts, from
// modules/.
import assert from 'node:assert/strict'

import { describe, test } from 'vitest'

import type { ModuleDiagnostic } from '../src/build/compiler/index.ts'
import { frameworkAccess, frameworkCatalogue } from '../src/build/compiler/index.ts'
import { diagnostics as registry } from '../src/build/diagnostics.ts'
import { behindEngineFlags, floorLimited, withheldByHost } from '../src/build/module-runtime.ts'
import { parse } from '../src/commands.ts'
import { formatText, machineReport } from '../src/format.ts'
import { boundaries } from '../src/reference/boundaries.ts'
import { answer } from '../src/reference/inspect.ts'
import { shippedKnowledge } from '../src/reference/knowledge.ts'
import { checked, linkedModule } from './linked-module.ts'

const knowledge = shippedKnowledge()
const place = { file: 'src/module.tsx', line: 1, column: 1 }

// inspect has something for it: an entry, a boundary's flat no, an object and its calls, or an API
// the runtime lacks or a later macOS has.
const answers = ['found', 'unsupported', 'listed', 'unavailable', 'needs-newer-macos']
function found(reference: string) {
  const command = parse(['inspect', reference])
  assert.ok(command?.name === 'inspect' && command.asked.form !== 'project')
  const { outcome } = answer(command.asked, knowledge, import.meta.dirname)
  assert.ok(answers.includes(outcome), `${reference}: ${outcome}`)
}

const referenceOf = (record: ModuleDiagnostic) => {
  const [json] = machineReport({ diagnostics: [record] }).diagnostics
  return json?.reference
}

describe('everyReferenceResolves', () => {
  test.each(Object.keys(registry))('%s', code => {
    const report = { findings: [{ code, message: 'Something.' }] }
    assert.equal(machineReport(report).diagnostics[0]?.reference, code)
    assert.equal(formatText(report), `${code}: Something.\n  See bifrost-module inspect ${code}`)
    found(code)
  })

  test.each(
    frameworkCatalogue.operations.map(({ name, group, member, capability }) => ({
      operation: name,
      capability,
      call: ['bifrost', group, member].filter(Boolean).join('.'),
    })),
  )('$call', ({ operation, capability, call }) => {
    const unguarded = referenceOf({
      code: 'BF-CAP-001',
      ...place,
      operation,
      capability,
      call,
      minimum: 1,
      introduced: 2,
      source: 'baseline',
      manifest: 'bifrost-module.json',
      fixes: ['guard', 'raise-minimum'],
    })
    assert.equal(unguarded, call)
    found(call)
  })

  const { hookCalls, blockAccess, hooksGivenACall } = frameworkAccess
  const needing = [...Object.keys(hookCalls), ...Object.keys(blockAccess), ...hooksGivenACall]
  test.each(needing)('%s', name => found(name))

  const missing = [
    ...withheldByHost,
    ...behindEngineFlags,
    ...floorLimited.map(({ name }) => name),
    // A member of one the table has whole.
    'crypto.randomUUID',
  ]
  test.each(missing)('%s in the runtime', api => {
    const record = { code: 'BF-CAP-006', category: 'error', ...place, message: 'No.', api } as const
    const reference = String(referenceOf(record))
    assert.match(reference, /^runtime\./)
    found(reference)
  })
})

const errors = async (t: Parameters<typeof linkedModule>[0], ...lines: readonly string[]) => {
  const source = ["import { bifrost } from '@bifrost-modules/module-framework'", ...lines]
  const files = { 'src/module.tsx': `${source.join('\n')}\n` }
  const root = linkedModule(t, { permissions: ['slack-read'], files })
  const diagnostics = await checked(root)
  return { diagnostics, json: machineReport({ diagnostics }).diagnostics }
}

describe('aNameTheSDKsClientHasnt', () => {
  test('pointsAtTheBoundaryThatCoversIt', async t => {
    const { diagnostics, json } = await errors(t, "void bifrost.slack.search('release')")
    const [record] = json
    assert.deepEqual([json.length, record?.code], [1, 'TS2339'])
    assert.equal(record?.reference, 'boundary.slack-search')
    const text = formatText({ diagnostics })
    assert.match(text, /\n {2}See bifrost-module inspect boundary\.slack-search$/)
  })

  test.for([
    ['void bifrost.slack.react()', 'TS2339', 'bifrost.slack'],
    ["void bifrost.slack['react']()", 'TS7053', undefined],
    ['void bifrost.slack.histori', 'TS2551', 'bifrost.slack'],
    ['void bifrost.calendar', 'TS2339', 'bifrost'],
    ['const { slack } = bifrost; void slack.react', 'TS2339', 'bifrost.slack'],
    ['const { react } = bifrost.slack; void react', 'TS2339', 'bifrost.slack'],
    ['const { postMessage: post } = bifrost.slack; void post', 'TS2339', 'boundary.slack-post'],
    ['void bifrost.storage.delete', 'TS2339', 'bifrost.storage'],
    ['void bifrost.host.version', 'TS2339', 'bifrost.host'],
  ])('%s', async ([line = '', code, reference], t) => {
    const { json } = await errors(t, line)
    assert.deepEqual([json[0]?.code, json[0]?.reference], [code, reference])
    if (reference !== undefined) found(reference)
  })

  // A type of the module's own can be called anything, and so can a value.
  test('nothingOfTheModulesOwnIsTakenForIt', async t => {
    const { json } = await errors(
      t,
      'interface SlackClient { readonly own: string }',
      'declare const slack: SlackClient',
      'void slack.search',
      'void bifrost.slack.history.search',
      "void 'text'.react",
    )
    assert.deepEqual(
      json.map(each => [each.code, each.reference]),
      [
        ['TS2339', undefined],
        ['TS2339', 'bifrost.slack.history'],
        ['TS2339', undefined],
      ],
    )
  })
})

test('everyBoundaryIsFoundByItsId', () => {
  for (const { id } of boundaries) found(id)
})

// The same page isn't pointed at under each of a long list.
test('theTextPointsAtEachPlaceOnce', () => {
  const unchecked = (file: string): ModuleDiagnostic => ({
    code: 'BF-CAP-004',
    file,
    line: null,
    column: null,
    reason: 'ts-nocheck',
    tsconfig: 'tsconfig.json',
  })
  const report = { diagnostics: [unchecked('src/a.ts'), unchecked('src/b.ts')] }
  const text = formatText(report)
  assert.equal(text.match(/See bifrost-module inspect/g)?.length, 1)
  assert.ok(text.indexOf('See bifrost') < text.indexOf('src/b.ts'))
  assert.deepEqual(
    machineReport(report).diagnostics.map(({ reference }) => reference),
    ['BF-CAP-004', 'BF-CAP-004'],
  )
})
