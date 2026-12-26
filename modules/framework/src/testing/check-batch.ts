// Checks a module's batches the way Heimdall's shadow tree does (ShadowTree.swift, with the block
// rules in schema.ts, less what the Bifrost a run plays hasn't got yet), so a test fails on a batch
// Bifrost would refuse, which in Bifrost pauses the module. The root takes only Panels, a Panel
// goes only under the root and draws a panel the manifest names, once, a block holds only what its
// rule lets it, each prop has its rule's type and size, no text holds a hidden character, and the
// node, depth, ops and text caps hold.
//
// The renderer cleans what it sends, so a test feeds raw ops in here to check what the renderer
// would have hidden. Heimdall stops at the first op it refuses and takes nothing from that batch,
// so a refused batch gives one line, saying what's wrong in plain words, and leaves the tree as it
// was.

import { Buffer } from 'node:buffer'

import type { BlockRule, BlockType, PropRule } from '../blocks/schema.ts'
import { blocks, icons, maxWireID } from '../blocks/schema.ts'
import { isHostName } from '../build/manifest.ts'
import type { Json } from '../client/calls.ts'
import type { ClientLimits } from '../client/generated/baseline.ts'
import type { Catalogue } from '../client/generated/catalogue.ts'
import { catalogue } from '../client/generated/catalogue.ts'
import { limits as ownLimits } from '../client/generated/index.ts'
import { isHidden } from '../text.ts'
import { discussCards, slackIDs } from './call-args.ts'
import { hostLimits, isWellFormed } from './host.ts'

type Props = Record<string, Json>

type Content =
  | { readonly kind: 'root' }
  | { readonly kind: 'text'; readonly text: string }
  | { readonly kind: 'block'; readonly type: BlockType; readonly props: Props }

interface Node {
  content: Content
  parent: number | null
  children: number[]
  hidden: boolean
}

interface Tree {
  readonly nodes: Map<number, Node>
  // Nodes made but not placed yet. A batch can build a subtree before it hangs it on the tree,
  // but one that ends with any of these left over is refused.
  readonly loose: Set<number>
  // The node that draws each manifest panel.
  readonly panelNodes: Map<string, number>
}

const rules: Readonly<Record<BlockType, BlockRule>> = blocks
const { later = {}, capabilities }: Catalogue = catalogue

// The Bifrost a batch is checked for: its limits, and whether it has a block, a prop, a choice or
// an icon, by the catalogue's path for it.
interface Played {
  readonly limits: ClientLimits
  readonly has: Has
}
type Has = (path: string) => boolean
const hasAt =
  (ui: number): Has =>
  path =>
    (later[path] ?? 1) <= ui
const LF = 0x0a
const TAB = 0x09

// Thrown with the line that says why the batch is refused.
class Refused {
  readonly line: string
  constructor(line: string) {
    this.line = line.charAt(0).toUpperCase() + line.slice(1)
  }
}

// How a line puts a block, a prop or a value Bifrost doesn't have, which is the reason the panel's
// notice gives for them too (ModuleNotice.pausedOnUnknown).
const unknown = "this version of Bifrost doesn't have"

const count = (value: number) => value.toLocaleString('en-GB')

// A value from the module as a line shows it, cut short when it's long.
function shown(value: unknown): string {
  const json = JSON.stringify(value) ?? String(value)
  return json.length > 40 ? `${json.slice(0, 40)}...` : json
}

// A list of names as a line reads it, such as "leading, center or trailing".
function either(names: readonly string[], last = 'or'): string {
  if (names.length < 2) return names.join('')
  return `${names.slice(0, -1).join(', ')} ${last} ${names.at(-1)}`
}

const isObject = (value: unknown): value is Props =>
  typeof value === 'object' && value !== null && !Array.isArray(value)

const isWhole = (value: unknown, min: number, max: number): value is number =>
  typeof value === 'number' && Number.isInteger(value) && value >= min && value <= max

/**
 * Checks raw updates by the rules Bifrost keeps. `runModule` does this for you and puts what it
 * finds in `run.refusals`, so it's only for updates you got some other way.
 */
