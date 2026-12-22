// Holds the building blocks' rules, the icons, the tree caps and the hidden characters to
// Heimdall's own Swift, read as text, so none of them can drift from what Bifrost checks and no
// value is typed in here a second time.
import assert from 'node:assert/strict'
import { join } from 'node:path'

import { test } from 'vitest'

import { loadSpecs } from '../../protocol/src/check.ts'
import type { PropForm } from '../../protocol/src/spec.ts'

import * as components from '../src/blocks/blocks.ts'
import type { BlockRule, BlockType } from '../src/blocks/schema.ts'
import { blocks, icons, moduleLimits } from '../src/blocks/schema.ts'
import { limits } from '../src/client/generated/index.ts'
import type { SignalName } from '../src/client/signals.ts'
import { cleanText, hiddenRanges, isHidden } from '../src/text.ts'
import type { Environment, SwiftFile } from './swift-source.ts'
import {
  enumType,
  findLet,
  readBlockSchemas,
  readCases,
  readFields,
  readStrings,
  readSwift,
  readTrueCases,
  SwiftFields,
  swiftFile,
} from './swift-source.ts'

const blocksSwift = readSwift('Heimdall/Model/Blocks.swift')
const moduleLimitsSwift = readSwift('Heimdall/Model/ModuleLimits.swift')
const callLimitsSwift = readSwift('Heimdall/Model/Capabilities/Capabilities.generated.swift')
const wireSwift = readSwift('Heimdall/Model/Wire.swift')
const rulesSwift = readSwift('BifrostSessions/Model/Rules.swift')

// The names BlockSchema.of reads besides its own lets, each from the Swift that sets it.
function environment(): Environment {
  return {
    limits: readFields(moduleLimitsSwift, 'standard'),
    wireIDs: findLet(wireSwift, 'wireIDs'),
    CallLimits: new SwiftFields(new Map([['standard', readFields(callLimitsSwift, 'standard')]])),
    PropType: enumType,
  }
}

// A block's props as plain data, with each limit as its number and without the mark on a text the
// renderer cuts, which Heimdall has no say in.
function plainProps(rule: BlockRule) {
  const props = Object.entries(rule.props).map(([key, prop]) => {
    if (prop.kind !== 'text' && prop.kind !== 'line') return [key, prop]
    const { cut: _cut, limit, ...rest } = prop
    return [key, { ...rest, max: limits[limit] }]
  })
  return Object.fromEntries(props)
}

// A block's rule with the props given, and with the required ones and the ones it needs exactly one
// of sorted as the reader gives them.
function plain(rule: Omit<BlockRule, 'props'>, props: Record<string, unknown>) {
  return {
    props,
    required: [...rule.required].sort(),
    exactlyOne: [...(rule.exactlyOne ?? [])].sort(),
    children: rule.children,
  }
}

test('theBlocksMatchHeimdall', () => {
  const kinds = readCases(blocksSwift, 'BlockKind')
  assert.deepEqual(Object.keys(blocks).sort(), kinds.map(kind => kind.value).sort())
  const schemas = readBlockSchemas(blocksSwift, environment())
  assert.deepEqual([...schemas.keys()].sort(), kinds.map(kind => kind.name).sort())
  for (const kind of kinds) {
    const rule: BlockRule = blocks[kind.value as BlockType]
    assert.deepEqual(plain(rule, plainProps(rule)), schemas.get(kind.name), kind.value)
  }
})

// JSX checks the props, but what reaches the renderer is still the block's name.
test('eachBlockIsItsWireName', () => {
  assert.deepEqual(Object.keys(components).sort(), Object.keys(blocks).sort())
  for (const [name, component] of Object.entries(components)) assert.equal(component, name)
})

test('theIconsMatchHeimdall', () => {
  assert.deepEqual([...icons].sort(), readStrings(blocksSwift, 'names').sort())
})

