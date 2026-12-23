// BF-CAP-007, the warning for a permission a module provably needs and doesn't ask for: what gives
// it, everything that's too uncertain to, and what it never does, which is fail a build, change the
// manifest, raise a minimum, have Eir ask for the permission or change any other answer. The
// modules are linked to this framework, so what a call, a hook and a block need comes from the real
// catalogue and client/access.ts, and inspect's answer is held to the same. Vitest runs this file
// as it is: pnpm exec vitest run framework/test/missing-permission.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, readdirSync, readFileSync, symlinkSync } from 'node:fs'
import { join } from 'node:path'

import { describe, onTestFinished, test } from 'vitest'

import type { ModuleDiagnostic } from '../src/build/compiler/index.ts'
import { frameworkCatalogue, frameworkSdk, ModuleCompiler } from '../src/build/compiler/index.ts'
import { hookCalls } from '../src/client/access.ts'
import { catalogue } from '../src/client/generated/catalogue.ts'
import { apply, plan } from '../src/eir/index.ts'
import { formatText, machineReport } from '../src/format.ts'
import { answer } from '../src/reference/inspect.ts'
import { shippedKnowledge } from '../src/reference/knowledge.ts'
import { againstFramework, checked, linkedModule } from './linked-module.ts'
import { tempModule } from './temp-module.ts'

const t = { onTestFinished }
const sdk = frameworkSdk.specifier
const framework = join(import.meta.dirname, '..')

type Missing = Extract<ModuleDiagnostic, { code: 'BF-CAP-007' }>
const isMissing = (each: ModuleDiagnostic): each is Missing => each.code === 'BF-CAP-007'

// Each warning a module of this code gets, as its place and permission, once nothing else is wrong.
async function warned(
  code: string,
  permissions: readonly string[] = [],
  others: Readonly<Record<string, string>> = {},
): Promise<string[]> {
  const root = linkedModule(t, { permissions, files: { 'src/module.tsx': code, ...others } })
  const diagnostics = await checked(root)
  assert.equal(formatText({ diagnostics: diagnostics.filter(each => !isMissing(each)) }), '')
  return diagnostics
    .filter(isMissing)
    .map(({ file, line, column, permission }) => `${file}:${line}:${column} ${permission}`)
}

const imports = (...names: string[]) => `import { ${names.join(', ')} } from '${sdk}'\n`

// A panel that draws what's given inside a component.
const panel = (names: readonly string[], body: string, before = '') =>
  `${imports(...new Set(['render', 'Panels', 'Text', ...names]))}${before}` +
  `function Main() {\n${body}\n}\n` +
  'render(<Panels panels={{ main: () => <Main /> }} />)\n'

// A panel that reads Slack and only asks for jobs, as an agent's first try at one did.
const slackPanel = panel(
  ['useSlack'],
  "  const { page } = useSlack('C0123ABCD')\n  return <Text>{page?.messages.length ?? 0}</Text>",
)

test('aPanelThatReadsSlackWithoutAskingIsWarnedOnce', async () => {
  const root = linkedModule(t, {
    permissions: ['llm-jobs'],
    files: { 'src/module.tsx': slackPanel },
  })
  const diagnostics = await checked(root)
  const says = "This module uses Slack history but doesn't request slack-read."
  assert.deepEqual(diagnostics, [
    {
      code: 'BF-CAP-007',
      category: 'warning',
      file: 'src/module.tsx',
      line: 3,
      column: 20,
      message: says,
      permission: 'slack-read',
      operation: 'slack.history',
      capability: 'slack',
      call: 'bifrost.slack.history',
      hook: 'useSlack',
      manifest: 'bifrost-module.json',
    },
  ])
  const [first] = formatText({ diagnostics }).split('\n')
  assert.equal(first, `src/module.tsx:3:20 - BF-CAP-007: ${says}`)
  const [machine] = machineReport({ diagnostics }).diagnostics
  assert.equal(machine?.category, 'warning')
  assert.equal(machine?.blocks, false)
  assert.equal(machine?.reference, 'useSlack')
})

// useCall's own card only says it needs whatever the call needs.
test('aCallUseCallIsHandedIsTheOneToLookUp', async () => {
  const body = '  const { value } = useCall(bifrost.usage)\n  return <Text>{value?.source}</Text>'
  const files = { 'src/module.tsx': panel(['useCall', 'bifrost'], body) }
  const diagnostics = await checked(linkedModule(t, { permissions: [], files }))
  assert.deepEqual(
    diagnostics.map(each => ('hook' in each ? each.hook : undefined)),
    ['useCall'],
  )
  const [machine] = machineReport({ diagnostics }).diagnostics
  assert.equal(machine?.reference, 'bifrost.usage')
})

