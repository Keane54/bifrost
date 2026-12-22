// What the generated blocks (generated/blocks.ts) are made of. Each block is only its wire name,
// typed as a component of its props, so JSX checks what a module passes while React still hands the
// renderer the plain string, which is how Heimdall knows which block to draw.
import type { ReactNode } from 'react'

import type { BlockType } from './schema.ts'

export function block<Props>(type: BlockType): (props: Props) => ReactNode {
  return type as unknown as (props: Props) => ReactNode
}

/**
 * What a block that holds only text can have inside it. A number or a string shows as text, and
 * true, false, null and undefined show nothing, as in React.
 */
export type TextChild = string | number | boolean | null | undefined
export type TextChildren = TextChild | readonly TextChild[]

/** One choice of a `Segmented` or a `Select`. */
export interface Option {
  /** What `onChange` gives you, up to 200 units. No two options can have the same one. */
  readonly value: string
  /** What the user sees. */
  readonly label: string
}
