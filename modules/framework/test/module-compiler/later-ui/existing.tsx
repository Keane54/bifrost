// What modules already write with the blocks, which has to go on compiling when one of them gains
// something, whatever revision of ui the module is sure of. Each of these is right today.
import {
  Badge,
  type BadgeProps,
  Button,
  type ButtonProps,
  Card,
  type CardProps,
  type IconName,
  Loading,
  Panel,
  Row,
  SourceLink,
  Stack,
  Stat,
  Text,
  Toolbar,
} from '@bifrost-modules/module-framework'
import {
  type ComponentProps,
  type ComponentType,
  cloneElement,
  createElement,
  type FC,
  memo,
  type ReactElement,
  type ReactNode,
} from 'react'

interface Counted extends CardProps {
  count: number
}
export const Extends = ({ count, ...rest }: Counted) => (
  <Card {...rest}>
    <Text>{count}</Text>
  </Card>
)

// A prop of the author's own that a Card comes to have, with another type.
interface OwnMotto extends CardProps {
  motto: string & { readonly mine: true }
}
export const ExtendsWithTheSameName = ({ motto, ...rest }: OwnMotto) => (
  <Card {...rest}>
    <Text>{motto}</Text>
  </Card>
)
type OtherMotto = Omit<CardProps, 'motto'> & { motto: { text: string } }
export const OmitsTheSameName = ({ motto, ...rest }: OtherMotto) => (
  <Card {...rest}>
    <Text>{motto.text}</Text>
  </Card>
)

export class Implements implements CardProps {
  title = 'Build'
}
export const indexed: NonNullable<CardProps['title']> = 'Build'
export const everyTone = (tone: NonNullable<BadgeProps['tone']>): string => tone
export const partial: Partial<CardProps> = {}
export const icons: IconName[] = ['check', 'message-square']

export const PropsOfTheBlock = (props: ComponentProps<typeof Card>) => <Card {...props} />
interface FromTheBlock extends ComponentProps<typeof Card> {
  note: string
}
export const ExtendsTheBlock = ({ note, ...rest }: FromTheBlock) => (
  <Card {...rest}>
    <Text>{note}</Text>
  </Card>
)

export const componentType: ComponentType<CardProps> = Card
export const functionComponent: FC<CardProps> = Card
export const plainFunction: (props: CardProps) => ReactNode = Card
export const ownSignature: typeof Card = props => <Stack>{props.children}</Stack>
export const Either: (props: { title?: string; children?: ReactNode }) => ReactNode =
  Math.random() > 0.5 ? Card : Stack
let Box = Card
Box = Stack
export const assigned = <Box />
export const same = (block: typeof Card | typeof Stack) => block === Card

// React works out one set of props for the two, which it can only do for some pairs, today as well.
// Which ones goes by the order TypeScript has the types in, so it moves a little once something has
// come later, and the last two are the ones of these it stops for.
export const eitherCreated = {
  loadingOrStat: createElement(Math.random() > 0.5 ? Loading : Stat),
  cardOrPanel: createElement(Math.random() > 0.5 ? Card : Panel),
  loadingOrLink: createElement(Math.random() > 0.5 ? Loading : SourceLink),
  buttonOrLoading: createElement(Math.random() > 0.5 ? Button : Loading), // until 3: TS2769
  cardOrToolbar: createElement(Math.random() > 0.5 ? Card : Toolbar), // until 2: TS2769
}

const parts = { Card, Badge, Row } as const
export const fromATable = (
  <parts.Row>
    <parts.Card title="Build" />
    <parts.Badge tone="accent">New</parts.Badge>
  </parts.Row>
)
export const byName: Record<string, typeof Card> = { Card, Stack }
export const created = createElement(Card, { title: 'Build' }, <Text>New</Text>)
export const Remembered = memo(Card)
export const cloned = (card: ReactElement<CardProps>) => cloneElement(card, { title: 'Test' })
export const As = ({ as: Block = Card, ...rest }: { as?: typeof Card } & CardProps) => (
  <Block {...rest} />
)
export const WithAKind = ({ kind, ...rest }: ButtonProps & { kind: 'main' | 'other' }) => (
  <Button {...rest} style={kind === 'main' ? 'primary' : 'plain'} />
)
export const inAList = [Card, Stack, Row].map((Each, at) => (
  // biome-ignore lint/suspicious/noArrayIndexKey: the list never changes
  <Each key={at}>
    <Text>New</Text>
  </Each>
))
