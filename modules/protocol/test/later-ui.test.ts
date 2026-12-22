// Tests what the generator makes of a block, a prop, a choice or an icon that came after the
// framework baseline, on the real ui.json with a few made-up ones added (later-ui.ts): the props
// a module can use at the revision it's sure of, a block that may not be there, ifSupported with
// what it can be asked, and what the catalogue tells the module compiler and the harness. How it
// all type-checks and runs is framework/test/later-ui.test.ts's.
// Vitest runs this file as it is: pnpm exec vitest run protocol/test/later-ui.test.ts, from
// modules/.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import { describe, test } from 'vitest'

import { lockText, readLock } from '../src/lock.ts'
import type { Releases } from '../src/releases.ts'
import { baselineBelowUI, framework } from '../src/releases.ts'
import type { UISpec } from './later-ui.ts'
import { laterUI, laterUIFiles, steps, uiBaselines } from './later-ui.ts'

const repo = join(import.meta.dirname, '..', '..', '..')
const paths = {
  blocks: 'modules/framework/src/blocks/generated/blocks.ts',
  rules: 'modules/framework/src/blocks/generated/rules.ts',
  catalogue: 'modules/framework/src/client/generated/catalogue.json',
}
type Name = keyof typeof paths
const textOf = (files: Map<string, string>, name: Name) => files.get(paths[name]) ?? ''

const files = laterUIFiles()
const holds = (name: Name, ...lines: string[]) => {
  const text = textOf(files, name)
  assert.ok(text.includes(lines.join('\n')), text)
}

describe('whatCameAfterTheBaseline', () => {
  test('aPropIsOnTheBlockFromItsRevisionAndRefusedByNameBelowIt', () => {
    holds(
      'blocks',
      'interface CardLater {',
      '  /** Small text under the title. */',
      '  motto: Came<2, string>',
      '  /** The user folded or unfolded it. */',
      '  onFold: Came<2, (state: string) => void>',
      '}',
      '',
      '/** The props of a `Card`. */',
      'export interface CardProps extends Reached<CardLater> {',
      '  title?: string',
    )
    assert.doesNotMatch(textOf(files, 'blocks'), /export interface CardProps[^}]*(motto|onFold)/)
    holds(
      'blocks',
      "export const Card: Block<CardProps & NotYet<'Card', CardLater>, 'Card'> = block('Card')",
    )
  })

  test('aBlockWithNoPropsCanGainOne', () =>
    holds(
      'blocks',
      '/** The props of a `Toolbar`. */',
      'export interface ToolbarProps extends Reached<ToolbarLater> {',
      '  children?: ReactNode',
      '}',
    ))

  test('aBlockThatNeedsOneOfTwoPropsCanGainAThird', () =>
    holds(
      'blocks',
      '  | {',
      '      /** The message to open. */',
      '      slack: SlackRef',
      '      href?: never',
      '    }',
      ') & Reached<SourceLinkLater>',
    ))

  test('whatABlockHoldsIsAPropOfItWhenItHeldNothing', () => {
    holds('blocks', 'interface LoadingLater {', '  children: Came<3, TextChildren>', '}')
    holds(
      'blocks',
      'export interface LoadingProps extends Reached<LoadingLater> {',
      '  label?: string',
      '}',
    )
    holds('blocks', '  Loading: LoadingLater')
  })

  test('aBlockMayNotBeThere', () => {
    holds(
      'blocks',
      'export const Ribbon: LaterBlock<',
      '  2,',
      "  Block<RibbonProps & NotYet<'Ribbon', RibbonLater>, 'Ribbon'>",
      "> = laterBlock('Ribbon', 2)",
    )
    holds('blocks', 'interface RibbonLater {', '  inset: Came<3, boolean>', '}')
  })

  test('aChoiceIsOnlyInThePropsTypeFromItsRevision', () => {
    const before = String.raw`(?:\s*\|?\s*'(?!festive)\w+')+`
    const tone = new RegExp(`\n {2}tone\\?:${before}\\s*\\| Since<3, 'festive', never>\n`)
    assert.match(textOf(files, 'blocks'), tone)
  })

  test('anIconTheSame', () =>
    holds(
      'rules',
      "export type IconName = Exclude<(typeof icons)[number], Since<3, never, 'kite'>>",
    ))

  test('aBlockThatGainedNothingHasItsNameInItsType', () =>
    holds('blocks', "export const Stack: Block<StackProps, 'Stack'> = block('Stack')"))

  test('ifSupportedCanBeAskedForEachOfThemWithItsBlock', () => {
    holds('blocks', '  Card: CardLater')
    holds('blocks', '  Badge: {', '    /** What it means, neutral when you leave it out. */')
    assert.match(textOf(files, 'blocks'), /\n {4}tone: Came<\s*3,(?:\s*\|?\s*'\w+')+\s*>\n/)
    holds('blocks', '  Button: {', '    icon: Came<3, (typeof icons)[number]>', '  }')
    holds('blocks', 'export function ifSupported<B extends AnyBlock>(')
    holds('blocks', "export type * from '../../client/requires.ts'")
  })

  test('theRulesSayWhichRevisionBroughtEach', () =>
    holds(
      'rules',
      'export const later: { readonly [path: string]: number } = {',
      "  'Card.motto': 2,",
      "  'Card.onFold': 2,",
      "  'Toolbar.motto': 2,",
      "  'Loading.children': 3,",
      "  'SourceLink.aside': 2,",
      "  'Ribbon.inset': 3,",
      "  'Badge.tone.festive': 3,",
      "  'icons.kite': 3,",
      '}',
    ))
})

