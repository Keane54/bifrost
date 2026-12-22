// The docs on what an author imports, as the built declarations carry them: that every hook, block,
// type and testing export has one, and that what one says by name or by number is so. It can only
// hold what can be looked up, which is each code, limit, permission, block and hook a doc names,
// and the caps it gives in numbers. It reads the reference the build wrote, so pnpm build has to
// have run. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/export-docs.test.ts, from modules/.
import assert from 'node:assert/strict'

import { describe, test } from 'vitest'

import { limits } from '../src/client/calls.ts'
import type { Entry } from '../src/reference/format.ts'
import { shippedKnowledge } from '../src/reference/knowledge.ts'
import { refusalTexts } from '../src/testing/index.ts'

const knowledge = shippedKnowledge()
const { entries } = knowledge
const sdk = '@bifrost-modules/module-framework'
const written = Object.entries(entries).filter(
  ([, { from }]) => from === sdk || from === `${sdk}/testing`,
)
const docOf = ({ summary, detail }: Entry) => `${summary ?? ''} ${detail ?? ''}`

test('everythingAnAuthorImportsHasADoc', () => {
  assert.ok(written.length > 70)
  assert.deepEqual(
    written.filter(([, { summary }]) => summary === null).map(([id]) => id),
    [],
  )
})

// A field with nothing to say beyond its name and type can go without.
test('soDoesEveryFieldOfARun', () => {
  for (const id of ['type.RunOptions', 'type.ModuleRun', 'type.AnswerContext']) {
    const fields = entries[id]?.fields as { name: string; doc?: string }[]
    assert.deepEqual(
      fields.filter(({ doc }) => doc === undefined).map(({ name }) => name),
      [],
      id,
    )
  }
})

describe('whatADocNamesIsReal', () => {
  // Every doc there is, a field's and a prop's included.
  const docs = written.flatMap(([id, entry]) => {
    const inside = [entry.fields, Object.values((entry.props as object | undefined) ?? {})].flat()
    const more = inside.flatMap(each => (each as { doc?: string } | undefined)?.doc ?? [])
    return [docOf(entry), ...more].map(doc => ({ id, doc }))
  })
  const quoted = docs.flatMap(({ id, doc }) =>
    [...doc.matchAll(/`([^`]+)`/g)].map(([, code = '']) => ({ id, code })),
  )

  test('codesAndPermissions', () => {
    const codes = ['too-many-calls', 'call-too-large', ...Object.keys(refusalTexts)]
    const known = new Set([...codes, ...knowledge.catalogue.permissions.map(({ id }) => id)])
    const named = quoted.filter(({ code }) => /^[a-z]{2,}(?:-[a-z]+)+$/.test(code))
    assert.ok(named.length > 30)
    assert.deepEqual(
      named.filter(({ code }) => !known.has(code)),
      [],
    )
  })

  test('limits', () => {
    const named = docs.flatMap(({ id, doc }) =>
      [...doc.matchAll(/\blimits\.(\w+)/g)].map(([, name = '']) => ({ id, name })),
    )
    assert.ok(named.length > 5)
    for (const { id, name } of named) assert.ok(Object.hasOwn(limits, name), `${id}: ${name}`)
  })

  test('hooksAndBlocks', () => {
    const named = quoted.flatMap(({ id, code }) =>
      [...code.matchAll(/\b(use[A-Z]\w+)\(?|<([A-Z]\w+)/g)].map(([, hook, block]) => ({
        id,
        name: hook ?? block ?? '',
      })),
    )
    // React's, Vitest's, and a component of the author's own in an example.
    const others = ['useState', 'useEffect', 'useFakeTimers', 'Notes']
    for (const { id, name } of named) {
      assert.ok(entries[name] !== undefined || others.includes(name), `${id}: ${name}`)
    }
  })

  test('theFieldsOfARun', () => {
    const run = entries['type.ModuleRun'] as Entry
    const fields = (run.fields as { name: string }[]).map(each => each.name)
    for (const { id, code } of quoted) {
      for (const [, name = ''] of code.matchAll(/\brun\.(\w+)/g)) {
        assert.ok(fields.includes(name), `${id}: ${name}`)
      }
    }
  })
})

test('aHookNamesThePermissionItNeeds', () => {
  for (const [id, entry] of written) {
    if (entry.kind !== 'hook') continue
    const needs = (entry.permissions ?? []) as readonly string[]
    const says =
      needs.length > 0 ? needs.map(each => `\`${each}\``) : [/no permission|the call needs/]
    for (const each of says) {
      const doc = docOf(entry)
      assert.ok(typeof each === 'string' ? doc.includes(each) : each.test(doc), `${id}: ${each}`)
    }
  }
})

// The caps a doc gives in numbers, against the ones the specs have.
test.each([
  ['useNotify', ['notifyTitle', 'notifyBody']],
  ['useDiscuss', ['discussTitle', 'discussCards', 'discussLabel', 'discussText']],
  ['useSlack', ['slackHistory', 'slackHistoryDefault']],
  ['useStorage', ['storageKey']],
  ['DiscussButton', ['discussCards', 'discussLabel', 'discussText']],
  ['Text', ['longText']],
  ['List', ['nodes']],
] as const)('%s gives its caps as they are', (id, names) => {
  const doc = docOf(entries[id] as Entry)
  for (const name of names) {
    const value = limits[name as keyof typeof limits]
    assert.match(doc, new RegExp(`\\b${value.toLocaleString('en-GB')}\\b`), name)
  }
})
