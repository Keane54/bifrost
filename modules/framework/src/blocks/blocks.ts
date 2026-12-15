// The building blocks a module draws its panels with. Each one is only its wire name, typed as a
// component of its props, so JSX checks what a module passes while React still hands the renderer
// the plain string, which is how Heimdall knows which block to draw.
import type { ReactNode } from 'react'

import type { BlockType } from './schema.ts'
import type {
  BadgeProps,
  ButtonProps,
  CardProps,
  DiscussButtonProps,
  EmptyStateProps,
  ErrorLineProps,
  HeadingProps,
  ListProps,
  LoadingProps,
  PanelProps,
  RowProps,
  SegmentedProps,
  SelectProps,
  SourceLinkProps,
  StackProps,
  StatProps,
  TextFieldProps,
  TextProps,
  ToolbarProps,
} from './types.ts'

function block<Props>(type: BlockType): (props: Props) => ReactNode {
  return type as unknown as (props: Props) => ReactNode
}

export const Panel = block<PanelProps>('Panel')
export const Stack = block<StackProps>('Stack')
export const Row = block<RowProps>('Row')
export const Card = block<CardProps>('Card')
export const Toolbar = block<ToolbarProps>('Toolbar')
export const Text = block<TextProps>('Text')
export const Heading = block<HeadingProps>('Heading')
export const Badge = block<BadgeProps>('Badge')
export const Stat = block<StatProps>('Stat')
export const Button = block<ButtonProps>('Button')
export const Segmented = block<SegmentedProps>('Segmented')
export const Select = block<SelectProps>('Select')
export const TextField = block<TextFieldProps>('TextField')
export const List = block<ListProps>('List')
export const Loading = block<LoadingProps>('Loading')
export const EmptyState = block<EmptyStateProps>('EmptyState')
export const ErrorLine = block<ErrorLineProps>('ErrorLine')
export const DiscussButton = block<DiscussButtonProps>('DiscussButton')
export const SourceLink = block<SourceLinkProps>('SourceLink')
