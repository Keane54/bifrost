// B3 prototype for the function-reference candidate, bifrost.host.supports(history, 'cursor').
// Every SDK function is registered against the call it makes as the client is built, in a private
// WeakMap, so supports can answer for the function it's handed, however the module reached it,
// and false for anything else, such as a wrapper or a method of the same name. Types carry the
// same two facts: the call a function makes, which a wrapper doesn't have, and the later options a
// guard has proven, which build up as guards are combined.
import { hasArg } from './b3-support.ts'

declare const operation: unique symbol
declare const proven: unique symbol

export interface Operation<Call extends string, P extends string> {
  readonly [operation]: Call
  readonly [proven]?: { readonly [K in P]: true }
}

// The later options in L a guard has already proven for F.
export type ProvenOf<F, L extends string> = F extends { readonly [proven]?: infer M }
  ? keyof NonNullable<M> & L
  : never

const operations = new WeakMap<object, readonly [capability: string, wire: string]>()

export function register<F extends object>(fn: F, capability: string, wire: string): F {
  operations.set(fn, [capability, wire])
  return fn
}

// Whether the host takes the option on the call the SDK function makes. It says nothing about
// the user's permission or Slack's connection, which the call itself still answers for.
export function supports(call: unknown, option: unknown): boolean {
  if (typeof call !== 'function' || typeof option !== 'string') return false
  const found = operations.get(call)
  return found !== undefined && hasArg(found[0], found[1], option)
}
