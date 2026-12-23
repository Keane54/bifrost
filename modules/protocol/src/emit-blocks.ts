// Writes the building blocks for the framework from ui.json. rules.ts holds each block's rules, for
// the renderer's clean, which goes into a module's bundle, and for the harness. A form that comes
// up more than once is written once, so the bundle stays small. blocks.ts holds the props and the
// components an author draws with, with the spec's docs on them. The kinds of rule, the types a
// prop can name and what makes a component are the framework's own, in src/blocks/schema.ts and
// component.ts.
//
// Once something has come later than the first framework baseline, each block says its name in its
// type, a later one may be undefined, a later prop, choice or icon is typed by the revision that
// brought it (src/blocks/later.ts), and ifSupported comes with them. The index exports everything
// in blocks.ts, so there's nothing for anybody to remember. Until then none of it is written.
import { header, tsString } from './emit-ts.ts'
import { aOrAn, docComment, fit, grouped, lineMost } from './layout.ts'
import type { LaterUI } from './model.ts'
import { pascal } from './model.ts'
import type { Block, Prop, PropForm, Spec } from './spec.ts'

// What came later than the first framework baseline, and the revision of ui this framework's own
// baseline has. A module may not have what came after that one, and can ask about all of it, so
// what was written with ifSupported for one framework still compiles with the next. A test for a
// block mostly does too, but once the block is always there TypeScript refuses one whose answer
// doesn't use it, such as Ribbon ? children : null (TS2774).
export interface Later {
  readonly since: LaterUI
  readonly baseline: number
}

// The revision that brought it, when that's after the framework baseline.
const gate = ({ since, baseline }: Later, path: string): number | undefined => {
  const at = since.get(path)
  return at === undefined || at <= baseline ? undefined : at
}

// A type after its lead, on one line, or as a union with a line for each part when it's too long.
function typed(lead: string, type: string, indent: string, tail = ''): string[] {
  const line = `${indent}${lead}${type}${tail}`
  if (line.length <= lineMost) return [line]
  const parts = type.split(' | ').map(part => `${indent}  | ${part}`)
  return [
    ...(lead === '' ? [] : [`${indent}${lead.trimEnd()}`]),
    ...parts.slice(0, -1),
    `${parts.at(-1)}${tail}`,
  ]
}

// A type with its arguments, each on a line of its own when they're too long for one.
function generic(lead: string, name: string, args: string[], indent: string, tail = ''): string[] {
  const line = `${indent}${lead}${name}<${args.join(', ')}>${tail}`
  if (line.length <= lineMost) return [line]
  return [
    `${indent}${lead}${name}<`,
    ...args.flatMap((arg, place) =>
      typed('', arg, `${indent}  `, place < args.length - 1 ? ',' : ''),
    ),
    `${indent}>${tail}`,
  ]
}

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

// Each icon by name, less the ones that came after the baseline until a module is sure of them.
function iconName(spec: Spec, later: Later): string[] {
  const gated = spec.icons.flatMap(icon => {
    const since = gate(later, `icons.${icon}`)
    return since === undefined ? [] : [`Since<${since}, never, ${tsString(icon)}>`]
  })
  const lead = 'export type IconName = '
  const every = '(typeof icons)[number]'
  return gated.length === 0
    ? [`${lead}${every}`]
    : generic(lead, 'Exclude', [every, gated.join(' | ')], '')
}

export function tsBlockRules(spec: Spec, later: Later): string {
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
  const icon = iconName(spec, later)
  const lines = [
    ...header(`capabilities/${spec.capability}.json`),
    ...(icon.join('').includes('Since<') ? ["import type { Since } from '../later.ts'"] : []),
    "import type { BlockRule } from '../schema.ts'",
    '',
    ...docComment(['The icons a block or a panel can name.'], ''),
    ...fit(`export const icons = ${strings(spec.icons)} as const`, '', 'ts'),
    '',
    ...docComment(
      ["The icons a `Button`, an `EmptyState` or a panel can have, each one of Bifrost's own."],
      '',
    ),
    ...icon,
    '',
    ...laterRules(later),
    ...[...named].flatMap(([name, rule]) => fit(`const ${name} = ${rule} as const`, '', 'ts')),
    '',
    '// Each block by its wire name, with its literal type, so BlockType comes from it.',
    'export const blocks = {',
    ...blocks,
    '} as const satisfies Record<string, BlockRule>',
  ]
  return `${lines.join('\n')}\n`
}

