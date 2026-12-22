// The answers of `bifrost-module inspect`, as text and as the fields its JSON has. Everything here
// is worked out from the knowledge and, where there is one, the module's manifest. Nothing is
// written, no module code runs and nothing here loads TypeScript, Vite or Vitest.
//
// An answer that finds something exits with 0, and so does one for a call whose permission the
// manifest leaves out, as the question was still answered. One that comes down to no exits with 1,
// and its outcome says which kind of no it is: unsupported for what Bifrost has settled a module
// can't do, unavailable or needs-newer-macos for a built-in the runtime lacks, not-in-sdk for a
// name this SDK hasn't got, and not-covered for one the reference simply hasn't got to yet, which
// is never the same answer. ambiguous and no-match are a question that needs asking another way.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import type { Inspect } from '../commands.ts'
import { card, fieldRow, propRow, refusalCard, summaryOf, titleOf } from './cards.ts'
import type { CallFacts, Module, PermissionFact } from './context.ts'
import { callFacts, moduleIn, permissionFact } from './context.ts'
import type { Entry } from './format.ts'
import { printed } from './guides.ts'
import type { Knowledge } from './knowledge.ts'
import type { Row } from './layout.ts'
import { ascii, listed, rows, table, wrap } from './layout.ts'
import { distance, resolve } from './lookup.ts'
import { bundling, formattingNamed, globalNamed, packageNamed, reactNamed } from './outside.ts'
import { pasted } from './printed.ts'
import type { PropAnswer, PropOn } from './props.ts'
import { propNamed } from './props.ts'
import type { Recipe } from './recipes.ts'
import { runtimeEntry } from './runtime.ts'
import type { Match } from './search.ts'
import { search } from './search.ts'

export interface Answer {
  readonly outcome: string
  readonly code: 0 | 1
  readonly fields: Readonly<Record<string, unknown>>
  readonly text: string
}

const command = 'bifrost-module inspect'

export function answer(
  asked: Exclude<Inspect, { form: 'project' }>,
  knowledge: Knowledge,
  root: string,
): Answer {
  switch (asked.form) {
    case 'overview':
      return overview(knowledge)
    case 'find': {
      const about = explained(asked.words.join(' '), false, knowledge, root)
      return about ?? withoutUnread(find(asked.words, asked.all, knowledge), knowledge)
    }
    case 'list':
      return withoutUnread(list(asked.kind, knowledge), knowledge)
    case 'guide':
      return guide(asked.guide, knowledge)
    case 'recipe':
      return recipe(asked.recipe, asked.file, knowledge)
    case 'entry':
      return look(asked.name, asked.full, knowledge, root)
  }
}

// A find or a list goes on without a recipe that can't be read, and says so, where asking for that
// recipe fails.
function withoutUnread(answer: Answer, { unreadRecipes }: Knowledge): Answer {
  if (unreadRecipes.size === 0) return answer
  const says = [...unreadRecipes.values()].map(({ message }) => `${message} It's left out here.`)
  const fields = { ...answer.fields, unreadRecipes: [...unreadRecipes.keys()] }
  const text = [answer.text, ...says.map(each => ascii(wrap(each, '')))].join('\n\n')
  return { ...answer, fields, text }
}

export function reply(
  outcome: string,
  code: 0 | 1,
  { sdk }: Knowledge,
  fields: Readonly<Record<string, unknown>>,
  text: string,
): Answer {
  return { outcome, code, fields: { outcome, sdk, ...fields }, text }
}

const version = ({ sdk }: Knowledge) =>
  `SDK ${sdk.version}${sdk.build === 'local' ? ' (a local build)' : ''}`

// What a line somebody pasted from a build, or from a call's refusal, is about.
function explained(
  text: string,
  full: boolean,
  knowledge: Knowledge,
  root: string,
): Answer | undefined {
  const ids = pasted(text, knowledge.entries)
  if (ids.length > 1) {
    const entries = ids.map(id => brief(id, knowledge))
    return reply('listed', 0, knowledge, { entries }, ascii(lines(entries, knowledge)))
  }
  const [id = ''] = ids
  const entry = knowledge.entries[id]
  return entry && found(id, entry, full, knowledge, moduleIn(root))
}