const catalogued = (made: Map<string, string>) => JSON.parse(textOf(made, 'catalogue')).later

// ifSupported shows an author the first later thing there is, never one that isn't.
test('theExampleIsAlwaysOneThereIs', () => {
  const example = (...changes: typeof steps) => {
    const text = textOf(laterUIFiles(laterUI(changes)), 'blocks')
    return /spread on the block(?:: `([^`]+)`)?\. It gives/.exec(text.replace(/\n \* /g, ' '))
  }
  assert.equal(example(...steps)?.[1], '<Card {...ifSupported(Card, { motto })}>')
  const tone = ({ blocks }: UISpec) => blocks.Badge.props.tone.choice.push('festive')
  assert.equal(example(tone)?.[1], "<Badge {...ifSupported(Badge, { tone: 'festive' })}>")
  const icon = ({ icons }: UISpec) => icons.push('kite')
  assert.deepEqual(example(icon)?.slice(1), [undefined])
})

test('theCatalogueHasEachLaterThingByItsPath', () => {
  const later = {
    Ribbon: 2,
    'Card.motto': 2,
    'Card.onFold': 2,
    'Toolbar.motto': 2,
    'SourceLink.aside': 2,
    'Ribbon.inset': 3,
    'Loading.children': 3,
    'Badge.tone.festive': 3,
    'icons.kite': 3,
  }
  assert.deepEqual(catalogued(files), later)
  assert.deepEqual(catalogued(laterUIFiles(laterUI(), uiBaselines(1, 3))), later)
})

// A framework whose baseline has caught up types a thing as any other, and a guard an author wrote
// against the framework before it still compiles.
test('aThingTheBaselineHasIsPlainAndCanStillBeAskedFor', () => {
  const caughtUp = laterUIFiles(laterUI(), uiBaselines(1, 2), { ui: 2 })
  const blocks = textOf(caughtUp, 'blocks')
  assert.match(blocks, /\nexport interface CardProps \{\n {2}title\?: string\n/)
  assert.match(blocks, /\n {2}motto\?: string\n/)
  assert.match(blocks, /\nexport const Card: Block<CardProps, 'Card'> = block\('Card'\)\n/)
  assert.match(blocks, /\nexport const Ribbon: Block<RibbonProps/)
  assert.match(blocks, /\n {2}Card: \{\n/)
  assert.doesNotMatch(textOf(caughtUp, 'rules'), /'Card\.motto'/)
  assert.match(textOf(caughtUp, 'rules'), /\n {2}'Badge\.tone\.festive': 3,\n/)
})

// A block that always held something has no revision for that, and today's lock says nothing of it.
test('theLockSaysWhenABlockCameToHoldSomething', () => {
  const { lock } = laterUI()
  const { props = {} } = lock.capabilities.ui.introduced
  const held = Object.entries(props).filter(([, each]) => Object.hasOwn(each, 'children'))
  assert.deepEqual(held, [['Loading', { label: 1, children: 3 }]])
  const again = readLock(lockText(lock))
  assert.deepEqual(again.capabilities.ui, lock.capabilities.ui)
  const kept = laterUI([...steps, () => {}])
  assert.equal(kept.lock.capabilities.ui.introduced.props?.Loading.children, 3)

  const wrong = structuredClone(lock)
  wrong.capabilities.ui.introduced.props ??= {}
  wrong.capabilities.ui.introduced.props.Stat = { label: 1, value: 1, children: 2 }
  assert.throws(() => readLock(lockText(wrong)), /has a revision for Stat's prop children/)
})

test('aSpecCantCallAPropChildren', () => {
  const change = ({ blocks }: UISpec) => {
    blocks.Stat.props.children = { text: 'shortText' }
  }
  assert.throws(() => laterUI([change]), /children is what the block holds/)
})

// What came before any module could have been built for less was never later for anybody.
test('aThingInTheFirstBaselineIsPlain', () => {
  const made = laterUIFiles(laterUI(steps.slice(0, 1)), uiBaselines(2))
  assert.match(textOf(made, 'blocks'), /\nexport const Card = block<CardProps>\('Card'\)\n/)
  assert.doesNotMatch(textOf(made, 'blocks'), /ifSupported|GuaranteedRevisions|Later/)
  assert.doesNotMatch(textOf(made, 'rules'), /later/)
  assert.equal(catalogued(made), undefined)
})

// Something is only ever later than what a release shipped. So while the table has no release, the
// baseline goes up with ui, and by the time anything can be later there's a release out with the
// module host, which tells the user why a module is paused when it draws what their Bifrost hasn't
// got. The generator holds that rather than whoever adds the first later block.
describe('untilAReleaseHasItsRow', () => {
  const { lock } = laterUI(steps.slice(0, 1))
  const problems = (table: Releases) => baselineBelowUI(table, lock)

  test('aNewBlockIsRefusedByNameWhileTheBaselineIsBelowIt', () => {
    assert.deepEqual(problems(uiBaselines(1)), [
      'releases.json: the framework 1 baseline has ui at 1, but Ribbon and 4 others came after ' +
        'that, and no release is out for them to be later than, so set it to 2',
    ])
    assert.deepEqual(problems(uiBaselines(2)), [])
  })

  test('onceItHasOneTheyreLater', () => {
    const { baselines } = uiBaselines(1)
    const row = { bifrost: '2.0.0', core: 1, capabilities: baselines[framework] ?? {} }
    assert.deepEqual(problems({ baselines, releases: [row] }), [])
  })
})

// While nothing has come later, the real blocks are written as they always were, with nothing an
// author would see of any of this. ifSupported comes with the first one that does.
test('theRealBlocksHaveNoneOfThisUntilSomethingIsLater', () => {
  const read = (name: Name) => readFileSync(join(repo, paths[name]), 'utf8')
  const later = Object.hasOwn(JSON.parse(read('catalogue')), 'later')
  assert.equal(/ifSupported|GuaranteedRevisions|Later/.test(read('blocks')), later)
  assert.equal(/\blater\b/.test(read('rules')), later)
  assert.equal(/\nexport const Card = block<CardProps>\('Card'\)\n/.test(read('blocks')), !later)
})
