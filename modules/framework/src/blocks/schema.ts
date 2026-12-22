// The building blocks' rules as data, the same ones Heimdall checks every batch against
// (BlockSchema.of in Blocks.swift, with ModuleLimits.standard). The block types read them, and so
// do the renderer's clean and the test harness, and a test reads the Swift to keep them in step.
import { uiLimits } from '../client/generated/ui.ts'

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

// The icons a block or a panel can name, each one of Bifrost's own (ModuleIcons.names).
export const icons = [
  'check',
  'x',
  'copy',
  'plus',
  'info',
  'list',
  'eye',
  'activity',
  'gauge',
  'puzzle',
  'message-square',
  'chevron-right',
] as const

/** The icons a `Button`, an `EmptyState` or a panel can have, each one of Bifrost's own. */
export type IconName = (typeof icons)[number]

// The top of Heimdall's wire IDs, which is Int32.max. Every node and handler id is a whole number
// from 1 to it, and a field's valueSeq goes up to it too.
export const maxWireID = 2_147_483_647

// An id or a value, and then the texts a block only shows, on one line or on many.
const name = { kind: 'text', limit: 'shortText', lines: false } as const
const short = { ...name, cut: true } as const
const long = { kind: 'text', limit: 'longText', lines: true, cut: true } as const
const field = { kind: 'text', limit: 'fieldMax', lines: true } as const
const gap = { kind: 'int', min: 0, max: 32 } as const
const handler = { kind: 'handler' } as const

// Each block by its wire name. It keeps its literal type, so BlockType and the check of every
// props interface come from it. It can only be checked as a record of strings, as a record of
// BlockType would name its own keys, and the test against Blocks.swift holds the keys to BlockKind.
export const blocks = {
  Panel: { props: { id: name }, required: ['id'], children: 'blocks' },
  Stack: {
    props: { gap, align: { kind: 'choice', values: ['leading', 'center', 'trailing'] } },
    required: [],
    children: 'blocks',
  },
  Row: {
    props: { gap, align: { kind: 'choice', values: ['top', 'center', 'bottom'] } },
    required: [],
    children: 'blocks',
  },
  Card: { props: { title: short }, required: [], children: 'blocks' },
  Toolbar: { props: {}, required: [], children: 'blocks' },
  Text: {
    props: {
      tone: { kind: 'choice', values: ['normal', 'dim', 'strong'] },
      lines: { kind: 'int', min: 1, max: 20 },
    },
    required: [],
    children: 'text',
  },
  Heading: { props: { level: { kind: 'int', min: 1, max: 3 } }, required: [], children: 'text' },
  Badge: {
    props: {
      tone: { kind: 'choice', values: ['neutral', 'accent', 'success', 'warning', 'danger'] },
    },
    required: [],
    children: 'text',
  },
  Stat: { props: { label: short, value: short }, required: ['label', 'value'], children: 'none' },
  Button: {
    props: {
      label: short,
      icon: { kind: 'icon' },
      style: { kind: 'choice', values: ['primary', 'plain'] },
      disabled: { kind: 'bool' },
      onPress: handler,
    },
    required: [],
    children: 'text',
  },
  Segmented: {
    props: {
      options: { kind: 'options', min: 2, max: 8 },
      value: name,
      label: short,
      onChange: handler,
    },
    required: ['options'],
    children: 'none',
  },
  Select: {
    props: {
      options: { kind: 'options', min: 1, max: 50 },
      value: name,
      label: short,
      onChange: handler,
    },
    required: ['options'],
    children: 'none',
  },
  TextField: {
    props: {
      label: short,
      placeholder: short,
      defaultValue: field,
      value: field,
      valueSeq: { kind: 'int', min: 0, max: maxWireID },
      maxLength: { kind: 'int', min: 1, max: uiLimits.fieldMax },
      disabled: { kind: 'bool' },
      onChange: handler,
      onSubmit: handler,
    },
    required: [],
    children: 'none',
  },
  List: { props: { gap }, required: [], children: 'blocks' },
  Loading: { props: { label: short }, required: [], children: 'none' },
  EmptyState: {
    props: { title: short, detail: long, icon: { kind: 'icon' } },
    required: ['title'],
    children: 'none',
  },
  ErrorLine: { props: {}, required: [], children: 'text' },
  // A press goes straight to Bifrost and never to the module, so it has no handler.
  DiscussButton: {
    props: {
      label: short,
      title: { kind: 'line', min: 1, limit: 'discussTitle', cut: true },
      cards: { kind: 'cards' },
      disabled: { kind: 'bool' },
    },
    required: ['title'],
    children: 'none',
  },
  // No handler either, as a press goes to Heimdall, which opens the link or asks first.
  SourceLink: {
    props: {
      label: { kind: 'line', min: 1, limit: 'shortText', cut: true },
      href: { kind: 'link' },
      slack: { kind: 'slackRef' },
      disabled: { kind: 'bool' },
    },
    required: ['label'],
    exactlyOne: ['href', 'slack'],
    children: 'none',
  },
} as const satisfies Record<string, BlockRule>

/** The name of a block, as a test finds one by: `run.find('Button', 'Save')`. */
// It's its wire name, the type Heimdall draws it by.
export type BlockType = keyof typeof blocks
