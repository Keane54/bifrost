// The building blocks a module draws its panels with. Each one is only its wire name, typed as a
// component of its props, so JSX checks what a module passes while React still hands the renderer
// the plain string, which is how Heimdall knows which block to draw. What each block is for is said
// here and what a prop does in types.ts, both as an author reads them, in the editor and through
// `bifrost-module inspect`, which adds the types and the caps from schema.ts.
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

/**
 * One of the module's panels, by its id in bifrost-module.json. `Panels` makes these for you and
 * only draws the open ones, so you rarely need it. It can only go at the root, and an id the
 * manifest hasn't got pauses the module.
 */
export const Panel = block<PanelProps>('Panel')

/**
 * Puts blocks one under another: `<Stack gap={12}>...</Stack>`. The space between them is 8 when
 * you leave `gap` out. For a list that can get long, `List` only draws the rows in view.
 */
export const Stack = block<StackProps>('Stack')

/**
 * Puts blocks side by side: `<Row><Text>Status</Text><Badge>Idle</Badge></Row>`. They're centred up
 * and down unless you give `align`, and it doesn't wrap onto a second line.
 */
export const Row = block<RowProps>('Row')

/**
 * Draws a box round its blocks, with an optional title on top, to group things that belong
 * together.
 */
export const Card = block<CardProps>('Card')

/**
 * A row of buttons and other controls with a line under it, for the top of a panel. The panel's
 * title bar has its own Refresh button already, so there's no need for one here.
 */
export const Toolbar = block<ToolbarProps>('Toolbar')

/**
 * Shows text, which wraps: `<Text tone="dim">{name}</Text>`. It holds only text and numbers, so
 * another block inside it pauses the module.
 *
 * Text over 8,000 units is cut with "...", and a row under it is a `Text` of its own. It isn't
 * Markdown or HTML, and the user can't press it: use `Button` or `SourceLink` for that.
 */
export const Text = block<TextProps>('Text')

/**
 * A heading inside a panel, for a section. The panel has its title in its title bar already.
 * `level` is 1 to 3, where 1 is the biggest, and 2 when you leave it out.
 */
export const Heading = block<HeadingProps>('Heading')

/**
 * A small label in one of Bifrost's colours, for a status or a count: `<Badge
 * tone="success">Passed</Badge>`. It's on one line. `tone` says what it means, and you can't pick a
 * colour of your own.
 */
export const Badge = block<BadgeProps>('Badge')

/**
 * Shows one figure with its label above it: `<Stat label="Used today" value={String(used)} />`.
 * Each is on one line, and `value` has to be a string, so format a number first.
 */
export const Stat = block<StatProps>('Stat')

/**
 * A button the user presses to do something: `<Button onPress={save}>Save</Button>`.
 *
 * The words go inside it. `label` is what VoiceOver reads out, and what shows if there's nothing
 * else, though an older Bifrost shows a blank button then. Give an icon on its own a `label`.
 *
 * `onPress` gets no event. To open a link use `SourceLink`, as a module can't open one itself, and
 * to suggest a session use `DiscussButton`.
 */
export const Button = block<ButtonProps>('Button')

/**
 * Lets the user pick one of 2 to 8 options shown side by side, like tabs or a filter: `<Segmented
 * options={[{ value: 'all', label: 'All' }, ...]} value={view} onChange={setView} />`. For more
 * options use `Select`.
 *
 * It shows the `value` you give it, so nothing moves until `onChange` sets a new one. No two
 * options can have the same value.
 */
export const Segmented = block<SegmentedProps>('Segmented')

/**
 * A pop-up menu to pick one of 1 to 50 options, such as a channel picker: `<Select
 * options={channels.map(({ id, name }) => ({ value: id, label: name }))} value={channel}
 * onChange={setChannel} />`.
 *
 * It shows the `value` you give it, so nothing moves until `onChange` sets a new one, and nothing
 * is picked when no option has it. An empty list pauses the module, so draw something else until
 * there's an option. No two options can have the same value.
 */
export const Select = block<SelectProps>('Select')

/**
 * A one-line box for the user to type in: `<TextField value={text} onChange={setText}
 * onSubmit={save} placeholder="Add a note" />`.
 *
 * `onChange` and `onSubmit` get the text itself, not an event. `onSubmit` comes when the user
 * presses Return, and the box keeps its text until you change `value`. Typing never waits for your
 * module. Leave `value` out and it looks after its own text, starting from `defaultValue`.
 *
 * `label` is only read out, by VoiceOver, so put a `Text` beside it for a label people can see.
 * There's no field with many lines.
 */
export const TextField = block<TextFieldProps>('TextField')

/**
 * Puts blocks one under another like a `Stack`, but only draws the ones in view, so it suits a long
 * list of rows. Give each row a `key`. It's for blocks only, so there are no bullets. The whole
 * module can have 5,000 blocks and texts, so show the newest and a "Show more" button for more than
 * that.
 */
export const List = block<ListProps>('List')

/**
 * A spinner with a label, for the first time something loads: `<Loading label="Reading Slack" />`.
 * Once there's something to show, keep showing it while it loads again.
 */
export const Loading = block<LoadingProps>('Loading')

/**
 * Says there's nothing to show and why, in the middle of the panel: `<EmptyState title="No messages
 * yet" detail="Pick a channel to start." />`. It has no button, so put one under it. It's also
 * right for something the user has to do first, such as connect Slack.
 */
export const EmptyState = block<EmptyStateProps>('EmptyState')

/**
 * Shows what went wrong, in the error colour: `<ErrorLine>Couldn't read the sessions.</ErrorLine>`.
 * Write it for the user, from the error's `code`. It has no close button, so stop drawing it when
 * it's over.
 */
export const ErrorLine = block<ErrorLineProps>('ErrorLine')

/**
 * A button that suggests a session for the user to start, with cards they can copy from:
 * `<DiscussButton title="Fix the build" cards={[{ label: 'Log', text: log }]} />`. Needs `discuss`,
 * and it's off without it.
 *
 * It has no `onPress`, as a press goes to Bifrost and your module never hears of it. The user
 * writes the prompt themselves, and the cards aren't sent with it. The cards aren't cut, so one
 * that's too long pauses the module: up to 8, each with a label of up to 40 units and a text of 1
 * to 4,000.
 */
export const DiscussButton = block<DiscussButtonProps>('DiscussButton')

/**
 * A link the user can press, to a web page or a Slack message, and the only way a module can open
 * one: `<SourceLink label="Open in Slack" slack={{ channel, ts: message.ts }} />` or `<SourceLink
 * label="Release notes" href="https://example.com/notes" />`. Give it one of the two, never both.
 *
 * `slack` needs `slack-read` and the channel chosen. `href` needs `open-links`: a host the manifest
 * names opens straight away and any other asks the user first. Without what it needs it's drawn
 * off, so there's no need to hide it.
 *
 * An `href` that isn't `https`, or has a login, a port or a private host, pauses the module, so
 * check a URL you got from a message before you draw it. It has no `onPress`, as your module never
 * hears of the press.
 */
export const SourceLink = block<SourceLinkProps>('SourceLink')
