// An option that came after its call, from the author's side of the installed SDK: a module that
// asks for one with withOptions is checked by the module compiler, built by the build and run on
// Bifrosts with and without it. with-options.test-d.ts holds the types themselves and
// client.test.ts what withOptions does; these hold what an author meets, which is each diagnostic
// at its own line, in a project with exactOptionalPropertyTypes off and on, what an editor says, a
// build that's refused until the option is guarded, and one bundle that runs on every Bifrost. The
// SDK is the framework's own with one generated file from the protocol fixture's next step
// (later-options.ts). Vitest runs this file as it is:
// pnpm exec vitest run framework/test/later-options.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, readFileSync, rmSync } from 'node:fs'
import { join } from 'node:path'

import { afterAll, beforeAll, describe, onTestFinished, test } from 'vitest'

import {
  frameworkCatalogue,
  frameworkSdk,
  ModuleCompiler,
  type ModuleDiagnostic,
} from '../src/build/compiler/index.ts'
import { buildModule, bundle, CheckError } from '../src/build/index.ts'
import type { Catalogue } from '../src/client/generated/catalogue.ts'
import { inventoryFrom } from '../src/testing/inventory.ts'
import { createOf, handlerOf, waitFor } from './harness.ts'
import type { LaterHost } from './later-options.ts'
import { fixture, laterModule, laterWorkspace, runLater, tsc } from './later-options.ts'

let workspace = ''
let code = ''

// Building the SDK and one bundle takes a second or two on a quiet machine and several times that
// under load, so 30 s, as the tests have, only stops a hang.
beforeAll(async () => {
  workspace = laterWorkspace()
  code = await bundle({ root: laterModule(workspace, 'bundled') })
}, 30_000)

afterAll(() => {
  if (workspace !== '') rmSync(workspace, { recursive: true, force: true })
})

async function check(root: string): Promise<readonly ModuleDiagnostic[]> {
  const compiler = new ModuleCompiler({ catalogue: frameworkCatalogue, sdk: frameworkSdk })
  onTestFinished(() => compiler.close())
  return (await compiler.check({ root })).diagnostics
}

const read = (name: string) => readFileSync(join(fixture, name), 'utf8')

// The codes each line of a file says it expects, as "line: codes".
const expected = (text: string) =>
  text.split('\n').flatMap((line, index) => {
    const codes = /\/\/ expect: (.+)$/.exec(line)?.[1]
    return codes === undefined ? [] : [`${index + 1}: ${codes}`]
  })

// What a check found in a file, in the same form.
function found(diagnostics: readonly ModuleDiagnostic[], file: string): string[] {
  const lines = new Map<number, string[]>()
  for (const each of diagnostics) {
    if (each.file !== file || each.line === null) continue
    lines.set(each.line, [...(lines.get(each.line) ?? []), each.code])
  }
  return [...lines].map(([line, codes]) => `${line}: ${codes.join(', ')}`)
}

// TypeScript calls an option nothing can be passed for undefined, or never through a variable with
// the setting on, which are the words the module docs tell an author to look for. The second only
// comes with the setting on, so it shows each project really had its own.
const settings = [
  { mode: 'off', exact: false, gate: 'undefined' },
  { mode: 'on', exact: true, gate: 'never' },
]

describe.each(settings)('with exactOptionalPropertyTypes $mode', ({ mode, exact, gate }) => {
  test('eachLineGivesExactlyTheCodesItExpects', async () => {
    const cases = read('cases.ts')
    const files = { 'src/cases.ts': cases }
    const diagnostics = await check(laterModule(workspace, `cases-${mode}`, { exact, files }))
    assert.equal(expected(cases).length, 22)
    assert.deepEqual(found(diagnostics, 'src/cases.ts'), expected(cases))
    // The module's own files, which guard every option, have nothing to report.
    assert.deepEqual(
      diagnostics.filter(each => each.file !== 'src/cases.ts'),
      [],
    )
  })

  test('anEditorsTscNamesTheGateAndPassesTheGuardedModule', () => {
    const run = (name: string, files = {}) =>
      spawnSync(tsc, ['-p', 'tsconfig.json', '--pretty', 'false'], {
        cwd: laterModule(workspace, name, { exact, files }),
        encoding: 'utf8',
      })
    const guarded = run(`guarded-${mode}`)
    assert.deepEqual([guarded.status, guarded.stdout], [0, ''])
    const { stdout } = run(`unguarded-${mode}`, { 'src/reads.ts': read('unguarded.ts') })
    const lines = stdout.trimEnd().split('\n')
    assert.deepEqual(
      lines.flatMap(line => /^src\/(\S+: error TS\d+):/.exec(line)?.[1] ?? []),
      ['reads.ts(7,43): error TS2322', 'reads.ts(12,41): error TS2345'],
    )
    assert.match(lines[0] ?? '', /Type 'string' is not assignable to type 'undefined'\.$/)
    assert.equal(lines.at(-1), `    Type 'string' is not assignable to type '${gate}'.`)
  })
})

