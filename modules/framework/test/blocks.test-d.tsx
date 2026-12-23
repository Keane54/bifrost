// Type tests of the building blocks and Panels, which tsc checks in the module's own program
// rather than Node runs. Every line marked to expect an error has to fail the check, or tsc
// reports the marker as unused and the test it's in fails, and the rest have to pass.
import type { ReactNode } from 'react'
import { assertType, test } from 'vitest'

import type { SlackRef } from '../src/index.ts'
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
  // @ts-expect-error Bifrost has no unicorn icon.
  assertType<ReactNode>(<Button icon="unicorn" />)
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
