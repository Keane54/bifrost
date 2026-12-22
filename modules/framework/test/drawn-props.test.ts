// That Bifrost's views read everything ui.json lets a module give a block. A prop that's only in
// the spec passes every other check, and a Bifrost that shipped it would take it, draw nothing and
// have promised it for good. It reads the Swift as text, so what it can say is that a view never
// asks for a prop or a choice by its name, and not that it draws it well. Vitest runs this file as
// it is: pnpm exec vitest run framework/test/drawn-props.test.ts, from modules/.
import { readdirSync } from 'node:fs'
import { join } from 'node:path'

import { expect, test } from 'vitest'

import { blocks } from '../src/blocks/generated/rules.ts'
import type { BlockRule } from '../src/blocks/schema.ts'
import { readSwift } from './swift-source.ts'

const folder = 'Heimdall/UI/Blocks'
const sources = join(import.meta.dirname, '..', '..', '..', 'Packages', 'Bifrost', 'Sources')

// Each type and function of the views' files, by its name.
const declared = new Map(
  readdirSync(join(sources, folder)).flatMap(file => {
    const { text } = readSwift(`${folder}/${file}`)
    const found = text.matchAll(/^(?:[\w@]+ )*(?:struct|class|enum|func) (\w+)[\s\S]*?\n\}/gm)
    return [...found].map(([body, name]): [string, string] => [name ?? '', body])
  }),
)

// The view BlockView draws each kind with, as in `case .panel, .stack: StackBlock(`.
const views = new Map(
  [...(declared.get('BlockView') ?? '').matchAll(/case ([^:]+): (\w+)\(/g)].flatMap(
    ([, kinds = '', view = '']) =>
      kinds.split(', ').map((kind): [string, string] => [kind.slice(1), view]),
  ),
)

// The Swift of a view and of everything of the views' own it goes on to name, apart from BlockView,
// which would bring in every other block.
function reached(view: string): string {
  const seen = new Set(['BlockView'])
  const names = [view]
  let text = ''
  for (let name = names.pop(); name !== undefined; name = names.pop()) {
    const body = declared.get(name)
    if (body === undefined || seen.has(name)) continue
    seen.add(name)
    text += body
    names.push(...(body.match(/\w+/g) ?? []))
  }
  return text
}

type Blocks = Readonly<Record<string, BlockRule>>

// The tree finds an open panel by its id, so no view has to read it.
const readElsewhere = new Set(['Panel.id'])

// What no view reads. A view draws one value of a choice when it's given none it knows, so one that
// isn't named is all right and two aren't.
function unread(its: Blocks): string[] {
  return Object.entries(its).flatMap(([block, { props }]) => {
    const view = views.get(`${block[0]?.toLowerCase()}${block.slice(1)}`)
    if (view === undefined) return [block]
    const text = reached(view)
    const reads = (...forms: string[]) => forms.some(form => new RegExp(form).test(text))
    return Object.entries(props).flatMap(([prop, rule]) => {
      const path = `${block}.${prop}`
      if (readElsewhere.has(path)) return []
      if (!reads(`"${prop}"`, `node\\.${prop}\\b`)) return [path]
      const values = rule.kind === 'choice' ? rule.values : []
      const missing = values.filter(each => !reads(`"${each}"`, `case [^:\\n]*\\b${each}\\b`))
      return missing.length > 1 ? missing.map(each => `${path}.${each}`) : []
    })
  })
}

test('bifrostReadsEveryPropAndChoiceABlockTakes', () => {
  expect(unread(blocks), 'draw these in Packages/Bifrost/Sources/Heimdall/UI/Blocks').toEqual([])
})

test('oneItNeverReadsIsNamed', () => {
  const { Card, Text } = blocks
  const tone = { kind: 'choice', values: [...Text.props.tone.values, 'festive'] } as const
  const its: Blocks = {
    Card: {
      ...Card,
      props: { ...Card.props, motto: { kind: 'text', limit: 'shortText', lines: false } },
    },
    Text: { ...Text, props: { ...Text.props, tone } },
    Ribbon: { props: {}, required: [], children: 'none' },
  }
  expect(unread(its)).toEqual(['Card.motto', 'Text.tone.normal', 'Text.tone.festive', 'Ribbon'])
})
