// The tree of plain nodes React keeps for one root, and the ops that tell the host what changed.
// Each root has its own node and handler numbers, and every string goes out cleaned by its
// block's rule (clean.ts), so what reaches the host never holds a hidden character, and a text
// that's only shown is never over its cap.
import type { OnCut } from './clean.ts'
import { cleanNodeText, cleanProps } from './clean.ts'

export type Props = Record<string, unknown>
export type Callback = (value: unknown) => unknown

/** One change to the screen, as a module sends it to Bifrost. `run.batches` holds them. */
// The root is node 0. A function prop goes out as {"$fn": n}, where n stays the same for as long
// as that prop of that node is a function, so a new closure for it sends nothing.
export type Op =
  | ['create', number, string, Props]
  | ['text', number, string]
  | ['append', number, number]
  | ['insert', number, number, number]
  | ['remove', number, number]
  | ['update', number, Props]
  | ['setText', number, string]
  | ['hide', number]
  | ['unhide', number]

export interface HostNode {
  readonly id: number
  // null for a text node.
  readonly type: string | null
  props: Props
  text: string
  // The type of the block it's in, once React has put it in one, for a line about its text.
  block: string | null
  readonly children: HostNode[]
  // The handler number of each function prop, once the node has gone to the host.
  readonly handlers: Map<string, number>
  // React makes nodes while it renders and can throw a render away, so a node only goes to the
  // host when a commit attaches it. Until then nothing about it is sent.
  sent: boolean
  // The seq of the last field edit the host sent for this node. It goes back as valueSeq with any
  // value the module sends, so Bifrost can tell a value that's caught up with the typing from one
  // that's older than it.
  seq: number | null
  // The last seq that went out as valueSeq, so an edit that a commit already answered isn't
  // answered twice.
  echoed: number | null
  // Set once React removes the node or one above it. The host has dropped it by then, so nothing
  // may name it again.
  removed: boolean
}

interface Bound {
  readonly node: HostNode
  readonly callback: Callback
}

function makeNode(id: number, type: string | null, props: Props, text: string): HostNode {
  return {
    id,
    type,
    props,
    text,
    block: null,
    children: [],
    handlers: new Map(),
    sent: false,
    seq: null,
    echoed: null,
    removed: false,
  }
}

// React passes children, and in React 19 ref, as props, but neither means anything to the host.
const ownProp = (key: string) => key !== 'children' && key !== 'ref'

// A prop's own value, or undefined when the props haven't got it, so a key such as __proto__ or
// constructor never finds what Object gives every object.
const ownValue = (props: Props, key: string): unknown =>
  Object.hasOwn(props, key) ? props[key] : undefined

function detach(parent: HostNode, child: HostNode) {
  const index = parent.children.indexOf(child)
  if (index >= 0) parent.children.splice(index, 1)
}

export class Tree {
  // The host has the root before anything else is sent.
  readonly root: HostNode = { ...makeNode(0, 'root', {}, ''), sent: true }
  private nextNode = 1
  private nextHandler = 1
  // What each handler number calls, and the node whose prop it is.
  private readonly bound = new Map<number, Bound>()
  // The ops of the commit in progress.
  private ops: Op[] = []
  // Where a text has been cut, so each block and prop is only logged once.
  private readonly cuts = new Set<string>()
  private readonly onCut: OnCut = (where, from, to) => {
    if (this.cuts.has(where)) return
    this.cuts.add(where)
    console.warn(
      `Cut the ${where} from ${from} to ${to} units, the most Bifrost takes there. ` +
        "Shorten it yourself to choose what's kept.",
    )
  }

  createNode(type: string, props: Props): HostNode {
    return makeNode(this.nextNode++, type, props, '')
  }

  createText(text: string): HostNode {
    return makeNode(this.nextNode++, null, {}, text)
  }

  // The ops so far, which the commit sends as one batch, and a fresh list for the next one.
  take(): Op[] {
    const batch = this.ops
    this.ops = []
    return batch
  }

  // The node and callback a handler number stands for, while that prop is still a function.
  target(handler: number): Bound | undefined {
    return this.bound.get(handler)
  }

  // Before a commit attaches a node, React only builds it up, and nothing is sent.
  appendInitial(parent: HostNode, child: HostNode) {
    child.block = parent.type
    parent.children.push(child)
  }

  appendChild(parent: HostNode, child: HostNode) {
    detach(parent, child)
    child.block = parent.type
    parent.children.push(child)
    if (!parent.sent) return
    this.sendTree(child)
    this.ops.push(['append', parent.id, child.id])
  }

  // A before that isn't a child of the parent throws rather than going on, as indexOf's -1 would
  // splice the child in before the last one and leave the tree out of step with the host.
  insertBefore(parent: HostNode, child: HostNode, before: HostNode) {
    if (before === child || !parent.children.includes(before)) {
      throw new Error(`node ${before.id} isn't a child of node ${parent.id}`)
    }
    detach(parent, child)
    child.block = parent.type
    parent.children.splice(parent.children.indexOf(before), 0, child)
    if (!parent.sent) return
    this.sendTree(child)
    this.ops.push(['insert', parent.id, child.id, before.id])
  }

