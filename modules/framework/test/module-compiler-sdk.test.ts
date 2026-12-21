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
import { test } from 'vitest'

import type { Catalogue, ModuleDiagnostic } from '../src/build/compiler/index.ts'
import {
  catalogueFrom,
  frameworkCatalogue,
  frameworkSdk,
  ModuleCompiler,
} from '../src/build/compiler/index.ts'
import { catalogue as generated } from '../src/client/generated/catalogue.ts'
import { testBaseline } from './same-bundle.ts'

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

// The framework's catalogue with the baseline given in place of the release table's, as a host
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
    fixes: ['guard', 'raise-minimum'],
  }
}

test('theGeneratedCatalogueIsTheCompilersWithNothingCopied', () => {
  const baseline = generated.baselines['1']
  assert.deepEqual(
    frameworkCatalogue.capabilities,
    Object.entries(generated.capabilities).map(([name, { title, revision }]) => ({
      name,
      title,
      baseline: baseline[name as keyof typeof baseline],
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
  assert.equal(frameworkCatalogue.releases, generated.releases)
  // A framework the table has no baseline for leaves every capability one a host can lack.
  const unknown = catalogueFrom(generated, '2').capabilities.map(each => each.baseline)
  assert.deepEqual(new Set(unknown), new Set([0]))
  const deeper = { ...generated, calls: { 'bifrost.a.b.c': generated.calls['bifrost.notify'] } }
  assert.throws(
    () => catalogueFrom(deeper),
    new Error("The catalogue's bifrost.a.b.c isn't a call on bifrost or one of its objects."),
  )
})

// At the release table's baseline every call on the real client is direct, the SDK's own globals
// are its own rather than extra declarations, and nothing else comes back.
test('atTheBaselineTheRealClientsCallsAreDirectAndItsGlobalsAreAllowed', async t => {
  const root = sdkProject(t, { code: calls.join('\n') })
  const baseline = generated.baselines['1']
  const result = await compiler(t).check({ root })
  assert.deepEqual(result, {
    minimums: baseline,
    sources: Object.fromEntries(Object.keys(baseline).map(name => [name, 'baseline'])),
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
  const requires = { slack: 2, github: 1 }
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
        'Known: storage, notify, bifrost-data, jobs, discuss, slack, links.',
      capability: 'github',
      requested: 1,
      supported: null,
    },
    {
      ...shared,
      line: null,
      column: null,
      message: 'requires.slack exceeds SDK support (2 requested, 1 supported).',
      capability: 'slack',
      requested: 2,
      supported: 1,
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