test('anOptionalPermissionCountsAsAsked', async () => {
  assert.deepEqual(await warned(slackPanel, ['slack-read?']), [])
  assert.deepEqual(await warned(slackPanel, ['slack-read']), [])
})

describe('theCallsItFollows', () => {
  test.each([
    ['on bifrost', "bifrost.notify('Done')", '2:9'],
    ['by element access', "bifrost['notify']('Done')", '2:9'],
    ['through a const', "const say = bifrost.notify\nsay('Done')", '3:1'],
    ['through a const of a const', "const a = bifrost.notify\nconst b = a\nb('Done')", '4:1'],
    ['by destructuring', "const { notify: say } = bifrost\nsay('Done')", '3:1'],
    ['through an alias of bifrost', "const host = bifrost\nhost.notify('Done')", '3:6'],
    ['when it may not be there', "bifrost.notify?.('Done')", '2:9'],
    [
      'in a method of a class the panel uses',
      "class Say {\n  hi() { bifrost.notify('Hi') }\n}\nnew Say().hi()",
      '3:18',
    ],
    ['in a function the panel uses', "const say = () => bifrost.notify('Hi')\nsay()", '2:27'],
    [
      'in a wrapper round a wrapper',
      'function say(text: string) { return bifrost.notify(text) }\n' +
        "const hi = () => say('Hi')\nhi()",
      '2:45',
    ],
  ])('%s', async (_, body, at) => {
    const code = `${imports('bifrost')}${body}\n`
    assert.deepEqual(await warned(code), [`src/module.tsx:${at} notify`])
    assert.deepEqual(await warned(code, ['notify']), [])
  })

  test('renamedAsItsImported', async () => {
    const renamed = `import { bifrost as host } from '${sdk}'\nhost.notify('Done')\n`
    assert.deepEqual(await warned(renamed), ['src/module.tsx:2:6 notify'])
    const all = `import * as sdk from '${sdk}'\nsdk.bifrost.notify('Done')\n`
    assert.deepEqual(await warned(all), ['src/module.tsx:2:13 notify'])
  })

  // Whichever of the two is asked about first, both run.
  describe('functionsThatCallEachOther', () => {
    const poll = 'function poll() { bifrost.usage().then(schedule, schedule) }'
    const schedule = "function schedule() { bifrost.notify('Hi'); setTimeout(poll, 60_000) }"
    test.each([
      ['called last', [poll, schedule, 'poll()'], ['2:27 read-usage', '3:31 notify']],
      ['called first', ['poll()', poll, schedule], ['3:27 read-usage', '4:31 notify']],
      ['the other way round', [schedule, poll, 'poll()'], ['2:31 notify', '3:27 read-usage']],
      ['by the other one', [poll, schedule, 'schedule()'], ['2:27 read-usage', '3:31 notify']],
    ])('%s', async (_, body, at) => {
      const found = await warned(`${imports('bifrost')}${body.join('\n')}\n`)
      assert.deepEqual(
        found,
        at.map(each => `src/module.tsx:${each}`),
      )
    })

    test('threeInARingWithOneThatOnlyLeadsToThem', async () => {
      const code =
        `${imports('bifrost')}function one() { bifrost.usage(); two() }\n` +
        "function two() { bifrost.notify('Hi'); three(); one() }\n" +
        'function three() { one(); two() }\nfunction start() { three() }\nstart()\n'
      const found = await warned(code)
      assert.deepEqual(found, ['src/module.tsx:2:26 read-usage', 'src/module.tsx:3:26 notify'])
    })

    test('componentsThatDrawEachOther', async () => {
      const before =
        'function Folder({ depth }: { depth: number }) {\n' +
        '  return depth > 3 ? null : <Entry depth={depth + 1} />\n}\n' +
        'function Entry({ depth }: { depth: number }) {\n' +
        "  useSlack('C0123ABCD')\n  return <Folder depth={depth} />\n}\n"
      const code = panel(['useSlack'], '  return <Folder depth={0} />', before)
      assert.deepEqual(await warned(code), ['src/module.tsx:6:3 slack-read'])
    })
  })

  test('aDefaultExportThatsDrawn', async () => {
    const spare =
      `${imports('useSlack', 'Text')}function Spare() {\n  useSlack('C0123ABCD')\n` +
      '  return <Text>Spare</Text>\n}\nexport default Spare\n'
    const code = `import Spare from './spare.tsx'\n${panel([], '  return <Spare />')}`
    const found = await warned(code, [], { 'src/spare.tsx': spare })
    assert.deepEqual(found, ['src/spare.tsx:3:3 slack-read'])
  })

  test('inAnotherFileOfTheModules', async () => {
    const say = `${imports('bifrost')}export const say = () => bifrost.notify('Hi')\n`
    const found = await warned("import { say } from './say.ts'\nsay()\n", [], { 'src/say.ts': say })
    assert.deepEqual(found, ['src/say.ts:2:34 notify'])
  })

  test('theCallUseCallIsGiven', async () => {
    const body = '  const { value } = useCall(bifrost.usage)\n  return <Text>{value?.source}</Text>'
    const found = await warned(panel(['useCall', 'bifrost'], body))
    assert.deepEqual(found, ['src/module.tsx:3:37 read-usage'])
  })
})