  removeChild(parent: HostNode, child: HostNode) {
    detach(parent, child)
    this.forget(child)
    if (parent.sent && child.sent) this.ops.push(['remove', parent.id, child.id])
  }

  clear(container: HostNode) {
    for (const child of [...container.children]) this.removeChild(container, child)
  }

  update(node: HostNode, type: string, oldProps: Props, newProps: Props) {
    node.props = newProps
    const changed = this.changedProps(node, oldProps, newProps)
    if (changed === null) return
    if ('value' in changed && node.seq !== null) {
      changed.valueSeq = node.seq
      node.echoed = node.seq
    }
    this.ops.push(['update', node.id, cleanProps(type, changed, this.onCut)])
  }

  setText(node: HostNode, text: string) {
    node.text = text
    this.ops.push(['setText', node.id, cleanNodeText(text, node.block, this.onCut)])
  }

  // Suspense hides what it has already shown while it waits, rather than removing it. Hiding has
  // its own ops, so it never looks like a prop the module set or text it changed.
  hide(node: HostNode) {
    this.ops.push(['hide', node.id])
  }

  unhide(node: HostNode) {
    this.ops.push(['unhide', node.id])
  }

  // React hands over the text to show again, so if it isn't what the host has, that goes first.
  unhideText(node: HostNode, text: string) {
    if (node.text !== text) this.setText(node, text)
    this.unhide(node)
  }

  // A field edit always gets its seq back, so the field settles on the module's value even when
  // the module turns the edit down. React commits nothing for state that didn't change, so then
  // no update carried the value, and this gives the op that does, for a batch of its own. A field
  // the handler removed gets nothing, as the host no longer has it, and nor does one with no value
  // prop, which keeps its own text.
  echo(node: HostNode, seq: number): Op | null {
    const value = node.props.value
    if (node.type === null || node.removed || node.echoed === seq) return null
    if (value === undefined || value === null) return null
    node.echoed = seq
    return ['update', node.id, cleanProps(node.type, { value, valueSeq: seq })]
  }

  private handlerFor(node: HostNode, key: string, callback: Callback) {
    let handler = node.handlers.get(key)
    if (handler === undefined) {
      handler = this.nextHandler++
      node.handlers.set(key, handler)
    }
    this.bound.set(handler, { node, callback })
    return { $fn: handler }
  }

  private dropHandler(node: HostNode, key: string) {
    const handler = node.handlers.get(key)
    if (handler === undefined) return
    this.bound.delete(handler)
    node.handlers.delete(key)
  }

  // The props are built with Object.fromEntries and read through ownValue, as cleanProps does, so
  // a prop named __proto__ goes on to Heimdall like any other key rather than setting the copy's
  // prototype. React drops such a prop itself when it copies an element's props, as
  // createElement always does and the JSX runtime does for an element with a key, but an
  // element without a key keeps the props object it was given, own __proto__ key and all.
  private encodeProps(node: HostNode, type: string): Props {
    const encoded = Object.entries(node.props).flatMap(([key, value]) => {
      if (!ownProp(key) || value === undefined) return []
      const sent =
        typeof value === 'function' ? this.handlerFor(node, key, value as Callback) : value
      return [[key, sent] as const]
    })
    return cleanProps(type, Object.fromEntries(encoded), this.onCut)
  }

  // Only what changed goes out, with null for a prop that's gone. Values compare by identity, so a
  // module should pass plain JSON values and keep any object prop it doesn't mean to change.
  private changedProps(node: HostNode, oldProps: Props, newProps: Props): Props | null {
    const changed: [string, unknown][] = []
    for (const [key, value] of Object.entries(newProps)) {
      if (!ownProp(key) || value === undefined) continue
      if (typeof value === 'function') {
        const known = node.handlers.has(key)
        const encoded = this.handlerFor(node, key, value as Callback)
        if (!known) changed.push([key, encoded])
      } else if (node.handlers.has(key) || !Object.is(ownValue(oldProps, key), value)) {
        this.dropHandler(node, key)
        changed.push([key, value])
      }
    }
    for (const [key, value] of Object.entries(oldProps)) {
      if (!ownProp(key) || value === undefined || ownValue(newProps, key) !== undefined) continue
      this.dropHandler(node, key)
      changed.push([key, null])
    }
    return changed.length > 0 ? Object.fromEntries(changed) : null
  }

  // Sends a node the host hasn't seen, with everything React attached to it while rendering.
  private sendTree(node: HostNode) {
    if (node.sent) return
    node.sent = true
    if (node.type === null) {
      this.ops.push(['text', node.id, cleanNodeText(node.text, node.block, this.onCut)])
    } else this.ops.push(['create', node.id, node.type, this.encodeProps(node, node.type)])
    for (const child of node.children) {
      this.sendTree(child)
      this.ops.push(['append', node.id, child.id])
    }
  }

  private forget(node: HostNode) {
    node.removed = true
    for (const handler of node.handlers.values()) this.bound.delete(handler)
    node.handlers.clear()
    for (const child of node.children) this.forget(child)
  }
}
