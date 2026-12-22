// The module's own test, which pnpm test runs with Vitest through bifrost-module test. It bundles
// src/module.tsx and runs it the way Bifrost's module host does, with its calls answered from
// sample-data.json, so it sees what Bifrost would show and fails on anything Bifrost would refuse,
// naming the block and the prop.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import { bundle } from '@bifrost-modules/module-framework/build'
import { runModule, sampleAnswers } from '@bifrost-modules/module-framework/testing'
import { expect, test } from 'vitest'

const root = join(import.meta.dirname, '..')
const readJSON = (name: string): unknown => JSON.parse(readFileSync(join(root, name), 'utf8'))

test('the note saves, and Summarise shows the answer', async () => {
  const code = await bundle({ root })
  const run = runModule(code, {
    manifest: readJSON('bifrost-module.json'),
    answer: sampleAnswers(readJSON('sample-data.json')),
  })
  await run.settle()
  expect(run.errors).toEqual([])
  expect(run.refusals).toEqual([])
  expect(run.tree().map(panel => (typeof panel === 'string' ? panel : panel.props.id))).toEqual([
    'main',
  ])

  // The field starts with the note in the sample's storage.
  const field = run.find('TextField')
  expect(field.props.value).toBe('Try Summarise on this note.')
  run.edit(field, 'Buy milk and eggs')
  await run.settle()

  run.press(run.find('Button', 'Save'))
  await run.settle()
  expect(run.calls.at(-1)).toEqual({
    name: 'storage.set',
    args: { key: 'note', value: 'Buy milk and eggs' },
  })

  run.press(run.find('Button', 'Summarise'))
  await run.settle()
  expect(run.calls.at(-1)).toEqual({
    name: 'llm.job',
    args: { prompt: 'Summarise this note in one sentence.', input: 'Buy milk and eggs' },
  })
  run.find('Text', 'A one-line note about trying Summarise.')
  expect(run.refusals).toEqual([])
})
