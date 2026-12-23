// The registry of BF codes, src/build/diagnostics.ts: that it has every code the SDK gives and no
// other, and that inspect finds one by its code or by the sentence a build printed, however much of
// the output comes with it. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/diagnostics.test.ts, from modules/.
import assert from 'node:assert/strict'
import { readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'

import { describe, test } from 'vitest'

import { type DiagnosticInfo, diagnostics } from '../src/build/diagnostics.ts'
import { blocks, categoryOf } from '../src/build/severity.ts'
import { commands, usageFor } from '../src/commands.ts'
import { formatText } from '../src/format.ts'
import { answer } from '../src/reference/inspect.ts'
import { shippedKnowledge } from '../src/reference/knowledge.ts'

const knowledge = shippedKnowledge()
const src = join(import.meta.dirname, '..', 'src')
const all = Object.entries(diagnostics) as [string, DiagnosticInfo][]

const ask = (name: string) =>
  answer({ form: 'entry', name, full: false }, knowledge, import.meta.dirname)
const askWords = (text: string) =>
  answer({ form: 'find', words: text.split(' '), all: false }, knowledge, import.meta.dirname)
const idOf = ({ fields }: ReturnType<typeof ask>) =>
  (fields.entry as { id?: string } | undefined)?.id

test('itHasEveryCodeTheSDKGivesAndNoOther', () => {
  const given = new Set<string>()
  for (const path of readdirSync(src, { recursive: true, encoding: 'utf8' })) {
    if (!path.endsWith('.ts') || path.endsWith('diagnostics.ts')) continue
    const code = readFileSync(join(src, path), 'utf8')
    for (const [, each = ''] of code.matchAll(/'(BF-[A-Z]{3}-\d{3})'/g)) given.add(each)
  }
  assert.deepEqual([...given].sort(), all.map(([code]) => code).sort())
})

test('whatBlocksIsWhatItSaysBlocks', () => {
  for (const [code, info] of all) {
    const finding = { code, message: 'Something.' }
    assert.equal(blocks(finding, false), info.blocks !== 'never', code)
    assert.equal(blocks(finding, true), info.blocks === 'always', code)
    assert.equal(categoryOf(finding), info.blocks === 'never' ? 'warning' : 'error', code)
  }
})

describe('inspectKnows', () => {
  test.each(all)('%s', (code, info) => {
    const { outcome, text } = ask(code)
    assert.equal(outcome, 'found')
    const flat = text.replace(/\s+/g, ' ')
    assert.ok(flat.startsWith(`${code} diagnostic`), text)
    assert.ok(flat.includes(info.about) && flat.includes(info.instead), text)
    assert.equal(idOf(ask(code.toLowerCase())), code)
    assert.ok(text.split('\n').length <= 24, text)
  })
})

// A sentence as a build would print it, each {name} in it given something with a space, a dot and
// a slash, as paths and names have.
const printed = (sentence: string) => sentence.replace(/\{\w+\}/g, 'my file/a.b')

test('aSentenceABuildPrintedFindsItsCode', () => {
  for (const [code, { says }] of all) {
    for (const sentence of Object.values(says)) {
      const text = printed(sentence)
      const line = formatText({ findings: [{ code, file: 'src/a.tsx', line: 3, message: text }] })
      for (const pasted of [line, line.replace('- ', '-\n   ')]) {
        assert.equal(idOf(ask(pasted)), code, pasted)
        assert.equal(idOf(askWords(pasted)), code, pasted)
      }
      // Three of the syntax codes can share a sentence, and the first of them has the most to say.
      const wanted = code === 'BF-SYN-003' && sentence.includes('{form}') ? 'BF-SYN-001' : code
      assert.equal(idOf(ask(text)), wanted, text)
    }
  }
})

test('soDoesALineItPrintedUnderneath', () => {
  for (const [code, { remedies = {} }] of all) {
    for (const line of Object.values(remedies)) assert.equal(idOf(ask(printed(line))), code, line)
  }
})

test('severalCodesAtOnceAreListed', () => {
  const { outcome, text } = ask('a.ts - BF-CAP-001: x\nb.ts - BF-INP-002: y')
  assert.equal(outcome, 'listed')
  assert.match(text, /BF-CAP-001[\s\S]+BF-INP-002/)
})

test('aRefusalsWordsFindTheRefusal', () => {
  const { summary } = knowledge.entries['refusal.too-fast'] ?? {}
  assert.equal(idOf(ask(`too-fast: ${summary}`)), 'refusal.too-fast')
})

test('aCodeThatIsNotOneOfThemSaysSo', () => {
  const unknown = ask('BF-CAP-099')
  assert.equal(unknown.outcome, 'not-in-sdk')
  assert.match(unknown.text, /list diagnostic/)
  const typescript = ask('TS2304')
  assert.equal(typescript.outcome, 'not-covered')
  assert.match(typescript.text, /TypeScript's own/)
})

test('plainWordsAreStillASearch', () => {
  assert.equal(askWords('save settings').outcome, 'matched')
  assert.equal(askWords('remove a message').outcome, 'matched')
})

test('everyCommandHasACard', () => {
  for (const command of commands) {
    const { outcome, text } = ask(command.name)
    assert.equal(outcome, 'found', command.name)
    assert.equal(idOf(ask(`command.${command.name}`)), `command.${command.name}`)
    const flat = text.replace(/\s+/g, ' ')
    assert.ok(flat.includes(usageFor(command).replace('Usage: ', '')), text)
    for (const { name, says } of command.options) {
      assert.ok(flat.includes(name) && flat.includes(says), text)
    }
  }
})
