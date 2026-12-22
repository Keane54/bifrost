// What the generated blocks (generated/blocks.ts) are made of once something came after the
// framework baseline, so an older Bifrost may not have it. A later block is undefined there, and a
// later prop, choice or icon is left out of the block's props until the module is sure of it, which
// it is once its manifest requires that revision of ui or it asks with ifSupported. Nothing has
// come later yet, so nothing in the SDK reads this file until the generator writes a block that
// does.
//
// Each type here goes by GuaranteedUI, the one line the module compiler changes, so a module is
// checked at the revision its manifest guarantees with nothing else to swap.
import type { ReactNode } from 'react'

import type { GuaranteedUI } from '../client/module-client.ts'
import { support } from '../client/support.ts'
import type { BlockRule, BlockType } from './schema.ts'

// T once the module is sure of ui N, and Else until then.
export type Since<N extends number, T, Else> = N extends GuaranteedUI ? T : Else

// A prop that came with ui N, and what it takes.
export interface Came<N extends number, T> {
  readonly since: N
  readonly takes: T
}

type Takes<C> = C extends Came<number, infer T> ? T : never

// The later props the module is sure of, as part of the block's own.
export type Reached<L> = {
  [K in keyof L as L[K] extends Came<GuaranteedUI, unknown> ? K : never]?: Takes<L[K]>
}

declare const needs: unique symbol

// What an editor shows for a prop some of the module's Bifrosts haven't got, with the way to ask.
export interface NeedsBlocks<N, Or extends string> {
  readonly [needs]: [N, Or]
}

// The later props the module isn't sure of, each refused by its own name rather than as one the
// block has never heard of. It's on the block and not in its props, so a component with a prop of
// the same name can still extend those.
export type NotYet<B extends string, L> = {
  readonly [K in keyof L as L[K] extends Came<GuaranteedUI, unknown>
    ? never
    : K]?: L[K] extends Came<infer N, infer T>
    ? T & NeedsBlocks<N, `or ifSupported(${B}, { ${K & string} })`>
    : never
}

// A block and its name, which the module compiler reads to say what a mistake is about. Nothing in
// the type uses the name, so any component still goes where a block does. The props come first, as
// TypeScript puts the two sides of `flag ? Card : Toolbar` in order by them, and createElement
// takes more of the pairs it always has that way than with the name first. It isn't exported from
// the SDK, as a module that added a signature to it would hide its own mistakes.
// biome-ignore lint/correctness/noUnusedVariables: the name is only there to be read
export interface Block<Props, N extends string> {
  // biome-ignore lint/style/useShorthandFunctionType: only an interface keeps the name
  (props: Props): ReactNode
}

export type LaterBlock<N extends number, B> = Since<N, B, B | undefined>

export type AnyBlock = (props: never) => ReactNode

// What ifSupported can't be asked about, with the block or the component it was asked for.
export interface NothingCameLater<B> {
  readonly [needs]: B
}

// The props ifSupported can be asked about on a block, from what came later to each. Any component
// is a Block of some name, so one of the author's own has no name in particular.
export type Asking<L, B> =
  B extends Block<never, infer N>
    ? string extends N
      ? NothingCameLater<'a component of your own'>
      : N extends keyof L
        ? { [K in keyof L[N]]?: Takes<L[N][K]> | undefined }
        : NothingCameLater<N>
    : never

// Whether the Bifrost the module runs on has what came with that revision of ui.
const has = (since = 1) => since <= (support.revision('ui') ?? 1)

// Bundlers read the comment on this one, and leave out each later block a module doesn't draw.
/* @__NO_SIDE_EFFECTS__ */
export function laterBlock<Props>(
  type: BlockType,
  since: number,
): ((props: Props) => ReactNode) | undefined {
  return has(since) ? (type as unknown as (props: Props) => ReactNode) : undefined
}

// The props as they are when the host has each of them and each value given for one, and undefined
// when it hasn't. A prop given as undefined isn't asked about, as React leaves it out.
export function supported(
  rules: { readonly [type: string]: BlockRule },
  later: { readonly [path: string]: number },
  block: unknown,
  props: object,
): object | undefined {
  const missing = Object.entries(props).some(([prop, value]) => {
    if (value === undefined) return false
    const path = `${block}.${prop}`
    const values = rules[`${block}`]?.props[prop]?.kind === 'icon' ? 'icons' : path
    return !has(later[path]) || (typeof value === 'string' && !has(later[`${values}.${value}`]))
  })
  return missing ? undefined : props
}
