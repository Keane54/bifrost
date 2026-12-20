// Type tests of the building blocks and Panels, which tsc checks in the module's own program
// rather than Node runs. Every line marked to expect an error has to fail the check, or tsc
// reports the marker as unused and the test it's in fails, and the rest have to pass.
import type { ReactNode } from 'react'
import { assertType, expectTypeOf, test } from 'vitest'

import type * as Components from '../src/blocks/blocks.ts'
import type { blocks } from '../src/blocks/schema.ts'
import type { BlockType, DiscussCard, IconName, Option, SlackRef, TextChild } from '../src/index.ts'
import { Badge, Button, Card, Panels, SourceLink, Stack, Stat, Text } from '../src/index.ts'

const ref: SlackRef = { channel: 'C0123ABCD', ts: '1765101600.000100' }

test('aSourceLinkNeedsItsLabelAndExactlyOneOfHrefAndSlack', () => {
  // @ts-expect-error A SourceLink needs an href or a slack ref.
  assertType<ReactNode>(<SourceLink label="a" />)
  // @ts-expect-error And never both.
  assertType<ReactNode>(<SourceLink label="a" href="x" slack={ref} />)
  // @ts-expect-error It needs its label.
  assertType<ReactNode>(<SourceLink href="https://example.com" />)
  assertType<ReactNode>(<SourceLink label="About" href="https://example.com/" />)
  const reply = { ...ref, thread: null }
  assertType<ReactNode>(<SourceLink label="Open in Slack" slack={reply} disabled />)
})

test('aBlockTakesEachPropOnlyAsItsRuleTypesIt', () => {
  // @ts-expect-error A gap is a number, never a string.
  assertType<ReactNode>(<Stack gap="8" />)
  assertType<ReactNode>(<Stack gap={8} />)
  // @ts-expect-error A Stat needs its value as well as its label.
  assertType<ReactNode>(<Stat label="Count" />)
  // @ts-expect-error Bifrost has no rocket icon.
  assertType<ReactNode>(<Button icon="rocket" />)
  // @ts-expect-error Pink isn't one of a Badge's tones.
  assertType<ReactNode>(<Badge tone="pink" />)
})

test('aBlockHoldsOnlyTheChildrenItsRuleAllows', () => {
  const card = <Card title="A" />
  // @ts-expect-error A Text holds only text, never a block.
  assertType<ReactNode>(<Text>{card}</Text>)
  const words = 'child'
  assertType<ReactNode>(
    // @ts-expect-error A Stat holds nothing.
    <Stat label="a" value="b">
      {words}
    </Stat>,
  )
  assertType<ReactNode>(<Text>{3} items</Text>)
  assertType<ReactNode>(<Stack>{card}</Stack>)
})

test('eachOfPanelsEntriesIsAFunctionThatDrawsThePanel', () => {
  // @ts-expect-error A panel's entry is a function, never the panel already drawn.
  assertType<ReactNode>(<Panels panels={{ main: <Text>Main</Text> }} />)
  assertType<ReactNode>(<Panels panels={{ main: () => <Text>Main</Text> }} />)
})

// Every props interface against its rule in blocks: the same keys, children only where the block
// holds any, the same required keys, and each prop of the type its rule takes, every choice
// included. A difference leaves Problems naming it, such as "Stack.align".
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
  keyof Rules[B]['props'] | (Rules[B]['children'] extends 'none' ? never : 'children')

type RequiredOf<Props> = {
  // biome-ignore lint/complexity/noBannedTypes: a key {} fits is optional, the usual way to tell
  [K in keyof Props]-?: {} extends Pick<Props, K> ? never : K
}[keyof Props]

// The props a block needs exactly one of. Each is required in one branch of a union of props, which
// RequiredOf can count as required, so they're left out of that check, and the SourceLink test
// above holds a SourceLink to one of them.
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

test('everyBlocksPropsMatchItsRuleInTheSchema', () => {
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
  // NoProblems takes only never, so a failure here is tsc saying Problems doesn't satisfy that,
  // naming the first block or prop out of step with its rule, such as "Stat keys", however many
  // there are. expectTypeOf on Problems alone would name only a lone one.
  type NoProblems<T extends never> = T
  expectTypeOf<NoProblems<Problems>>().toBeNever()
})