// One entry by name, or which kind of no it comes to.
function look(name: string, full: boolean, knowledge: Knowledge, root: string): Answer {
  const { entries } = knowledge
  const about = explained(name, full, knowledge, root)
  if (about !== undefined) return about
  const ids = resolve(name, knowledge)
  if (ids.length > 1) {
    const candidates = ids.map(id => brief(id, knowledge))
    const head = `${name} is the name of ${ids.length} entries. Ask for one of them:`
    const text = `${head}\n\n${lines(candidates, knowledge)}`
    return reply('ambiguous', 1, knowledge, { requested: name, candidates }, ascii(text))
  }
  if (ids.length === 0 && knowledge.unreadRecipes.has(name.replace(/^recipe\./, ''))) {
    return recipe(name.replace(/^recipe\./, ''), undefined, knowledge)
  }
  const on = ids.length === 0 ? group(name, knowledge) : undefined
  if (on !== undefined) return on
  const bare = name.replace(/\(.*\)?$/, '')
  const id =
    ids[0] ??
    (globalNamed(bare) === undefined ? runtimeEntry(bare) : undefined) ??
    boundaryFor(bare, knowledge)
  const entry = id === undefined ? undefined : entries[id]
  if (id === undefined || entry === undefined) {
    return beside(name, bare, knowledge) ?? missing(name, bare, knowledge)
  }
  if (entry.kind === 'guide') return guide(id.slice('guide.'.length), knowledge)
  if (entry.kind === 'recipe') return recipe(id.slice('recipe.'.length), undefined, knowledge)
  if (entry.kind === 'boundary' || entry.kind === 'runtime') {
    const outcome =
      entry.kind === 'boundary'
        ? 'unsupported'
        : entry.why === 'later-macos'
          ? 'needs-newer-macos'
          : 'unavailable'
    const fields = { requested: name, entry: { id, ...entry } }
    return reply(outcome, 1, knowledge, fields, refusalCard(entry, id, full))
  }
  return found(id, entry, full, knowledge, moduleIn(root))
}

// What's on an object of bifrost's, such as bifrost.slack, which has no entry of its own.
function group(name: string, knowledge: Knowledge): Answer | undefined {
  const on = `${name.toLowerCase()}.`
  const ids = Object.keys(knowledge.entries).filter(id => id.toLowerCase().startsWith(on))
  const [first] = ids
  if (!on.startsWith('bifrost.') || first === undefined) return undefined
  const written = first.slice(0, name.length)
  const entries = ids.map(id => brief(id, knowledge))
  const text = `${written} has:\n\n${lines(entries, knowledge)}`
  return reply('listed', 0, knowledge, { group: written, entries }, ascii(text))
}

function boundaryFor(name: string, { entries }: Knowledge): string | undefined {
  const folded = name.toLowerCase()
  return Object.keys(entries).find(id => {
    const { kind, names } = entries[id] ?? {}
    if (kind !== 'boundary' || !Array.isArray(names)) return false
    return names.some(each => [each, `bifrost.${each}`].some(one => one.toLowerCase() === folded))
  })
}

function found(
  id: string,
  entry: Entry,
  full: boolean,
  knowledge: Knowledge,
  module: Module,
): Answer {
  const calls = callsOf(id, entry).map(each => callFacts(each, module, knowledge))
  const permissions = permissionsOf(entry, calls, module)
  // A block that needs one only with a prop it might not have isn't missing it.
  const lacking = permissions.some(each => each.declared === false && each.prop === undefined)
  const context = module.available
    ? { available: true }
    : { available: false, reason: module.reason }
  const block = entry.kind === 'block'
  const facts = {
    ...(entry.kind === 'call' || block ? calls[0] : calls.length === 0 ? {} : { calls }),
    ...(permissions.length === 0 || (calls.length > 0 && !block) ? {} : { permissions }),
  }
  const shown = card({ id, entry, full, module, calls, permissions }, knowledge)
  const fields = { entry: { id, ...entry, documented: entry.summary !== null }, ...facts, context }
  return reply(lacking ? 'permission-missing' : 'found', 0, knowledge, fields, shown)
}

