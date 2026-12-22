// Holds the tree caps, the signals and the hidden characters to Heimdall's own Swift, read as text,
// so none of them can drift from what Bifrost checks and no value is typed in here a second time.
// The blocks' rules and the icons need no such test, as both sides' come from ui.json.
import assert from 'node:assert/strict'
import { join } from 'node:path'

import { test } from 'vitest'

import { loadSpecs } from '../../protocol/src/check.ts'

import * as components from '../src/blocks/generated/blocks.ts'
import { blocks, moduleLimits } from '../src/blocks/schema.ts'
import type { SignalName } from '../src/client/signals.ts'
import { cleanText, hiddenRanges, isHidden } from '../src/text.ts'
import type { SwiftFile } from './swift-source.ts'
import { readCases, readModuleLimits, readSwift, readTrueCases, swiftFile } from './swift-source.ts'

const rulesSwift = readSwift('BifrostSessions/Model/Rules.swift')

// JSX checks the props, but what reaches the renderer is still the block's name.
test('eachBlockIsItsWireName', () => {
  assert.deepEqual(Object.keys(components).sort(), Object.keys(blocks).sort())
  for (const [name, component] of Object.entries(components)) assert.equal(component, name)
})

test('theLimitsMatchHeimdall', () => {
  const standard = readModuleLimits()
  for (const [key, value] of Object.entries(moduleLimits)) {
    assert.ok(standard.fields.has(key), `ModuleLimits has no ${key}`)
    assert.equal(value, standard.fields.get(key), key)
  }
})

// A signal gets its revision from the spec that has it, so neither side can change without the lock
// seeing it.
test('theSignalsMatchTheSpecs', () => {
  const root = join(import.meta.dirname, '..', '..', 'protocol')
  const { specs } = loadSpecs(root)
  // Neither side lists its signals as data, so their names are read from ModuleSignal, which makes
  // every one Bifrost sends, and from the type a listener names one by.
  const signals = specs.flatMap(spec => Object.keys(spec.signals)).sort()
  const made = readSwift('Heimdall/Model/ModuleSignal.swift').text
  const sent = [...made.matchAll(/case \.\w+: "(\w+)"/g)].map(([, name]) => name)
  assert.deepEqual(sent.sort(), signals)
  const heard: Record<SignalName, true> = { refresh: true, panels: true, focus: true, update: true }
  assert.deepEqual(Object.keys(heard).sort(), signals)
  // update is about what Slack has read, and nothing else can be added to it later: every Slack
  // hook asks again when one comes, whatever it says.
  const owner = specs.find(spec => Object.hasOwn(spec.signals, 'update'))
  assert.equal(owner?.capability, 'slack')
})

test('theHiddenCharactersMatchHeimdall', () => {
  const ranges = readTrueCases(rulesSwift, 'isUnsafeInText')
  assert.deepEqual(hiddenRanges, ranges)
  const inSwift = (code: number) => ranges.some(([from, to]) => code >= from && code <= to)
  for (const [from, to] of ranges) {
    for (const code of [from - 1, from, to, to + 1].filter(code => code >= 0)) {
      assert.equal(isHidden(code), inSwift(code), `U+${code.toString(16).toUpperCase()}`)
    }
  }
})

test('cleanTextTakesOutHiddenCharacters', () => {
  const text = 'a\u{200B}b\r\n\tc\u{E0041}\u{2066}'
  assert.equal(cleanText(text, true), 'ab\n\tc')
  assert.equal(cleanText(text, false), 'ab  c')
  // The joiner and a variation selector stay, as emoji and some scripts need them.
  const emoji = 'caf\u{E9} \u{1F469}\u{200D}\u{1F4BB} \u{2764}\u{FE0F}'
  assert.equal(cleanText(emoji, false), emoji)
})

// A copy of the file with one line changed, which has to be there for the change to mean anything.
function changed(file: SwiftFile, from: string, to: string): { file: SwiftFile; line: number } {
  const at = file.text.indexOf(from)
  assert.ok(at >= 0, `${file.name} no longer has ${from}`)
  const line = file.text.slice(0, at).split('\n').length
  return { file: swiftFile(file.name, file.text.replace(from, to)), line }
}

test('theReaderNamesTheFileAndLineItCouldntRead', () => {
  const where = (name: string, line: number) =>
    new RegExp(`^Error: ${name.replaceAll('.', '\\.')}:${line}: couldn't read `)
  const blocksSwift = readSwift('Heimdall/Model/Capabilities/Blocks.generated.swift')
  const kind = changed(blocksSwift, 'case stack = "Stack"', 'case stack = Stack')
  assert.throws(() => readCases(kind.file, 'BlockKind'), where(blocksSwift.name, kind.line))
  const hidden = changed(rulesSwift, '0x180E,', '0x180E as UInt32,')
  const ranges = () => readTrueCases(hidden.file, 'isUnsafeInText')
  assert.throws(ranges, where(rulesSwift.name, hidden.line))
})
