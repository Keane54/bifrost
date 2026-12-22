// Tests what ui can gain once a release has shipped it: a block, a prop, a choice, an icon and
// children where there were none come in as later things, and what the build could never tell a
// module about is refused.
// Vitest runs this file as it is: pnpm exec vitest run protocol/test/ui-growth.test.ts, from
// modules/.
import assert from 'node:assert/strict'

import { describe, test } from 'vitest'

import { planLock } from '../src/plan.ts'
import { nothingReleased } from '../src/released.ts'
import type { UIChange, UISpec } from './later-ui.ts'
import { laterUI, steps } from './later-ui.ts'
import { planShipped } from './shipped.ts'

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
      "Stack's prop gap takes more than it did, and a build can't warn an author that an older " +
        'Bifrost refuses the new values. Add a new prop for it instead',
    ],
    [
      'more options',
      ({ blocks }) => {
        blocks.Segmented.props.options.options = [1, 8]
      },
      "Segmented's prop options takes more than it did, and a build can't warn an author that an " +
        'older Bifrost refuses the new values. Add a new prop for it instead',
    ],
    [
      'a text with another cap',
      ({ blocks }) => {
        blocks.Card.props.title.text = 'longText'
      },
      "Card's prop title takes more than it did, and a build can't warn an author that an older " +
        'Bifrost refuses the new values. Add a new prop for it instead',
    ],
    [
      'a prop that can be left out',
      ({ blocks }) => {
        blocks.Select.required = []
      },
      "Select's prop options can be left out now, and a module has no way to ask whether an " +
        'older Bifrost lets it. Leave it in required, or make another block',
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

// Neither of these is on the wire. A handler's argument is only in the types, and a text is cut in
// the module's own bundle, so the lock is where a change to one shows.
describe('whatAHandlerIsGivenAndWhatIsCutStayAsTheyWere', () => {
  const rows: [string, UIChange, string][] = [
    [
      'a handler that starts being given a value',
      ({ blocks }) => {
        blocks.Button.props.onPress = { handler: 'value' }
      },
      "Button's prop onPress gives its handler a value now, where an older Bifrost gives it " +
        'nothing',
    ],
    [
      'a handler that stops being given one',
      ({ blocks }) => {
        blocks.Select.props.onChange = 'handler'
      },
      "Select's prop onChange gives its handler nothing now, where it gave it a value",
    ],
    [
      "a text that isn't cut",
      ({ blocks }) => {
        delete blocks.Card.props.title.cut
      },
      "Card's prop title isn't cut to fit now, so one that's too long is refused",
    ],
    [
      "a line that isn't cut",
      ({ blocks }) => {
        delete blocks.DiscussButton.props.title.cut
      },
      "DiscussButton's prop title isn't cut to fit now, so one that's too long is refused",
    ],
    [
      'a text that starts being cut',
      ({ blocks }) => {
        blocks.TextField.props.value.cut = true
      },
      "TextField's prop value is cut to fit now, so a module can lose some of it and not hear, " +
        'add a new prop instead',
    ],
  ]
  test.each(rows)('%s', (_name, change, line) => {
    assert.deepEqual(refusals(change), [`capabilities/ui.json: ${line}`])
    // Before a release has it, it's the next revision's like any other change.
    assert.equal(
      planLock(shipped.lock, laterUI([change]).specs, nothingReleased).lock.capabilities.ui
        .revision,
      2,
    )
  })

  test('butTheNameOfAHandlersArgumentIsOnlyForItsDocs', () => {
    const change = ({ blocks }: UISpec) => {
      blocks.Select.props.onChange.handler = 'text'
    }
    assert.deepEqual(refusals(change), [])
    assert.equal(
      planShipped(shipped.lock, laterUI([change]).specs).lock.capabilities.ui.revision,
      1,
    )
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
      "capabilities/ui.json: TextField's prop maxLength takes more than it did, and a build " +
        "can't warn an author that an older Bifrost refuses the new values. Add a new prop for " +
        'it instead',
    ])
  })
})
