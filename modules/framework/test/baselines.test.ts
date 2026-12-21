// An author's guards for a later option survive a later framework baseline. The same source,
// fixtures/history-author.ts, written against the client whose baseline has slack at 1, is
// type-checked unchanged against the slack client the generator makes at slack baselines 1, 2 and
// 3, with exactOptionalPropertyTypes off and on, and has to compile clean every time. Each check
// runs in a folder of its own, with that client in place of the one the source was written against
// and the client's own imports beside it, so it's tsc's verdict on exactly that pair. Then the same
// guards run against each client: a name the baseline has always gets the call, whatever the
// inventory says. Every check extends the SDK's module config, as an author's tsconfig does.
// Vitest runs this file as it is:
// pnpm exec vitest run framework/test/baselines.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { afterAll, test } from 'vitest'

import { call } from '../src/client/calls.ts'
import { readSupport } from '../src/client/support.ts'
import { baseline as baselineAt1 } from './fixtures/generated/baseline.ts'
import { baseline as baselineAt2 } from './fixtures/generated/baseline-at2.ts'
import { baseline as baselineAt3 } from './fixtures/generated/baseline-at3.ts'
import { slackCalls as slackAt1 } from './fixtures/generated/slack.ts'
import { slackCalls as slackAt2 } from './fixtures/generated/slack-at2.ts'
import { slackCalls as slackAt3 } from './fixtures/generated/slack-at3.ts'

const fixtures = join(import.meta.dirname, 'fixtures')
const options = join(import.meta.dirname, '..', 'src', 'client', 'options.ts')
// The SDK's module config, with the target and the closed list of libraries every module's
// tsconfig extends, so each check is the program an author's module gets.
const moduleConfig = join(import.meta.dirname, '..', 'tsconfig.module.json')
const tsc = join(import.meta.dirname, '..', '..', 'node_modules', '.bin', 'tsc')
const scratch = mkdtempSync(join(tmpdir(), 'bifrost-baselines-'))
afterAll(() => rmSync(scratch, { recursive: true, force: true }))

const author = readFileSync(join(fixtures, 'history-author.ts'), 'utf8')

// The generated slack client at each slack baseline.
const clients = [
  [1, 'slack.ts'],
  [2, 'slack-at2.ts'],
  [3, 'slack-at3.ts'],
] as const

// tsc's errors for the source, with the generated slack client named given as ./generated/slack.ts
// beside it, and the ../calls.ts and ../options.ts that client imports.
function typeErrors(given: string, exact: boolean, source = author): string[] {
  const folder = mkdtempSync(join(scratch, 'check-'))
  mkdirSync(join(folder, 'generated'))
  writeFileSync(join(folder, 'author.ts'), source)
  cpSync(join(fixtures, 'generated', given), join(folder, 'generated', 'slack.ts'))
  writeFileSync(
    join(folder, 'calls.ts'),
    'export type Json = null | boolean | number | string | ' + 'Json[] | { [key: string]: Json }\n',
  )
  const from = JSON.stringify(options)
  writeFileSync(
    join(folder, 'options.ts'),
    `export { withOptions } from ${from}\n` + `export type { Gated, Requested } from ${from}\n`,
  )
  writeFileSync(join(folder, 'package.json'), '{ "type": "module" }\n')
  const compilerOptions = {
    strict: true,
    noEmit: true,
    module: 'nodenext',
    allowImportingTsExtensions: true,
    verbatimModuleSyntax: true,
    exactOptionalPropertyTypes: exact,
  }
  writeFileSync(
    join(folder, 'tsconfig.json'),
    JSON.stringify({ extends: moduleConfig, compilerOptions, files: ['author.ts'] }),
  )
  const done = spawnSync(tsc, ['-p', 'tsconfig.json', '--pretty', 'false'], {
    cwd: folder,
    encoding: 'utf8',
  })
  assert.equal(done.error, undefined, String(done.error))
  return `${done.stdout}${done.stderr}`.split('\n').filter(line => line.trim() !== '')
}

for (const [baseline, given] of clients) {
  for (const exact of [false, true]) {
    const mode = exact ? 'On' : 'Off'
    test(`theAuthorsGuardsCompileAtSlackBaseline${baseline}WithExactOptionalTypes${mode}`, () => {
      assert.deepEqual(typeErrors(given, exact), [])
    })
  }
}

// The checks run in the program an author's module gets: an API from a later edition than ES2022
// that the module config takes, such as toSorted or Error.isError, compiles, and fetch, which
// the module runtime hasn't got and the config leaves out, doesn't.
test('theChecksAreTheProgramAModuleGets', () => {
  const later = 'export const later = [Error.isError(1), [2, 1].toSorted()]\n'
  assert.deepEqual(typeErrors('slack.ts', false, later), [])
  const errors = typeErrors(
    'slack.ts',
    false,
    "export const page = fetch('https://example.com/')\n",
  )
  assert.match(errors.join('\n'), /error TS2304: Cannot find name 'fetch'/)
})

