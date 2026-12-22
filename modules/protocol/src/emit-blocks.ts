// Writes the building blocks for the framework from ui.json. rules.ts holds each block's rules, for
// the renderer's clean, which goes into a module's bundle, and for the harness. A form that comes
// up more than once is written once, so the bundle stays small. blocks.ts holds the props and the
// components an author draws with, with the spec's docs on them. The kinds of rule, the types a
// prop can name and what makes a component are the framework's own, in src/blocks/schema.ts and
// component.ts.
import { header, tsString } from './emit-ts.ts'
import { aOrAn, docComment, fit, grouped } from './layout.ts'
import { pascal } from './model.ts'
import type { Block, Prop, PropForm, Spec } from './spec.ts'

// The type of each plain kind a prop's value has. A handler's depends on what it's given.
const plainTypes: Record<Exclude<Extract<PropForm, string>, 'handler'>, string> = {
  bool: 'boolean',
  icon: 'IconName',
  cards: 'readonly DiscussCard[]',
  link: 'string',
  slackRef: 'SlackRef',
}

// One rule as the framework's PropRule has it, and the name it goes by. A choice has no name, as
// its values say more where they are.
function ruleOf({ form, cut }: Prop): { name?: string; rule: string } {
  const cutText = cut === true ? ', cut: true' : ''
  const cutName = cut === true ? 'Cut' : ''
  if (typeof form === 'string') return { name: form, rule: `{ kind: ${tsString(form)} }` }
  if ('text' in form) {
    const lines = form.lines === true
    return {
      name: `${form.text}${lines ? 'Lines' : ''}${cutName}`,
      rule: `{ kind: 'text', limit: ${tsString(form.text)}, lines: ${lines}${cutText} }`,
    }
  }
  if ('line' in form) {
    const [min] = form.line
    return {
      name: `line${min}To${pascal(form.end)}${cutName}`,
      rule: `{ kind: 'line', min: ${min}, limit: ${tsString(form.end)}${cutText} }`,
    }
  }
  if ('choice' in form) {
    return { rule: `{ kind: 'choice', values: [${form.choice.map(tsString).join(', ')}] }` }
  }
  const [kind, [min, max]] = 'int' in form ? ['int', form.int] : ['options', form.options]
  return {
    name: `${kind}${min}To${max}`,
    rule: `{ kind: '${kind}', min: ${grouped(min)}, max: ${grouped(max)} }`,
  }
}

const strings = (list: readonly string[]) => `[${list.map(tsString).join(', ')}]`

export function tsBlockRules(spec: Spec): string {
  const named = new Map<string, string>()
  const blocks = Object.entries(spec.blocks).flatMap(([name, block]) => {
    const props = Object.entries(block.props).map(([prop, held]) => {
      const { name: called, rule } = ruleOf(held)
      if (called === undefined) return `${prop}: ${rule}`
      named.set(called, rule)
      return called === prop ? prop : `${prop}: ${called}`
    })
    const one = block.exactlyOne === undefined ? [] : [`exactlyOne: ${strings(block.exactlyOne)}`]
    const members = [
      props.length === 0 ? 'props: {}' : `props: { ${props.join(', ')} }`,
      `required: ${strings(block.required)}`,
      ...one,
      `children: ${tsString(block.children)}`,
    ]
    return fit(`${name}: { ${members.join(', ')} },`, '  ', 'ts')
  })
  const lines = [
    ...header(`capabilities/${spec.capability}.json`),
    "import type { BlockRule } from '../schema.ts'",
    '',
    ...docComment(['The icons a block or a panel can name.'], ''),
    ...fit(`export const icons = ${strings(spec.icons)} as const`, '', 'ts'),
    '',
    ...[...named].flatMap(([name, rule]) => fit(`const ${name} = ${rule} as const`, '', 'ts')),
    '',
    '// Each block by its wire name, with its literal type, so BlockType comes from it.',
    'export const blocks = {',
    ...blocks,
    '} as const satisfies Record<string, BlockRule>',
  ]
  return `${lines.join('\n')}\n`
}

function propType({ form, gives }: Prop): string {
  if (form === 'handler') return `(${gives === undefined ? '' : `${gives}: string`}) => void`
  if (typeof form === 'string') return plainTypes[form]
  if ('choice' in form) return form.choice.map(tsString).join(' | ')
  if ('options' in form) return 'readonly Option[]'
  return 'int' in form ? 'number' : 'string'
}

const childTypes = { text: 'TextChildren', blocks: 'ReactNode', none: undefined }

// The props interface of a block. One that needs exactly one of a few props has a union with a
// branch for each, where the rest can't be there.
function propsLines(name: string, block: Block): string[] {
  const one = block.exactlyOne ?? []
  const child = childTypes[block.children]
  const member = (prop: string, indent: string, required: boolean) => [
    ...docComment(block.props[prop].doc ?? [], indent),
    ...fit(`${prop}${required ? '' : '?'}: ${propType(block.props[prop])}`, indent, 'ts'),
  ]
  const members = [
    ...Object.keys(block.props)
      .filter(prop => !one.includes(prop))
      .flatMap(prop => member(prop, '  ', block.required.includes(prop))),
    ...(child === undefined ? [] : [`  children?: ${child}`]),
  ]
  const article = aOrAn(name).split(' ')[0].toLowerCase()
  const bare = Object.keys(block.props).length === 0
  if (bare && child === undefined) {
    return [
      ...docComment([`${aOrAn(name).split(' ')[0]} \`${name}\` has no props.`], ''),
      `export type ${name}Props = Record<never, never>`,
    ]
  }
  if (one.length === 0) {
    const says = bare
      ? `What ${article} \`${name}\` holds, as it has no props of its own.`
      : `The props of ${article} \`${name}\`.`
    return [...docComment([says], ''), `export interface ${name}Props {`, ...members, '}']
  }
  const either = one.map(prop => `\`${prop}\``).join(' or ')
  const never = one.length === 2 ? 'both' : 'two'
  return [
    ...docComment(
      [`The props of ${article} \`${name}\`, with either ${either} and never ${never}.`],
      '',
    ),
    `export type ${name}Props = {`,
    ...members,
    '} & (',
    ...one.flatMap(prop => [
      '  | {',
      ...member(prop, '      ', true),
      ...one.filter(other => other !== prop).map(other => `      ${other}?: never`),
      '    }',
    ]),
    ')',
  ]
}

export function tsBlocks(spec: Spec): string {
  const props = Object.entries(spec.blocks).map(([name, block]) => propsLines(name, block))
  const text = props.flat().join('\n')
  const uses = (names: readonly string[]) =>
    names.filter(name => new RegExp(`\\b${name}\\b`).test(text))
  const importing = (names: readonly string[], from: string) => {
    const used = uses(names)
    return used.length === 0 ? [] : [`import type { ${used.join(', ')} } from '${from}'`]
  }
  const lines = [
    ...header(`capabilities/${spec.capability}.json`),
    ...importing(['ReactNode'], 'react'),
    '',
    ...importing(['DiscussCard', 'SlackRef'], '../../client/calls.ts'),
    ...importing(['Option', 'TextChildren'], '../component.ts'),
    "import { block } from '../component.ts'",
    ...importing(['IconName'], '../schema.ts'),
    ...Object.entries(spec.blocks).flatMap(([name, block], place) => [
      '',
      ...props[place],
      '',
      ...docComment(block.doc, ''),
      `export const ${name} = block<${name}Props>('${name}')`,
    ]),
  ]
  return `${lines.join('\n')}\n`
}
