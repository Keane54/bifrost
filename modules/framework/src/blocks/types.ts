// The props of each building block, as Heimdall takes them (schema.ts). A test holds every
// interface to the rules there, so a prop, a choice or a required prop can't drift from what
// Bifrost accepts. Texts are capped in UTF-16 units: a label, a title or an option takes up to 200
// on one line, and a text block's text, a detail or a field's value can hold lines.
import type { ReactNode } from 'react'

import type { DiscussCard, SlackRef } from '../client/calls.ts'
import type { IconName } from './schema.ts'

/**
 * What a block that holds only text can have inside it. A number or a string shows as text, and
 * true, false, null and undefined show nothing, as in React.
 */
export type TextChild = string | number | boolean | null | undefined
type TextChildren = TextChild | readonly TextChild[]

/** One choice of a `Segmented` or a `Select`. */
export interface Option {
  /** What `onChange` gives you, up to 200 units. No two options can have the same one. */
  readonly value: string
  /** What the user sees. */
  readonly label: string
}

/** The props of a `Panel`. */
export interface PanelProps {
  /** The panel's id in bifrost-module.json. */
  id: string
  children?: ReactNode
}

/** The props of a `Stack`. */
export interface StackProps {
  /** The space between the blocks, 8 when you leave it out. */
  gap?: number
  align?: 'leading' | 'center' | 'trailing'
  children?: ReactNode
}

/** The props of a `Row`. */
export interface RowProps {
  /** The space between the blocks, 8 when you leave it out. */
  gap?: number
  align?: 'top' | 'center' | 'bottom'
  children?: ReactNode
}

/** The props of a `Card`. */
export interface CardProps {
  title?: string
  children?: ReactNode
}

/** What a `Toolbar` holds, as it has no props of its own. */
export interface ToolbarProps {
  children?: ReactNode
}

/** The props of a `Text`. */
export interface TextProps {
  tone?: 'normal' | 'dim' | 'strong'
  /** The most lines to show, with the rest cut short. Leave it out to show them all. */
  lines?: number
  children?: TextChildren
}

/** The props of a `Heading`. */
export interface HeadingProps {
  /** 1 is the biggest, and it's 2 when you leave it out. */
  level?: number
  children?: TextChildren
}

/** The props of a `Badge`. */
export interface BadgeProps {
  /** What it means, neutral when you leave it out. */
  tone?: 'neutral' | 'accent' | 'success' | 'warning' | 'danger'
  children?: TextChildren
}

/** The props of a `Stat`. */
export interface StatProps {
  label: string
  value: string
}

/** The props of a `Button`. */
export interface ButtonProps {
  /** What's read out, and what shows if there's nothing else. The words go inside the button. */
  label?: string
  icon?: IconName
  /** primary for the main thing to do, plain for no border. */
  style?: 'primary' | 'plain'
  disabled?: boolean
  onPress?: () => void
  children?: TextChildren
}

/** The props of a `Segmented`. */
export interface SegmentedProps {
  /** 2 to 8 of them. */
  options: readonly Option[]
  /** The value of the option that's picked. */
  value?: string
  /** Only read out, never shown. */
  label?: string
  /** Gets the value of the option the user picks. */
  onChange?: (value: string) => void
}

/** The props of a `Select`. */
export interface SelectProps {
  /** 1 to 50 of them. */
  options: readonly Option[]
  /** The value of the option that's picked. */
  value?: string
  /** Only read out, never shown. */
  label?: string
  /** Gets the value of the option the user picks. */
  onChange?: (value: string) => void
}

/** The props of a `TextField`. */
export interface TextFieldProps {
  /** Only read out, never shown. */
  label?: string
  /** Shows in the box while it's empty. */
  placeholder?: string
  /** What it starts with when there's no `value`. */
  defaultValue?: string
  value?: string
  /** Leave it out, as the framework sends it with each `value`. */
  // So Bifrost can tell a value that's caught up with the typing from an older one.
  valueSeq?: number
  /** The most the user can type, 2,000 when you leave it out. */
  maxLength?: number
  disabled?: boolean
  /** Gets the text after each edit. */
  onChange?: (text: string) => void
  /** Gets the text when the user presses Return. */
  onSubmit?: (text: string) => void
}

/** The props of a `List`. */
export interface ListProps {
  /** The space between the rows, 4 when you leave it out. */
  gap?: number
  children?: ReactNode
}

/** The props of a `Loading`. */
export interface LoadingProps {
  label?: string
}

/** The props of an `EmptyState`. */
export interface EmptyStateProps {
  title: string
  /** Smaller text under the title, which can have line breaks. */
  detail?: string
  icon?: IconName
}

/** What an `ErrorLine` holds, as it has no props of its own. */
export interface ErrorLineProps {
  children?: TextChildren
}

/** The props of a `DiscussButton`. */
export interface DiscussButtonProps {
  /** The words on the button, Discuss when you leave it out. */
  label?: string
  /** What the session would be about, which the user sees first. */
  title: string
  /** Up to 8 texts the user can copy into their prompt. */
  cards?: readonly DiscussCard[]
  disabled?: boolean
}

/** The props of a `SourceLink`, with either `href` or `slack` and never both. */
// Bifrost builds a Slack message's link itself. The rules for an href are LinkRule's.
export type SourceLinkProps = { label: string; disabled?: boolean } & (
  | {
      /** An https URL to a public host, up to 2,048 units. */
      href: string
      slack?: never
    }
  | {
      /** The message to open. */
      slack: SlackRef
      href?: never
    }
)
