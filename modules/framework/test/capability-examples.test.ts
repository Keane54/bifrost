// Replays every example the capability specs give through the harness an author tests with,
// runModule over sampleAnswers, so the framework's side of each call is held to the specs as
// CapabilityExamplesTests.swift holds Heimdall's. Until a capability's code moves behind its spec,
// a failure here means the spec is wrong rather than the code. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/capability-examples.test.ts, from modules/.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import { test } from 'vitest'

import { loadSpecs } from '../../protocol/src/check.ts'
import { envelope } from '../../protocol/src/emit-swift.ts'
import type { Example, Json, Spec } from '../../protocol/src/spec.ts'
import { runModule, sampleAnswers } from '../src/testing/index.ts'

const repo = join(import.meta.dirname, '..', '..', '..')
const specs = loadSpecs(join(repo, 'modules', 'protocol')).specs

// The value with each {"$repeat": s, "times": n} spelt out as the string it stands for, as the
// specs write a long string that way to keep within 100 columns.
function expanded(value: Json): Json {
  if (Array.isArray(value)) return value.map(expanded)
  if (value === null || typeof value !== 'object') return value
  if (Object.hasOwn(value, '$repeat')) return String(value.$repeat).repeat(Number(value.times))
  return Object.fromEntries(Object.entries(value).map(([key, item]) => [key, expanded(item)]))
}

// What the module heard back from one call: the answer, or the refusal's code.
type Heard = { value: Json } | { code: string }

// The start of the line the module logs with what it heard, as a sample answer can log lines of
// its own, such as a notification's.
const heardLine = 'heard '

// Makes the example's call from a module of its own, with a manifest asking for the example's
// grants (the spec's permissions when it names none) and sample answers made from the sample it
// names, so nothing carries from one example to the next.
async function replay(spec: Spec, example: Example): Promise<Heard> {
  const grants = example.grants ?? Object.keys(spec.permissions)
  const manifest = {
    panels: [{ id: 'main' }],
    permissions: grants.map(id => ({ id, reason: 'To try it.' })),
  }
  const sample = example.sample === undefined ? { version: 1 } : envelope(spec, example.sample)
  const code = `
    __bifrostCall(${JSON.stringify(example.call)}, ${JSON.stringify(expanded(example.args))}).then(
      value => console.log(${JSON.stringify(heardLine)} + JSON.stringify({ value })),
      error => console.log(${JSON.stringify(heardLine)} + JSON.stringify({ code: error.code })),
    )`
  const run = runModule(code, { manifest, answer: sampleAnswers(sample) })
  await run.settle()
  const heard = run.logs.filter(line => line.startsWith(heardLine))
  assert.equal(heard.length, 1, `${example.call}: ${run.logs.join('\n')}`)
  return JSON.parse(heard[0]?.slice(heardLine.length) ?? '') as Heard
}

const shown = (spec: Spec, example: Example) =>
  `${spec.capability}: ${example.name ?? JSON.stringify(example.call)}`

test('everyExampleGivesItsAnswerOrRefusal', async () => {
  let ran = 0
  for (const spec of specs) {
    for (const example of spec.examples) {
      const heard = await replay(spec, example)
      const wanted =
        'answer' in example ? { value: expanded(example.answer) } : { code: example.refused }
      assert.deepEqual(heard, wanted, shown(spec, example))
      ran += 1
    }
  }
  // Heimdall's side replays the same examples, from the Swift the generator wrote for it.
  const swift = readFileSync(
    join(repo, 'Packages/Bifrost/Tests/HeimdallTests/Model/CapabilityExamples.generated.swift'),
    'utf8',
  )
  assert.equal(ran, swift.match(/^ +CapabilityExample\($/gm)?.length ?? 0)
  assert.ok(ran > 0)
})

// Each call has at least one example that answers and one that's refused, so an empty or lopsided
// list can't pass the replay above. An unknown-call example can name a call outside its spec, so
// it counts for no call. Only links.json, as the user's press is what opens a link, and ui.json,
// which holds the blocks, have no calls, so they have nothing to give examples of.
test('everyCallHasAnAnswerAndARefusal', () => {
  assert.ok(specs.length > 0)
  for (const spec of specs) {
    const calls = Object.keys(spec.calls)
    if (['links', 'ui'].includes(spec.capability)) {
      assert.deepEqual([calls, spec.examples], [[], []])
      continue
    }
    assert.ok(calls.length > 0, spec.capability)
    for (const call of calls) {
      const own = spec.examples.filter(example => example.call === call)
      assert.ok(
        own.some(example => 'answer' in example),
        `${call} has no example that answers`,
      )
      assert.ok(
        own.some(example => 'refused' in example),
        `${call} has no example that's refused`,
      )
    }
  }
})
