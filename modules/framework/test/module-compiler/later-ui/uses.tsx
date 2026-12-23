// Each way a module can draw with something later, and what a build says of it, which has to be the
// same however the use is written. A line that's missed for good says why, after "missed".
// biome-ignore-all lint/suspicious/noExplicitAny: any is one of the ways
// biome-ignore-all lint/style/noNonNullAssertion: so is !
// biome-ignore-all lint/correctness/noChildrenProp: and children as a prop
// biome-ignore-all lint/suspicious/noTsIgnore: and a directive
// biome-ignore-all lint/complexity/noExtraBooleanCast: and Boolean() is one way to guard
import type { BadgeProps, CardProps, IconName } from '@bifrost-modules/module-framework'
import * as SDK from '@bifrost-modules/module-framework'
import {
  Badge,
  Button,
  bifrost,
  Card,
  EmptyState,
  ifSupported,
  Loading,
  Ribbon,
  SourceLink,
  Stack,
  Text,
  Toolbar,
} from '@bifrost-modules/module-framework'
import { DrawsRibbon, Box as TakesCardProps } from 'draws-later'
import type { ComponentProps, ComponentType, ReactNode } from 'react'
import { cloneElement, createElement, memo, useMemo } from 'react'

interface Item {
  readonly id: string
  readonly motto: string
  readonly tone: 'festive' | 'neutral'
}
declare const items: readonly Item[]
declare const flag: boolean

// A block.
export const inNamespace = <SDK.Ribbon /> // until 2: Ribbon
export const withProps = <Ribbon width={3} /> // until 2: Ribbon
export const inAMap = items.map(each => <Ribbon key={each.id} />) // until 2: Ribbon
export const twice = [<Ribbon key="1" />, <Ribbon key="2" />] // until 2: Ribbon and until 2: Ribbon
export const byCreateElement = createElement(Ribbon) // until 2: Ribbon
export const withItsProps = createElement(Ribbon, { width: 2 }) // until 2: Ribbon
export const eitherElement = createElement(flag ? Ribbon : Toolbar) // until 2: Ribbon
export const wrongPropOfItsOwn = <Ribbon size={3} /> // until 2: Ribbon and from 2: TS2322
export const propsOfIt: ComponentProps<typeof Ribbon> = {} // until 2: Ribbon

const parts = { rule: Ribbon, text: Text }
export const inAnObject = <parts.rule /> // until 2: Ribbon
export const lookedUp = (kind: keyof typeof parts) => {
  const Part = parts[kind]
  return <Part /> // until 2: Ribbon
}

const Same = Ribbon
export const renamed = <Same /> // until 2: Ribbon
export const renamedInACallback = Same ? items.map(each => <Same key={each.id} />) : null

const Either = flag ? Ribbon : Card
export const either = <Either /> // until 2: Ribbon

const Memoised = memo(Ribbon) // until 2: Ribbon
export const memoised = <Memoised />

const pick = () => Ribbon
const Picked = pick()
export const picked = <Picked /> // until 2: Ribbon

const Drawn = () => <Ribbon /> // until 2: Ribbon
export const drawnOnce = [<Drawn key="1" />, <Drawn key="2" />]

const Takes = ({ as: As }: { as: ComponentType }) => <As />
export const givenToAComponent = <Takes as={Ribbon} /> // until 2: Ribbon

const Asserted = Ribbon! // until 2: Ribbon
export const asserted = <Asserted />

const Cast = Ribbon as ComponentType // until 2: Ribbon
export const cast = <Cast />

const CastToAny = Ribbon as any // until 2: Ribbon
export const castToAny = <CastToAny />

// next until 2: Ribbon
export const checkedByRevision = (bifrost.host.revision('ui') ?? 1) >= 2 ? <Ribbon /> : null

// Guards, none of which is a use.
export const guarded = Ribbon ? <Ribbon /> : <Text>-</Text>
export const guardedByAnd = <Stack>{Ribbon && <Ribbon />}</Stack>
export const GuardedEarly = () => {
  if (!Ribbon) return null
  return <Ribbon />
}
const Fallback = Ribbon ?? Text
export const fallback = <Fallback />
export const guardedButWrong = Ribbon ? <Ribbon width="3" /> : null // always: TS2322

// Safe and still refused, as TypeScript doesn't follow the guard. A call is no different.
const has = Ribbon !== undefined
export const guardedByAConstant = has ? <Ribbon /> : null // until 2: Ribbon
export const guardedByACall = Boolean(Ribbon) ? <Ribbon /> : null // until 2: Ribbon

