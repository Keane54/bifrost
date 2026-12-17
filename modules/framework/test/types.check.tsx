// Type-level tests of the building blocks, the hooks and the calls, which the framework's typecheck
// runs in the module-facing program, so they see only the globals the host gives a module. Every
// line marked to expect an error has to fail the check, or tsc reports the marker as unused, and
// the rest pass.
import type { ReactNode } from 'react'

import type * as Components from '../src/blocks/blocks.ts'
import type { blocks } from '../src/blocks/schema.ts'
import {
  Badge,
  bifrost,
  Button,
  Card,
  Panels,
  SourceLink,
  Stack,
  Stat,
  Text,
  useStorage,
} from '../src/index.ts'
import type {
  BlockType,
  DiscussCard,
  IconName,
  Json,
  Option,
  SlackRef,
  TextChild,
} from '../src/index.ts'
import { notesCalls } from './fixtures/generated/notes.ts'
import type { Note } from './fixtures/generated/notes.ts'

const ref: SlackRef = { channel: 'C0123ABCD', ts: '1765101600.000100' }

export function refused(): unknown[] {
  return [
    // @ts-expect-error A SourceLink needs an href or a slack ref.
    <SourceLink label="a" />,
    // @ts-expect-error And never both.
    <SourceLink label="a" href="x" slack={ref} />,
    // @ts-expect-error It needs its label.
    <SourceLink href="https://example.com" />,
    // @ts-expect-error A gap is a number, never a string.
    <Stack gap="8" />,
    // @ts-expect-error A Stat needs its value as well as its label.
    <Stat label="Count" />,
    // @ts-expect-error Bifrost has no rocket icon.
    <Button icon="rocket" />,
    // @ts-expect-error A Text holds only text, never a block.
    <Text><Card /></Text>,
    // @ts-expect-error A Stat holds nothing.
    <Stat label="a" value="b">child</Stat>,
    // @ts-expect-error Pink isn't one of a Badge's tones.
    <Badge tone="pink" />,
    // @ts-expect-error A module has no fetch, as the host gives it no network.
    fetch('x'),
    // @ts-expect-error Each of Panels' entries is a function that draws the panel.
    <Panels panels={{ main: <Text>Main</Text> }} />,
  ]
}

export function taken(): ReactNode {
  return (
    <>
      <Text>{3} items</Text>
      <Stack gap={8}>
        <Card title="A" />
      </Stack>
      <Panels panels={{ main: () => <Text>Main</Text> }} />
      <SourceLink label="About" href="https://example.com/" />
      <SourceLink label="Open in Slack" slack={{ ...ref, thread: null }} disabled />
    </>
  )
}

// A stored value takes its type from the default, widened, so a note that starts as '' can be
// saved as any string and a count that starts at 0 as any number, and an object keeps its shape.
// A type named in the call stays exactly as it's named.
export function stored(): unknown[] {
  const [note, saveNote] = useStorage('note', '')
  saveNote('A longer note')
  const [count, setCount] = useStorage('count', 0)
  setCount(count + 1)
  const [shown, setShown] = useStorage('shown', false)
  setShown(!shown)
  const [prefs, setPrefs] = useStorage('prefs', { size: 2, tags: ['a'], open: true })
  setPrefs({ size: 3, tags: [], open: false })
  // @ts-expect-error The stored object keeps the default's shape, so size stays a number.
  setPrefs({ size: 'big', tags: [], open: false })
  const [view, setView] = useStorage<'list' | 'grid'>('view', 'list')
  setView('grid')
  // @ts-expect-error A union named in the call stays that union.
  setView('table')
  const text: string = note
  return [text, prefs, view]
}

// A generic hook around useStorage names its type, as TypeScript can't match the widened V to V
// while V is generic. An empty array widens to never[], so it needs its type named as well.
export function useSetting<V extends Json>(key: string, initial: V) {
  const [value, setValue] = useStorage<V>(key, initial)
  const reset = () => setValue(initial)
  return [value, reset] as const
}

export function useUnnamedSetting<V extends Json>(key: string, initial: V) {
  const [value, setValue] = useStorage(key, initial)
  // @ts-expect-error With no type named, the setter takes the widened V, which V isn't.
  const reset = () => setValue(initial)
  return [value, reset] as const
}

export function emptyLists(): unknown[] {
  const [items, setItems] = useStorage<string[]>('items', [])
  setItems(['a'])
  const [guessed, setGuessed] = useStorage('guessed', [])
  // @ts-expect-error An unnamed empty array is never[], so nothing can go in it.
  setGuessed(['a'])
  return [items, guessed]
}

// Every props interface against its rule in blocks: the same keys, children only where the block
// holds any, the same required keys, and each prop of the type its rule takes, every choice
// included. A difference leaves Problems naming it, such as "Stack.align", and fails the check.
type Equal<A, B> =
  (<T>() => T extends A ? 1 : 2) extends <T>() => T extends B ? 1 : 2 ? true : false

