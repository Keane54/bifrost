// What `bifrost-module inspect project` answers: what the manifest declares and which Bifrost it
// needs, and with --check, whether anything stops a build and the one thing to do next. The check
// is given here, so each kind of result can be tried, and the last tests run the real one through
// the command. pnpm build has to have run. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/inspect-project.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync } from 'node:fs'
import { join } from 'node:path'

import { describe, onTestFinished, test } from 'vitest'

import type { CapabilityDiagnostic, ModuleDiagnostic } from '../src/build/compiler/index.ts'
import { floorOf, provenanceOf } from '../src/build/compiler/requirements.ts'
import { readManifest } from '../src/build/manifest.ts'
import { hintsFor } from '../src/eir/hints.ts'
import { shippedKnowledge } from '../src/reference/knowledge.ts'
import type { Check } from '../src/reference/project.ts'
import { project } from '../src/reference/project.ts'
import { linkedModule } from './linked-module.ts'
import { code, manifest, tempModule } from './temp-module.ts'

const t = { onTestFinished }
const knowledge = shippedKnowledge()
const cli = join(import.meta.dirname, '..', 'lib', 'cli.js')

const wants = (id: string, optional?: true) => ({
  id,
  reason: 'To show what you pick.',
  ...(optional ? { optional } : {}),
})

const module = (fields: Record<string, unknown> = {}) =>
  tempModule(t, { 'bifrost-module.json': JSON.stringify(manifest(fields)) })

// The SDK as it will be once Slack has two more revisions and slack-read came with the first.
const slackNow = knowledge.catalogue.capabilities.find(each => each.name === 'slack')?.baseline ?? 0
const slackNext = slackNow + 1
const later = {
  ...knowledge,
  catalogue: {
    ...knowledge.catalogue,
    capabilities: knowledge.catalogue.capabilities.map(each =>
      each.name === 'slack' ? { ...each, latest: slackNext + 1 } : each,
    ),
    permissions: knowledge.catalogue.permissions.map(each =>
      each.id === 'slack-read' ? { ...each, introduced: slackNext } : each,
    ),
  },
}

async function ask(root: string, check?: Check, from = knowledge) {
  const given = await project(root, from, { hintsFor, check })
  // biome-ignore lint/suspicious/noExplicitAny: a test reads whatever the document holds
  const json = JSON.parse(JSON.stringify(given.fields)) as any
  assert.ok(!/[^\n -~]/.test(given.text), 'the text is ASCII')
  assert.equal(json.outcome, given.outcome)
  return { ...given, json }
}

const finds =
  (...diagnostics: ModuleDiagnostic[]): Check =>
  async root => {
    const read = readManifest(root)
    const facts = provenanceOf(read, floorOf(read, knowledge.catalogue))
    return { ...facts, diagnostics, findings: [] }
  }