// The build an author runs refuses the unguarded option and writes nothing, and goes ahead once
// it's guarded.
test('aBuildRefusesAnUnguardedOptionAndTakesTheGuardedOne', async () => {
  const files = { 'src/reads.ts': read('unguarded.ts') }
  const root = laterModule(workspace, 'refused', { files })
  await assert.rejects(buildModule({ root }), error => {
    assert.ok(error instanceof CheckError)
    assert.deepEqual(found(error.diagnostics, 'src/reads.ts'), ['7: TS2322', '12: TS2345'])
    assert.equal(error.diagnostics.length, 2)
    return true
  })
  assert.equal(existsSync(join(root, 'dist')), false)

  const guarded = laterModule(workspace, 'built')
  const built = await buildModule({ root: guarded })
  assert.deepEqual([built.validation, built.diagnostics], ['full', []])
  assert.equal(readFileSync(join(guarded, 'dist', 'module.js'), 'utf8'), code)
})

const golden = join(
  import.meta.dirname,
  '../../protocol/test/golden/later-client-catalogue.json.golden',
)
const slackAt = (slack: number) =>
  inventoryFrom(JSON.parse(readFileSync(golden, 'utf8')) as Catalogue, { slack })

const channel = 'C0123ABCD'
const cursor = '1765101600.000200'
const since = 1765101500000
const history = (args: object): [string, object] => ['slack.history', { channel, ...args }]

const hosts: { host: string; inventory: LaterHost['inventory']; slack: number }[] = [
  { host: 'no environment', inventory: 'no-environment', slack: 1 },
  { host: 'no inventory', inventory: 'none', slack: 1 },
  { host: 'Slack 1', inventory: slackAt(1), slack: 1 },
  { host: 'Slack 2', inventory: slackAt(2), slack: 2 },
  { host: 'Slack 3', inventory: slackAt(3), slack: 3 },
]

// What withOptions says about each option, and about both.
const lookups = ({ reads }: ReturnType<typeof runLater>) =>
  [['cursor'], ['since'], ['cursor', 'since']].map(
    names => reads.bifrost.slack.history.withOptions(...names) !== undefined,
  )

// The one bundle, on each Bifrost it could meet.
describe.each(hosts)('one bundle on a Bifrost with $host', ({ inventory, slack }) => {
  test('eachReadSendsWhatItAsksForOrNothing', async () => {
    const run = runLater(code, { inventory })
    await waitFor(() => run.calls.length > 0, "the panel's own read")
    run.calls.length = 0
    assert.deepEqual(lookups(run), [slack >= 2, slack >= 3, slack >= 3])
    assert.deepEqual(run.calls, [], 'asking made a call')
    const answers = [
      await run.reads.olderThan(channel, cursor),
      await run.reads.olderThanRetrying(channel, cursor),
      await run.reads.between(channel, cursor, since),
    ]
    assert.deepEqual(
      answers.map(answer => answer !== undefined),
      [slack >= 2, slack >= 2, slack >= 3],
    )
    assert.deepEqual(run.calls, [
      ...(slack >= 2 ? [history({ cursor }), history({ cursor })] : []),
      ...(slack >= 3 ? [history({ cursor, since })] : []),
    ])
  })

  test('thePanelOffersOlderMessagesOnlyWhereItCanPage', async () => {
    const run = runLater(code, { inventory })
    const drawn = () => JSON.stringify(run.batches)
    await waitFor(() => drawn().includes('"Newest"'), 'the newest messages')
    const pages = slack >= 2
    assert.equal(drawn().includes('"Older"'), pages)
    if (pages) {
      const batch = run.batches.find(ops => JSON.stringify(ops).includes('"Older"')) ?? []
      assert.equal(createOf(batch, 'Button')[3].label, 'Older')
      run.send(handlerOf(batch, 'Button', 'onPress'), null)
      await waitFor(() => drawn().includes('"Earlier"'), 'the older messages')
    }
    const older = history({ cursor: '1765101600.000100' })
    assert.deepEqual(run.calls, [history({}), ...(pages ? [older] : [])])
  })
})

// A permission the user hasn't given or a Slack that isn't connected is the call's own refusal, and
// changes nothing withOptions says.
test.each(['not-allowed', 'slack-not-connected'])(
  'a call refused with $0 still has its options',
  async refusal => {
    const run = runLater(code, { inventory: slackAt(3), refuse: () => refusal })
    await waitFor(() => JSON.stringify(run.batches).includes(`"${refusal}"`), 'the refusal')
    assert.deepEqual(lookups(run), [true, true, true])
    await assert.rejects(run.reads.olderThan(channel, cursor), {
      name: 'BifrostCallError',
      code: refusal,
    })
    assert.deepEqual(lookups(run), [true, true, true])
  },
)

// An author's own wrapper round the call withOptions hands back keeps its option on the second try.
test('aWrapperAsksAgainWithTheSameOption', async () => {
  const run = runLater(code, {
    inventory: slackAt(3),
    refuse: place => (place === 2 ? 'too-fast' : undefined),
  })
  await waitFor(() => run.calls.length > 0, "the panel's own read")
  assert.notEqual(await run.reads.olderThanRetrying(channel, cursor), undefined)
  assert.deepEqual(run.calls, [history({}), history({ cursor }), history({ cursor })])
})
