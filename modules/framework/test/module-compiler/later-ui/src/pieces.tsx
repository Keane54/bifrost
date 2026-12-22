// What an author draws with something an older Bifrost may not have, each with something else to
// draw there, in the shapes the guide gives: a later block tested for, and a later prop, handler,
// choice, icon or children asked for with ifSupported.
import {
  Badge,
  Button,
  Card,
  type CardProps,
  ifSupported,
  Loading,
  Ribbon,
  Row,
  SourceLink,
  Stack,
  Text,
  Toolbar,
} from '@bifrost-modules/module-framework'

export interface Build {
  readonly name: string
  readonly when: string
  readonly state: 'running' | 'passed'
}

const looks = {
  running: { tone: 'festive', icon: 'kite' },
  passed: { tone: 'success', icon: 'check' },
} as const

// Draws the time some other way where a Card has no motto.
export function Summary({ when }: { when: string }) {
  const motto = ifSupported(Card, { motto: when })
  return (
    <Card title="Build" {...motto}>
      {motto ? null : <Text tone="dim">{when}</Text>}
    </Card>
  )
}

// A later prop of a block that's later itself.
export const Between = () =>
  Ribbon ? <Ribbon width={2} {...ifSupported(Ribbon, { inset: true })} /> : <Text>...</Text>

// A tone and an icon that come from data, each after the one to fall back on.
export const State = ({ state }: { state: Build['state'] }) => (
  <Row>
    <Badge tone="accent" {...ifSupported(Badge, { tone: looks[state].tone })}>
      {state}
    </Badge>
    <Button icon="activity" {...ifSupported(Button, { icon: looks[state].icon })} label="Run" />
  </Row>
)

// In a map, with a handler that knows what it's given. The two came together, so a Bifrost has
// both or neither.
export const Builds = ({ builds, fold }: { builds: Build[]; fold: (state: string) => void }) => (
  <Stack>
    {builds.map(({ name, when }) => (
      <Card
        key={name}
        title={name}
        {...ifSupported(Card, { motto: when, onFold: state => fold(state.toUpperCase()) })}
      />
    ))}
  </Stack>
)

// A component of the author's own with a prop of the same name, which it may not be given.
export const Section = ({ motto, ...rest }: CardProps & { motto?: string }) => (
  <Card {...rest} {...ifSupported(Card, { motto })} />
)

export const Others = () => (
  <Stack>
    <Toolbar {...ifSupported(Toolbar, { motto: 'Tools' })}>
      <Text>Tools</Text>
    </Toolbar>
    <Loading label="Reading" {...ifSupported(Loading, { children: 'Nearly there' })} />
    <SourceLink
      label="Notes"
      href="https://example.com/notes"
      {...ifSupported(SourceLink, { aside: 'New' })}
    />
  </Stack>
)
