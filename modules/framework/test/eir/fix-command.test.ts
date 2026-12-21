// bifrost-module fix as Node runs it, against the framework's own catalogue, where every
// capability's newest revision is its baseline's, so a raise is either guaranteed already or more
// than this SDK supports: what it prints and where, the JSON, and the exit codes for each, the
// usages it doesn't take included. The plans and applies themselves are Eir's tests, on a catalogue
// with room to raise. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/eir/fix-command.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { readdirSync, readFileSync, statSync } from 'node:fs'
import { join } from 'node:path'

import { onTestFinished, test } from 'vitest'

import { ManifestError } from '../../src/build/manifest.ts'
import { typeDiagnosticsHidden } from '../../src/format.ts'
import { manifest, tempModule, usageLine } from '../temp-module.ts'

const cli = join(import.meta.dirname, '..', '..', 'src', 'cli.ts')
const t = { onTestFinished }
const planId = 'a'.repeat(64)

function command(root: string, ...args: string[]) {
  const done = spawnSync(process.execPath, [cli, ...args], { cwd: root, encoding: 'utf8' })
  return { status: done.status, stdout: done.stdout, stderr: done.stderr }
}

// A file's bytes, or nothing for a folder.
const contentsOf = (path: string) => (statSync(path).isFile() ? readFileSync(path) : null)

const json = (root: string, ...args: string[]) => {
  const done = command(root, ...args, '--json')
  return { status: done.status, document: JSON.parse(done.stdout), stderr: done.stderr }
}

const guaranteed = {
  outcome: 'unchanged',
  request: { remedy: 'raise-minimum', capability: 'slack', revision: 1 },
  hints: [],
  reason: 'guaranteed',
  capability: 'slack',
  revision: 1,
  minimum: 1,
  source: 'baseline',
}

// A revision the module already has changes nothing, so it prints nothing and exits 0, a dry run
// or an apply, with a plan's id or without one.
test.each([
  { how: 'a dry run', args: ['--dry-run'] },
  { how: 'an apply', args: ['--apply'] },
  { how: 'an apply with a plan', args: ['--apply', '--plan', planId] },
])('$how of a revision the module has prints nothing and exits 0', ({ args }) => {
  const root = tempModule(t)
  const manifest = readFileSync(join(root, 'bifrost-module.json'), 'utf8')
  assert.deepEqual(command(root, 'fix', '--require', 'slack@1', ...args), {
    status: 0,
    stdout: '',
    stderr: '',
  })
  assert.deepEqual(json(root, 'fix', '--require', 'slack@1', ...args), {
    status: 0,
    document: { schemaVersion: 1, ...guaranteed, diagnostics: [] },
    stderr: '',
  })
  assert.equal(readFileSync(join(root, 'bifrost-module.json'), 'utf8'), manifest)
})

// More than this SDK supports, or a capability it doesn't know, is refused with the preview's
// BF-CAP-002 and exits 1, and an apply writes nothing.
test.each([
  {
    how: 'a revision above the newest',
    require: 'slack@2',
    line:
      'bifrost-module.json - BF-CAP-002: ' +
      'requires.slack exceeds SDK support (2 requested, 1 supported).',
  },
  {
    how: "a capability this SDK doesn't know",
    require: 'teams@1',
    line:
      "bifrost-module.json - BF-CAP-002: requires.teams isn't a capability. " +
      'Known: storage, notify, bifrost-data, jobs, discuss, slack, links.',
  },
])('$how is refused with BF-CAP-002 and exits 1', ({ require, line }) => {
  const root = tempModule(t)
  const manifest = readFileSync(join(root, 'bifrost-module.json'), 'utf8')
  for (const how of ['--dry-run', '--apply']) {
    assert.deepEqual(command(root, 'fix', '--require', require, how), {
      status: 1,
      stdout: '',
      stderr: `${line}\n`,
    })
    const done = json(root, 'fix', '--require', require, how)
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
  const root = tempModule(t, {
    'bifrost-module.json': `${JSON.stringify(manifest({ requires: { slack: 2 } }), null, 2)}\n`,
  })
  const before = readFileSync(join(root, 'bifrost-module.json'), 'utf8')
  const line =
    'bifrost-module.json - BF-CAP-002: ' +
    'requires.slack exceeds SDK support (2 requested, 1 supported).'
  for (const how of ['--dry-run', '--apply']) {
    assert.deepEqual(command(root, 'fix', '--require', 'slack@2', how), {
      status: 1,
      stdout: '',
      stderr: `${line}\n`,
    })
    const done = json(root, 'fix', '--require', 'slack@2', how)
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
// node_modules that no package there names, is refused before anything's written, so an apply
// says nothing of a change it didn't make, in text or JSON, and every file keeps its bytes.
test('anApplyRefusedBeforeTheWriteSaysNothingOfUpdatingAndWritesNothing', () => {
  const root = tempModule(t, {
    'node_modules/stray/types.d.ts': 'declare const stray: NoSuchType\n',
    'src/stray.ts': '/// <reference path="../node_modules/stray/types.d.ts" />\nexport {}\n',
  })
  const files = readdirSync(root, { recursive: true }).map(String).sort()
  const bytes = () => files.map(file => [file, contentsOf(join(root, file))])
  const before = bytes()
  const line = `node_modules/stray/types.d.ts - BF-INP-001: ${typeDiagnosticsHidden}\n`
  assert.deepEqual(command(root, 'fix', '--require', 'slack@1', '--apply'), {
    status: 1,
    stdout: '',
    stderr: line,
  })
  const done = json(root, 'fix', '--require', 'slack@1', '--apply')
  assert.equal(done.status, 1)
  assert.deepEqual(
    [done.document.outcome, done.document.refusal, 'verified' in done.document],
    ['refused', 'outside-dependencies', false],
  )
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
        diagnostics: [{ file: 'bifrost-module.json', message, refusal: 'badRequiresRevision' }],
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
    document: { schemaVersion: 1, outcome: 'usage', diagnostics: [{ message: usage }] },
    stderr: `${usage}\n`,
  })
})
