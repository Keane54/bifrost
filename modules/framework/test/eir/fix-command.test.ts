// bifrost-module fix as Node runs it, against the framework's own catalogue, with raises that are
// either in its baseline already or more than this SDK supports: what it prints and where, the
// JSON, and the exit codes for each, the usages it doesn't take included. A hook Node loads first
// puts the compiler fixture's catalogue in its place for the cases that need a raise to plan: a
// raise refused before the write, an apply it couldn't verify and a stale plan's new one. The rest
// of the plans and applies are Eir's tests, on that catalogue. Vitest runs this file as it is: pnpm
// exec vitest run framework/test/eir/fix-command.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { pathToFileURL } from 'node:url'

import { onTestFinished, test } from 'vitest'

import { ManifestError } from '../../src/build/manifest.ts'
import { catalogue } from '../../src/client/generated/catalogue.ts'
import { typeDiagnosticsHidden, updatedUnverified } from '../../src/format.ts'
import { project, tree } from '../module-compiler-fixture.ts'
import { manifest, refusedOutside, see, stops, tempModule, usageLine } from '../temp-module.ts'

const cli = join(import.meta.dirname, '..', '..', 'src', 'cli.ts')
const t = { onTestFinished }
const planId = 'a'.repeat(64)

function command(root: string, ...args: string[]) {
  return commandWith([], root, ...args)
}

// The command with options for Node itself first, such as an --import.
function commandWith(node: readonly string[], root: string, ...args: string[]) {
  const done = spawnSync(process.execPath, [...node, cli, ...args], {
    cwd: root,
    encoding: 'utf8',
    timeout: 60_000,
  })
  return { status: done.status, stdout: done.stdout, stderr: done.stderr }
}

// A file's bytes, or nothing for a folder.
const contentsOf = (path: string) => (statSync(path).isFile() ? readFileSync(path) : null)

const json = (root: string, ...args: string[]) => {
  const done = command(root, ...args, '--json')
  return { status: done.status, document: JSON.parse(done.stdout), stderr: done.stderr }
}

const baseline = catalogue.baselines['1'].slack
const already = `Every Bifrost that runs modules has Slack ${baseline}.`
const guaranteed = {
  outcome: 'unchanged',
  message: already,
  request: { remedy: 'raise-minimum', capability: 'slack', revision: 1 },
  hints: [],
  reason: 'guaranteed',
  capability: 'slack',
  revision: 1,
  minimum: baseline,
  source: 'baseline',
}

// A revision the module already has changes nothing, so it says so and exits 0, a dry run or an
// apply, with a plan's id or without one.
test.each([
  { how: 'a dry run', args: ['--dry-run'] },
  { how: 'an apply', args: ['--apply'] },
  { how: 'an apply with a plan', args: ['--apply', '--plan', planId] },
])('$how of a revision the module has says so and exits 0', ({ args }) => {
  const root = tempModule(t)
  const manifest = readFileSync(join(root, 'bifrost-module.json'), 'utf8')
  assert.deepEqual(command(root, 'fix', '--require', 'slack@1', ...args), {
    status: 0,
    stdout: `${already}\n`,
    stderr: '',
  })
  assert.deepEqual(json(root, 'fix', '--require', 'slack@1', ...args), {
    status: 0,
    document: { schemaVersion: 1, ...guaranteed, diagnostics: [] },
    stderr: '',
  })
  assert.equal(readFileSync(join(root, 'bifrost-module.json'), 'utf8'), manifest)
})

// The Slack revision after the newest this SDK has.
const newest = catalogue.capabilities.slack.revision
const tooNew = newest + 1
const tooNewLine =
  'bifrost-module.json - BF-CAP-002: ' +
  `requires.slack exceeds SDK support (${tooNew} requested, ${newest} supported).\n` +
  see('BF-CAP-002')