// What ifSupported goes by in a module, which has no need of what the baseline has. A block isn't
// here, as it carries its own revision.
function laterRules({ since, baseline }: Later): string[] {
  if (since.size === 0) return []
  const rows = [...since].filter(([path, at]) => path.includes('.') && at > baseline)
  return [
    "// The revision of ui that brought each prop, choice and icon the framework baseline hasn't",
    "// got, by the catalogue's path for it.",
    'export const later: { readonly [path: string]: number } = {',
    ...rows.map(([path, at]) => `  ${tsString(path)}: ${at},`),
    '}',
    '',
  ]
}

// What a prop takes. since gives the revision of a choice a module may not have, and left out
// it's every choice and every icon there is.
function propType({ form, gives }: Prop, since?: (choice: string) => number | undefined): string {
  if (form === 'handler') return `(${gives === undefined ? '' : `${gives}: string`}) => void`
  if (form === 'icon' && since === undefined) return '(typeof icons)[number]'
  if (typeof form === 'string') return plainTypes[form]
  if ('choice' in form) {
    return form.choice
      .map(choice => {
        const at = since?.(choice)
        return at === undefined ? tsString(choice) : `Since<${at}, ${tsString(choice)}, never>`
      })
      .join(' | ')
  }
  if ('options' in form) return 'readonly Option[]'
  return 'int' in form ? 'number' : 'string'
}

const childTypes = { text: 'TextChildren', blocks: 'ReactNode', none: undefined }

// A prop with what it takes from the newest Bifrost.
interface FullProp {
  prop: string
  doc: readonly string[]
  type: string
}

// Each of a block's props, and what it holds, which to React and an author is one called children.
function fullProps(block: Block): FullProp[] {
  const child = childTypes[block.children]
  return [
    ...Object.entries(block.props).map(([prop, held]) => ({
      prop,
      doc: held.doc ?? [],
      type: propType(held),
    })),
    ...(child === undefined ? [] : [{ prop: 'children', doc: [], type: child }]),
  ]
}

// The props of a block that came after the baseline, with the revision that brought each, for the
// block to take the ones a module is sure of from and refuse the rest.
function cameLines(name: string, block: Block, later: Later): string[] {
  const members = fullProps(block).flatMap(each => {
    const at = gate(later, `${name}.${each.prop}`)
    return at === undefined ? [] : cameLine(each, at)
  })
  return members.length === 0 ? [] : [`interface ${name}Later {`, ...members, '}', '']
}

const cameLine = ({ prop, doc, type }: FullProp, at: number, indent = '  '): string[] => [
  ...docComment(doc, indent),
  ...generic(`${prop}: `, 'Came', [`${at}`, type], indent),
]

// The props interface of a block. One that needs exactly one of a few props has a union with a
// branch for each, where the rest can't be there.
function propsLines(name: string, block: Block, later: Later): string[] {
  const one = block.exactlyOne ?? []
  const child = childTypes[block.children]
  const member = (prop: string, indent: string, required: boolean) => {
    const type = propType(block.props[prop], choice => gate(later, `${name}.${prop}.${choice}`))
    return [
      ...docComment(block.props[prop].doc ?? [], indent),
      ...typed(`${prop}${required ? '' : '?'}: `, type, indent),
    ]
  }
  const members = [
    ...Object.keys(block.props)
      .filter(prop => !one.includes(prop) && gate(later, `${name}.${prop}`) === undefined)
      .flatMap(prop => member(prop, '  ', block.required.includes(prop))),
    ...(child === undefined || gate(later, `${name}.children`) !== undefined
      ? []
      : [`  children?: ${child}`]),
  ]
  const came = cameLines(name, block, later)
  const reached = `Reached<${name}Later>`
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
    const from = came.length === 0 ? '' : ` extends ${reached}`
    return [
      ...came,
      ...docComment([says], ''),
      `export interface ${name}Props${from} {`,
      ...members,
      '}',
    ]
  }
  const either = one.map(prop => `\`${prop}\``).join(' or ')
  const never = one.length === 2 ? 'both' : 'two'
  return [
    ...came,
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
    came.length === 0 ? ')' : `) & ${reached}`,
  ]
}