describe('whatIsTooUncertainToSay', () => {
  test.each([
    [
      'a shadowed name',
      "{\n  const bifrost = { notify: (text: string) => text }\n  bifrost.notify('Hi')\n}",
    ],
    [
      'a name worked out as it runs',
      "const name = 'notify' as 'notify' | 'usage'\n;(bifrost[name] as () => void)()",
    ],
    ['a call it only looks at', 'export const has = bifrost.notify !== undefined'],
    [
      'a client it is handed',
      "function say(client: Pick<typeof bifrost, 'notify'>) { return client.notify('Hi') }\n" +
        'say({ notify: async () => ({}) as never })',
    ],
    ['a let', "let say = bifrost.notify\nsay = async () => ({}) as never\nsay('Hi')"],
    ['a function nothing uses', "export function spare() { return bifrost.notify('Hi') }"],
    [
      'functions that only use each other',
      'function one(): unknown { return other() }\n' +
        "function other(): unknown { one(); return bifrost.notify('Hi') }",
    ],
    ['a type alone', 'type Say = typeof bifrost.notify\nexport type Said = ReturnType<Say>'],
  ])('%s', async (_, body) => {
    assert.deepEqual(await warned(`${imports('bifrost')}${body}\n`), [])
  })

  test('functionsThatOnlyCallEachOther', async () => {
    const code =
      `${imports('bifrost')}function poll() { bifrost.usage().then(schedule, schedule) }\n` +
      "export function schedule() { bifrost.notify('Hi'); setTimeout(poll, 60_000) }\n"
    assert.deepEqual(await warned(code), [])
  })

  test('aDefaultExportNothingImports', async () => {
    const spare =
      `${imports('useSlack', 'Text')}export const label = 'Spare'\n` +
      "function Spare() {\n  useSlack('C0123ABCD')\n  return <Text>{label}</Text>\n}\n" +
      'export default Spare\n'
    const imported = "import { label } from './spare.tsx'\n"
    const code = imported + panel([], '  return <Text>{label}</Text>')
    assert.deepEqual(await warned(code, [], { 'src/spare.tsx': spare }), [])
  })

  test('aFileTheModuleNeverImports', async () => {
    const spare = `${imports('bifrost')}bifrost.notify('Hi')\n`
    const types = `${spare}export type Kind = 'a'\n`
    const code = "import type { Kind } from './types.ts'\nexport const kind: Kind = 'a'\n"
    assert.deepEqual(await warned(code, [], { 'src/spare.ts': spare, 'src/types.ts': types }), [])
  })

  test('aHookOfTheModulesOwnWithTheSameName', async () => {
    const own = 'const useSlack = (id: string) => ({ page: { messages: [id] } })\n'
    const body = "  return <Text>{useSlack('C1').page.messages.length}</Text>"
    assert.deepEqual(await warned(panel([], body, own)), [])
  })
})