const tooNewWhy =
  `This framework doesn't have slack@${tooNew}, as it stops at slack@${newest}. ` +
  'Nothing was written. Update the framework if a newer one has it.'

// More than this SDK supports, or a capability it doesn't know, is refused with the preview's
// BF-CAP-002 and exits 1, and an apply writes nothing.
test.each([
  {
    how: 'a revision above the newest',
    require: `slack@${tooNew}`,
    why: tooNewWhy,
    line: tooNewLine,
  },
  {
    how: "a capability this SDK doesn't know",
    require: 'teams@1',
    why:
      "This framework doesn't know a capability called teams. Nothing was written. " +
      'Ask for one of those BF-CAP-002 lists.',
    line:
      "bifrost-module.json - BF-CAP-002: requires.teams isn't a capability. " +
      `Known: ${Object.keys(catalogue.capabilities).join(', ')}.\n${see('BF-CAP-002')}`,
  },
])('$how is refused with BF-CAP-002 and exits 1', ({ require, why, line }) => {
  const root = tempModule(t)
  const manifest = readFileSync(join(root, 'bifrost-module.json'), 'utf8')
  for (const how of ['--dry-run', '--apply']) {
    assert.deepEqual(command(root, 'fix', '--require', require, how), {
      status: 1,
      stdout: '',
      stderr: `${why}\n${line}\n`,
    })
    const done = json(root, 'fix', '--require', require, how)
    assert.equal(done.document.message, why)
    assert.equal(done.status, 1)
    assert.equal(done.document.outcome, 'refused')
    assert.equal(done.document.refusal, 'unsupported')
    assert.deepEqual(
      done.document.diagnostics.map((each: { code: string }) => each.code),
      ['BF-CAP-002'],
    )
  }
  assert.equal(readFileSync(join(root, 'bifrost-module.json'), 'utf8'), manifest)
})

// A revision this SDK can't meet is refused with BF-CAP-002 when the module already requires it
// too, never called guaranteed, and an apply writes nothing.
test('aRevisionTheModuleRequiresButThisSdkCantMeetIsRefused', () => {
  const requiring = JSON.stringify(manifest({ requires: { slack: tooNew } }), null, 2)
  const root = tempModule(t, { 'bifrost-module.json': `${requiring}\n` })
  const before = readFileSync(join(root, 'bifrost-module.json'), 'utf8')
  for (const how of ['--dry-run', '--apply']) {
    assert.deepEqual(command(root, 'fix', '--require', `slack@${tooNew}`, how), {
      status: 1,
      stdout: '',
      stderr: `${tooNewWhy}\n${tooNewLine}\n`,
    })
    const done = json(root, 'fix', '--require', `slack@${tooNew}`, how)
    assert.equal(done.document.message, tooNewWhy)
    assert.equal(done.status, 1)
    assert.equal(done.document.outcome, 'refused')
    assert.equal(done.document.refusal, 'unsupported')
    assert.deepEqual(
      done.document.diagnostics.map((each: { code: string }) => each.code),
      ['BF-CAP-002'],
    )
  }
  assert.equal(readFileSync(join(root, 'bifrost-module.json'), 'utf8'), before)
})

