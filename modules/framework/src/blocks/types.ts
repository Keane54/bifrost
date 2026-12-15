// The props of each building block, as Heimdall takes them (schema.ts). A test holds every
// interface to the rules there, so a prop, a choice or a required prop can't drift from what
// Bifrost accepts. Texts are capped in UTF-16 units: a label, a title or an option takes up to 200
// on one line, and a text block's text, a detail or a field's value can hold lines.
import type { ReactNode } from 'react'

import type { DiscussCard, SlackRef } from '../client/calls.ts'
import type { IconName } from './schema.ts'

// What a block that holds only text can have inside it. A number or a string becomes a text node,
// and true, false, null and undefined show nothing, as React does with them.
export type TextChild = string | number | boolean | null | undefined
type TextChildren = TextChild | readonly TextChild[]

// One choice of a Segmented or a Select. No two options can have the same value.
export interface Option {
  readonly value: string
  readonly label: string
}

// One of the module's panels, named by its id in bifrost-module.json. Panels only go at the root.
export interface PanelProps {
  id: string
  children?: ReactNode
}

// Blocks one under another. gap is the space between them, from 0 to 32, and follows the
// Interface scale like every other size in a panel.
export interface StackProps {
  gap?: number
  align?: 'leading' | 'center' | 'trailing'
  children?: ReactNode
}

// Blocks side by side, with gap as the space between them, as in a Stack.
export interface RowProps {
  gap?: number
  align?: 'top' | 'center' | 'bottom'
  children?: ReactNode
}

// A square box round its blocks, with the title on top.
export interface CardProps {
  title?: string
  children?: ReactNode
}

// A row of controls with a line under it, for the actions at the top of a panel.
export interface ToolbarProps {
  children?: ReactNode
}

// lines caps how many lines it shows, from 1 to 20, and the rest of the text is cut short.
export interface TextProps {
  tone?: 'normal' | 'dim' | 'strong'
  lines?: number
  children?: TextChildren
}

// level is 1 to 3, where 1 is the biggest.
export interface HeadingProps {
  level?: number
  children?: TextChildren
}

export interface BadgeProps {
  tone?: 'neutral' | 'accent' | 'success' | 'warning' | 'danger'
  children?: TextChildren
}

export interface StatProps {
  label: string
  value: string
}

export interface ButtonProps {
  label?: string
  icon?: IconName
  style?: 'primary' | 'plain'
  disabled?: boolean
  onPress?: () => void
  children?: TextChildren
}

// Two to eight options, with onChange given the value of the one the user picks.
export interface SegmentedProps {
  options: readonly Option[]
  value?: string
  label?: string
  onChange?: (value: string) => void
}

// One to 50 options, with onChange given the value of the one the user picks.
export interface SelectProps {
  options: readonly Option[]
  value?: string
  label?: string
  onChange?: (value: string) => void
}

// onChange gets the text after each edit and onSubmit the text when the user presses Return.
// maxLength is 1 to 10,000. The renderer sends valueSeq itself with each value, so Bifrost can
// tell a value that's caught up with the typing from an older one, and a module leaves it out.
export interface TextFieldProps {
  label?: string
  placeholder?: string
  defaultValue?: string
  value?: string
  valueSeq?: number
  maxLength?: number
  disabled?: boolean
  onChange?: (text: string) => void
  onSubmit?: (text: string) => void
}

// Blocks one under another like a Stack, but only the ones in view are drawn, so it suits a long
// list of rows.
export interface ListProps {
  gap?: number
  children?: ReactNode
}

export interface LoadingProps {
  label?: string
}

// detail can hold lines, up to 8,000 UTF-16 units.
export interface EmptyStateProps {
  title: string
  detail?: string
  icon?: IconName
}

export interface ErrorLineProps {
  children?: TextChildren
}

// A press asks Bifrost to start a session with the title and the cards, straight away and without
// the module, so it has no handler. The title is 1 to 80 UTF-16 units on one line, and the cards
// follow the same caps as a discuss call's (limits in the client).
export interface DiscussButtonProps {
  label?: string
  title: string
  cards?: readonly DiscussCard[]
  disabled?: boolean
}

// A link the user can press, to a web page by its href or to a Slack message by its slack ref, and
// never both. A press goes to Bifrost rather than the module, so there's no handler. Bifrost
// builds a Slack message's link itself and opens it while the module has slack-read and the
// channel is chosen. A web link needs open-links, or it draws as off, and it opens straight away
// when its host is one open-links names, asks the user first otherwise, and never opens when it
// looks like it holds a token or key. The href has to be an https URL of up to 2,048 UTF-16 units
// with no user or password, no port but 443 and a public host, or Bifrost refuses the batch.
export type SourceLinkProps = { label: string; disabled?: boolean } & (
  | { href: string; slack?: never }
  | { slack: SlackRef; href?: never }
)
