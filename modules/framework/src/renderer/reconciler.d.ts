// The parts of react-reconciler the renderer uses, declared here rather than taken from
// @types/react-reconciler, so they follow the one version the framework pins. The host config
// stays an open record, as React looks up each method it wants by name.
declare module 'react-reconciler' {
  import type { ReactNode } from 'react'

  // React's FiberRoot for one container, which the renderer only hands back to the reconciler.
  export interface OpaqueRoot {
    readonly current: unknown
  }

  export type ErrorHandler = (
    error: unknown,
    info: { readonly componentStack?: string | null; readonly errorBoundary?: unknown },
  ) => void

  export interface Reconciler {
    createContainer(
      containerInfo: unknown,
      tag: number,
      hydrationCallbacks: null,
      isStrictMode: boolean,
      concurrentUpdatesByDefaultOverride: null,
      identifierPrefix: string,
      onUncaughtError: ErrorHandler,
      onCaughtError: ErrorHandler,
      onRecoverableError: ErrorHandler,
      onDefaultTransitionIndicator: () => void,
    ): OpaqueRoot
    updateContainerSync(
      element: ReactNode,
      container: OpaqueRoot,
      parentComponent: null,
      callback: null,
    ): number
    flushSyncWork(): boolean
    discreteUpdates<T>(fn: () => T): T
  }

  export default function createReconciler(config: Readonly<Record<string, unknown>>): Reconciler
}

declare module 'react-reconciler/constants.js' {
  export const ConcurrentRoot: number
  export const DefaultEventPriority: number
  export const NoEventPriority: number
}