test('theLimitsMatchHeimdall', () => {
  const standard = readFields(moduleLimitsSwift, 'standard')
  for (const [key, value] of Object.entries(moduleLimits)) {
    assert.ok(standard.fields.has(key), `ModuleLimits has no ${key}`)
    assert.equal(value, standard.fields.get(key), key)
  }
})

// Both sides against ui.json, where the blocks, icons, tree caps and signals get their revision, so
// neither can change without the lock seeing it. BlocksTests holds the Swift's blocks, icons and
// caps to the same spec.
test('swiftAndTypeScriptMatchTheUISpec', () => {
  const root = join(import.meta.dirname, '..', '..', 'protocol')
  const ui = loadSpecs(root).specs.find(spec => spec.capability === 'ui')
  assert.ok(ui)
  const most = (name: string) => {
    const limit = ui.limits[name]
    assert.ok(limit !== undefined && 'value' in limit, name)
    return limit.value
  }
  const rule = (form: PropForm) => {
    if (typeof form === 'string') return { kind: form }
    if ('text' in form) {
      return { kind: 'text', max: most(form.text), lines: form.lines === true }
    }
    if ('choice' in form) return { kind: 'choice', values: form.choice }
    if ('line' in form) return { kind: 'line', min: form.line[0], max: form.line[1] }
    if ('int' in form) return { kind: 'int', min: form.int[0], max: form.int[1] }
    return { kind: 'options', min: form.options[0], max: form.options[1] }
  }
  const wanted = Object.entries(ui.blocks).map(([name, block]) => [
    name,
    plain(
      block,
      Object.fromEntries(Object.entries(block.props).map(([prop, form]) => [prop, rule(form)])),
    ),
  ])
  const written = Object.entries<BlockRule>(blocks).map(([name, each]) => [
    name,
    plain(each, plainProps(each)),
  ])
  assert.deepEqual(Object.fromEntries(written), Object.fromEntries(wanted))
  assert.deepEqual([...icons], ui.icons)
  assert.deepEqual(
    { ...moduleLimits },
    Object.fromEntries(Object.keys(ui.limits).map(name => [name, most(name)])),
  )

  // Neither side lists its signals as data, so their names are read from where each is sent and
  // from the type a listener names one by.
  const signals = Object.keys(ui.signals).sort()
  const hub = readSwift('Heimdall/UI/ModuleHub.swift').text
  const runtime = readSwift('Heimdall/Services/ModuleRuntime.swift').text
  const sent = [...`${hub}\n${runtime}`.matchAll(/\.signal\((?:name: )?"(\w+)"/g)]
  assert.deepEqual([...new Set(sent.map(([, name]) => name))].sort(), signals)
  const heard: Record<SignalName, true> = { refresh: true, panels: true, focus: true, update: true }
  assert.deepEqual(Object.keys(heard).sort(), signals)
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
  const gap = changed(blocksSwift, 'PropType.int(0...32)', 'PropType.int(0..<33)')
  assert.throws(() => readBlockSchemas(gap.file, environment()), where(blocksSwift.name, gap.line))
  const style = changed(blocksSwift, '.choice(["primary", "plain"])', '.choice(buttonStyles)')
  const read = () => readBlockSchemas(style.file, environment())
  assert.throws(read, where(blocksSwift.name, style.line))
  const one = changed(blocksSwift, 'exactlyOne: ["href", "slack"]', 'exactlyOne: targets')
  const targets = () => readBlockSchemas(one.file, environment())
  assert.throws(targets, where(blocksSwift.name, one.line))
  const kind = changed(blocksSwift, 'case stack = "Stack"', 'case stack = Stack')
  assert.throws(() => readCases(kind.file, 'BlockKind'), where(blocksSwift.name, kind.line))
  const hidden = changed(rulesSwift, '0x180E,', '0x180E as UInt32,')
  const ranges = () => readTrueCases(hidden.file, 'isUnsafeInText')
  assert.throws(ranges, where(rulesSwift.name, hidden.line))
})
