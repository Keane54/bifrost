// The module's own test. It bundles src/module.tsx and runs it the way Bifrost's module host does,
// with its calls answered from sample-data.json, so it sees what Bifrost would show and fails on
// anything Bifrost would refuse, naming the block and the prop.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'

import { bundle } from '@bifrost-modules/module-framework/build'
import { runModule, sampleAnswers } from '@bifrost-modules/module-framework/testing'

const root = join(import.meta.dirname, '..')
const readJSON = (name: string): unknown => JSON.parse(readFileSync(join(root, name), 'utf8'))

test('the note saves, and Summarise shows the answer', async () => {
  const code = await bundle({ root })
  const run = runModule(code, {
    manifest: readJSON('bifrost-module.json'),
    answer: sampleAnswers(readJSON('sample-data.json')),
  })
  await run.settle()
  assert.deepEqual(run.refusals, [])
  assert.deepEqual(
    run.tree().map(panel => (typeof panel === 'string' ? panel : panel.props.id)),
    ['main'],
  )

  // The field starts with the note in the sample's storage.
  const field = run.find('TextField')
  assert.equal(field.props.value, 'Try Summarise on this note.')
  run.edit(field, 'Buy milk and eggs')
  await run.settle()

  run.press(run.find('Button', 'Save'))
  await run.settle()
  assert.deepEqual(run.calls.at(-1), {
    name: 'storage.set',
    args: { key: 'note', value: 'Buy milk and eggs' },
  })

  run.press(run.find('Button', 'Summarise'))
  await run.settle()
  assert.deepEqual(run.calls.at(-1), {
    name: 'llm.job',
    args: { prompt: 'Summarise this note in one sentence.', input: 'Buy milk and eggs' },
  })
  run.find('Text', 'A one-line note about trying Summarise.')
  assert.deepEqual(run.refusals, [])
})
