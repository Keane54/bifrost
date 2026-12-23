// The inspect command as Node runs it from the built package: its exit codes, one JSON document on
// stdout whatever happens, and the promise that a lookup works offline: with nothing to reach on
// the network it answers without loading TypeScript, Vite or Vitest, running the module's code or
// changing a file. pnpm build has to have run. Vitest runs this file as it is: pnpm exec vitest
// run framework/test/inspect-cli.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  cpSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { describe, onTestFinished, test } from 'vitest'

import { tempModule, usageLine } from './temp-module.ts'

const framework = join(import.meta.dirname, '..')
const built = join(framework, 'lib', 'cli.js')
const t = { onTestFinished }

// Fails the command if it so much as resolves one of the tools, opens a connection, looks a name
// up or loads a file of the module's own.
const guard = (root: string) =>
  `data:text/javascript,${encodeURIComponent(`
import { registerHooks } from 'node:module'
import { Socket } from 'node:net'
import dns from 'node:dns'
const stop = what => { console.error('GUARD ' + what); process.exit(99) }
Socket.prototype.connect = () => stop('network')
dns.lookup = () => stop('network')
globalThis.fetch = () => stop('network')
registerHooks({
  resolve(specifier, context, next) {
    if (/^(?:typescript|vite|vitest|rolldown|esbuild)(?:\\/|$)/.test(specifier)) stop(specifier)
    const resolved = next(specifier, context)
    if (resolved.url.includes(${JSON.stringify(root)})) stop(resolved.url)
    return resolved
  },
})
`)}`

function run(root: string, args: readonly string[], cli = built) {
  const done = spawnSync(process.execPath, ['--import', guard(root), cli, 'inspect', ...args], {
    cwd: root,
    encoding: 'utf8',
    timeout: 60_000,
  })
  return { status: done.status, stdout: done.stdout, stderr: done.stderr }
}

function hashes(root: string): Record<string, string> {
  const files = readdirSync(root, { recursive: true, encoding: 'utf8' }).sort()
  return Object.fromEntries(
    files.map(file => {
      const path = join(root, file)
      const { mtimeMs } = statSync(path)
      const is = statSync(path).isDirectory() ? '' : readFileSync(path)
      return [file, `${mtimeMs} ${createHash('sha256').update(is).digest('hex')}`]
    }),
  )
}

const throws = "throw new Error('the module ran')\n"

const cases: readonly { args: string[]; status: number; outcome: string }[] = [
  { args: [], status: 0, outcome: 'listed' },
  { args: ['bifrost.notify'], status: 0, outcome: 'permission-missing' },
  { args: ['useStorage', '--full'], status: 0, outcome: 'found' },
  { args: ['find', 'save', 'settings'], status: 0, outcome: 'matched' },
  { args: ['list', 'blocks'], status: 0, outcome: 'listed' },
  { args: ['recipe'], status: 0, outcome: 'listed' },
  { args: ['slack.search'], status: 1, outcome: 'unsupported' },
  { args: ['fetch'], status: 1, outcome: 'unavailable' },
  { args: ['Math.sumPrecise'], status: 1, outcome: 'needs-newer-macos' },
  { args: ['slack.react'], status: 1, outcome: 'not-in-sdk' },
  { args: ['notify'], status: 1, outcome: 'ambiguous' },
  { args: ['TS2304'], status: 1, outcome: 'not-covered' },
  { args: ['guide'], status: 0, outcome: 'listed' },
  { args: ['guide', 'testing'], status: 0, outcome: 'found' },
  { args: ['BF-CAP-001'], status: 0, outcome: 'found' },
  {
    args: ['Capability', 'checks', 'skipped', 'for', 'this', 'file.'],
    status: 0,
    outcome: 'found',
  },
  { args: ['project'], status: 0, outcome: 'manifest-read' },
  { args: ['find', 'zebra'], status: 1, outcome: 'no-match' },
  { args: ['find'], status: 2, outcome: 'usage' },
  { args: ['search', 'save', 'settings'], status: 0, outcome: 'matched' },
  { args: ['save', 'settings'], status: 0, outcome: 'matched' },
  { args: ['useState'], status: 0, outcome: 'found' },
  { args: ['node:fs'], status: 1, outcome: 'unavailable' },
  { args: ['list', 'one', 'two'], status: 2, outcome: 'usage' },
]

describe('everyOutcomeOfflineInTextAndJSON', () => {
  test.each(cases)('$outcome $args', ({ args, status, outcome }) => {
    const root = tempModule(t, { 'src/module.tsx': throws, 'vite.config.ts': throws })
    const before = hashes(root)
    const text = run(root, args)
    assert.equal(text.status, status, text.stderr)
    const json = run(root, [...args, '--json'])
    assert.equal(json.status, status, json.stderr)
    const document = JSON.parse(json.stdout)
    assert.equal(document.schemaVersion, 1)
    assert.equal(document.outcome, outcome)
    assert.ok(Array.isArray(document.diagnostics))
    if (status === 2) {
      assert.match(text.stderr, usageLine)
      assert.equal(text.stdout, '')
    } else {
      assert.notEqual(text.stdout, '')
      assert.equal(text.stderr + json.stderr, '')
    }
    assert.deepEqual(hashes(root), before)
  })
})

// The guard has to be able to catch what it's there for, or the test above proves nothing.
test('theGuardCatchesACommandThatLoadsTheTools', () => {
  const root = tempModule(t)
  const done = spawnSync(process.execPath, ['--import', guard(root), built, 'analyze'], {
    cwd: root,
    encoding: 'utf8',
    timeout: 60_000,
  })
  assert.equal(done.status, 99, done.stderr)
  assert.match(done.stderr, /^GUARD /m)
})

// A reference that isn't there or can't be read is the SDK's own failure, so it exits with 3, and
// so does one in a form a later SDK writes.
describe('aReferenceItCannotReadExits3', () => {
  test.each([
    { name: 'missing', text: undefined },
    { name: 'notJSON', text: '{' },
    { name: 'aLaterForm', text: '{"referenceVersion":2,"entries":{}}' },
  ])('$name', ({ text }) => {
    const copy = mkdtempSync(join(tmpdir(), 'sdk-'))
    onTestFinished(() => rmSync(copy, { recursive: true, force: true }))
    cpSync(join(framework, 'lib'), join(copy, 'lib'), { recursive: true })
    cpSync(join(framework, 'package.json'), join(copy, 'package.json'))
    symlinkSync(join(framework, 'node_modules'), join(copy, 'node_modules'))
    const path = join(copy, 'lib', 'reference', 'reference.json')
    if (text === undefined) rmSync(path)
    else writeFileSync(path, text)
    const root = join(copy, 'module')
    mkdirSync(root)
    const cli = join(copy, 'lib', 'cli.js')
    const said = run(root, ['useSlack'], cli)
    assert.equal(said.status, 3)
    assert.match(said.stderr, /^The SDK's reference can't be read: /)
    const json = run(root, ['useSlack', '--json'], cli)
    assert.equal(json.status, 3)
    const document = JSON.parse(json.stdout)
    assert.equal(document.outcome, 'failed')
    assert.match(document.diagnostics[0].message, /reference can't be read/)
  })
})