export class BatchChecker {
  readonly #panels: ReadonlySet<string>
  readonly #played: Played
  #tree: Tree = {
    nodes: new Map([[0, { content: { kind: 'root' }, parent: null, children: [], hidden: false }]]),
    loose: new Set(),
    panelNodes: new Map(),
  }

  // panels are the ids of the manifest's panels, which are the only ones a Panel can draw. limits
  // are those of the Bifrost a run plays, this SDK's own when left out, and every cap on a text or
  // on the tree goes by them. ui is its revision of the blocks, this SDK's own when left out too,
  // and anything that came after it is refused as something it has never heard of.
  constructor(
    panels: readonly string[],
    limits: ClientLimits = ownLimits,
    ui: number = capabilities.ui.revision,
  ) {
    this.#panels = new Set(panels)
    this.#played = { limits, has: hasAt(ui) }
  }

  /**
   * Checks one update against what the ones before it drew. It gives an empty list for one Bifrost
   * would take, and otherwise one line that says why it wouldn't.
   */
  // A batch that passes is kept, and one that doesn't leaves the tree as it was. The batch goes
  // through JSON first, as it does on its way to Bifrost.
  check(ops: readonly unknown[]): string[] {
    let batch: unknown
    try {
      batch = JSON.parse(JSON.stringify(ops))
    } catch {
      return ["The batch isn't JSON, so it can't go to Bifrost"]
    }
    if (!Array.isArray(batch)) return ["The batch isn't a list of ops"]
    if (!isWellFormed(batch)) {
      return ["The batch has a lone surrogate in a string, so it isn't JSON Bifrost can read"]
    }
    const { limits } = this.#played
    if (batch.length > limits.opsPerBatch) {
      const cap = count(limits.opsPerBatch)
      return [`The batch has ${count(batch.length)} ops, over Heimdall's cap of ${cap}`]
    }
    // The line the host sends it on. Most Chinese, Japanese and Korean characters take three bytes
    // there, so a lot of them can go over it while the text is still within its budget.
    const bytes = Buffer.byteLength(JSON.stringify({ ops: batch, type: 'batch' }))
    if (bytes > hostLimits.replyLineBytes) {
      const cap = count(hostLimits.replyLineBytes)
      return [`The batch is ${count(bytes)} bytes of JSON, over Heimdall's cap of ${cap}`]
    }
    const tree = structuredClone(this.#tree)
    try {
      batch.forEach((op, index) => {
        this.#apply(tree, op, index)
      })
      // Counted once the batch is done, as React makes rows that move to another list before it
      // takes the old ones away.
      const nodes = tree.nodes.size - 1
      if (nodes > limits.nodes) {
        throw new Refused(
          `the tree would hold ${count(nodes)} nodes, ` +
            `over Heimdall's cap of ${count(limits.nodes)} nodes`,
        )
      }
      const left = Math.min(...tree.loose)
      if (Number.isFinite(left)) {
        throw new Refused(`${describe(tree, left)} was made but never put in the tree`)
      }
      const units = textUnits(tree)
      if (units > limits.textBudget) {
        throw new Refused(
          `the tree would hold ${count(units)} UTF-16 units of text, ` +
            `over Heimdall's budget of ${count(limits.textBudget)}`,
        )
      }
    } catch (error) {
      if (error instanceof Refused) return [error.line]
      throw error
    }
    this.#tree = tree
    return []
  }

  #apply(tree: Tree, op: unknown, index: number) {
    const fields = Array.isArray(op) ? (op as unknown[]) : []
    const [name, first, second, third] = fields
    const id = (value: unknown, root = false) => nodeID(value, root, index)
    const shape = (size: number) => fields.length === size
    if (name === 'create' && shape(4)) {
      const made = id(first)
      if (typeof second !== 'string') throw badOp(op, index)
      if (!Object.hasOwn(rules, second) || !this.#played.has(second)) {
        fail(`op ${index} makes a ${shown(second)}, which is a block ${unknown}`)
      }
      if (!isObject(third)) throw badOp(op, index)
      this.#create(tree, made, second as BlockType, third, index)
    } else if ((name === 'text' || name === 'setText') && shape(3)) {
      const node = id(first)
      if (typeof second !== 'string') throw badOp(op, index)
      if (name === 'text') makeText(tree, node, second, index, this.#played)
      else setText(tree, node, second, index, this.#played)
    } else if ((name === 'append' && shape(3)) || (name === 'insert' && shape(4))) {
      const parent = id(first, true)
      const child = id(second)
      place(tree, child, parent, name === 'insert' ? id(third) : null, index, this.#played)
    } else if (name === 'remove' && shape(3)) {
      const parent = id(first, true)
      remove(tree, id(second), parent, index)
    } else if (name === 'update' && shape(3)) {
      const node = id(first)
      if (!isObject(second)) throw badOp(op, index)
      this.#update(tree, node, second, index)
    } else if ((name === 'hide' || name === 'unhide') && shape(2)) {
      nodeAt(tree, id(first), index).hidden = name === 'hide'
    } else {
      throw badOp(op, index)
    }
  }

  // A new node needs an id nothing else has. Its props are checked in
  // the order of their names, and a null one is left out, as it would be on the way to the screen.
  #create(tree: Tree, id: number, type: BlockType, props: Props, index: number) {
    checkFree(tree, id, index)
    const where = `${type} node ${id}`
    const kept: Props = {}
    for (const key of Object.keys(props).sort()) {
      const value = props[key]
      if (value === null || value === undefined) continue
      checkProp(type, key, value, where, this.#played)
      kept[key] = value
    }
    checkRequired(type, kept, where)
    if (type === 'Panel') this.#claimPanel(tree, kept, id, null)
    tree.nodes.set(id, { content: { kind: 'block', type, props: kept }, ...unplaced() })
    tree.loose.add(id)
  }

  // A null change takes that prop away, and the block still has to have every prop it needs.
  #update(tree: Tree, id: number, changes: Props, index: number) {
    const node = nodeAt(tree, id, index)
    if (node.content.kind !== 'block') {
      throw new Refused(`op ${index} changes the props of ${describe(tree, id)}, which has none`)
    }
    const { type, props: old } = node.content
    const where = `${type} node ${id}`
    const props = { ...old }
    for (const key of Object.keys(changes).sort()) {
      const change = changes[key]
      if (change === null || change === undefined) {
        checkKnown(type, key, where, this.#played.has)
        delete props[key]
      } else {
        checkProp(type, key, change, where, this.#played)
        props[key] = change
      }
    }
    checkRequired(type, props, where)
    if (type === 'Panel') this.#claimPanel(tree, props, id, old)
    node.content = { kind: 'block', type, props }
  }

  // A Panel draws one of the manifest's panels, and no two Panels can draw the same one. An update
  // can move a Panel to another panel, which frees the one it had.
  #claimPanel(tree: Tree, props: Props, id: number, old: Props | null) {
    const panel = props.id
    if (typeof panel !== 'string') return
    if (!this.#panels.has(panel)) {
      const named = this.#panels.size === 0 ? 'none' : either([...this.#panels])
      throw new Refused(
        `Panel node ${id}: the manifest has no panel ${shown(panel)}, only ${named}`,
      )
    }
    const holder = tree.panelNodes.get(panel)
    if (holder !== undefined && holder !== id) {
      throw new Refused(
        `Panel node ${id}: the panel ${shown(panel)} is already drawn by Panel node ${holder}`,
      )
    }
    if (old !== null && typeof old.id === 'string' && old.id !== panel) {
      tree.panelNodes.delete(old.id)
    }
    tree.panelNodes.set(panel, id)
  }
}

const unplaced = () => ({ parent: null, children: [], hidden: false })

function badOp(op: unknown, index: number): Refused {
  return new Refused(`op ${index} isn't an op Heimdall knows: ${shown(op)}`)
}

// A node's id, or 0 where the root can stand, which is the parent of a place or a remove.
function nodeID(value: unknown, root: boolean, index: number): number {
  if (isWhole(value, root ? 0 : 1, maxWireID)) return value
  return fail(
    `op ${index} has ${shown(value)} where a node's id goes, ` +
      `and that has to be a whole number from ${root ? 0 : 1} to ${count(maxWireID)}`,
  )
}

function fail(line: string): never {
  throw new Refused(line)
}

function nodeAt(tree: Tree, id: number, index: number): Node {
  return tree.nodes.get(id) ?? fail(`op ${index} names node ${id}, which isn't in the tree`)
}

// How a line names a node: by its block and id, as a text node, or as the root. A text node gets
// "the" in front, so a line that starts with one can't be read as a Text block.
function describe(tree: Tree, id: number): string {
  const content = tree.nodes.get(id)?.content
  if (content?.kind === 'block') return `${content.type} node ${id}`
  if (content?.kind === 'text') return `the text node ${id}`
  return id === 0 ? 'the root' : `node ${id}`
}

function checkFree(tree: Tree, id: number, index: number) {
  if (tree.nodes.has(id)) fail(`op ${index} makes node ${id}, which is already in the tree`)
}

// A text node holds up to longText, where LF and tab can go.
function makeText(tree: Tree, id: number, text: string, index: number, played: Played) {
  checkFree(tree, id, index)
  checkNodeText(text, id, played)
  tree.nodes.set(id, { content: { kind: 'text', text }, ...unplaced() })
  tree.loose.add(id)
}

function setText(tree: Tree, id: number, text: string, index: number, played: Played) {
  const node = nodeAt(tree, id, index)
  if (node.content.kind !== 'text') {
    fail(`op ${index} sets the text of ${describe(tree, id)}, which isn't a text node`)
  }
  checkNodeText(text, id, played)
  node.content = { kind: 'text', text }
}

function checkNodeText(text: string, id: number, { limits }: Played) {
  checkLength(text, 0, limits.longText, `the text node ${id}`)
  checkCharacters(text, true, `the text node ${id}`)
}

// Hangs a child on a parent, before one of the parent's children or at the end. Placing a child
// that's already the parent's own moves it, which is how a renderer reorders, but a node never
// moves to another parent.
function place(
  tree: Tree,
  child: number,
  parent: number,
  before: number | null,
  index: number,
  played: Played,
) {
  const parentNode = nodeAt(tree, parent, index)
  const childNode = nodeAt(tree, child, index)
  checkFits(tree, child, parent, index, played.has)
  if (before !== null) {
    const beforeNode = nodeAt(tree, before, index)
    if (before === child || beforeNode.parent !== parent) {
      fail(
        `op ${index} puts node ${child} before node ${before}, ` +
          `which isn't another child of ${describe(tree, parent)}`,
      )
    }
  }
  if (childNode.parent === null) {
    checkCycleAndDepth(tree, child, parent, index, played)
    tree.loose.delete(child)
    childNode.parent = parent
  } else if (childNode.parent === parent) {
    parentNode.children.splice(parentNode.children.indexOf(child), 1)
  } else {
    fail(
      `op ${index} puts node ${child} in ${describe(tree, parent)}, but it's already in ` +
        `${describe(tree, childNode.parent)}, and a node never moves to another parent`,
    )
  }
  const at = before === null ? -1 : parentNode.children.indexOf(before)
  parentNode.children.splice(at < 0 ? parentNode.children.length : at, 0, child)
}

// The root takes only Panels, a Panel goes only under the root, and every other block takes what
// its rule says: nothing, only text nodes, or blocks.
function checkFits(tree: Tree, child: number, parent: number, index: number, has: Has) {
  const outer = nodeAt(tree, parent, index).content
  const inner = nodeAt(tree, child, index).content
  const what = describe(tree, child)
  const into = describe(tree, parent)
  if (outer.kind === 'root') {
    if (inner.kind === 'block' && inner.type === 'Panel') return
    fail(`${what} can't go at the root, which only takes Panels`)
  }
  if (inner.kind === 'block' && inner.type === 'Panel') {
    fail(`${what} can't go in ${into}, as a Panel only goes at the root`)
  }
  const isHolder = outer.kind === 'block' && has(`${outer.type}.children`)
  const holds = isHolder ? rules[outer.type].children : 'none'
  if (holds === 'text' && inner.kind === 'block') {
    fail(`${into} only holds text, so ${what} can't go in it`)
  }
  if (holds === 'blocks' && inner.kind === 'text') {
    fail(`${into} only holds blocks, so ${what} can't go in it, but a Text can hold it`)
  }
  if (holds === 'none') fail(`${into} can't hold anything, so ${what} can't go in it`)
}

// A node placed for the first time brings its whole subtree. The walk up from the parent finds a
// cycle and the parent's depth, and the walk down finds how deep the subtree goes. A loose
// subtree's top counts as depth 1, as only a Panel can go under the root, so the real depth is
// checked again when the subtree is hung on the tree.
function checkCycleAndDepth(
  tree: Tree,
  child: number,
  parent: number,
  index: number,
  { limits }: Played,
) {
  const tooDeep = () =>
    fail(
      `op ${index} puts node ${child} in ${describe(tree, parent)}, which takes the tree ` +
        `deeper than Heimdall's cap of ${limits.depth} levels`,
    )
  let depth = 0
  let current = parent
  while (current !== 0) {
    if (current === child) fail(`op ${index} would put node ${child} inside itself`)
    const up = tree.nodes.get(current)?.parent ?? null
    depth += 1
    if (up === null) break
    if (depth > limits.depth) tooDeep()
    current = up
  }
  const room = limits.depth - depth - 1
  if (room < 0) tooDeep()
  const pending: [number, number][] = [[child, 0]]
  for (let next = pending.pop(); next !== undefined; next = pending.pop()) {
    const [id, level] = next
    const children = tree.nodes.get(id)?.children ?? []
    if (children.length === 0) continue
    if (level >= room) tooDeep()
    for (const below of children) pending.push([below, level + 1])
  }
}

// Takes a node out of its parent and forgets it with everything under it, which frees their ids
// and any panel they drew.
function remove(tree: Tree, child: number, parent: number, index: number) {
  const parentNode = nodeAt(tree, parent, index)
  const childNode = nodeAt(tree, child, index)
  if (childNode.parent !== parent) {
    fail(`op ${index} takes node ${child} out of ${describe(tree, parent)}, but it isn't there`)
  }
  parentNode.children.splice(parentNode.children.indexOf(child), 1)
  const pending = [child]
  for (let id = pending.pop(); id !== undefined; id = pending.pop()) {
    const node = tree.nodes.get(id)
    if (node === undefined) continue
    tree.nodes.delete(id)
    pending.push(...node.children)
    const content = node.content
    if (content.kind === 'block' && content.type === 'Panel') {
      const panel = content.props.id
      if (typeof panel === 'string' && tree.panelNodes.get(panel) === id) {
        tree.panelNodes.delete(panel)
      }
    }
  }
}

function checkKnown(type: BlockType, key: string, where: string, has: Has): PropRule {
  const rule = rules[type]
  const isKnown = (prop: string) => has(`${type}.${prop}`)
  if (Object.hasOwn(rule.props, key) && isKnown(key)) return rule.props[key]
  const known = Object.keys(rule.props).filter(isKnown)
  const takes = known.length === 0 ? 'it takes no props' : `it only takes ${either(known, 'and')}`
  return fail(`${where} has a prop ${unknown}, ${shown(key)}, as ${takes}`)
}

// Every required prop is there, and of the props a block needs exactly one of, one is, so a
// SourceLink with neither target or both is refused, at its create and at an update that takes one
// away or adds the other.
function checkRequired(type: BlockType, props: Props, where: string) {
  const rule = rules[type]
  for (const key of [...rule.required].sort()) {
    if (!Object.hasOwn(props, key)) fail(`${where}: ${key} is required`)
  }
  const one = [...(rule.exactlyOne ?? [])].sort()
  if (one.length > 0 && one.filter(key => Object.hasOwn(props, key)).length !== 1) {
    fail(`${where} needs ${one.join(' or ')}, not both.`)
  }
}

// Checks one prop's value against its rule: its type and size, and no hidden character anywhere
// in it.
function checkProp(
  type: BlockType,
  key: string,
  value: Json,
  where: string,
  { limits, has }: Played,
) {
  const rule = checkKnown(type, key, where, has)
  const prop = `${where}: ${key}`
  switch (rule.kind) {
    case 'text':
      if (typeof value !== 'string') fail(`${prop} ${shown(value)} isn't text`)
      checkLength(value, 0, limits[rule.limit], prop)
      checkCharacters(value, rule.lines, prop)
      return
    case 'line':
      if (typeof value !== 'string') fail(`${prop} ${shown(value)} isn't text`)
      checkLength(value, rule.min, limits[rule.limit], prop)
      checkCharacters(value, false, prop)
      return
    case 'int':
      if (!isWhole(value, rule.min, rule.max)) {
        const range = `from ${count(rule.min)} to ${count(rule.max)}`
        fail(`${prop} ${shown(value)} isn't a whole number ${range}`)
      }
      return
    case 'bool':
      if (typeof value !== 'boolean') fail(`${prop} ${shown(value)} isn't true or false`)
      return
    case 'choice':
      checkValue(value, rule.values, prop, each => has(`${type}.${key}.${each}`))
      return
    case 'icon':
      checkValue(value, icons, prop, each => has(`icons.${each}`))
      return
    case 'options':
      checkOptions(value, rule, key, where, limits)
      return
    case 'handler': {
      const only = isObject(value) && Object.keys(value).length === 1
      if (!only || !isWhole(value.$fn, 1, maxWireID)) {
        fail(`${prop} ${shown(value)} isn't a handler`)
      }
      return
    }
    case 'cards':
      checkCards(value, key, where, limits)
      return
    case 'link':
      if (typeof value !== 'string') fail(`${prop} ${shown(value)} isn't text`)
      checkLength(value, 0, linkUnits, prop)
      checkCharacters(value, false, prop)
      if (webLink(value) === null) {
        fail(
          `${prop} ${shown(value)} must be an https URL to a public host, with no login ` +
            'details or custom port.',
        )
      }
      return
    case 'slackRef':
      checkSlackRef(value, prop)
      return
    default:
      // A new kind of prop doesn't compile until it has its check above.
      return rule satisfies never
  }
}

// One of the names a choice or an icon can be.
function checkValue(value: Json, values: readonly string[], prop: string, has: Has) {
  if (typeof value !== 'string') fail(`${prop} ${shown(value)} isn't text`)
  if (values.includes(value) && has(value)) return
  const known = either(values.filter(has), 'and')
  fail(`${prop} ${shown(value)} is a value ${unknown}, as it only takes ${known}`)
}

// The longest a web link can be, in UTF-16 units (LinkRule.maxUnits).
export const linkUnits = 2_048

const scheme = 'https://'
// ASCII letters and digits, - . _ ~, the delimiters : / ? # @ ! $ & ' ( ) * + , ; = and the % of
// an escape. Square brackets only belong round an IP address, which a link can't have.
const urlCharacters = /^[A-Za-z0-9\-._~:/?#@!$&'()*+,;=%]+$/

// The text when it's a web link Heimdall can open (LinkRule.web), or null: an https URL of up to
// linkUnits, written only in the characters a URL can hold as it is, so nothing hidden, no space
// and no backslash, which browsers read as a slash. It has no user or password, no port but a
// literal 443, and a host isHostName takes. Every % starts an escape of two hex digits and a
// fragment holds no second #, as Foundation's parse refuses anything else, and Heimdall needs its
// parse to agree with the text.
export function webLink(text: string): string | null {
  if (text.length > linkUnits || !urlCharacters.test(text) || !text.startsWith(scheme)) return null
  const authority = /^[^/?#]*/.exec(text.slice(scheme.length))?.[0] ?? ''
  if (authority.includes('@')) return null
  const colon = authority.indexOf(':')
  if (colon >= 0 && authority.slice(colon + 1) !== '443') return null
  if (!isHostName(colon >= 0 ? authority.slice(0, colon) : authority)) return null
  if (/%(?![0-9A-Fa-f]{2})/.test(text)) return null
  const hash = text.indexOf('#')
  return hash >= 0 && text.includes('#', hash + 1) ? null : text
}

// A Slack message: an object of exactly channel and ts, and thread for a reply, each one of
// Slack's ids, where a null thread counts as none (SourceLinkTarget.slackRef). A hidden character
// in any of its strings refuses the node first, as it would in any other prop.
function checkSlackRef(value: Json, prop: string) {
  if (isObject(value)) {
    for (const [field, text] of Object.entries(value)) {
      if (typeof text === 'string') checkCharacters(text, false, `${prop}.${field}`)
    }
  }
  const fields: Props = isObject(value) ? value : {}
  const { channel, ts, thread = null } = fields
  const known = Object.keys(fields).every(key => ['channel', 'ts', 'thread'].includes(key))
  const ids = slackIDs.isChannel(channel) && slackIDs.isTimestamp(ts)
  if (!isObject(value) || !known || !ids || !(thread === null || slackIDs.isTimestamp(thread))) {
    fail(`${prop} ${shown(value)} must be {channel, ts} with Slack ids, plus thread for a reply.`)
  }
}

function checkLength(text: string, min: number, max: number, prop: string) {
  if (text.length > max) {
    fail(`${prop} is ${count(text.length)} UTF-16 units long, over its cap of ${count(max)}`)
  }
  if (text.length < min) {
    fail(`${prop} is ${count(text.length)} UTF-16 units long, and it needs at least ${count(min)}`)
  }
}

// A hidden character refuses the node whatever prop it's in. LF and tab are fine where the text
// can hold lines. The subject is what the line names, such as "Button node 3: label".
function checkCharacters(text: string, lines: boolean, subject: string) {
  for (const character of text) {
    const code = character.codePointAt(0) ?? 0
    if (!isHidden(code)) continue
    if (code === LF || code === TAB) {
      if (lines) continue
      fail(`${subject} has a line break or tab, but it has to be on one line`)
    }
    const name = `U+${code.toString(16).toUpperCase().padStart(4, '0')}`
    fail(`${subject} holds the hidden character ${name}, which Heimdall refuses in any text`)
  }
}

// An array of {value, label}, as many as the rule allows, each on one line within shortText, with
// no value twice.
function checkOptions(
  value: Json,
  { min, max }: { readonly min: number; readonly max: number },
  key: string,
  where: string,
  limits: ClientLimits,
) {
  const prop = `${where}: ${key}`
  if (!Array.isArray(value)) return fail(`${prop} ${shown(value)} isn't a list of options`)
  if (value.length < min || value.length > max) {
    fail(`${prop} has ${value.length} options, and it takes ${min} to ${max}`)
  }
  const seen = new Set<string>()
  value.forEach((item, at) => {
    const option = `${key}[${at}]`
    const fields = isObject(item) && Object.keys(item).length === 2 ? item : {}
    const { value: chosen, label } = fields
    if (typeof chosen !== 'string' || typeof label !== 'string') {
      fail(`${where}: ${option} ${shown(item)} isn't {value, label}, both text`)
    }
    // Composed, as Swift takes two ways to write the same accented letter for one text.
    const same = chosen.normalize('NFC')
    if (seen.has(same)) fail(`${where}: ${option} has the value ${shown(chosen)} again`)
    seen.add(same)
    for (const [field, text] of [
      ['value', chosen],
      ['label', label],
    ] as const) {
      const subject = `${where}: ${option}.${field}`
      checkLength(text, 0, limits.shortText, subject)
      checkCharacters(text, false, subject)
    }
  })
}

// Cards as a Discuss request takes them (DiscussRequest.cards). Cards it turns down are looked
// through for a hidden character first, as one of those refuses the node in any prop.
function checkCards(value: Json, key: string, where: string, limits: ClientLimits) {
  if (discussCards(value, limits) !== null) return
  if (Array.isArray(value)) {
    value.forEach((item, at) => {
      if (!isObject(item)) return
      for (const [field, text] of Object.entries(item)) {
        const subject = `${where}: ${key}[${at}].${field}`
        if (typeof text === 'string') checkCharacters(text, true, subject)
      }
    })
  }
  fail(
    `${where}: ${key} aren't cards a Discuss request takes: up to ${limits.discussCards}, each ` +
      `with only a label of 1 to ${limits.discussLabel} UTF-16 units on one line and a text of ` +
      `1 to ${count(limits.discussText)}`,
  )
}

// The UTF-16 units of every string in the tree: text nodes, and every string in a prop, however
// deep, as an option's label counts too.
function textUnits(tree: Tree): number {
  let units = 0
  for (const { content } of tree.nodes.values()) {
    if (content.kind === 'text') units += content.text.length
    else if (content.kind === 'block') units += unitsIn(content.props)
  }
  return units
}

function unitsIn(value: Json): number {
  if (typeof value === 'string') return value.length
  if (typeof value !== 'object' || value === null) return 0
  return Object.values(value).reduce<number>((sum, item) => sum + unitsIn(item), 0)
}

// What to add when all React says is that something it was given to draw was undefined, and only in
// a link. On a Bifrost older than a block that's nearly always the block, so this names each one it
// hasn't got.
export function undefinedBlock(line: string, ui: number): string {
  if (!/Minified React error #130;.*args\[\]=undefined/.test(line)) return ''
  const missing = Object.entries(later).filter(([path, at]) => !path.includes('.') && at > ui)
  const [first] = missing
  if (first === undefined) return ''
  const { title } = capabilities.ui
  const named = either(missing.map(([name, since]) => `${name} (${title} ${since})`))
  return (
    ` The Bifrost this run plays has ${title} ${ui}, so it has no ${named}, and a block it ` +
    `hasn't got is undefined. Test for it first, as in \`${first[0]} ? <${first[0]} /> : null\`, ` +
    'or require the revision that brought it.'
  )
}