type Rules = typeof blocks
type PropsOf<B extends BlockType> = Parameters<(typeof Components)[B]>[0]

type TypeOf<Rule> = Rule extends { kind: 'text' | 'line' }
  ? string
  : Rule extends { kind: 'int' }
    ? number
    : Rule extends { kind: 'bool' }
      ? boolean
      : Rule extends { kind: 'choice'; values: readonly (infer Value)[] }
        ? Value
        : Rule extends { kind: 'icon' }
          ? IconName
          : Rule extends { kind: 'options' }
            ? readonly Option[]
            : Rule extends { kind: 'cards' }
              ? readonly DiscussCard[]
              : Rule extends { kind: 'link' }
                ? string
                : Rule extends { kind: 'slackRef' }
                  ? SlackRef
                  : never

type ChildrenOf<Rule> = Rule extends 'text'
  ? TextChild | readonly TextChild[]
  : Rule extends 'blocks'
    ? ReactNode
    : never

type KeysOf<B extends BlockType> =
  | keyof Rules[B]['props']
  | (Rules[B]['children'] extends 'none' ? never : 'children')

type RequiredOf<Props> = {
  [K in keyof Props]-?: {} extends Pick<Props, K> ? never : K
}[keyof Props]

// The props a block needs exactly one of. Each is required in one branch of a union of props, which
// RequiredOf can count as required, so they're left out of that check, and the lines marked in
// refused hold a SourceLink to one of them.
type ExactlyOneOf<B extends BlockType> = Rules[B] extends { exactlyOne: readonly (infer K)[] }
  ? K
  : never

type PropProblems<B extends BlockType> = {
  [K in keyof Rules[B]['props'] & keyof PropsOf<B>]: Rules[B]['props'][K] extends {
    kind: 'handler'
  }
    ? NonNullable<PropsOf<B>[K]> extends (...args: never[]) => void
      ? never
      : `${B}.${K & string}`
    : Equal<NonNullable<PropsOf<B>[K]>, TypeOf<Rules[B]['props'][K]>> extends true
      ? never
      : `${B}.${K & string}`
}[keyof Rules[B]['props'] & keyof PropsOf<B>]

type ChildrenProblem<B extends BlockType, Props = PropsOf<B>> = 'children' extends keyof Props
  ? Equal<Props['children' & keyof Props], ChildrenOf<Rules[B]['children']>> extends true
    ? never
    : `${B}.children`
  : never

type Problems =
  | (Equal<keyof typeof Components, BlockType> extends true ? never : 'a component per block')
  | {
      [B in BlockType]:
        | (Equal<keyof PropsOf<B>, KeysOf<B>> extends true ? never : `${B} keys`)
        | (Equal<
            Exclude<RequiredOf<PropsOf<B>>, ExactlyOneOf<B>>,
            Rules[B]['required'][number]
          > extends true
            ? never
            : `${B} required`)
        | ChildrenProblem<B>
        | PropProblems<B>
    }[BlockType]

type NoProblems<T extends never> = T
export type Checked = NoProblems<Problems>

// The keys of an object type that are optional.
type OptionalKeys<T> = { [K in keyof T]-?: {} extends Pick<T, K> ? K : never }[keyof T]

// Every call on bifrost is in the framework baseline today, so the published types make each one
// direct, and none of them is optional.
type Bifrost = typeof bifrost
export type EveryCallIsDirect = NoProblems<
  | OptionalKeys<Bifrost>
  | OptionalKeys<Bifrost['storage']>
  | OptionalKeys<Bifrost['slack']>
  | OptionalKeys<Bifrost['host']>
>

// The protocol fixture's notes, made against a baseline with notes at 1: notes.list came at notes
// 2, so its published type is optional and the calls notes 1 had stay direct.
declare const call: <T>(name: string, args?: Record<string, Json | undefined>) => Promise<T>
const notes = notesCalls(call, { has: () => true })
export type OnlyTheNewerCallIsOptional = NoProblems<
  Equal<OptionalKeys<typeof notes>, 'list'> extends true ? never : 'notes.list alone is optional'
>

export function guarded(): unknown[] {
  // @ts-expect-error notes.list may not be there, so it can't be called as it is.
  notes.list()
  // A guard lets it through, and the fallback makes no call.
  const list = notes.list
  const listed: Promise<Note[]> = list ? list({ limit: 5 }) : Promise.resolve([])
  // revision takes a capability this SDK knows, and a host may not have it.
  const revision: number | undefined = bifrost.host.revision('bifrost-data')
  // @ts-expect-error github isn't a capability this SDK knows.
  bifrost.host.revision('github')
  // @ts-expect-error A host may not have the capability at all.
  const sure: number = bifrost.host.revision('slack')
  // @ts-expect-error bifrost.host has no arg check yet.
  bifrost.host.supports('slack.history', 'limit')
  return [notes.write('A title'), listed, revision, sure]
}