describe('theManifestAlone', () => {
  test('saysWhenTheEditorIsOutOfStep', async () => {
    const file = 'src/requires.d.ts'
    const hint = { hint: 'editor-types', capability: 'ui', file, revision: 2 }
    const given = await project(module(), knowledge, { hintsFor: () => [hint] })
    const says =
      "Editor src/requires.d.ts doesn't match bifrost-module.json, so your editor and pnpm " +
      'typecheck may be wrong. Run bifrost-module fix --require ui@2 --apply.'
    assert.ok(given.text.replace(/\s+/g, ' ').includes(says), given.text)
  })

  test('saysWhatItDeclaresAndThatTheCodeWasNotRead', async () => {
    const permissions = [wants('slack-read'), wants('notify', true)]
    const { outcome, code, json, text } = await ask(module({ permissions }))
    assert.deepEqual([outcome, code], ['manifest-read', 0])
    assert.deepEqual(json.module, { id: 'demo-module', name: 'Demo module', version: '1.2.0' })
    assert.deepEqual(json.panels, ['main'])
    assert.deepEqual(json.permissions, [
      { id: 'slack-read', capability: 'slack' },
      { id: 'notify', capability: 'notify', optional: true },
    ])
    assert.equal(json.codeChecked, false)
    assert.deepEqual(json.next.commands, ['bifrost-module inspect project --check'])
    assert.equal(
      text,
      [
        'demo-module 1.2.0  Demo module',
        '',
        'Panels       main',
        'Permissions  slack-read',
        '             notify, optional',
        'Runs on      every Bifrost that runs modules',
        '',
        "This only read bifrost-module.json, not the module's code. To check that too:",
        'bifrost-module inspect project --check',
      ].join('\n'),
    )
  })

  test('saysWhichBifrostItNeedsAndWhatSetThat', async () => {
    const root = module({
      permissions: [wants('slack-read'), wants('notify', true)],
      requires: { slack: 1, storage: 1 },
    })
    const { json, text } = await ask(root, undefined, later)
    assert.deepEqual(json.minimums.slack, {
      revision: slackNext,
      source: 'permission',
      permission: 'slack-read',
    })
    assert.deepEqual(json.minimums.notify, { revision: 1, source: 'baseline' })
    assert.deepEqual(
      json.hints.map((each: { hint: string; capability: string }) => [each.hint, each.capability]),
      [
        ['permission-minimum', 'slack'],
        ['redundant-requires', 'slack'],
        ['redundant-requires', 'storage'],
      ],
    )
    assert.match(text, new RegExp(`^Runs on {6}Slack ${slackNext} or later, from slack-read$`, 'm'))
    assert.match(
      text,
      new RegExp(
        `^Can go {7}slack in requires, as slack-read already needs Slack ${slackNext}$`,
        'm',
      ),
    )
    assert.match(text, /^ +storage in requires, as every Bifrost that runs modules has Storage 1$/m)
    const required = await ask(module({ requires: { slack: slackNext + 1 } }), undefined, later)
    assert.match(
      required.text,
      new RegExp(`^Runs on {6}Slack ${slackNext + 1} or later, from requires$`, 'm'),
    )
  })

  test('aRequirementTheSDKCannotMeetIsWrongAlready', async () => {
    const { outcome, code, json, report, text } = await ask(module({ requires: { slack: 9 } }))
    assert.deepEqual([outcome, code], ['blocked', 1])
    assert.equal(report.diagnostics?.[0]?.code, 'BF-CAP-002')
    assert.equal(json.next.code, 'BF-CAP-002')
    assert.match(text, /^bifrost-module\.json - BF-CAP-002: /m)
    assert.match(text, /This only read bifrost-module\.json/)
  })

  test('noManifestAndOneBifrostRefusesSaySo', async () => {
    const none = await ask(join(module(), 'src'))
    assert.deepEqual([none.outcome, none.code], ['no-module', 1])
    assert.match(none.text, /^There's no bifrost-module\.json in this folder\./)
    const never: Check = () => assert.fail('nothing to check')
    const refused = await ask(module({ panels: [] }), never)
    assert.deepEqual([refused.outcome, refused.code], ['manifest-refused', 1])
    assert.equal(refused.report.findings?.[0]?.file, 'bifrost-module.json')
    assert.match(refused.text, /panels/)
  })
})

const unguarded: CapabilityDiagnostic = {
  code: 'BF-CAP-001',
  file: 'src/module.tsx',
  line: 3,
  column: 5,
  operation: 'slack.search',
  capability: 'slack',
  call: 'bifrost.slack.search',
  minimum: 1,
  introduced: 3,
  source: 'baseline',
  manifest: 'bifrost-module.json',
  fixes: ['guard', 'raise-minimum'],
}
const wrongType: ModuleDiagnostic = {
  code: 'TS2322',
  category: 'error',
  file: 'src/a.tsx',
  line: 1,
  column: 1,
  message: "Type 'string' is not assignable to type 'number'.",
}
const warning: ModuleDiagnostic = {
  code: 'BF-CAP-005',
  category: 'warning',
  file: 'src/a.d.ts',
  line: 1,
  column: null,
  message: 'Adds APIs.',
}
const setting: ModuleDiagnostic = {
  code: 'BF-CAP-003',
  file: 'tsconfig.json',
  line: null,
  column: null,
  setting: 'strictNullChecks',
}

describe('theCheckGivesOneThingToDoNext', () => {
  test('aCallThatNeedsATestHasBothWaysIn', async () => {
    const { outcome, code, json, text } = await ask(module(), finds(unguarded))
    assert.deepEqual([outcome, code, json.codeChecked], ['blocked', 1, true])
    const { why, commands, ...at } = json.next
    assert.deepEqual(at, { code: 'BF-CAP-001', file: 'src/module.tsx', line: 3, column: 5 })
    assert.deepEqual(commands, [
      'bifrost-module inspect bifrost.slack.search',
      'bifrost-module inspect BF-CAP-001',
      'bifrost-module fix --require slack@3 --dry-run',
    ])
    assert.match(why, /stops the module on an older Bifrost, so ask the user first/)
    assert.match(text, /^1 problem stops the build\.$/m)
    assert.match(text, /^src\/module\.tsx:3:5 - BF-CAP-001: slack\.search requires Slack 3\./m)
    assert.match(text, /^ {2}See bifrost-module inspect bifrost\.slack\.search$/m)
    assert.match(text, /^More about it: bifrost-module inspect BF-CAP-001$/m)
    assert.doesNotMatch(text, /build --json/)
  })

  test('aSettingComesBeforeWhatItCouldHaveCausedAndTheRestIsLeftToTheBuild', async () => {
    const found = finds(wrongType, unguarded, warning, setting)
    const { json, report, text } = await ask(module(), found)
    assert.equal(json.next.code, 'BF-CAP-003')
    assert.equal(report.diagnostics?.length, 4)
    assert.match(text, /^3 problems stop the build, and there's 1 warning\. Start with this one:$/m)
    assert.doesNotMatch(text, /TS2322|BF-CAP-001|BF-CAP-005/)
    assert.match(text, /bifrost-module build --json/)
  })

  test('typeScriptsOwnCodeHasNothingToLookUp', async () => {
    const { json } = await ask(module(), finds(wrongType))
    assert.deepEqual(json.next.commands, [])
  })

  test('aCleanCheckSendsYouToTheBuildAndSaysWhatItCannotSee', async () => {
    const { outcome, code, json, text } = await ask(module(), finds())
    assert.deepEqual([outcome, code], ['checked', 0])
    assert.deepEqual(json.next.commands, ['bifrost-module build --json'])
    assert.match(text, /^Nothing in the manifest or the types stops the build\./m)
    const unseen = text.replace(/\s+/g, ' ')
    assert.match(unseen, /The check warns about a permission your code needs and doesn't ask for/)
    assert.match(unseen, /It can't follow a call you hand to a function of your own/)
    assert.doesNotMatch(unseen, /Neither/)
  })

  test('aWarningIsShownWithACleanCheck', async () => {
    const one = await ask(module(), finds(warning))
    assert.deepEqual([one.outcome, one.code], ['checked', 0])
    assert.match(one.text, /there's 1 warning:\n\nsrc\/a\.d\.ts:1 - BF-CAP-005: Adds APIs\./)
    assert.deepEqual(one.json.next.commands, ['bifrost-module build --json'])
    const two = await ask(module(), finds(warning, warning))
    assert.match(two.text, /there are 2 warnings\. The first is:\n\nsrc\/a\.d\.ts:1/)
  })
})

describe('theCommandRunsTheRealCheck', () => {
  const run = (root: string, ...args: string[]) =>
    spawnSync(process.execPath, [cli, 'inspect', 'project', ...args], {
      cwd: root,
      encoding: 'utf8',
      timeout: 60_000,
    })

  test('andWritesNothing', () => {
    const root = tempModule(t)
    const { status, stdout, stderr } = run(root, '--check', '--json')
    assert.equal(status, 0, stderr)
    const document = JSON.parse(stdout)
    assert.deepEqual([document.outcome, document.diagnostics], ['checked', []])
    assert.equal(existsSync(join(root, 'dist')), false)
  })

  test('andSaysWhatTheCodeUsesAndAsksForNothingItself', () => {
    const root = linkedModule(t, {
      permissions: ['llm-jobs'],
      files: {
        'src/module.tsx': [
          'import { bifrost, Card, Panels, render, Text, useSlack } from',
          "  '@bifrost-modules/module-framework'",
          'function Main() {',
          "  const { page } = useSlack('C0123ABCD')",
          '  return <Card><Text>{page?.messages.length ?? 0}</Text><Text>two</Text></Card>',
          '}',
          "void bifrost.storage.get('kept')",
          'render(<Panels panels={{ main: () => <Main /> }} />)',
          '',
        ].join('\n'),
      },
    })
    const document = JSON.parse(run(root, '--check', '--json').stdout)
    assert.equal(document.outcome, 'checked')
    assert.deepEqual(document.uses, {
      calls: ['bifrost.storage.get'],
      hooks: ['useSlack'],
      blocks: ['Card', 'Text'],
      note: 'These are the ones the check could see, so there may be more.',
    })
    assert.deepEqual(
      document.diagnostics.map((each: { code: string }) => each.code),
      ['BF-CAP-007'],
    )
    const { stdout, status } = run(root, '--check')
    assert.equal(status, 0)
    assert.match(stdout, /^Uses {9}bifrost\.storage\.get\n {13}useSlack\n {13}Card and Text$/m)
    assert.match(stdout, /the ones the check could see, so there may be more/)
    assert.match(
      stdout,
      /BF-CAP-007: This module uses Slack history but doesn't request slack-read/,
    )
    // Without a check nothing has read the code, so there's nothing to say about it.
    assert.equal(JSON.parse(run(root, '--json').stdout).uses, undefined)
  })

  test('andAnErrorExits1WithEverythingInTheJSON', () => {
    const root = tempModule(t, { 'src/module.tsx': `${code}const n: number = 'a'\nn.b\n` })
    const { status, stdout, stderr } = run(root, '--check', '--json')
    assert.equal(status, 1, stderr)
    const document = JSON.parse(stdout)
    assert.equal(document.outcome, 'blocked')
    assert.deepEqual(
      document.diagnostics.map((each: { code: string; blocks: boolean }) => [
        each.code,
        each.blocks,
      ]),
      [
        ['TS2322', true],
        ['TS2339', true],
      ],
    )
    assert.equal(run(root).status, 0)
  })

  test('andShowsNothingOfAFileOutsideTheModule', () => {
    const outside = tempModule(t, { 'src/other.ts': "export const secret: number = 'hidden'\n" })
    const from = join(outside, 'src', 'other.ts')
    const root = tempModule(t, {
      'src/module.tsx': `import { secret } from ${JSON.stringify(from)}\n${code}secret.b\n`,
    })
    const { status, stdout } = run(root, '--check', '--json')
    assert.equal(status, 1)
    assert.deepEqual(
      JSON.parse(stdout).diagnostics.map((each: { code: string }) => each.code),
      ['BF-INP-001'],
    )
    assert.doesNotMatch(stdout, /'hidden'|Property 'b'/)
  })
})
