// The module compiler against the framework's own SDK: the catalogue the generator made, read
// through the compiler's interface with nothing copied, and the real client, whose
// module-client.d.ts in the built lib/ the compiler replaces. Each module here is linked to this
// framework, as pnpm links an installed one, with the scaffold's own tsconfig, checking
// declarations too, so it reads the built lib/ and the module config every module extends; pnpm
// build makes lib/ before the package's tests run. create-module's clean-machine test makes the
// same check through the packed framework, installed offline.
import assert from 'node:assert/strict'
import {
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import type { TestContext } from 'vitest'
import { onTestFinished, test } from 'vitest'

import { loadSpecs } from '../../protocol/src/check.ts'
import type { Catalogue, ModuleDiagnostic } from '../src/build/compiler/index.ts'
import {
  catalogueFrom,
  frameworkCatalogue,
  frameworkSdk,
  ModuleCompiler,
} from '../src/build/compiler/index.ts'
import { catalogue as generated } from '../src/client/generated/catalogue.ts'
import { formatText, machineReport } from '../src/format.ts'
import { withRealReact } from './module-compiler-fixture.ts'
import { testBaseline } from './same-bundle.ts'
import { see } from './temp-module.ts'

const framework = join(import.meta.dirname, '..')
const template = join(framework, '..', 'create-module', 'template', 'tsconfig.json')

interface Options {
  readonly permissions?: readonly string[]
  readonly requires?: Readonly<Record<string, number>>
  readonly code: string
}

// A module linked to this framework, with a manifest Bifrost takes and the code given as its
// entry, which has no JSX so it needs no React of its own.
function sdkProject(t: TestContext, options: Options): string {
  const temp = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-module-compiler-sdk-')))
  t.onTestFinished(() => rmSync(temp, { recursive: true, force: true }))
  const root = join(temp, 'module')
  mkdirSync(join(root, 'src'), { recursive: true })
  mkdirSync(join(root, 'node_modules', '@bifrost-modules'), { recursive: true })
  symlinkSync(framework, join(root, 'node_modules', frameworkSdk.specifier))
  writeFileSync(join(root, 'package.json'), '{ "name": "sdk-check", "type": "module" }\n')
  // An author's check skips every .d.ts, the client the compiler makes in memory among them, so
  // they're checked here, or a type that client can't find would pass as any.
  const config = readFileSync(template, 'utf8').replace(
    '"noEmit": true',
    '"noEmit": true, "skipLibCheck": false',
  )
  assert.ok(config.includes('"skipLibCheck": false'))
  writeFileSync(join(root, 'tsconfig.json'), config)
  writeManifest(root, options.permissions ?? [], options.requires)
  writeFileSync(join(root, 'src', 'module.tsx'), options.code)
  return root
}

function writeManifest(
  root: string,
  permissions: readonly string[],
  requires?: Readonly<Record<string, number>>,
): void {
  const manifest = {
    framework: 1,
    id: 'sdk-check',
    name: 'SDK check',
    panels: [{ id: 'main', title: 'Main', icon: 'check' }],
    ...(permissions.length === 0
      ? {}
      : { permissions: permissions.map(id => ({ id, reason: 'For the tests.' })) }),
    ...(requires === undefined ? {} : { requires }),
    version: '0.1.0',
  }
  writeFileSync(join(root, 'bifrost-module.json'), `${JSON.stringify(manifest, null, 2)}\n`)
}

// The framework's catalogue with the baseline given in place of its own, as a host
// from before a capability had it, which is how a call on the real client can be above the floor.
function atBaseline(revisions: Readonly<Record<string, number>>): Catalogue {
  return {
    ...frameworkCatalogue,
    capabilities: frameworkCatalogue.capabilities.map(each => ({
      ...each,
      baseline: revisions[each.name] ?? 0,
    })),
  }
}

function compiler(t: TestContext, catalogue: Catalogue = frameworkCatalogue): ModuleCompiler {
  const made = new ModuleCompiler({ catalogue, sdk: frameworkSdk })
  t.onTestFinished(() => made.close())
  return made
}

// Each call on the real client, with the SDK's own globals beside them.
const calls = [
  "import { bifrost } from '@bifrost-modules/module-framework'",
  '',
  'export async function run(): Promise<unknown> {',
  "  const timer = setTimeout(() => console.log('tick'), 10)",
  '  clearTimeout(timer)',
  '  queueMicrotask(() => undefined)',
  "  await bifrost.storage.get('note')",
  "  await bifrost.notify('Done')",
  "  await bifrost.job({ prompt: 'Summarise this.' })",
  '  await bifrost.slack.channels()',
  "  await bifrost.slack.history('C1', { limit: 5 })",
  '  const thread = bifrost.slack.thread',
  "  if (thread) await thread('C1', '1')",
  "  return bifrost.host.revision('slack')",
  '}',
  '',
]

const slackOnly = [
  "import { bifrost } from '@bifrost-modules/module-framework'",
  '',
  'export const channels = () => bifrost.slack.channels()',
  '',
]

// BF-CAP-001 for one of the calls above, found by the text of its line.
function unguarded(
  lines: readonly string[],
  call: string,
  operation: string,
  capability: string,
  minimum = 0,
  source: 'baseline' | 'permission' | 'requires' = 'baseline',
): ModuleDiagnostic {
  const line = lines.findIndex(each => each.includes(call)) + 1
  const column = (lines[line - 1] ?? '').indexOf(call) + call.lastIndexOf('.') + 2
  return {
    code: 'BF-CAP-001',
    file: 'src/module.tsx',
    line,
    column,
    operation,
    capability,
    minimum,
    introduced:
      frameworkCatalogue.operations.find(each => each.name === operation)?.introduced ?? -1,
    source,
    manifest: 'bifrost-module.json',
    call: Object.entries(generated.calls).find(([, each]) => each.wire === operation)?.[0] ?? '',
    fixes: ['guard', 'raise-minimum'],
  }
}

// The revision of a capability the framework baseline has, which is 0 for one that came after it.
function baselineOf(name: string): number {
  const baseline: Readonly<Record<string, number>> = generated.baselines['1']
  return baseline[name] ?? 0
}

test('theGeneratedCatalogueIsTheCompilersWithNothingCopied', () => {
  assert.deepEqual(
    frameworkCatalogue.capabilities,
    Object.entries(generated.capabilities).map(([name, { title, revision }]) => ({
      name,
      title,
      baseline: baselineOf(name),
      latest: revision,
    })),
  )
  assert.deepEqual(
    frameworkCatalogue.operations.map(each => [each.name, each.capability, each.introduced]),
    Object.values(generated.calls).map(call => [call.wire, call.capability, call.since]),
  )
  // Each call sits where its path puts it, on bifrost or one of its objects, with the type the
  // SDK's own client gives it.
  const at = (operation: Catalogue['operations'][number]) =>
    ['bifrost', operation.group, operation.member].filter(part => part !== null).join('.')
  assert.deepEqual(frameworkCatalogue.operations.map(at), Object.keys(generated.calls))
  const notify = frameworkCatalogue.operations.find(each => each.name === 'notify')
  const history = frameworkCatalogue.operations.find(each => each.name === 'slack.history')
  assert.equal(notify?.type, "NonNullable<BifrostClient['notify']>")
  assert.equal(history?.type, "NonNullable<BifrostClient['slack']['history']>")
  assert.deepEqual(
    frameworkCatalogue.permissions,
    Object.entries(generated.capabilities).flatMap(([capability, { permissions }]) =>
      Object.entries(permissions).map(([id, { since }]) => ({ id, capability, introduced: since })),
    ),
  )
  assert.ok(frameworkCatalogue.permissions.some(each => each.id === 'slack-read'))
  // Each capability goes by its spec's title, so a diagnostic says Slack rather than slack.
  const slack = frameworkCatalogue.capabilities.find(each => each.name === 'slack')
  assert.equal(slack?.title, 'Slack')
  // This checkout's package.json has no releases, as only a packed SDK's does.
  assert.deepEqual(frameworkCatalogue.releases, [])
  const rows = [{ bifrost: '2.0.0', core: 3, capabilities: { slack: 4 } }]
  assert.equal(catalogueFrom(generated, '1', rows).releases, rows)
  // A framework with no baseline leaves every capability one a host can lack.
  const unknown = catalogueFrom(generated, '2').capabilities.map(each => each.baseline)
  assert.deepEqual(new Set(unknown), new Set([0]))
  const deeper = { ...generated, calls: { 'bifrost.a.b.c': generated.calls['bifrost.notify'] } }
  assert.throws(
    () => catalogueFrom(deeper),
    new Error("The catalogue's bifrost.a.b.c isn't a call on bifrost or one of its objects."),
  )
})

// Every type and enum a spec names for its calls to answer with and take can be imported
// from the framework, so an author can name what a call gave them. client/calls.ts and
// client/index.ts export each by hand, and leaving one out breaks nothing else.
test('everyTypeASpecNamesIsExportedToAuthors', async t => {
  const specs = loadSpecs(join(framework, '..', 'protocol')).specs
  const names = specs
    .flatMap(spec => Object.keys({ ...spec.enums, ...spec.types }))
    .filter(name => !specs.some(spec => spec.manifestEnums.includes(name)))
    .sort()
  assert.ok(names.includes('SlackPage') && names.includes('SessionState'))
  const from = `from '${frameworkSdk.specifier}'`
  const code = names.map(name => `export type { ${name} } ${from}\n`).join('')
  const result = await compiler(t).check({ root: sdkProject(t, { code }) })
  assert.deepEqual(result.diagnostics, [])
})

// At the framework's baseline every call on the real client is direct, the SDK's own globals
// are its own rather than extra declarations, and nothing else comes back.
test('atTheBaselineTheRealClientsCallsAreDirectAndItsGlobalsAreAllowed', async t => {
  const root = sdkProject(t, { code: calls.join('\n') })
  const names = Object.keys(generated.capabilities)
  const result = await compiler(t).check({ root })
  assert.deepEqual(result, {
    minimums: Object.fromEntries(names.map(name => [name, baselineOf(name)])),
    sources: Object.fromEntries(names.map(name => [name, 'baseline'])),
    diagnostics: [],
  })
})

// Below it, each unguarded call is BF-CAP-001, whether it's on bifrost itself, on one of its
// objects, a call with overloads or one with options, and a guarded call and bifrost.host aren't.
test('belowTheBaselineEachUnguardedCallOnTheRealClientIsBfCap001', async t => {
  const root = sdkProject(t, { code: calls.join('\n') })
  const result = await compiler(t, atBaseline({})).check({ root })
  assert.deepEqual(result.diagnostics, [
    unguarded(calls, "bifrost.storage.get('note')", 'storage.get', 'storage'),
    unguarded(calls, "bifrost.notify('Done')", 'notify', 'notify'),
    unguarded(calls, 'bifrost.job(', 'llm.job', 'jobs'),
    unguarded(calls, 'bifrost.slack.channels()', 'slack.channels', 'slack'),
    unguarded(calls, "bifrost.slack.history('C1'", 'slack.history', 'slack'),
  ])
})

// A signal is a hint, so listening for one the module's oldest Bifrost never sends is fine, where a
// call it hasn't got isn't. Here that's a Bifrost from before Slack.
test('aSignalAboveTheBaselineIsClean', async t => {
  const listen = [
    "import { bifrost, onSignal } from '@bifrost-modules/module-framework'",
    '',
    "export const revision = bifrost.host.revision('slack')",
    "export const stop = onSignal('update', () => console.log('Something new'))",
  ]
  const check = async (lines: string[]) => {
    const root = sdkProject(t, { code: [...lines, ''].join('\n') })
    return (await compiler(t, atBaseline({})).check({ root })).diagnostics
  }
  assert.deepEqual(await check(listen), [])
  const found = await check([...listen, 'export const channels = () => bifrost.slack.channels()'])
  assert.deepEqual(
    found.map(each => each.code),
    ['BF-CAP-001'],
  )
})

// D2's acceptance case for a permission: on a host from before Slack, as v1.7.0 was, a module
// that asks for slack-read is sure of Slack 1 with no requires entry, so its unguarded call is
// direct and the minimum says it came from the permission.
test('askingForSlackReadGuaranteesSlack1WithNoRequires', async t => {
  const older = atBaseline(testBaseline)
  const without = await compiler(t, older).check({
    root: sdkProject(t, { code: slackOnly.join('\n') }),
  })
  assert.deepEqual(without.diagnostics, [
    unguarded(slackOnly, 'bifrost.slack.channels()', 'slack.channels', 'slack'),
  ])
  assert.deepEqual([without.minimums.slack, without.sources.slack], [0, 'baseline'])
  const asked = sdkProject(t, { code: slackOnly.join('\n'), permissions: ['slack-read'] })
  const withIt = await compiler(t, older).check({ root: asked })
  assert.deepEqual(withIt.diagnostics, [])
  assert.deepEqual([withIt.minimums.slack, withIt.sources.slack], [1, 'permission'])
})

// D2's acceptance case for a preview: the same module previewed with Slack 1 required loses its
// BF-CAP-001, and the preview matches a fresh check of the module with that requires saved.
test('aPreviewThatRequiresSlack1ClearsTheCallAndMatchesTheSavedChange', async t => {
  const older = atBaseline(testBaseline)
  const root = sdkProject(t, { code: slackOnly.join('\n') })
  const service = compiler(t, older)
  const checked = await service.check({ root })
  assert.deepEqual(
    checked.diagnostics.map(each => each.code),
    ['BF-CAP-001'],
  )
  const preview = await service.simulate({ root }, { requires: { slack: 1 } })
  assert.deepEqual(preview.diagnostics, [])
  assert.deepEqual([preview.minimums.slack, preview.sources.slack], [1, 'requires'])
  const saved = sdkProject(t, { code: slackOnly.join('\n'), requires: { slack: 1 } })
  assert.deepEqual(preview, await compiler(t, older).check({ root: saved }))
  assert.deepEqual(await service.check({ root }), checked)
})

// A requires entry the real SDK can't meet: a Slack revision above the one it has, and a
// capability it doesn't know, the same from a check and a preview.
test('aRequirementTheRealSdkCantMeetIsBfCap002', async t => {
  const supported = generated.capabilities.slack.revision
  const requested = supported + 1
  const requires = { slack: requested, github: 1 }
  const root = sdkProject(t, { code: slackOnly.join('\n') })
  const preview = await compiler(t).simulate({ root }, { requires })
  const shared = { code: 'BF-CAP-002', category: 'error', file: 'bifrost-module.json' } as const
  assert.deepEqual(preview.diagnostics, [
    {
      ...shared,
      line: null,
      column: null,
      message:
        "requires.github isn't a capability. " +
        `Known: ${Object.keys(generated.capabilities).join(', ')}.`,
      capability: 'github',
      requested: 1,
      supported: null,
    },
    {
      ...shared,
      line: null,
      column: null,
      message:
        'requires.slack exceeds SDK support ' + `(${requested} requested, ${supported} supported).`,
      capability: 'slack',
      requested,
      supported,
    },
  ])
  const saved = sdkProject(t, { code: slackOnly.join('\n'), requires })
  assert.deepEqual(preview, await compiler(t).check({ root: saved }))
  assert.equal(readFileSync(join(root, 'bifrost-module.json'), 'utf8').includes('requires'), false)
})

// A preview of the real client's calls on bifrost itself, which the fixture's Slack can't show:
// below a bifrost-data baseline, as atBaseline sets one, sessions, usage and serviceStatus are each
// BF-CAP-001 unguarded, and a preview of requiring bifrost-data 1 clears them, giving what a fresh
// check of the manifest saved with it gives.
test('aPreviewOfBifrostDataMatchesAFreshCheck', async t => {
  const older = atBaseline({ ...testBaseline, 'bifrost-data': 0 })
  const code = [
    "import { bifrost } from '@bifrost-modules/module-framework'",
    '',
    'export async function read(): Promise<unknown> {',
    '  const sessions = await bifrost.sessions()',
    '  const usage = await bifrost.usage()',
    '  return [sessions, usage, await bifrost.serviceStatus()]',
    '}',
    '',
  ].join('\n')
  const operations = (result: { readonly diagnostics: readonly ModuleDiagnostic[] }) =>
    result.diagnostics.flatMap(each => (each.code === 'BF-CAP-001' ? [each.operation] : []))
  const root = sdkProject(t, { code })
  const service = compiler(t, older)
  const checked = await service.check({ root })
  assert.deepEqual(operations(checked), ['sessions.list', 'usage.get', 'serviceStatus.get'])
  const preview = await service.simulate({ root }, { requires: { 'bifrost-data': 1 } })
  assert.deepEqual(operations(preview), [])
  const saved = sdkProject(t, { code, requires: { 'bifrost-data': 1 } })
  assert.deepEqual(preview, await compiler(t, older).check({ root: saved }))
})

// The shipped catalogue with Slack a revision on and thread arriving in it, so a module that
// guarantees Slack 1 has to guard bifrost.slack.thread.
const threadLater: Catalogue = {
  ...atBaseline({ ...testBaseline, slack: 1 }),
  operations: frameworkCatalogue.operations.map(each =>
    each.name === 'slack.thread' ? { ...each, introduced: 2 } : each,
  ),
}

const panel = (...body: string[]) =>
  [
    "import { Button, bifrost } from '@bifrost-modules/module-framework'",
    "import { useEffect } from 'react'",
    '',
    ...body,
    '',
    'export const used = [Button, bifrost, useEffect]',
    '',
  ].join('\n')

const storeThread = 'Store bifrost.slack.thread in a local constant and check it before calling it.'

// Safe ways of guarding a later call that TypeScript can't narrow through, so the check refuses
// them, each with the same code after an author has done what the line under BF-CAP-001 says.
const safeStyles: { how: string; before: string[]; after: string[] }[] = [
  {
    how: 'a JSX && with the call in an onPress closure',
    before: [
      'export const Load = () =>',
      '  bifrost.slack.thread && (',
      "    <Button label=\"Load\" onPress={() => void bifrost.slack.thread('C1', '1')} />",
      '  )',
    ],
    after: [
      'export const Load = () => {',
      '  const thread = bifrost.slack.thread',
      "  return thread && <Button label=\"Load\" onPress={() => void thread('C1', '1')} />",
      '}',
    ],
  },
  {
    how: 'an early return with the call in a closure',
    before: [
      'export function Load() {',
      '  useEffect(() => {',
      '    if (!bifrost.slack.thread) return',
      "    const timer = setTimeout(() => void bifrost.slack.thread('C1', '1'), 10)",
      '    return () => clearTimeout(timer)',
      '  }, [])',
      '  return null',
      '}',
    ],
    after: [
      'export function Load() {',
      '  useEffect(() => {',
      '    const thread = bifrost.slack.thread',
      '    if (!thread) return',
      "    const timer = setTimeout(() => void thread('C1', '1'), 10)",
      '    return () => clearTimeout(timer)',
      '  }, [])',
      '  return null',
      '}',
    ],
  },
  {
    how: 'a boolean const',
    before: [
      'export async function load() {',
      '  const canLoad = bifrost.slack.thread !== undefined',
      "  return canLoad ? bifrost.slack.thread('C1', '1') : null",
      '}',
    ],
    after: [
      'export async function load() {',
      '  const thread = bifrost.slack.thread',
      '  const canLoad = thread !== undefined',
      "  return canLoad ? thread('C1', '1') : null",
      '}',
    ],
  },
  {
    how: 'a module-level boolean const',
    before: [
      'const canLoad = bifrost.slack.thread !== undefined',
      "export const load = async () => (canLoad ? bifrost.slack.thread('C1', '1') : null)",
    ],
    after: [
      'const thread = bifrost.slack.thread',
      "export const load = async () => (thread ? thread('C1', '1') : null)",
    ],
  },
  {
    how: "bifrost.host.revision('slack') >= 2",
    before: [
      'export async function load() {',
      "  if ((bifrost.host.revision('slack') ?? 0) >= 2) return bifrost.slack.thread('C1', '1')",
      '  return null',
      '}',
    ],
    after: [
      'export async function load() {',
      '  const thread = bifrost.slack.thread',
      "  if (thread) return thread('C1', '1')",
      '  return null',
      '}',
    ],
  },
  {
    how: "'thread' in bifrost.slack",
    before: [
      'export async function load() {',
      "  return 'thread' in bifrost.slack ? bifrost.slack.thread('C1', '1') : null",
      '}',
    ],
    after: [
      'export async function load() {',
      '  const { thread } = bifrost.slack',
      "  return thread ? thread('C1', '1') : null",
      '}',
    ],
  },
  {
    how: 'a supports() helper',
    before: [
      'const supports = (name: keyof typeof bifrost.slack) => bifrost.slack[name] !== undefined',
      'export async function load() {',
      "  return supports('thread') ? bifrost.slack.thread('C1', '1') : null",
      '}',
    ],
    after: [
      'const supports = (name: keyof typeof bifrost.slack) => bifrost.slack[name] !== undefined',
      'export async function load() {',
      '  const thread = bifrost.slack.thread',
      "  return supports('thread') && thread ? thread('C1', '1') : null",
      '}',
    ],
  },
]

test.each(safeStyles)('the line under BF-CAP-001 clears $how', async ({ before, after }) => {
  const t = { onTestFinished } as TestContext
  const check = async (body: string[]) => {
    const root = sdkProject(t, { code: panel(...body) })
    withRealReact(root)
    return (await compiler(t, threadLater).check({ root })).diagnostics
  }
  const refused = await check(before)
  const { capabilities } = threadLater
  assert.deepEqual(
    machineReport({ diagnostics: refused }, {}, { capabilities }).diagnostics.map(each => [
      each.code,
      each.message,
      each.remedies,
    ]),
    [
      [
        'BF-CAP-001',
        'slack.thread requires Slack 2. This module guarantees Slack 1.',
        [storeThread],
      ],
    ],
  )
  const line = `\n  ${storeThread}\n${see('bifrost.slack.thread')}`
  assert.ok(formatText({ diagnostics: refused }).endsWith(line))
  assert.deepEqual(await check(after), [])
})

// useCall takes a later call in a constant that's checked, so the check has nothing to say about
// it, while one it can't tell is safe still stops.
test('useCallTakesALaterCallTheCheckIsHappyWith', async t => {
  const check = async (...body: string[]) => {
    const code = panel(...body).replace('{ Button,', '{ useCall, Button,')
    const root = sdkProject(t, { code })
    withRealReact(root)
    return (await compiler(t, threadLater).check({ root })).diagnostics.map(each => each.code)
  }
  const guarded = [
    'export function useThread(ts: string) {',
    '  const thread = bifrost.slack.thread',
    "  return useCall(thread && (() => thread('C1', ts)), { every: 60_000 }).value?.messages",
    '}',
  ]
  assert.deepEqual(await check(...guarded), [])
  const unguarded = "export const useThread = () => useCall(() => bifrost.slack.thread('C1', '1'))"
  assert.deepEqual(await check(unguarded), ['BF-CAP-001'])
})

// The line reads right however the call was reached, as it names the call on bifrost rather than
// what the module calls it, and storing it is no guard on its own. A ! or a cast has to go as well,
// as one on the constant would hide the same thing again, and so does a directive.
test.each([
  {
    how: 'through a constant nothing checks',
    body: ['const thread = bifrost.slack.thread', "export const load = () => thread('C1', '1')"],
    remedies: [storeThread],
  },
  {
    how: 'by destructuring',
    body: ['const { thread } = bifrost.slack', "export const load = () => thread('C1', '1')"],
    remedies: [storeThread],
  },
  {
    how: 'through an alias of the object it is on',
    body: ['const api = bifrost.slack', "export const load = () => api.thread('C1', '1')"],
    remedies: [storeThread],
  },
  {
    how: 'with a !',
    body: ["export const load = () => bifrost.slack.thread!('C1', '1')"],
    remedies: [storeThread, 'Remove the non-null assertion (!).'],
  },
  {
    how: 'with a cast',
    body: ["export const load = () => (bifrost.slack.thread as any)('C1', '1')"],
    remedies: [storeThread, 'Remove the cast.'],
  },
  {
    how: 'under a directive',
    body: ['// @ts-ignore', "export const load = () => bifrost.slack.thread('C1', '1')"],
    remedies: [storeThread, 'Remove // @ts-ignore.'],
  },
])('the line under BF-CAP-001 reads right for a call reached $how', async each => {
  const t = { onTestFinished } as TestContext
  const root = sdkProject(t, { code: panel(...each.body) })
  withRealReact(root)
  const { diagnostics } = await compiler(t, threadLater).check({ root })
  assert.deepEqual(
    machineReport({ diagnostics }).diagnostics.map(({ code, remedies }) => [code, remedies]),
    [['BF-CAP-001', each.remedies]],
  )
})