// The calls an entry comes to, and a block that came later, which a module may be without as it may
// a call.
function callsOf(id: string, { kind, calls, since }: Entry): readonly string[] {
  if (kind === 'call' || (kind === 'block' && since !== undefined)) return [id]
  return kind === 'hook' && Array.isArray(calls) ? calls : []
}

// What an entry needs: for a call or a hook, what its calls need, and for a block, what it always
// needs and what each prop does. An entry that only describes a permission doesn't need it.
function permissionsOf(
  entry: Entry,
  calls: readonly CallFacts[],
  module: Module,
): readonly PermissionFact[] {
  if (entry.kind !== 'block') {
    const facts = calls.flatMap(each => (each.permission === undefined ? [] : [each.permission]))
    return [...new Map(facts.map(each => [each.id, each])).values()]
  }
  const always = Array.isArray(entry.permissions) ? entry.permissions : []
  const props = Object.entries((entry.props ?? {}) as Record<string, { permission?: string }>)
  return [
    ...always.map((id: string) => permissionFact(id, module)),
    ...props.flatMap(([prop, { permission }]) =>
      permission === undefined ? [] : [permissionFact(permission, module, prop)],
    ),
  ]
}

// A name that's something, though not an entry of the SDK's: a global the host gives, React's, the
// SDK's own package, a prop of a block, a module of Node's or a package.
function beside(name: string, bare: string, knowledge: Knowledge): Answer | undefined {
  const { sdk, entries } = knowledge
  const inside = Object.keys(entries).filter(id => entries[id]?.from === bare)
  if (inside.length > 0) {
    const from = inside.map(id => brief(id, knowledge))
    const text = ascii(lines(from, knowledge))
    return reply('listed', 0, knowledge, { package: bare, entries: from }, text)
  }
  if (bare.startsWith(sdk.package)) return undefined
  const plain = globalNamed(bare) ?? formattingNamed(bare) ?? reactNamed(bare)
  const prop = plain === undefined ? propNamed(bare, knowledge) : undefined
  if (prop !== undefined) return aboutProp(name, prop, knowledge)
  const members = plain === undefined ? membersCalled(bare, knowledge) : []
  if (members.length > 0) {
    const text = table(members.map(({ id, field }) => [id.replace('type.', ''), fieldRow(field)]))
    const all = members.map(({ id, field }) => ({ id, ...field }))
    return reply('listed', 0, knowledge, { requested: name, members: all }, ascii(text))
  }
  const outside = plain ?? packageNamed(bare)
  if (outside === undefined) return undefined
  const { outcome, says, ...rest } = outside
  const fields = { requested: name, entry: { ...rest, summary: says } }
  return reply(outcome, outcome === 'found' ? 0 : 1, knowledge, fields, ascii(wrap(says, '')))
}

interface Member {
  readonly id: string
  readonly field: Readonly<Record<string, unknown>>
}

// The fields of the SDK's types that go by the name, with or without the type's own in front. What
// runModule gives back is run in every example, so run stands for its type.
function membersCalled(asked: string, { entries }: Knowledge): readonly Member[] {
  const [, owner, name] = /^(?:(\w+)\.)?(\w+)$/.exec(asked) ?? []
  const type = owner === 'run' ? 'ModuleRun' : owner
  return Object.entries(entries).flatMap(([id, entry]) => {
    if (entry.kind !== 'type' || !Array.isArray(entry.fields)) return []
    if (type !== undefined && id !== `type.${type}`) return []
    return entry.fields.filter(field => field.name === name).map(field => ({ id, field }))
  })
}

function aboutProp(asked: string, answered: PropAnswer, knowledge: Knowledge): Answer {
  const shown = (name: string, on: readonly PropOn[]) =>
    ascii(table(on.map(({ id, prop }) => [id, propRow(name, prop, titleOf('ui', knowledge))])))
  const blocks = (on: readonly PropOn[]) => on.map(({ id, prop }) => ({ id, ...prop }))
  if (answered.found) {
    const { name, on } = answered
    return reply('listed', 0, knowledge, { prop: name, blocks: blocks(on) }, shown(name, on))
  }
  const { nearest, styling } = answered
  const none = `No block has ${asked}.`
  if (nearest === undefined) {
    const why = styling
      ? ' Bifrost draws the blocks, so a module can only style them with props such as tone, gap ' +
        'and align.'
      : ` List them with ${command} list block.`
    const fields = { requested: asked, closest: [] }
    return reply('not-in-sdk', 1, knowledge, fields, ascii(wrap(none + why, '')))
  }
  const { name, on } = nearest
  const text = ascii(`${none} The nearest is ${name}, on:\n\n${shown(name, on)}`)
  const fields = { requested: asked, closest: [name], blocks: blocks(on) }
  return reply('not-in-sdk', 1, knowledge, fields, text)
}