// A module whose check read a file outside it and its declared dependencies, here a stray file in
// node_modules that no package there names, is refused before anything's written, so an apply says
// nothing of a change it didn't make, in text or JSON, and every file keeps its bytes. This holds
// the unchanged path, as every Bifrost has Slack 1 already, and
// aPlannedRaiseIsRefusedBeforeTheWriteWhenItsPreviewCantBeShown holds the planned one.
test('anApplyRefusedBeforeTheWriteSaysNothingOfUpdatingAndWritesNothing', () => {
  const root = tempModule(t, {
    'node_modules/stray/types.d.ts': 'declare const stray: NoSuchType\n',
    'src/stray.ts': '/// <reference path="../node_modules/stray/types.d.ts" />\nexport {}\n',
  })
  const files = readdirSync(root, { recursive: true }).map(String).sort()
  const bytes = () => files.map(file => [file, contentsOf(join(root, file))])
  const before = bytes()
  const why =
    'The check read node_modules/stray/types.d.ts, outside the module and its declared ' +
    "dependencies, so fix can't vouch for this change. Nothing was written. " +
    'Add stray to package.json, then run the command again.'
  const line = `${refusedOutside('node_modules/stray/types.d.ts', typeDiagnosticsHidden)}\n`
  assert.deepEqual(command(root, 'fix', '--require', 'slack@1', '--apply'), {
    status: 1,
    stdout: '',
    stderr: `${why}\n${line}`,
  })
  const done = json(root, 'fix', '--require', 'slack@1', '--apply')
  assert.equal(done.status, 1)
  assert.deepEqual(
    [done.document.outcome, done.document.refusal, done.document.message],
    ['refused', 'outside-dependencies', why],
  )
  assert.equal('verified' in done.document, false)
  assert.deepEqual(bytes(), before)
})

// A revision outside the range Bifrost takes, above any it takes or 0, is the manifest check's own
// refusal, in its own words, for a dry run and an apply alike.
test.each([
  { how: 'above any Bifrost takes', require: 'slack@10000' },
  { how: '0', require: 'slack@0' },
])('a revision $how is the manifest checks refusal', ({ require }) => {
  const root = tempModule(t)
  const before = readFileSync(join(root, 'bifrost-module.json'), 'utf8')
  const { message } = new ManifestError('badRequiresRevision', 'requires.slack')
  for (const how of ['--dry-run', '--apply']) {
    assert.deepEqual(command(root, 'fix', '--require', require, how), {
      status: 1,
      stdout: '',
      stderr: `${message}\n`,
    })
    assert.deepEqual(json(root, 'fix', '--require', require, how), {
      status: 1,
      document: {
        schemaVersion: 1,
        outcome: 'refused',
        diagnostics: [
          { file: 'bifrost-module.json', message, refusal: 'badRequiresRevision', ...stops },
        ],
      },
      stderr: '',
    })
  }
  assert.equal(readFileSync(join(root, 'bifrost-module.json'), 'utf8'), before)
})

test.each([
  { wrong: 'no request', args: ['fix', '--dry-run'] },
  { wrong: 'neither a dry run nor an apply', args: ['fix', '--require', 'slack@3'] },
  {
    wrong: 'both a dry run and an apply',
    args: ['fix', '--require', 'slack@3', '--dry-run', '--apply'],
  },
  { wrong: 'a request with no revision', args: ['fix', '--require', 'slack', '--dry-run'] },
  {
    wrong: 'a revision that isnt a number',
    args: ['fix', '--require', 'slack@three', '--dry-run'],
  },
  {
    wrong: 'a plan with a dry run',
    args: ['fix', '--require', 'slack@3', '--dry-run', '--plan', planId],
  },
  {
    wrong: 'a plan that isnt an id',
    args: ['fix', '--require', 'slack@3', '--apply', '--plan', 'x'],
  },
  { wrong: 'a flag twice', args: ['fix', '--require', 'slack@3', '--dry-run', '--dry-run'] },
  { wrong: 'two requests', args: ['fix', '--require', 'a@1', '--require', 'b@2', '--dry-run'] },
  { wrong: 'an argument left over', args: ['fix', '--require', 'slack@3', '--dry-run', 'now'] },
])('fix with $wrong is a usage it doesnt take', ({ args }) => {
  const root = tempModule(t)
  const done = command(root, ...args)
  assert.deepEqual([done.status, done.stdout], [2, ''])
  assert.match(done.stderr, usageLine)
  const usage = done.stderr.trimEnd()
  assert.deepEqual(json(root, ...args), {
    status: 2,
    document: { schemaVersion: 1, outcome: 'usage', diagnostics: [{ message: usage, ...stops }] },
    stderr: `${usage}\n`,
  })
})

