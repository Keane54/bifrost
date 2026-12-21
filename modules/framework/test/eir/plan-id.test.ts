// A plan's id: the same for the same inputs, request, change and tools, whatever order their keys
// come in, and another for another TypeScript, framework, catalogue or SDK binding, as each changes
// what the check finds, or for another preview of the same change. Vitest runs this file as it
// is: pnpm exec vitest run framework/test/eir/plan-id.test.ts, from modules/.
import assert from 'node:assert/strict'

import { test } from 'vitest'

import type { Fingerprint } from '../../src/build/compiler/index.ts'
import { planIdOf, toolchainOf } from '../../src/eir/plan-id.ts'
import { catalogue, sdk } from '../module-compiler-fixture.ts'

const fingerprint: Fingerprint = { digest: 'a'.repeat(64), inputs: [], typescript: '7.1.2' }
const request = { remedy: 'raise-minimum', capability: 'slack', revision: 3 } as const
const changes = [{ file: 'bifrost-module.json', before: 'b'.repeat(64), after: 'c'.repeat(64) }]
const idWith = (toolchain = toolchainOf(fingerprint, catalogue, sdk), preview = 'd'.repeat(64)) =>
  planIdOf({ inputs: fingerprint.digest, preview, request, changes, toolchain })

test('theSamePlanHasTheSameIdWhateverOrderItsKeysComeIn', () => {
  const reordered = Object.fromEntries(Object.entries(sdk).reverse()) as typeof sdk
  assert.equal(idWith(toolchainOf(fingerprint, catalogue, reordered)), idWith())
  assert.match(idWith(), /^[0-9a-f]{64}$/)
})

test.each([
  {
    what: 'TypeScript',
    toolchain: toolchainOf({ ...fingerprint, typescript: '7.1.3' }, catalogue, sdk),
  },
  {
    what: 'catalogue',
    toolchain: toolchainOf(
      fingerprint,
      { ...catalogue, operations: catalogue.operations.slice(1) },
      sdk,
    ),
  },
  {
    what: 'SDK binding',
    toolchain: toolchainOf(fingerprint, catalogue, { ...sdk, clientDeclaration: 'client.d.ts' }),
  },
  {
    what: 'framework',
    toolchain: { ...toolchainOf(fingerprint, catalogue, sdk), framework: '0.0.1' },
  },
])('another $what is another plan', ({ toolchain }) => {
  assert.notEqual(idWith(toolchain), idWith())
})

// The same change previewed from other inputs, such as a config it newly extends that's changed
// since, is another plan.
test('anotherPreviewIsAnotherPlan', () => {
  assert.notEqual(idWith(undefined, 'e'.repeat(64)), idWith())
})