// The checks above see what they should: since passed directly to the slack 2 client, whose
// baseline doesn't have it, is refused in each mode, and the same line is fine against the slack
// 3 client, whose baseline does. TypeScript names the gate undefined or never, depending on the
// mode and where the value is written, so either will do.
test('theSameCheckSeesAnOptionTheBaselineDoesntHave', () => {
  const gated = [
    "import { slackCalls } from './generated/slack.ts'",
    'declare const call: <T>(name: string, args?: Record<string, unknown>) => Promise<T>',
    'declare const support: Parameters<typeof slackCalls>[1]',
    "void slackCalls(call, support).history('C0123ABCD', { since: 1 })",
    '',
  ].join('\n')
  const refused = /^author\.ts\(4,\d+\): error TS2322: .* type '(undefined|never)'\.$/
  for (const exact of [false, true]) {
    const errors = typeErrors('slack-at2.ts', exact, gated)
    assert.equal(errors.length, 1, errors.join('\n'))
    assert.match(errors[0] ?? '', refused)
    assert.deepEqual(typeErrors('slack-at3.ts', exact, gated), [])
  }
})

type Call = (name: string, args: Record<string, unknown>) => Promise<unknown>
const host = globalThis as typeof globalThis & { __bifrostCall?: Call }

// Stands in for the host, keeping each call as its name and args.
function stand(): [string, Record<string, unknown>][] {
  const calls: [string, Record<string, unknown>][] = []
  host.__bifrostCall = (name, args) => {
    calls.push([name, { ...args }])
    return Promise.resolve({ messages: [], fetchedAt: null, pending: false })
  }
  return calls
}

// An environment whose inventory has slack at the revision given, with slack.history taking the
// args given, which can leave out one the baseline has, as a partial entry would.
const hostWith = (revision: number, args: string[]) => ({
  inventory: { schema: 1, capabilities: { slack: { revision, calls: { 'slack.history': args } } } },
})

// slack.history at each slack baseline, for a host with the environment given, typed loosely
// here, as the type tests above hold its types and these only its answers.
type History = {
  withOptions(...options: string[]): ((...args: unknown[]) => Promise<unknown>) | undefined
}
const made: { [baseline in 1 | 2 | 3]: (given: unknown) => History } = {
  1: given => slackAt1(call, readSupport(given, baselineAt1)).history as unknown as History,
  2: given => slackAt2(call, readSupport(given, baselineAt2)).history as unknown as History,
  3: given => slackAt3(call, readSupport(given, baselineAt3)).history as unknown as History,
}

// What withOptions gives for each request, as a call or undefined, at a baseline and a host.
function answers(baseline: 1 | 2 | 3, given: unknown) {
  const history = made[baseline](given)
  const got = (found: unknown) => (found === history ? 'call' : found === undefined ? 'none' : '?')
  return {
    cursor: got(history.withOptions('cursor')),
    since: got(history.withOptions('since')),
    both: got(history.withOptions('cursor', 'since')),
  }
}

// A name the baseline has always gets the call, even from an inventory whose entry leaves it out,
// as the call's type already takes it directly, while a name above the baseline still goes by the
// inventory. Asking makes no call.
test('aNameTheBaselineHasAlwaysGetsTheCall', () => {
  const calls = stand()
  const none = { cursor: 'none', since: 'none', both: 'none' }
  const cursor = { cursor: 'call', since: 'none', both: 'none' }
  const every = { cursor: 'call', since: 'call', both: 'call' }
  const cases: [1 | 2 | 3, string, unknown, object][] = [
    [1, 'no inventory', {}, none],
    [1, 'a slack 1 host', hostWith(1, ['channel', 'limit']), none],
    [1, 'a slack 3 host', hostWith(3, ['channel', 'cursor', 'limit', 'since']), every],
    [2, 'no inventory', {}, cursor],
    [2, 'an entry without cursor', hostWith(2, ['channel', 'limit']), cursor],
    [2, 'a slack 3 host', hostWith(3, ['channel', 'cursor', 'limit', 'since']), every],
    [3, 'no inventory', {}, every],
    [3, 'an entry with neither', hostWith(3, ['channel']), every],
  ]
  for (const [baseline, what, given, expected] of cases) {
    assert.deepEqual(answers(baseline, given), expected, `slack baseline ${baseline}: ${what}`)
  }
  assert.deepEqual(calls, [])
})

// The guard a module wrote at slack 1 still runs at slack 2 and 3 and sends exactly what it's
// given, once.
test('aGuardWrittenAtSlack1SendsItsArgsOnceAtEveryBaseline', async () => {
  for (const baseline of [1, 2, 3] as const) {
    const calls = stand()
    const page = made[baseline](hostWith(3, ['channel', 'cursor', 'limit', 'since'])).withOptions(
      'cursor',
    )
    const shown = page ? await page('C0123ABCD', { cursor: '1765101600.000100' }) : null
    assert.notEqual(shown, null, String(baseline))
    assert.deepEqual(
      calls,
      [['slack.history', { channel: 'C0123ABCD', cursor: '1765101600.000100' }]],
      String(baseline),
    )
  }
})