// Nothing later in either, and still refused: two blocks that each have something later don't go in
// one place any more, and a block's props by typeof have the later ones in them where CardProps
// hasn't.
export const eitherBlock = createElement(flag ? Card : Toolbar) // until 2: something
export const eitherDrawn = flag ? <Card /> : <Toolbar />
export let changes = Card
changes = Toolbar // until 2: something
const OwnMotto = ({ motto, ...rest }: ComponentProps<typeof Card> & { motto: string }) => (
  <Stack>
    <Card {...rest} />
    <Text>{motto}</Text>
  </Stack>
)
export const ownMotto = <OwnMotto motto="x" /> // until 2: Card.motto
const OwnToo = ({ motto, ...rest }: CardProps & { motto: string }) => (
  <Stack>
    <Card {...rest} />
    <Text>{motto}</Text>
  </Stack>
)
export const ownMottoOnCardProps = <OwnToo motto="x" />

// A prop.
// next until 2: Card.motto and until 2: Card.onFold
export const two = <Card motto="x" onFold={() => {}} />
export const inTheNamespace = <SDK.Card motto="x" /> // until 2: Card.motto
// next until 2: Card.motto
export const perItem = items.map(each => <Card key={each.id} motto={each.motto} />)
export const maybe = <Card motto={flag ? 'x' : undefined} /> // until 2: Card.motto
export const spreadLiteral = <Card {...{ motto: 'x' }} /> // until 2: Card.motto
export const spreadMaybe = <Card {...(flag ? { motto: 'x' } : {})} /> // until 2: Card.motto
export const besideAMistake = <Card motto="x" title={3} /> // until 2: Card.motto and always: TS2322
export const givenUndefined = <Card motto={undefined} />

const SameCard = Card
export const renamedCard = <SameCard motto="x" /> // until 2: Card.motto

const props = { title: 'a', motto: 'x' }
export const spread = <Card {...props} /> // until 2: Card.motto
export const createdWith = createElement(Card, props) // until 2: Card.motto

const typed: CardProps = { motto: 'x' } // until 2: Card.motto
export const spreadTyped = <Card {...typed} />
const returned = (): CardProps => ({ title: 'a', motto: 'x' }) // until 2: Card.motto
export const spreadReturned = <Card {...returned()} />

// What comes with the block's own props is never what's wrong with a spread of them.
// next until 2: Card.motto
export const SpreadOfMore = (given: CardProps & { motto: string }) => <Card {...given} />
const joined = Object.assign({} as CardProps, { motto: 'x' })
export const spreadJoined = <Card {...joined} /> // until 2: Card.motto
interface Row extends CardProps {
  readonly tone: BadgeProps['tone']
  readonly icon: IconName
  readonly aside: string
}
// next until 2: SourceLink.aside
export const spreadOfARow = ({ title, ...row }: Row) => <SourceLink label="x" href="x" {...row} />

const Wrapper = (given: CardProps) => <Card {...given} />
export const onAWrapper = <Wrapper motto="x" /> // until 2: Card.motto
const OwnProps = ({ says }: { says: string }) => <Card motto={says} /> // until 2: Card.motto
export const onOwnProps = <OwnProps says="x" />
interface WideProps extends CardProps {
  wide?: boolean
}
const Extended = ({ wide, ...rest }: WideProps) => <Card {...rest} title={wide ? 'a' : 'b'} />
export const onAnExtended = <Extended motto="x" /> // until 2: Card.motto
const MemoCard = memo(Card)
export const onAMemo = <MemoCard motto="x" /> // until 2: Card.motto
export const onADependencys = <TakesCardProps motto="x" /> // until 2: Card.motto

function Generic<P extends CardProps>(given: P) {
  return <Card {...given} />
}
export const onAGeneric = <Generic motto="x" /> // until 2: something
type Motto = ComponentProps<typeof Card>['motto']
export const byItsType: Motto = 'x' // until 2: something

export const Memo = () => {
  const given = useMemo(() => ({ motto: 'x' }), [])
  return <Card {...given} /> // until 2: Card.motto
}

export const asked = <Card title="a" {...ifSupported(Card, { motto: 'x' })} />
export const askedPerItem = items.map(({ id, motto }) => (
  <Card key={id} {...ifSupported(Card, { motto })} />
))
// next until 2: Card.onFold
export const askedForOne = <Card {...ifSupported(Card, { motto: 'x' })} onFold={() => {}} />