// A name nothing here has. It's only said to be missing from the SDK when the SDK is known not to
// have it: a call the catalogue, which is complete, hasn't got, or a name shaped like an export
// that none of the package's declarations have. Any other word is just one to search for.
function missing(name: string, plain: string, knowledge: Knowledge): Answer {
  if (/^guide\./i.test(plain)) return guide(plain.slice('guide.'.length), knowledge)
  if (knowledge.exports(plain)) {
    const text = `${name} isn't covered by this reference yet, so this says nothing either way.`
    return reply('not-covered', 1, knowledge, { requested: name }, ascii(wrap(text, '')))
  }
  if (/^BF-/i.test(plain)) {
    const text = `${name} isn't a code this SDK gives. List them with ${command} list diagnostic.`
    return reply('not-in-sdk', 1, knowledge, { requested: name }, ascii(wrap(text, '')))
  }
  if (/^TS\d+$/i.test(plain)) {
    const text =
      `${name} is TypeScript's own code, and the build prints it with TypeScript's message. This ` +
      "reference only has Bifrost's, which start with BF-."
    return reply('not-covered', 1, knowledge, { requested: name }, ascii(wrap(text, '')))
  }
  const groups = new Set(
    Object.keys(knowledge.entries)
      .filter(id => id.startsWith('bifrost.'))
      .flatMap(id => id.split('.').slice(1, -1)),
  )
  const [first = ''] = plain.replace(/^bifrost\./, '').split('.')
  const call = plain.startsWith('bifrost.') || (plain.includes('.') && groups.has(first))
  const exported = /^(?:use[A-Z]|[A-Z][a-z]+[A-Z])\w*$/.test(plain)
  if (!call && !exported) {
    const text = `Nothing in this reference is called ${name}. Search for it: ${command} find `
    // A plain word might be a package, which only the author knows.
    const also = /^[a-z][a-z\d._-]*$/.test(plain) ? `\n\n${wrap(bundling, '')}` : ''
    return reply('no-match', 1, knowledge, { requested: name }, ascii(wrap(text + name, '') + also))
  }
  const closest = near(plain, call, knowledge)
  const { framework } = knowledge.sdk
  const head = `${name} isn't in ${version(knowledge)}, framework ${framework}.`
  const text = closest.length === 0 ? head : `${head}\n\n${rows([['Closest', closest.join('  ')]])}`
  return reply('not-in-sdk', 1, knowledge, { requested: name, closest }, ascii(text))
}

// The names nearest one that isn't there: for a call, those beside it in its group, and for an
// export, those a few letters away.
function near(name: string, call: boolean, { entries }: Knowledge): string[] {
  const wanted = name.replace(/^bifrost\./, '').toLowerCase()
  const kinds = call ? ['call'] : ['hook', 'block', 'function', 'type', 'class']
  const group = wanted.includes('.') ? `${wanted.split('.')[0]}.` : ''
  return Object.entries(entries)
    .filter(([, { kind }]) => kinds.includes(kind))
    .map(([id]) => ({ id, short: id.replace(/^(?:bifrost|type|testing|build|release)\./, '') }))
    .map(({ id, short }) => ({ id, short, off: distance(short.toLowerCase(), wanted) }))
    .filter(
      ({ short, off }) =>
        (group !== '' && short.startsWith(group)) || off <= Math.max(2, wanted.length / 4),
    )
    .sort((one, other) => one.off - other.off || (one.id < other.id ? -1 : 1))
    .slice(0, 4)
    .map(({ id }) => id)
}

interface Brief {
  readonly id: string
  readonly kind: string
  readonly summary: string | null
}

const brief = (id: string, { entries }: Knowledge): Brief => ({
  id,
  kind: entries[id]?.kind ?? '',
  summary: entries[id]?.summary ?? null,
})

