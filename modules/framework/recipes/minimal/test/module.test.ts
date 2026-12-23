import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import { bundle } from '@bifrost-modules/module-framework/build'
import { refusalTexts, runModule, sampleAnswers } from '@bifrost-modules/module-framework/testing'
import { beforeAll, expect, test } from 'vitest'

const root = join(import.meta.dirname, '..')
const read = (file: string) => JSON.parse(readFileSync(join(root, file), 'utf8'))
const manifest = read('bifrost-module.json')
const sample = read('sample-data.json')

let code: string
beforeAll(async () => {
  code = await bundle({ root })
})

test('counts on from where it left off', async () => {
  const answer = sampleAnswers(sample)
  const run = runModule(code, { manifest, answer })
  await run.settle()
  run.find('Text', 'Count: 2')
  run.press(run.find('Button', 'Add one'))
  await run.settle()
  run.find('Text', 'Count: 3')
  expect(run.errors).toEqual([])
  expect(run.refusals).toEqual([])

  // The same answers again play the user opening the panel another time.
  const later = runModule(code, { manifest, answer })
  await later.settle()
  later.find('Text', 'Count: 3')
})

test("says when it can't save the count", async () => {
  const answer = sampleAnswers(sample)
  const run = runModule(code, {
    manifest,
    answer: (name, args, context) => {
      if (name === 'storage.set')
        throw { code: 'call-failed', message: refusalTexts['call-failed'] }
      return answer(name, args, context)
    },
  })
  await run.settle()
  run.press(run.find('Button', 'Add one'))
  await run.settle()
  run.find('ErrorLine', "Couldn't load or save the count.")
  run.find('Text', 'Count: 2')
})

test("never counts on from 0 when there's a count it hasn't loaded", async () => {
  const answer = sampleAnswers({ ...sample, storage: { count: 50 } })
  let busy = true
  const run = runModule(code, {
    manifest,
    answer: (name, args, context) => {
      if (busy) throw { code: 'too-fast', message: refusalTexts['too-fast'] }
      return answer(name, args, context)
    },
  })
  await run.settle()
  run.find('Loading')
  expect(() => run.find('Button')).toThrow()

  // The hook asks again by itself after 10 seconds.
  busy = false
  await run.advance(10_000)
  run.press(run.find('Button', 'Add one'))
  await run.settle()
  run.find('Text', 'Count: 51')
})
