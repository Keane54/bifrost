// B3 prototype for the operation-local candidate, history.withOptions('cursor', 'since'). Each
// generated function with later options gets withOptions, which closes over its own call, so
// there's no registry: it hands back the same function, typed to take the options asked for,
// when the host takes every one of them, and undefined otherwise.
import { hasArg } from './b3-support.ts'

// The options every branch of A certainly asks for, each as one literal, so a name typed
// 'cursor' | 'since', a union of tuples or a plain string[] never unlocks more than all of them
// ask for.
export type Requested<L extends string, A extends readonly L[]> = {
  [K in L]: (
    A extends unknown
      ? true extends { [I in keyof A]: [A[I]] extends [K] ? true : false }[number]
        ? true
        : false
      : never
  ) extends true
    ? K
    : never
}[L]

export function withOptions<F extends object>(fn: F, capability: string, wire: string): F {
  const ask = (...names: unknown[]) =>
    names.every(name => typeof name === 'string' && hasArg(capability, wire, name)) ? fn : undefined
  return Object.freeze(Object.assign(fn, { withOptions: ask }))
}