function lines(all: readonly Brief[], { entries }: Knowledge): string {
  return table(
    all.map(({ id, kind }) => {
      const entry = entries[id]
      return [id, kind, entry === undefined ? '' : summaryOf(entry, true)]
    }),
  )
}

const most = 5

function find(query: readonly string[], all: boolean, knowledge: Knowledge): Answer {
  const { matches, sure } = search(query, knowledge)
  const total = matches.length
  if (total === 0) {
    const text =
      `Nothing in this reference matches ${query.join(' ')}. ` +
      `Try fewer or plainer words, or ${command} list.`
    const fields = { query, sure, matches, total }
    return reply('no-match', 1, knowledge, fields, ascii(wrap(text, '')))
  }
  const shown = all ? matches : matches.slice(0, most)
  const head = sure ? [] : ['Nothing matches all of that. The nearest there is:']
  const tail =
    shown.length < total ? [`${shown.length} of ${total} matches. Add --all to see every one.`] : []
  const cells = shown.flatMap(match => [...lineOf(match, knowledge), ['', '', `(${why(match)})`]])
  const text = [...head, table(cells), ...tail].join('\n\n')
  return reply('matched', 0, knowledge, { query, sure, matches: shown, total }, ascii(text))
}

function lineOf({ id, kind }: Match, { entries }: Knowledge): string[][] {
  const entry = entries[id]
  return entry === undefined ? [] : [[id, kind, summaryOf(entry, true)]]
}

// Why an answer's there, in the question's own words.
function why({ matched, unmatched }: Match): string {
  const words = matched.map(({ word, as }) => (as === undefined ? word : `${word} as ${as}`))
  const without = unmatched.length === 0 ? '' : `, nothing for ${unmatched.join(', ')}`
  return `matched ${words.join(', ')}${without}`
}

function counts({ entries }: Knowledge): Record<string, number> {
  const kinds: Record<string, number> = {}
  for (const { kind } of Object.values(entries)) kinds[kind] = (kinds[kind] ?? 0) + 1
  return kinds
}

const plurals: Readonly<Record<string, string>> = {
  boundary: 'boundaries',
  capability: 'capabilities',
  class: 'classes',
  runtime: 'missing built-ins',
}
const plural = (kind: string) => plurals[kind] ?? `${kind}s`

function list(asked: string | undefined, knowledge: Knowledge): Answer {
  const kinds = counts(knowledge)
  if (asked === undefined) {
    const cells = Object.entries(kinds).map(([kind, count]) => [kind, String(count)])
    const text = `${table(cells)}\n\nList one kind: ${command} list hook`
    return reply('listed', 0, knowledge, { kinds }, ascii(text))
  }
  const kind = Object.keys(kinds).find(each => [each, plural(each)].includes(asked.toLowerCase()))
  if (kind === undefined) {
    const text = `There's no kind called ${asked}. There are ${listed(Object.keys(kinds))}.`
    const fields = { requested: asked, kinds: Object.keys(kinds) }
    return reply('no-match', 1, knowledge, fields, ascii(wrap(text, '')))
  }
  const entries = Object.keys(knowledge.entries)
    .filter(id => knowledge.entries[id]?.kind === kind)
    .map(id => brief(id, knowledge))
  return reply('listed', 0, knowledge, { kind, entries }, ascii(lines(entries, knowledge)))
}