// A file of the framework's by its URL, a module Node can load from its text alone, and the
// refusal a check that read the declaration beside the module gives.
const url = (path: string) => pathToFileURL(join(import.meta.dirname, path)).href
const asModule = (text: string) => `data:text/javascript,${encodeURIComponent(text)}`
const outsideFinding = {
  code: 'BF-INP-001',
  file: '../outside.d.ts',
  message: typeDiagnosticsHidden,
}

// A module Node loads first that puts a stand-in for the framework's sdk.ts in front of everything
// but the stand-in itself, which gives the compiler fixture's catalogue and SDK as the framework's,
// so Slack goes up to 3 and the command has a raise to plan. With unverified, the command's own
// judgement goes too, for one that refuses whatever a check found once the raised manifest is on
// disk, as a check after the write that read a file outside would.
function fixtureCatalogue(unverified = false): string[] {
  const [sdk, check] = [url('../../src/build/compiler/sdk.ts'), url('../../src/build/check.ts')]
  const fixture = url('../module-compiler-fixture.ts')
  const sdkStandIn = asModule(`
export { catalogueFrom } from '${sdk}'
export { catalogue as frameworkCatalogue, sdk as frameworkSdk } from '${fixture}'
export const frameworkAccess = undefined
`)
  const checkStandIn = asModule(`
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { inView as judged } from '${check}'
export * from '${check}'
export function inView(folder, run, makeView) {
  const { requires } = JSON.parse(readFileSync(join(folder, 'bifrost-module.json'), 'utf8'))
  if (requires?.slack !== 3) return judged(folder, run, makeView)
  return { diagnostics: [], refusals: [${JSON.stringify(outsideFinding)}] }
}
`)
  const [sdkAt, standInAt, checkAt, judgedAt, cliAt] = [
    sdk,
    sdkStandIn,
    check,
    checkStandIn,
    pathToFileURL(cli).href,
  ].map(each => JSON.stringify(each))
  const hook = asModule(`
import { registerHooks } from 'node:module'
registerHooks({
  resolve(specifier, context, nextResolve) {
    const resolved = nextResolve(specifier, context)
    const from = context.parentURL
    if (resolved.url === ${sdkAt} && from !== ${standInAt}) {
      return { url: ${standInAt}, shortCircuit: true }
    }
    if (${unverified} && resolved.url === ${checkAt} && from === ${cliAt}) {
      return { url: ${judgedAt}, shortCircuit: true }
    }
    return resolved
  },
})
`)
  return ['--import', hook]
}

// The compiler fixture's project, which requires Slack 2 and calls search, from Slack 3, declaring
// the SDK and React it links as a module does, so its own check is in the module's view.
function declared(files: Readonly<Record<string, string>> = {}): string {
  const dependencies = { '@bifrost-modules/module-framework': '0.0.0', react: '0.0.0' }
  const manifest = { name: 'fixture-module', private: true, type: 'module', dependencies }
  return project(t, { files: { ...files, 'package.json': JSON.stringify(manifest) } })
}

