// What a block's rules can say, for the rules the generator writes from ui.json, in
// generated/rules.ts. Heimdall checks every batch against the same spec (BlockSchema.of), and the
// renderer's clean and the test harness read them here.
import type { blocks, icons } from './generated/rules.ts'

export { blocks, icons } from './generated/rules.ts'

// The limits that cap a text prop, by their names in the client's limits, so the renderer can go
// by the ones the Bifrost it runs on keeps and the harness by the ones of the Bifrost it plays.
export type TextLimit = 'shortText' | 'longText' | 'fieldMax' | 'discussTitle'

// What a prop can hold. Text caps count UTF-16 units, as a string's length does. A text is on one
// line unless lines lets LF and tab in, and a line is one line that can't be shorter than min. cut
// marks one that's only there for the user to read, which the renderer cuts to its limit rather
// than have the module paused. An id, a value or anything else that means something to the module
// or to Bifrost never has it, as a part of one isn't the same thing.
export type PropRule =
  | { kind: 'text'; limit: TextLimit; lines: boolean; cut?: true }
  | { kind: 'line'; min: number; limit: TextLimit; cut?: true }
  | { kind: 'int'; min: number; max: number }
  | { kind: 'bool' }
  | { kind: 'choice'; values: readonly string[] }
  | { kind: 'icon' }
  | { kind: 'options'; min: number; max: number }
  | { kind: 'handler' }
  | { kind: 'cards' }
  // A web link Heimdall's link rule takes, and a Slack message as {channel, ts, thread}.
  | { kind: 'link' }
  | { kind: 'slackRef' }

// The props a block takes, the ones it can't do without, and what it can hold: nothing, only text,
// or any block but a Panel. exactlyOne names the props a block needs one of and never two, which
// only a SourceLink has, so the other blocks leave it out, as Swift's is empty by default.
export interface BlockRule {
  readonly props: Readonly<Record<string, PropRule>>
  readonly required: readonly string[]
  readonly exactlyOne?: readonly string[]
  readonly children: 'none' | 'text' | 'blocks'
}

// The caps Heimdall keeps on a module's tree (ModuleLimits.standard), from ui.json. They're this
// SDK's own rather than those of the Bifrost a module runs on, which are the client's limits, as
// the harness and the build check a module with them in Node. The renderer runs in a module, so it
// finds the limit a rule names among the client's instead.
export { uiLimits as moduleLimits } from '../client/generated/ui.ts'

/** The icons a `Button`, an `EmptyState` or a panel can have, each one of Bifrost's own. */
export type IconName = (typeof icons)[number]

// The top of Heimdall's wire IDs, which is Int32.max. Every node and handler id is a whole number
// from 1 to it, and a field's valueSeq goes up to it too.
export const maxWireID = 2_147_483_647

/** The name of a block, as a test finds one by: `run.find('Button', 'Save')`. */
// It's its wire name, the type Heimdall draws it by.
export type BlockType = keyof typeof blocks
