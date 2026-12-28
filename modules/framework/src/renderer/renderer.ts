// A small React renderer for a module in the host. React keeps its tree of plain nodes in a Tree
// (tree.ts), and each commit goes to the host as one batch of ops through __bifrostSend. The host
// calls __bifrostOnEvent with a handler number and a value when something happens on its side,
// plus a sequence number when it's an edit in a text field.
//
// Before you change how any of that works, keep a module from the last release
// (docs/module-framework.md, "Keep a module from the last release").
import type { ReactNode } from 'react'
import React from 'react'
import Reconciler from 'react-reconciler'
import {
  ConcurrentRoot,
  DefaultEventPriority,
  NoEventPriority,
} from 'react-reconciler/constants.js'
import { PanelBoundary } from '../client/panel-boundary.ts'
import type { HostNode, Op, Props } from './tree.ts'
import { Tree } from './tree.ts'

export type { Op } from './tree.ts'

const host = globalThis as typeof globalThis & {
  __bifrostSend(ops: Op[]): void
  __bifrostOnEvent?: (handler: number, value: unknown, seq?: number) => void
}

const hostContext = {}

// The host config for one root. Everything that changes as React works, the tree with its node
// and handler numbers and ops, and the update priority, belongs to that root alone.
function hostConfig(tree: Tree) {
  let updatePriority: number = NoEventPriority
  return {
    rendererPackageName: 'bifrost-module',
    rendererVersion: '0.0.0',
    supportsMutation: true,
    supportsPersistence: false,
    supportsHydration: false,
    isPrimaryRenderer: true,
    // The host gives a module setTimeout, clearTimeout and queueMicrotask, and nothing else that
    // schedules work.
    supportsMicrotasks: true,
    scheduleMicrotask: (callback: () => void) => queueMicrotask(callback),
    scheduleTimeout: (callback: () => void, delay: number) => setTimeout(callback, delay),
    cancelTimeout: (id: ReturnType<typeof setTimeout>) => clearTimeout(id),
    noTimeout: -1,

    // React wants a host context object, even though every node here gets the same one.
    getRootHostContext: () => hostContext,
    getChildHostContext: (context: object) => context,
    getPublicInstance: (node: HostNode) => node,
    shouldSetTextContent: () => false,
    createInstance: (type: string, props: Props) => tree.createNode(type, props),
    createTextInstance: (text: string) => tree.createText(text),
    appendInitialChild: (parent: HostNode, child: HostNode) => tree.appendInitial(parent, child),
    finalizeInitialChildren: () => false,

    prepareForCommit: () => null,
    // One batch per commit, and none for a commit that changed nothing the host can see.
    resetAfterCommit: () => {
      const batch = tree.take()
      if (batch.length > 0) host.__bifrostSend(batch)
    },
    preparePortalMount: () => {},
    clearContainer: (container: HostNode) => tree.clear(container),
    appendChild: (parent: HostNode, child: HostNode) => tree.appendChild(parent, child),
    appendChildToContainer: (parent: HostNode, child: HostNode) => tree.appendChild(parent, child),
    insertBefore: (parent: HostNode, child: HostNode, before: HostNode) =>
      tree.insertBefore(parent, child, before),
    insertInContainerBefore: (parent: HostNode, child: HostNode, before: HostNode) =>
      tree.insertBefore(parent, child, before),
    removeChild: (parent: HostNode, child: HostNode) => tree.removeChild(parent, child),
    removeChildFromContainer: (parent: HostNode, child: HostNode) =>
      tree.removeChild(parent, child),
    commitUpdate: (node: HostNode, type: string, oldProps: Props, newProps: Props) =>
      tree.update(node, type, oldProps, newProps),
    commitTextUpdate: (node: HostNode, _oldText: string, text: string) => tree.setText(node, text),
    commitMount: () => {},
    resetTextContent: () => {},
    hideInstance: (node: HostNode) => tree.hide(node),
    unhideInstance: (node: HostNode) => tree.unhide(node),
    hideTextInstance: (node: HostNode) => tree.hide(node),
    unhideTextInstance: (node: HostNode, text: string) => tree.unhideText(node, text),
    detachDeletedInstance: () => {},

    // React 19 asks the renderer for the priority of an update. The rest are hooks for
    // transitions, forms, suspended commits and focus, which this host has no use for.
    getCurrentUpdatePriority: () => updatePriority,
    setCurrentUpdatePriority: (priority: number) => {
      updatePriority = priority
    },
    resolveUpdatePriority: () =>
      updatePriority !== NoEventPriority ? updatePriority : DefaultEventPriority,
    NotPendingTransition: null,
    HostTransitionContext: React.createContext(null),
    resetFormInstance: () => {},
    shouldAttemptEagerTransition: () => false,
    trackSchedulerEvent: () => {},
    resolveEventType: () => null,
    // -1.1 is the value React reads as "no event time", and a host with no DOM events never has
    // one to give.
    resolveEventTimeStamp: () => -1.1,
    requestPostPaintCallback: () => {},
    maySuspendCommit: () => false,
    maySuspendCommitOnUpdate: () => false,
    maySuspendCommitInSyncRender: () => false,
    preloadInstance: () => true,
    startSuspendingCommit: () => null,
    suspendInstance: () => {},
    suspendOnActiveViewTransition: () => {},
    waitForCommitToBeReady: () => null,
    getSuspendedCommitReason: () => null,
    getInstanceFromNode: () => null,
    beforeActiveInstanceBlur: () => {},
    afterActiveInstanceBlur: () => {},
    prepareScopeUpdate: () => {},
    getInstanceFromScope: () => null,
  }
}