// A raise the command plans is refused before anything's written when the preview read a file
// outside the module and its declared dependencies, here a declaration beside the module that one
// of its files refers to: a dry run and an apply exit 1 with only the refusal, in text and in
// JSON, with no plan or change, and every file keeps its bytes.
test('aPlannedRaiseIsRefusedBeforeTheWriteWhenItsPreviewCantBeShown', () => {
  const reference = '/// <reference path="../../outside.d.ts" />\nexport {}\n'
  const root = declared({ 'src/outside.ts': reference })
  writeFileSync(join(root, '..', 'outside.d.ts'), 'declare const outside: NoSuchType\n')
  const folder = tree(dirname(root))
  const hook = fixtureCatalogue()
  const why =
    'The check read ../outside.d.ts, outside the module and its declared dependencies, so fix ' +
    "can't vouch for this change. Nothing was written. Move ../outside.d.ts into the module or " +
    'take out what reads it, then run the command again.'
  for (const how of ['--dry-run', '--apply']) {
    assert.deepEqual(commandWith(hook, root, 'fix', '--require', 'slack@3', how), {
      status: 1,
      stdout: '',
      stderr: `${why}\n${refusedOutside('../outside.d.ts', typeDiagnosticsHidden)}\n`,
    })
    const done = commandWith(hook, root, 'fix', '--require', 'slack@3', how, '--json')
    assert.equal(done.status, 1, done.stderr)
    const document = JSON.parse(done.stdout)
    assert.deepEqual(
      [document.outcome, document.refusal, document.message, document.diagnostics],
      [
        'refused',
        'outside-dependencies',
        why,
        [{ ...outsideFinding, ...stops, reference: 'BF-INP-001' }],
      ],
    )
    assert.equal('planId' in document, false)
    assert.equal('changes' in document, false)
  }
  assert.deepEqual(tree(dirname(root)), folder)
})

// An apply whose check after the write can't be shown has made its change, so it says so, and the
// command still exits 1, in text and in JSON, as refusedBy has it, rather than 0 for an outcome
// that isn't refused.
test('anApplyItCouldntVerifyExits1', () => {
  const hook = fixtureCatalogue(true)
  const text = declared()
  const human = commandWith(hook, text, 'fix', '--require', 'slack@3', '--apply')
  assert.equal(human.status, 1, human.stderr)
  assert.match(human.stdout, /^--- bifrost-module\.json\n/)
  const line = refusedOutside('../outside.d.ts', typeDiagnosticsHidden)
  assert.equal(human.stderr, `${updatedUnverified(['bifrost-module.json'])}\n${line}\n`)
  assert.equal(
    JSON.parse(readFileSync(join(text, 'bifrost-module.json'), 'utf8')).requires.slack,
    3,
  )

  const machine = declared()
  const done = commandWith(hook, machine, 'fix', '--require', 'slack@3', '--apply', '--json')
  assert.equal(done.status, 1, done.stderr)
  const document = JSON.parse(done.stdout)
  assert.deepEqual(
    [document.outcome, document.verified, document.message, document.diagnostics],
    [
      'applied',
      false,
      updatedUnverified(['bifrost-module.json']),
      [{ ...outsideFinding, ...stops, reference: 'BF-INP-001' }],
    ],
  )
})

// An agent whose plan went stale is told the command that gives a new one, so here it runs just
// what the line says, takes the id from its JSON and applies that. The text and the JSON say the
// same.
test('theCommandAStalePlanGivesMakesOneThatApplies', () => {
  const root = declared()
  const hook = fixtureCatalogue()
  const request = ['fix', '--require', 'slack@3']
  const stale = [...request, '--apply', '--plan', planId]
  const human = commandWith(hook, root, ...stale)
  assert.deepEqual([human.status, human.stdout], [1, ''])
  const machine = commandWith(hook, root, ...stale, '--json')
  const document = JSON.parse(machine.stdout)
  assert.deepEqual(
    [machine.status, document.refusal, document.plan, `${document.message}\n`],
    [1, 'stale-plan', planId, human.stderr],
  )
  const [, args = ''] = /Run pnpm exec bifrost-module (.+) for a new one\./.exec(human.stderr) ?? []
  const planned = commandWith(hook, root, ...args.split(' '))
  assert.equal(planned.status, 0, planned.stderr)
  const { outcome, planId: fresh } = JSON.parse(planned.stdout)
  assert.equal(outcome, 'planned')
  const applied = commandWith(hook, root, ...request, '--apply', '--plan', fresh)
  assert.equal(applied.status, 0, applied.stderr)
  const { requires } = JSON.parse(readFileSync(join(root, 'bifrost-module.json'), 'utf8'))
  assert.equal(requires.slack, 3)
})
