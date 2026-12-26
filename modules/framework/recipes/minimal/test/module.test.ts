import { openModule, refuse } from '@bifrost-modules/module-framework/testing'
import { expect, test } from 'vitest'

test('counts on from where it left off', async () => {
  const run = await openModule()
  run.find('Text', 'Count: 2')
  run.press(run.find('Button', 'Add one'))
  await run.settle()
  run.find('Text', 'Count: 3')
  expect(run.errors).toEqual([])
  expect(run.refusals).toEqual([])

  // This plays the user opening the panel another time.
  const later = await openModule({ after: run })
  later.find('Text', 'Count: 3')
})

test("says when it can't save the count", async () => {
  const run = await openModule({ answers: { 'storage.set': () => refuse('call-failed') } })
  run.press(run.find('Button', 'Add one'))
  await run.settle()
  run.find('ErrorLine', "Couldn't load or save the count.")
  run.find('Text', 'Count: 2')
})

test("never counts on from 0 when there's a count it hasn't loaded", async () => {
  let busy = true
  const run = await openModule({
    sample: { version: 1, storage: { count: 50 } },
    answers: {
      'storage.get': (_args, _context, fromSample) => (busy ? refuse('too-fast') : fromSample()),
    },
  })
  run.find('Loading')
  expect(() => run.find('Button')).toThrow()

  // The hook asks again by itself after 10 seconds.
  busy = false
  await run.advance(10_000)
  run.press(run.find('Button', 'Add one'))
  await run.settle()
  run.find('Text', 'Count: 51')
})
