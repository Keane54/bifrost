// The module's own test, which pnpm test runs with Vitest through bifrost-module test. openModule
// bundles src/module.tsx and runs it the way Bifrost's module host does, with its calls answered
// from sample-data.json, so it sees what Bifrost would show, and refusals names the block and the
// prop of anything Bifrost would refuse.
import { openModule, refuse } from '@bifrost-modules/module-framework/testing'
import { expect, test } from 'vitest'

test('the note saves, and Summarise shows the answer', async () => {
  const run = await openModule()
  expect(run.refusals).toEqual([])
  expect(run.tree().map(panel => (typeof panel === 'string' ? panel : panel.props.id))).toEqual([
    'main',
  ])

  // The field starts with the note in the sample's storage.
  const field = run.find('TextField')
  expect(field.props.value).toBe('Try Summarise on this note.')
  run.edit(field, 'Buy milk and eggs')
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

  // The summary is about the note as it was, so it goes with a change and there's none of nothing.
  run.edit(run.find('TextField'), '')
  await run.settle()
  expect(() => run.find('Text', 'A one-line note about trying Summarise.')).toThrow()
  expect(run.find('Button', 'Summarise').props.disabled).toBe(true)
  expect(run.refusals).toEqual([])
})

// Each press would be another job from the user's plan, and Refresh lets every one of them run.
test('Summarise is off while its job waits', async () => {
  const run = await openModule({ answers: { 'llm.job': () => new Promise(() => {}) } })
  run.press(run.find('Button', 'Summarise'))
  await run.settle()
  run.find('Loading')
  expect(run.find('Button', 'Summarise').props.disabled).toBe(true)
})

// An empty field would let the first letter typed in it replace the note.
test("the note can't be saved over before it has loaded", async () => {
  let busy = true
  const run = await openModule({
    answers: {
      'storage.get': (_args, _context, fromSample) => (busy ? refuse('too-fast') : fromSample()),
      'storage.set': () => refuse('call-failed'),
    },
  })
  run.find('Loading', 'Loading your note')
  expect(() => run.find('TextField')).toThrow()

  // Bifrost was only busy, so the hook asks again by itself after 10 seconds.
  busy = false
  await run.advance(10_000)
  expect(run.find('TextField').props.value).toBe('Try Summarise on this note.')

  // A save that fails says so, and the field shows the note that's stored.
  run.edit(run.find('TextField'), 'Buy milk')
  await run.settle()
  run.find('ErrorLine', "Couldn't load or save the note (call-failed).")
  expect(run.find('TextField').props.value).toBe('Try Summarise on this note.')
})