describe('theBlocks', () => {
  const drawing = (element: string, before = '') =>
    panel(['SourceLink', 'DiscussButton'], `  return ${element}`, before)
  const slack = '<SourceLink label="Open" slack={{ channel: "C0123ABCD", ts: "1.2" }} />'
  const page = '<SourceLink label="Open" href="https://example.com" />'

  test.each([
    ['SourceLink with href', page, 'open-links', 'slack-read'],
    ['SourceLink with slack', slack, 'slack-read', 'open-links'],
    ['DiscussButton', '<DiscussButton title="Fix it" />', 'discuss', 'notify'],
  ])('%s', async (_, element, needs, other) => {
    const code = drawing(element)
    assert.deepEqual(await warned(code, [other]), [`src/module.tsx:3:11 ${needs}`])
    assert.deepEqual(await warned(code, [needs]), [])
    assert.deepEqual(await warned(code, [`${needs}?`]), [])
  })

  test('bothLinksWithBothPermissions', async () => {
    const code = drawing(`<>${page}${slack}</>`)
    assert.deepEqual(await warned(code, ['open-links', 'slack-read']), [])
    assert.equal((await warned(code)).length, 2)
  })

  test('aLinkWhoseHrefIsAlwaysAString', async () => {
    const before = "const pages = [{ url: 'https://example.com' }]\n"
    const code = drawing('<>{pages.map(p => <SourceLink label="a" href={p.url} />)}</>', before)
    assert.deepEqual(await warned(code), ['src/module.tsx:4:29 open-links'])
  })

  test('aPropThatMayNotBeGivenSaysNothing', async () => {
    const before = 'declare const link: any\n'
    assert.deepEqual(await warned(drawing('<SourceLink label="a" href={link} />', before)), [])
    const none = slack.replace('/>', 'href={undefined} />')
    assert.deepEqual(await warned(drawing(none)), ['src/module.tsx:3:11 slack-read'])
  })

  test('aSpreadSaysNothing', async () => {
    const before = "const link = { label: 'Open', href: 'https://example.com' } as const\n"
    assert.deepEqual(await warned(drawing('<SourceLink {...link} />', before)), [])
  })

  test('itsWordsNameTheBlock', async () => {
    const root = linkedModule(t, { files: { 'src/module.tsx': drawing(page) } })
    const [found] = (await checked(root)).filter(isMissing)
    assert.equal(found?.message, "This module uses SourceLink but doesn't request open-links.")
    const { block, prop, operation } = found
    assert.deepEqual([block, prop, operation], ['SourceLink', 'href', undefined])
  })
})

// Every call the catalogue has and every hook, each used once in a module that asks for nothing,
// against what inspect says the same module lacks.
test('inspectAndTheWarningAgreeOnEveryCallAndHook', async () => {
  const knowledge = shippedKnowledge()
  const names = [...Object.keys(catalogue.calls), ...Object.keys(hookCalls)]
  const uses = names.map(name => `;(sdk.${name} as unknown as () => void)()`)
  const code = `import * as sdk from '${sdk}'\n${uses.join('\n')}\n`
  const root = linkedModule(t, { files: { 'src/module.tsx': code } })
  const found = (await checked(root)).filter(isMissing)
  const lacking = names.map(name => {
    const { outcome, fields } = answer({ form: 'entry', name, full: false }, knowledge, root)
    const called = (fields.calls ?? [fields]) as { permission?: { id: string } }[]
    const ids = called.flatMap(({ permission }) => (permission === undefined ? [] : permission.id))
    assert.equal(outcome === 'permission-missing', ids.length > 0, name)
    return [name, [...new Set(ids)]]
  })
  const warnings = names.map((name, index) => [
    name,
    found.filter(({ line }) => line === index + 2).map(({ permission }) => permission),
  ])
  assert.deepEqual(warnings, lacking)
  assert.ok(found.length > 10, `only ${found.length}`)
})

