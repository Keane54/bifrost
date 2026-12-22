// What an author forgets to ask about. Each line says the revision of ui the module has to be sure
// of for it to be right, and what tsc says of it until then.
import {
  Badge,
  Button,
  Card,
  type IconName,
  Loading,
  Ribbon,
  SourceLink,
} from '@bifrost-modules/module-framework'
import { createElement } from 'react'

const looks = { running: { tone: 'festive' }, passed: { tone: 'success' } } as const
declare const state: keyof typeof looks
const props = { title: 'Build', motto: 'today' }

export const prop = <Card title="Build" motto="today" /> // until 2: TS2322
export const handler = <Card onFold={state => void state.length} /> // until 2: TS2322
export const spread = <Card {...props} /> // until 2: TS2322
export const created = createElement(Card, { motto: 'today' }) // until 2: TS2769
export const block = <Ribbon /> // until 2: TS2604
export const laterStill = Ribbon ? <Ribbon inset /> : null // until 3: TS2322
export const tone = <Badge tone="festive">New</Badge> // until 3: TS2322
export const toneFromData = <Badge tone={looks[state].tone}>New</Badge> // until 3: TS2322
export const icon = <Button icon="kite" label="Fly" /> // until 3: TS2322
export const named: IconName = 'kite' // until 3: TS2322
export const children = <Loading>Nearly there</Loading> // until 3: TS2747
export const eitherOr = <SourceLink label="a" href="b" aside="c" /> // until 2: TS2322
// next until 2: TS2604
export const inACallback = Ribbon ? ['a'].map(each => <Ribbon key={each} />) : null
export const wrongType = <Card motto={3} /> // always: TS2322
export const misspelt = <Card moto="today" /> // always: TS2322
export const notATone = <Badge tone="pink">New</Badge> // always: TS2322