const report = (kind: string) => (error: unknown) => console.error(kind, error)

// An error that only Panels caught is still one the module didn't, so the log and a test's
// run.errors have it as that.
const reportCaught = (error: unknown, { errorBoundary }: { readonly errorBoundary?: unknown }) => {
  const kind = errorBoundary instanceof PanelBoundary ? 'Uncaught' : 'Caught'
  report(`${kind} render error`)(error)
}

// A root of its own, with its own reconciler, tree and numbers, so a test can render as many as
// it likes and none shares another's node or handler numbers. The newest root takes
// __bifrostOnEvent, as two roots can each have a handler 1. A module renders through render,
// which makes one.
export function createRoot(): { render(element: ReactNode): void } {
  const tree = new Tree()
  const reconciler = Reconciler(hostConfig(tree))
  const root = reconciler.createContainer(
    tree.root,
    ConcurrentRoot,
    null,
    false,
    null,
    '',
    report('Uncaught render error'),
    reportCaught,
    report('Recoverable render error'),
    () => {},
  )

  // An event runs at the priority of a click, and its commit is flushed before this returns, so
  // the host has the event's batch as soon as the call ends, even when the handler throws after
  // changing state. A handler that's gone is ignored. A field edit's seq is kept on its node
  // before the handler runs, so the commit it causes already echoes it, and if it causes none the
  // echo goes as a batch of its own.
  host.__bifrostOnEvent = (handler, value, seq) => {
    const target = tree.target(handler)
    if (target === undefined) return
    const edit = Number.isInteger(seq) ? (seq as number) : null
    if (edit !== null) target.node.seq = edit
    try {
      reconciler.discreteUpdates(() => {
        target.callback(value)
      })
    } finally {
      reconciler.flushSyncWork()
      const echo = edit === null ? null : tree.echo(target.node, edit)
      if (echo !== null) host.__bifrostSend([echo])
    }
  }

  // The first commit happens before render returns, so the whole first tree goes to the host as
  // one batch.
  return {
    render(element: ReactNode) {
      reconciler.updateContainerSync(element, root, null, null)
      reconciler.flushSyncWork()
    },
  }
}

let rendered = false

/**
 * Puts the module on screen: `render(<Panels panels={{ main: () => <Notes /> }} />)`, at the end of
 * src/module.tsx. Call it once, as a second call throws. What it's given has to come down to
 * `Panel`s, which `Panels` makes for you.
 */
// A second call would draw a second tree over the node numbers of the first.
export function render(element: ReactNode): void {
  if (rendered) throw new Error('render can only be called once')
  rendered = true
  createRoot().render(element)
}