describe('whatItNeverDoes', () => {
  const run = (root: string, ...args: string[]) =>
    spawnSync(process.execPath, [join(framework, 'src', 'cli.ts'), ...args], {
      cwd: root,
      encoding: 'utf8',
    })
  const files = { 'src/module.tsx': slackPanel }
  // Without the baselines, so that asking for slack-read is what would raise Slack's minimum, and
  // Eir has something to raise.
  const capabilities = frameworkCatalogue.capabilities.map(each => ({ ...each, baseline: 0 }))
  const older = { ...frameworkCatalogue, capabilities }

  test('failABuild', () => {
    const root = linkedModule(t, { files })
    const built = run(root, 'build', '--json')
    assert.equal(built.status, 0, built.stderr + built.stdout)
    const { outcome, diagnostics } = JSON.parse(built.stdout)
    assert.equal(outcome, 'built')
    assert.deepEqual(
      diagnostics.map((each: { code: string; blocks: boolean }) => [each.code, each.blocks]),
      [['BF-CAP-007', false]],
    )
    assert.ok(existsSync(join(root, 'dist', 'module.js')))
    assert.match(run(root, 'build').stderr, /BF-CAP-007: This module uses Slack history/)
  })

  // The check reads a file outside the module's view here, which hides whatever else it found and
  // stops the build. The warning quotes nothing from any file, so it mustn't bring that about.
  test('failABuildThatReadATypeFromOutsideTheModule', () => {
    const elsewhere = tempModule(t, {
      'package.json': '{ "name": "hidden", "types": "index.d.ts" }',
      'index.d.ts': 'export type Hidden = string\n',
    })
    const code = `import type { Hidden } from 'hidden'\n${slackPanel}export type Mine = Hidden\n`
    const root = linkedModule(t, { files: { 'src/module.tsx': code } })
    symlinkSync(elsewhere, join(root, 'node_modules', 'hidden'))
    const built = run(root, 'build', '--json')
    assert.equal(built.status, 0, built.stdout)
    const { diagnostics } = JSON.parse(built.stdout)
    assert.deepEqual(
      diagnostics.map((each: { code: string }) => each.code),
      ['BF-CAP-007'],
    )
  })

  // A plan's id hashes the fingerprint, the catalogue and the SDK's binding, so what the warning
  // reads can't be on any of them, or a plan from yesterday would be out of date.
  test.each([
    { asks: 'everything it needs', permissions: ['slack-read'], warnings: 0 },
    { asks: 'nothing', permissions: [], warnings: 1 },
  ])('changeAnyOtherAnswerForAModuleThatAsksFor$asks', async ({ permissions, warnings }) => {
    const root = linkedModule(t, { permissions, files })
    const { access, ...before } = againstFramework
    const check = async (options: typeof before & { access?: typeof access }) => {
      const compiler = new ModuleCompiler(options)
      onTestFinished(() => compiler.close())
      return compiler.check({ root }, { fingerprint: true })
    }
    const without = await check(before)
    const { diagnostics, ...rest } = await check(againstFramework)
    assert.equal(diagnostics.filter(isMissing).length, warnings)
    assert.deepEqual(
      { ...rest, diagnostics: diagnostics.filter(each => !isMissing(each)) },
      without,
    )
    assert.deepEqual(without.diagnostics, [])
    const fields = (value: object) => Object.keys(value).sort()
    assert.deepEqual(fields(frameworkSdk), ['client', 'clientDeclaration', 'imports', 'specifier'])
    const { operations, permissions: known } = frameworkCatalogue
    // It has later as well, once something is.
    const { later: _, ...catalogued } = frameworkCatalogue
    assert.deepEqual(fields(catalogued), ['capabilities', 'operations', 'permissions', 'releases'])
    const operation = ['capability', 'group', 'introduced', 'member', 'name', 'type']
    for (const each of operations) assert.deepEqual(fields(each), operation)
    for (const each of known) assert.deepEqual(fields(each), ['capability', 'id', 'introduced'])
  })

  test('changeTheManifest', () => {
    const root = linkedModule(t, { files })
    const before = readFileSync(join(root, 'bifrost-module.json'))
    const built = run(root, 'build')
    assert.match(built.stderr, /BF-CAP-007/)
    assert.ok(readFileSync(join(root, 'bifrost-module.json')).equals(before))
    const made = JSON.parse(readFileSync(join(root, 'dist', 'bifrost-module.json'), 'utf8'))
    assert.equal(made.permissions, undefined)
    assert.equal(made.requires, undefined)
  })

  test('raiseAMinimum', async () => {
    const compiler = new ModuleCompiler({ ...againstFramework, catalogue: older })
    onTestFinished(() => compiler.close())
    const minimum = async (permissions: string[]) => {
      const root = linkedModule(t, { permissions, files })
      const { minimums, sources, diagnostics } = await compiler.check({ root })
      return { slack: minimums.slack, source: sources.slack, warns: diagnostics.some(isMissing) }
    }
    assert.deepEqual(await minimum([]), { slack: 0, source: 'baseline', warns: true })
    const asked = { slack: 1, source: 'permission', warns: false }
    assert.deepEqual(await minimum(['slack-read']), asked)
  })

  test('haveEirAskForAPermission', async () => {
    const root = linkedModule(t, { files })
    const request = { remedy: 'raise-minimum', capability: 'slack', revision: 1 } as const
    const planned = await plan({ root }, request, { catalogue: older })
    assert.equal(planned.outcome, 'planned')
    assert.equal((await apply({ root }, request, { catalogue: older })).outcome, 'applied')
    const after = JSON.parse(readFileSync(join(root, 'bifrost-module.json'), 'utf8'))
    assert.equal(after.permissions, undefined)
    assert.deepEqual(after.requires, { slack: 1 })
    // No remedy of Eir's reads the code, so none can act on it.
    const eir = join(framework, 'src', 'eir')
    for (const file of readdirSync(eir)) {
      assert.ok(!readFileSync(join(eir, file), 'utf8').includes('BF-CAP-007'), file)
    }
  })
})