// A choice and an icon.
const festive = 'festive'
export const aVariable = <Badge tone={festive}>x</Badge> // until 3: Badge.tone.festive
// next until 3: Badge.tone.festive
export const aCondition = <Badge tone={flag ? 'festive' : 'neutral'}>x</Badge>
export const fromData = items.map(({ id, tone }) => (
  <Badge key={id} tone={tone} /> // until 3: Badge.tone.festive
))
export const narrowed = items.map(({ id, tone }) =>
  tone === 'festive' ? null : <Badge key={id} tone={tone} />,
)
const toneOf = (): 'festive' | 'danger' => (flag ? 'festive' : 'danger')
export const fromAFunction = <Badge tone={toneOf()}>x</Badge> // until 3: Badge.tone.festive
const tones: Record<string, BadgeProps['tone']> = {
  on: 'festive', // until 3: Badge.tone.festive
  off: 'neutral',
}
export const fromATable = <Badge tone={tones.on}>x</Badge>
// next until 3: Badge.tone.festive
export const OneTone = (given: BadgeProps & { tone: 'festive' }) => <Badge {...given} />
const looks = { tone: 'festive' as const }
export const spreadTone = <Badge {...looks}>x</Badge> // until 3: Badge.tone.festive
export const anyString = <Badge tone={items[0]?.id ?? ''}>x</Badge> // always: TS2322

// What the build says to do about a tone in a table, and about an icon in a table.
const held = { on: 'festive', off: 'neutral' } as const
const heldIcons = { on: 'kite', off: 'check' } as const
export const askedFromATable = (is: 'on' | 'off') => [
  <Badge key="1" tone="accent" {...ifSupported(Badge, { tone: held[is] })} />,
  <Button key="2" label="x" {...ifSupported(Button, { icon: heldIcons[is] })} />,
]

const kite: IconName = 'kite' // until 3: icons.kite
export const typedIcon = <EmptyState title="x" icon={kite} />
export const eitherIcon = <Button icon={flag ? 'kite' : 'check'} label="x" /> // until 3: icons.kite

// TypeScript puts these on the word return or satisfies, and on no node of its own.
export function toneFor(state: string): BadgeProps['tone'] {
  if (state === 'won') return 'festive' // until 3: Badge.tone.festive
  return 'neutral'
}
export async function tonePromised(): Promise<BadgeProps['tone']> {
  return 'festive' // until 3: something
}
export function iconFor(): IconName {
  return 'kite' // until 3: icons.kite
}
export function blockFor(): ComponentType {
  return Ribbon // until 2: Ribbon
}
export function propsFor(): CardProps {
  return props.title === 'a' ? { motto: 'x' } : {} // until 2: Card.motto
}
export const satisfied = 'festive' satisfies BadgeProps['tone'] // until 3: Badge.tone.festive
export const satisfiedBlock = Ribbon satisfies ComponentType // until 2: Ribbon
export const satisfiedProps = { icon: 'kite' } satisfies { icon: IconName } // until 3: icons.kite
export function* yielded(): Generator<IconName> {
  yield 'kite' // until 3: icons.kite
}

export const childrenAsAProp = <Loading children="x" /> // until 3: Loading.children

// What hides an error doesn't hide a use, and an own error under one stays hidden.
export const ignored = [
  // @ts-ignore
  <Card key="1" motto="x" />, // until 2: Card.motto
  // @ts-expect-error // from 2: TS2578
  <Ribbon key="2" />, // until 2: Ribbon
  // @ts-ignore
  <Card key="3" title={3} />,
]

// Missed for good, as nothing in the types says there's a use.
const anyProps: any = { motto: 'x' }
export const spreadAny = <Card {...anyProps} /> // missed: any
export const givenAny = <Card motto={anyProps.motto} /> // missed: any
const AnyCard = Card as any
export const onAnyCard = <AnyCard motto="x" /> // missed: any
export const castAway = <Card {...(props as object)} /> // missed: the cast
const castTo = { motto: 'x' } as CardProps // missed: the cast
export const spreadCast = <Card {...castTo} />
const widened: CardProps = props // missed: TypeScript drops a key it wasn't asked about
export const spreadWidened = <Card {...widened} />
const list: CardProps[] = items.map(({ id, motto }) => ({ title: id, motto })) // missed: a callback
export const spreadList = list.map(each => <Card key={each.title} {...each} />)
export const byName = createElement('Ribbon' as string) // missed: a name in a string
export const castWord = <Badge tone={'festive' as BadgeProps['tone']}>x</Badge> // missed: the cast
export const castIcon = <Button icon={'kite' as IconName} label="x" /> // missed: the cast
export const childAsAnArgument = createElement(Loading, null, 'x') // missed: React doesn't type it
export const childByCloning = cloneElement(<Loading />, undefined, 'x') // missed: nor here
export const cloned = cloneElement(<Card />, { motto: 'x' }) // missed: an element's props are any
// next missed: the answer is an object, so TypeScript asks nothing of what's beside it
export const askedOrElse = <Card {...(ifSupported(Card, { motto: 'x' }) ?? { motto: 'x' })} />
export const inADependency = <DrawsRibbon /> // missed: a dependency's built code

// An ordinary mistake is TypeScript's to say, in its own words.
export const mistake: ReactNode = <Card title={3} /> // always: TS2322
