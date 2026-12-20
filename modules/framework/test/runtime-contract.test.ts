// The runtime contract's fixture, which HeimdallTests' RuntimeContractTests runs in the real host
// (see runtime-contract.ts), has to be what the table, the module config and the probes make now,
// so a table entry or a probe the Swift test hasn't got fails here first. The probes have to match
// the table too: every API the minimum macOS lacks has its behaviour and nothing else has one,
// nothing the contract says a module has is in the table, and the host's rows are the globals the
// framework declares for a module plus the host's own.
import assert from 'node:assert/strict'
import { readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { Script } from 'node:vm'

import { test } from 'vitest'

import { floorLimited, hostExcluded } from '../src/build/module-runtime.ts'
import type { Row } from './runtime-contract.ts'
import { contractFiles, contractRows, fixtureFolder } from './runtime-contract.ts'
import { hostGlobals, later } from './runtime-probes.ts'

const regenerate =
  "The runtime contract's fixture isn't what the table, the module config and the probes make. " +
  'Run node test/runtime-contract.ts to write it again.'

// Making the rows asks TypeScript for the module config's globals, so it's done once.
let made: { rows: Row[]; files: Map<string, string> } | undefined
const contract = () => {
  made ??= { rows: contractRows(), files: contractFiles() }
  return made
}

test('theFixtureIsWhatTheTableTheConfigAndTheProbesMake', () => {
  const { files } = contract()
  assert.deepEqual(readdirSync(fixtureFolder).sort(), [...files.keys()].sort(), regenerate)
  for (const [name, text] of files) {
    assert.equal(readFileSync(join(fixtureFolder, name), 'utf8'), text, `${name}: ${regenerate}`)
  }
})

test('everyApiTheMinimumMacOSLacksHasItsBehaviourAndNothingElseHasOne', () => {
  assert.deepEqual(Object.keys(later).sort(), floorLimited.map(({ name }) => name).sort())
})

test('everyRowHasItsOwnName', () => {
  const keys = contract().rows.map(({ kind, name }) => `${kind} ${name}`)
  assert.equal(new Set(keys).size, keys.length)
  // The config has globals and methods in every edition up to ES2026, so a count this low means
  // the lookup found nothing rather than that the config shrank.
  const count = (kind: Row['kind']) => contract().rows.filter(row => row.kind === kind).length
  assert.ok(count('global') > 50 && count('member') > 500, `${count('global')}, ${count('member')}`)
})

// What the contract says a module has, and what the table says it lacks, can't overlap, or the
// Swift test would want the same API there and missing at once.
test('nothingTheContractSaysAModuleHasIsInTheTable', () => {
  const lacking = new Set([...floorLimited.map(({ name }) => name), ...hostExcluded])
  const has = contract().rows.flatMap(({ kind, apis }) =>
    ['global', 'member', 'probe', 'host'].includes(kind) ? apis : [],
  )
  assert.deepEqual(
    has.filter(api => lacking.has(api)),
    [],
  )
})

// The host's rows are each global the framework declares for a module's code, each of console's
// methods among them, and the host's own three that the framework's code uses.
test('theHostRowsAreTheGlobalsTheFrameworkDeclaresAndTheHostsOwn', () => {
  const globals = readFileSync(join(import.meta.dirname, '..', 'src', 'globals.ts'), 'utf8')
  const declared = [...globals.matchAll(/^ {2}(?:function|var) (\w+)/gm)].map(match => match[1])
  const consoleBlock = /^ {2}interface Console \{\n([\s\S]*?)^ {2}\}/m.exec(globals)?.[1] ?? ''
  const methods = [...consoleBlock.matchAll(/^ {4}(\w+)\(/gm)].map(match => `console.${match[1]}`)
  assert.deepEqual(methods, [
    'console.log',
    'console.info',
    'console.warn',
    'console.error',
    'console.debug',
  ])
  const expected = [
    ...declared.filter(name => name !== 'console'),
    ...methods,
    '__bifrostSend',
    '__bifrostCall',
    '__bifrostEnvironment',
  ]
  assert.deepEqual(
    hostGlobals.map(({ name }) => name),
    expected,
  )
})

// Node parses the probe as a script, which catches a mistake in the generator before a Swift run
// would. Each check's own syntax is JavaScriptCore's to judge, in the real host.
test('theProbeParsesAsAScript', () => {
  const probe = contract().files.get('probe.js') ?? ''
  assert.doesNotThrow(() => new Script(probe, { filename: 'probe.js' }))
  assert.ok(probe.includes('Promise.all(waiting).then(send, send)'))
})
