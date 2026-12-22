// The runtime contract's fixture, which HeimdallTests' RuntimeContractTests runs in the real host
// (see runtime-contract.ts), has to be what the table, the module config and the probes make now,
// so a table entry or a probe the Swift test hasn't got fails here first. The probes have to match
// the table too: every API the minimum macOS lacks has its behaviour and nothing else has one,
// every API a module never has says why, nothing the contract says a module has is in the table,
// and the host's rows are the globals the framework declares for a module plus the host's own.
import assert from 'node:assert/strict'
import { readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { Script } from 'node:vm'

import { test } from 'vitest'

import {
  behindEngineFlags,
  floorLimited,
  hostExcluded,
  withheldByHost,
} from '../src/build/module-runtime.ts'
import type { Row } from './runtime-contract.ts'
import { contractFiles, contractRows, declaredIn, fixtureFolder } from './runtime-contract.ts'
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

// Finder's .DS_Store is left out, as git ignores it and Finder can drop one in any folder.
test('theFixtureIsWhatTheTableTheConfigAndTheProbesMake', () => {
  const { files } = contract()
  const listed = readdirSync(fixtureFolder).filter(name => name !== '.DS_Store')
  assert.deepEqual(listed.sort(), [...files.keys()].sort(), regenerate)
  for (const [name, text] of files) {
    assert.equal(readFileSync(join(fixtureFolder, name), 'utf8'), text, `${name}: ${regenerate}`)
  }
})

test('everyApiTheMinimumMacOSLacksHasItsBehaviourAndNothingElseHasOne', () => {
  assert.deepEqual(Object.keys(later).sort(), floorLimited.map(({ name }) => name).sort())
})

// The table's two reasons split what a module never has, with nothing in both or in neither, and
// each excluded row in the fixture carries its own.
test('everyApiAModuleNeverHasSaysWhy', () => {
  assert.deepEqual(
    withheldByHost.filter(name => behindEngineFlags.includes(name)),
    [],
  )
  assert.deepEqual([...hostExcluded].sort(), [...withheldByHost, ...behindEngineFlags].sort())
  const reasons = contract().rows.flatMap(row =>
    row.kind === 'hostExcluded' ? [[row.name, row.reason]] : [],
  )
  assert.deepEqual(reasons, [
    ...withheldByHost.map(name => [name, 'host']),
    ...behindEngineFlags.map(name => [name, 'flag']),
  ])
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

// The host's rows are each global the framework declares for a module's code, however it's
// declared, and each method of one, console's among them, which TypeScript's checker finds in
// globals.ts, and the host's own three that the framework's code uses. A global with methods of
// its own, as console has, is covered by their rows. process is declared for the type of
// process.env.NODE_ENV alone, which the build replaces, so the host has none and gets no row.
test('theHostRowsAreTheGlobalsTheFrameworkDeclaresAndTheHostsOwn', () => {
  const file = join(import.meta.dirname, '..', 'src', 'globals.ts')
  const { globals, members } = declaredIn([file])
  const ours = ({ files }: { files: readonly string[] }) =>
    files.some(each => each.toLowerCase() === file.toLowerCase())
  const methods = members.filter(ours).map(({ name }) => name)
  const declared = [
    ...globals
      .filter(ours)
      .map(({ name }) => name)
      .filter(name => !methods.some(method => method.startsWith(`${name}.`))),
    ...methods,
  ]
  assert.ok(declared.includes('setTimeout') && declared.includes('console.log'), `${declared}`)
  assert.ok(declared.includes('process') && hostExcluded.includes('process'), `${declared}`)
  const there = declared.filter(name => name !== 'process')
  const own = ['__bifrostSend', '__bifrostCall', '__bifrostEnvironment']
  assert.deepEqual(hostGlobals.map(({ name }) => name).sort(), [...there, ...own].sort())
})

// Node parses the probe as a script, which catches a mistake in the generator before a Swift run
// would. Each check's own syntax is JavaScriptCore's to judge, in the real host.
test('theProbeParsesAsAScript', () => {
  const probe = contract().files.get('probe.js') ?? ''
  assert.doesNotThrow(() => new Script(probe, { filename: 'probe.js' }))
  assert.ok(probe.includes('Promise.all(waiting).then(send, send)'))
})
