// openModule, which opens an author's module in a test in one line, against a module linked to this
// framework as an installed one is. The recipes' own tests all go through it too, from the folder
// they run in, which node scripts/recipes.ts checks. It reads the built lib/, so pnpm build has to
// have run. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/open-module.test.ts, from modules/.
import assert from 'node:assert/strict'
import { rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

import { afterAll, beforeAll, test } from 'vitest'

import { inventoryAt, openModule, refuse, runModule } from '../src/testing/index.ts'
import { linkedModule } from './linked-module.ts'

// A saved count, and how much of the plan is used.
const code = `
import {
  bifrost, Button, Panels, render, Stack, Text, useCall, useStorage,
} from '@bifrost-modules/module-framework'

function Main() {
  const [count, setCount, saved] = useStorage('count', 0)
  const usage = useCall(bifrost.usage)
  return (
    <Stack>
      <Text>{\`Count: \${count}\`}</Text>
      <Button onPress={() => setCount(count + 1)}>Add one</Button>
      {saved.error && <Text>{\`Not saved: \${saved.error.code}\`}</Text>}
      <Text>{\`Used: \${usage.value?.fiveHour?.usedPercent ?? usage.error?.code}\`}</Text>
    </Stack>
  )
}

render(<Panels panels={{ main: () => <Main /> }} />)
`
const usage = (usedPercent: number, updatedAt = 1) => ({
  source: 'account',
  updatedAt,
  fiveHour: { usedPercent, resetsAt: null },
  sevenDay: null,
})
const sample = JSON.stringify({
  version: 1,
  storage: { count: 2 },
  calls: { 'usage.get': usage(42) },
})

const cleanUps: (() => void)[] = []
const linked = (files: Record<string, string>) =>
  linkedModule(
    { onTestFinished: done => cleanUps.push(done as () => void) },
    { permissions: ['read-usage'], files },
  )
let root = ''
beforeAll(() => {
  root = linked({ 'src/module.tsx': code, 'sample-data.json': sample })
})
afterAll(() => {
  for (const each of cleanUps) each()
})

test('itOpensTheFoldersModuleWithItsSample', async () => {
  const run = await openModule({ root })
  run.find('Text', 'Count: 2')
  run.find('Text', 'Used: 42')
  assert.deepEqual(run.refusals, [])
})

test('aSampleOfTheTestsOwnTakesTheFilesPlace', async () => {
  const run = await openModule({ root, sample: { version: 1, storage: { count: 50 } } })
  run.find('Text', 'Count: 50')
  run.find('Text', 'Used: no-sample-data')
})

test('aModuleWithNoSampleDataStartsWithNothing', async () => {
  const run = await openModule({ root: linked({ 'src/module.tsx': code }) })
  run.find('Text', 'Count: 0')
  run.find('Text', 'Used: no-sample-data')
})

test('answersTakeThePlaceOfTheSamplesForTheCallsTheyName', async () => {
  const heard: unknown[] = []
  let own = true
  const run = await openModule({
    root,
    answers: {
      'usage.get': (_args, context, fromSample) => {
        heard.push(context.now())
        return own ? usage(7, context.now()) : fromSample()
      },
      'storage.set': args => {
        heard.push(args)
        return refuse('storage-full')
      },
    },
  })
  run.find('Text', 'Count: 2')
  run.find('Text', 'Used: 7')
  run.press(run.find('Button', 'Add one'))
  await run.settle()
  run.find('Text', 'Not saved: storage-full')

  own = false
  await run.advance(60_000)
  run.signal('refresh', null)
  await run.settle()
  run.find('Text', 'Used: 42')
  const [opened, saved, later] = heard as [number, unknown, number]
  assert.deepEqual(saved, { key: 'count', value: 3 })
  // The clock is the module's, which advance moves.
  assert.ok(later - opened >= 60_000, String(later - opened))
})

test('anAnswerHasToBeForARealCallAndGiveARealCode', async () => {
  const unknown = { 'storage.save': () => null }
  await assert.rejects(
    openModule({ root, answers: unknown as object }),
    /^Error: answers names "storage\.save", which isn't a call\. The calls are .*storage\.set/,
  )
  const madeUp = 'no-room' as 'storage-full'
  await assert.rejects(
    openModule({ root, answers: { 'usage.get': () => refuse(madeUp) } }),
    /The test's answer to usage\.get refused it with "no-room", which isn't a code Bifrost gives/,
  )
})

test('afterCarriesOnFromWhatTheEarlierRunSaved', async () => {
  const saves = { 'usage.get': () => usage(9) }
  const first = await openModule({ root, answers: saves })
  first.press(first.find('Button', 'Add one'))
  await first.settle()

  const second = await openModule({ root, after: first })
  second.find('Text', 'Count: 3')
  // Only what's saved carries on, so an answer has to be given again.
  second.find('Text', 'Used: 42')
  second.press(second.find('Button', 'Add one'))
  await second.settle()
  const third = await openModule({ root, after: second, answers: saves })
  third.find('Text', 'Count: 4')
  third.find('Text', 'Used: 9')

  // Every other run starts from the sample again.
  const fresh = await openModule({ root })
  fresh.find('Text', 'Count: 2')
})

test('afterTakesOnlyARunOfItsOwnAndNoSample', async () => {
  const first = await openModule({ root })
  await assert.rejects(
    openModule({ root, after: first, sample: { version: 1 } }),
    /after starts with what the earlier run saved, so it takes no sample/,
  )
  const other = runModule('', { manifest: { panels: [{ id: 'main' }] } })
  await assert.rejects(openModule({ root, after: other }), /after takes a run that openModule gave/)
})

test('theRestOfTheOptionsGoToTheRun', async () => {
  const run = await openModule({ root, denied: ['read-usage'] })
  run.find('Text', 'Used: not-allowed')
})

// A module that fails as it loads draws nothing, so without this a test would only hear that there
// isn't a Button on screen.
test('aModuleWithAnErrorItDidntCatchThrows', async () => {
  const broken = linked({ 'src/module.tsx': "throw new Error('Nothing to draw')\n" })
  await assert.rejects(
    openModule({ root: broken }),
    /The module has an error it didn't catch:\nUncaught Error: Nothing to draw/,
  )
})

test('oneThatNeverStartsSaysWhyInItsLogs', async () => {
  const run = await openModule({ root, inventory: inventoryAt({ storage: 1 }) })
  assert.equal(run.logs.length, 1)
  assert.match(run.logs[0] ?? '', /demo-module/)
  assert.throws(() => run.find('Text'), /Module couldn't start/)
})

test('aFolderWithNoModuleSaysWhichFileIsMissing', async () => {
  const empty = linked({ 'src/module.tsx': code })
  rmSync(join(empty, 'bifrost-module.json'))
  await assert.rejects(openModule({ root: empty }), /There's no bifrost-module\.json in /)
})

test('theCodeIsBundledOnceForTheTestFile', async () => {
  const own = linked({ 'src/module.tsx': code, 'sample-data.json': sample })
  await openModule({ root: own })
  writeFileSync(join(own, 'src', 'module.tsx'), 'not a module at all')
  const again = await openModule({ root: own })
  again.find('Text', 'Count: 2')
})
