// B3 prototype for the operation-local candidate, history.withOptions('cursor', 'since'). Each
// generated function with later options gets withOptions, which closes over its own call, so
// there's no registry: it hands back the same function, typed to take the options asked for,
// when the host takes every one of them, and undefined otherwise.
import { hasArg } from './b3-support.ts'

// A call's options O, with each later option in L that isn't one of P typed never, so nothing can
// be passed for it, inline or through a variable, while leaving it out is always fine. never is
// what lets the function withOptions hands back fit wherever the baseline's is asked for: an
// options type that takes nothing for cursor goes into one that takes a string for it, so a
// function that takes cursor can stand in for one that doesn't. A named type in its place, such
// as Unavailable, would refuse that. The call's type also has to be an intersection of the call
// and its withOptions, as TypeScript compares two instances of one interface, or of one plain
// alias, by P itself, which refuses 'cursor' where never is asked for, and an intersection it
// compares by what's in it.
export type Gated<O, L, P extends keyof L> = {
  readonly [K in keyof O]?: K extends keyof L ? (K extends P ? O[K] : never) : O[K]
}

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
  // The generated call is frozen and has the real withOptions already, so the prototype's goes on
  // a function of its own that makes the same call.
  const own = (...args: unknown[]) => (fn as (...args: unknown[]) => unknown)(...args)
  const ask = (...names: unknown[]) =>
    names.every(name => typeof name === 'string' && hasArg(capability, wire, name))
      ? own
      : undefined
  return Object.freeze(Object.assign(own, { withOptions: ask })) as unknown as F
}