function overview(knowledge: Knowledge): Answer {
  const { sdk, coverage } = knowledge
  const kinds = counts(knowledge)
  const main = ['call', 'hook', 'block', 'type', 'permission', 'refusal', 'recipe']
  const has = main.filter(kind => kinds[kind] !== undefined)
  const capabilities = knowledge.catalogue.capabilities.map(({ name }) => name)
  const from = sdk.revision === null ? '' : `, built from ${sdk.revision.slice(0, 8)}`
  const start: Row[] = [
    ['inspect find <words>', 'what the SDK has for an idea'],
    ['inspect <name>', 'one call, hook, block, type, permission or refusal'],
    ['inspect list <kind>', 'every entry of a kind'],
    ['inspect guide', 'how to go about something, such as testing or releasing'],
    ['inspect recipe', 'working examples to build on'],
    ['inspect <BF code>', 'what a build said, by its code or the sentence itself'],
    ['inspect project', 'what this module asks for, and with --check what to fix'],
  ]
  const text = [
    `Bifrost module ${version(knowledge)}, framework ${sdk.framework}${from}`,
    rows([
      ['Capabilities', capabilities.join('  ')],
      ['Entries', has.map(kind => `${kinds[kind]} ${plural(kind)}`).join('  ')],
    ]),
    `Start with\n\n${table(start.map(([left, right]) => [`  ${left}`, String(right)]))}`,
    ...(coverage.missing.length === 0
      ? []
      : [`This reference doesn't cover ${listed(coverage.missing, 'or')} yet.`]),
  ].join('\n\n')
  const { undescribed, ...covers } = coverage
  const fields = { capabilities, kinds, coverage: { ...covers, undescribed: undescribed.length } }
  return reply('listed', 0, knowledge, fields, ascii(text))
}

function recipe(name: string | undefined, file: string | undefined, knowledge: Knowledge): Answer {
  const { recipes, recipesFolder } = knowledge
  const names = recipes.map(each => each.name)
  if (name === undefined) {
    const text =
      recipes.length === 0
        ? 'This SDK has no recipes yet.'
        : table(recipes.map(each => [each.name, needs(each), each.summary]))
    return withoutUnread(reply('listed', 0, knowledge, { recipes }, ascii(text)), knowledge)
  }
  const unread = knowledge.unreadRecipes.get(name.toLowerCase())
  if (unread !== undefined) throw unread
  const wanted = recipes.find(each => each.name === name.toLowerCase())
  if (wanted === undefined) {
    const which = names.length === 0 ? 'This SDK has none yet.' : `There are ${listed(names)}.`
    const text = `There's no recipe called ${name}. ${which}`
    return reply(
      'no-match',
      1,
      knowledge,
      { requested: name, recipes: names },
      ascii(wrap(text, '')),
    )
  }
  if (file === undefined) {
    return reply('found', 0, knowledge, { recipe: wanted }, recipeCard(wanted))
  }
  // Only a file the recipe lists is ever opened, so no path leads out of its folder.
  if (!wanted.files.includes(file)) {
    const text = `${wanted.name} has no file ${file}. It has ${listed(wanted.files)}.`
    const fields = { requested: file, recipe: wanted }
    return reply('no-match', 1, knowledge, fields, ascii(wrap(text, '')))
  }
  const text = readFileSync(join(recipesFolder, wanted.name, file), 'utf8')
  return reply('found', 0, knowledge, { recipe: wanted, file: { path: file, text } }, text)
}

// A guide as it's written, or which there are. Each is on one job, so it's printed whole.
function guide(name: string | undefined, knowledge: Knowledge): Answer {
  const { guides, entries } = knowledge
  if (name === undefined) {
    const text = table(guides.map(each => [each.name, each.summary]))
    const listing = guides.map(each => brief(`guide.${each.name}`, knowledge))
    return reply('listed', 0, knowledge, { kind: 'guide', entries: listing }, ascii(text))
  }
  const wanted = guides.find(each => each.name === name.toLowerCase())
  if (wanted === undefined) {
    const names = guides.map(each => each.name)
    const text = `There's no guide called ${name}. There are ${listed(names)}.`
    const fields = { requested: name, guides: names }
    return reply('no-match', 1, knowledge, fields, ascii(wrap(text, '')))
  }
  const id = `guide.${wanted.name}`
  const fields = { entry: { id, ...entries[id] }, text: wanted.text }
  return reply('found', 0, knowledge, fields, ascii(printed(wanted)))
}

const needs = ({ permissions }: Recipe) =>
  permissions.length === 0 ? 'no permission' : permissions.join(' ')

function recipeCard(made: Recipe): string {
  const { name, summary, files, covers, uses } = made
  return ascii(
    [
      `recipe ${name}  ${needs(made)}\n${wrap(summary, '  ')}`,
      rows([
        ['Files', files.join('  ')],
        ['Covers', covers],
        ['Uses', uses.join('  ')],
      ]),
      `Print a file: ${command} recipe ${name} src/module.tsx`,
    ].join('\n\n'),
  )
}
