// Tests what ui can gain once a release has shipped it and uiCanGrow is gone: a block, a prop, a
// choice, an icon and children where there were none come in as later things, and what the build
// could never tell a module about is still refused. uiCanGrow stands in the way of all of it for
// now, so it's on here alone, and ui.test.ts has what it holds back.
// Vitest runs this file as it is: pnpm exec vitest run protocol/test/ui-growth.test.ts, from
// modules/.
import assert from 'node:assert/strict'

import { describe, test, vi } from 'vitest'

import type { UIChange, UISpec } from './later-ui.ts'
import { laterUI, steps } from './later-ui.ts'
import { planShipped } from './shipped.ts'

vi.mock('../src/ui.ts', async original => ({
  ...(await original<typeof import('../src/ui.ts')>()),
  uiCanGrow: true,
}))

const shipped = laterUI([])

// What the plan refuses of a change to the real blocks once a release has them.
const refusals = (...changes: UIChange[]) =>
  planShipped(shipped.lock, laterUI(changes).specs).breaches

test('everyLaterThingCanComeIn', () => {
  assert.deepEqual(refusals(...steps), [])
  const { lock } = planShipped(shipped.lock, laterUI(steps).specs)
  assert.equal(lock.capabilities.ui.revision, 2)
})

describe('whatTheBuildCantTellAModuleAboutIsRefused', () => {
  const rows: [string, UIChange, string][] = [
    [
      'a wider number',
      ({ blocks }) => {
        blocks.Stack.props.gap.int = [0, 64]
      },
      "Stack's prop gap takes more than it did, and the build can't tell a module that an older " +
        'Bifrost refuses the rest. Add a prop of another name for it',
    ],
    [
      'more options',
      ({ blocks }) => {
        blocks.Segmented.props.options.options = [1, 8]
      },
      "Segmented's prop options takes more than it did, and the build can't tell a module that an " +
        'older Bifrost refuses the rest. Add a prop of another name for it',
    ],
    [
      'a text with another cap',
      ({ blocks }) => {
        blocks.Card.props.title.text = 'longText'
      },
      "Card's prop title takes more than it did, and the build can't tell a module that an older " +
        'Bifrost refuses the rest. Add a prop of another name for it',
    ],
    [
      'a prop that can be left out',
      ({ blocks }) => {
        blocks.Select.required = []
      },
      "Select's prop options can be left out now, and a module has no way to ask whether an older " +
        'Bifrost lets it. Leave it in required, or make another block',
    ],
    [
      'another way out of exactlyOne',
      ({ blocks }) => {
        blocks.SourceLink.props.aside = { text: 'shortText' }
        blocks.SourceLink.exactlyOne.push('aside')
      },
      'SourceLink takes aside in place of href or slack now, and a module has no way to ask ' +
        'whether an older Bifrost does. Leave exactlyOne as it was, or make another block',
    ],
    [
      'no exactlyOne',
      ({ blocks }) => {
        delete blocks.SourceLink.exactlyOne
      },
      "SourceLink doesn't need one of href or slack now, and a module has no way to ask whether " +
        'an older Bifrost does. Leave exactlyOne as it was, or make another block',
    ],
  ]
  test.each(rows)('%s', (_name, change, line) => {
    assert.deepEqual(refusals(change), [`capabilities/ui.json: ${line}`])
  })
})

// A module reads a cap from limits, so it hears the one its Bifrost keeps, and so does a range that
// ends at it, whichever spec the cap is in.
describe('aRangeCanFollowACapAModuleReads', () => {
  test('oneOfTheBlocksOwn', () => {
    const change = ({ limits }: UISpec) => {
      limits.shortText.value = 300
      limits.fieldMax.value = 12_000
    }
    assert.deepEqual(refusals(change), [])
  })

  test('anotherSpecs', () => {
    const change = (_ui: UISpec, { limits }: UISpec) => {
      limits.discussTitle.value = 100
    }
    assert.deepEqual(refusals(change), [])
  })

  test('butNotOneThatIsntReadable', () => {
    const unread = ({ limits }: UISpec) => {
      delete limits.fieldMax.client
    }
    const before = laterUI([unread])
    const after = laterUI([
      ui => {
        unread(ui)
        ui.limits.fieldMax.value = 12_000
      },
    ])
    assert.deepEqual(planShipped(before.lock, after.specs).breaches, [
      "capabilities/ui.json: TextField's prop maxLength takes more than it did, and the build " +
        "can't tell a module that an older Bifrost refuses the rest. Add a prop of another name " +
        'for it',
    ])
  })
})
