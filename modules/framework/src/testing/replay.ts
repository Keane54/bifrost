// Plays a module's batches into a tree the way the host draws them, for a test to look at. It only
// follows the ops, so it isn't a check: BatchChecker (check-batch.ts) holds the batches to
// Heimdall's rules, and this only fails on an op that names a node it doesn't have.

import type { BlockType } from '../blocks/schema.ts'
import type { Json } from '../client/calls.ts'
import type { Op } from '../renderer/tree.ts'

/** Something on screen in a test: a text as its string, or a block. */
export type Shown = string | ShownNode
/** A block on screen in a test, which `run.press` and `run.edit` take. */
export interface ShownNode {
  /** Bifrost's own number for it, which a test has no use for. */
  id: number
  /** Which block it is, such as `Button`. */
  type: BlockType
  /** Its props as Bifrost has them. A handler is a number of Bifrost's own, so press it instead. */
  props: Record<string, Json>
  /** The texts and blocks inside it, in order. */
  children: Shown[]
}

interface Held {
  readonly type: string | null
  readonly props: Record<string, Json>
  text: string
  readonly ids: number[]
  hidden: boolean
}

/**
 * Turns the raw updates a module sent into the tree they show. `run.tree()` does this for you, so
 * it's only for updates you got some other way.
 */
// Hidden nodes are left out. A removed node goes
// with everything under it, so an op that names a node the host doesn't have, or no longer has,
// throws, and so does one Heimdall has no name for.
export function replay(batches: readonly (readonly Op[])[]): Shown[] {
  const held = (type: string | null, props: Record<string, Json>, text: string): Held => ({
    type,
    props,
    text,
    ids: [],
    hidden: false,
  })
  const nodes = new Map<number, Held>([[0, held('root', {}, '')]])
  const node = (id: number) => {
    const found = nodes.get(id)
    if (found === undefined) throw new Error(`node ${id} wasn't created`)
    return found
  }
  const detach = (parent: number, id: number) => {
    const ids = node(parent).ids
    if (ids.includes(id)) ids.splice(ids.indexOf(id), 1)
  }
  const create = (id: number, made: Held) => {
    if (nodes.has(id)) throw new Error(`node ${id} was created twice`)
    nodes.set(id, made)
  }
  const drop = (id: number) => {
    for (const child of node(id).ids) drop(child)
    nodes.delete(id)
  }
  for (const op of batches.flat()) {
    switch (op[0]) {
      case 'create':
        create(op[1], held(op[2], { ...(op[3] as Record<string, Json>) }, ''))
        break
      case 'text':
        create(op[1], held(null, {}, op[2]))
        break
      case 'append':
        node(op[2])
        detach(op[1], op[2])
        node(op[1]).ids.push(op[2])
        break
      case 'insert': {
        node(op[2])
        detach(op[1], op[2])
        const ids = node(op[1]).ids
        if (!ids.includes(op[3])) throw new Error(`node ${op[3]} isn't a child of ${op[1]}`)
        ids.splice(ids.indexOf(op[3]), 0, op[2])
        break
      }
      case 'remove':
        if (!node(op[1]).ids.includes(op[2])) {
          throw new Error(`node ${op[2]} isn't a child of ${op[1]}`)
        }
        detach(op[1], op[2])
        drop(op[2])
        break
      case 'update':
        for (const [key, value] of Object.entries(op[2])) {
          if (value === null) delete node(op[1]).props[key]
          else node(op[1]).props[key] = value as Json
        }
        break
      case 'setText':
        node(op[1]).text = op[2]
        break
      case 'hide':
        node(op[1]).hidden = true
        break
      case 'unhide':
        node(op[1]).hidden = false
        break
      default:
        throw new Error(`unknown op ${JSON.stringify(op)}`)
    }
  }
  const show = (ids: number[]): Shown[] =>
    ids.flatMap((id): Shown[] => {
      const shown = node(id)
      if (shown.hidden) return []
      if (shown.type === null) return [shown.text]
      const type = shown.type as BlockType
      return [{ id, type, props: shown.props, children: show(shown.ids) }]
    })
  return show(node(0).ids)
}