// The component of a block. While nothing has come later it's written as it always was, and once
// something has, each has its name in its type, for the module compiler to say what a mistake is
// about. That type is written out, as tsc would otherwise work it out when the SDK is built and
// leave the revision out of it.
function blockLines(name: string, block: Block, later: Later): string[] {
  if (later.since.size === 0) return [`export const ${name} = block<${name}Props>('${name}')`]
  const refused = cameLines(name, block, later).length > 0
  const props = `${name}Props${refused ? ` & NotYet<'${name}', ${name}Later>` : ''}`
  const at = gate(later, name)
  const lead = `export const ${name}: `
  const type = [props, `'${name}'`]
  return at === undefined
    ? generic(lead, 'Block', type, '', ` = block('${name}')`)
    : generic(
        lead,
        'LaterBlock',
        [`${at}`, `Block<${type.join(', ')}>`],
        '',
        ` = laterBlock('${name}', ${at})`,
      )
}

// The first prop or choice that came later, as an author would ask for it, so the example is always
// one there is. A new block needs no ifSupported, so with nothing else later there's none to give.
function askingExample({ blocks }: Spec, since: LaterUI): string {
  for (const path of since.keys()) {
    const [name = '', prop, choice] = path.split('.')
    const block = blocks[name]
    if (block === undefined || prop === undefined || prop === 'children') continue
    const asked = choice === undefined ? prop : `${prop}: ${tsString(choice)}`
    const end = block.children === 'none' ? ' /' : ''
    return `: \`<${name} {...ifSupported(${name}, { ${asked} })}${end}>\``
  }
  return ''
}

// ifSupported, and what it can be asked of each block: every prop that came later, and every prop
// with a choice or an icon that did, whatever this framework's baseline has.
function askingLines(spec: Spec, { since, baseline }: Later): string[] {
  if (since.size === 0) return []
  const asked = Object.entries(spec.blocks).flatMap(([name, block]) => {
    const isGated = (path: string) => gate({ since, baseline }, path) !== undefined
    const props = fullProps(block)
    const from = props.some(({ prop }) => isGated(`${name}.${prop}`)) ? `${name}Later` : ''
    const lines = props.flatMap(each => {
      const path = `${name}.${each.prop}`
      if (isGated(path)) return []
      const values = block.props[each.prop]?.form === 'icon' ? 'icons.' : `${path}.`
      const at = [...since].flatMap(([item, revision]) =>
        item === path || item.startsWith(values) ? [revision] : [],
      )
      return at.length === 0 ? [] : cameLine(each, since.get(path) ?? Math.min(...at), '    ')
    })
    if (lines.length === 0) return from === '' ? [] : [`  ${name}: ${from}`]
    return [`  ${name}: ${from === '' ? '' : `${from} & `}{`, ...lines, '  }']
  })
  return [
    '',
    '// What came later to each block, for ifSupported to be asked about. It has what the',
    "// framework's baseline has too, so a module written for an older one goes on compiling.",
    'interface Later {',
    ...asked,
    '}',
    '',
    ...docComment(
      [
        'Props an older Bifrost may not have, or may not have that value for, to spread on the',
        `block${askingExample(spec, since)}. It gives them back when the user's Bifrost`,
        "has them all, and `undefined` when it hasn't. Put it after the prop it takes the place",
        'of, and use what it gives to draw something else instead.',
      ],
      '',
    ),
    'export function ifSupported<B extends AnyBlock>(',
    '  block: B,',
    '  props: Asking<Later, B>,',
    '): object | undefined {',
    '  return supported(blocks, later, block, props)',
    '}',
    '',
    "export type * from '../../client/requires.ts'",
  ]
}

export function tsBlocks(spec: Spec, later: Later): string {
  const body = [
    ...Object.entries(spec.blocks).flatMap(([name, block]) => [
      '',
      ...propsLines(name, block, later),
      '',
      ...docComment(block.doc, ''),
      ...blockLines(name, block, later),
    ]),
    ...askingLines(spec, later),
  ]
  const text = body.filter(line => !/^\s*(\/?\*|\/\/)/.test(line)).join('\n')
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
    ...importing(
      ['AnyBlock', 'Asking', 'Block', 'Came', 'LaterBlock', 'NotYet', 'Reached', 'Since'],
      '../later.ts',
    ),
    ...(later.since.size === 0
      ? []
      : [`import { ${uses(['laterBlock', 'supported']).join(', ')} } from '../later.ts'`]),
    ...importing(['IconName'], '../schema.ts'),
    ...(text.includes('(typeof icons)') ? ["import type { icons } from './rules.ts'"] : []),
    ...(later.since.size === 0 ? [] : ["import { blocks, later } from './rules.ts'"]),
    ...body,
  ]
  return `${lines.join('\n')}\n`
}
