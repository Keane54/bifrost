// Asking for the wrong thing, which is wrong whatever the module is sure of.
import { Badge, Card, ifSupported, Ribbon, Stack } from '@bifrost-modules/module-framework'

const Mine = ({ motto }: { motto?: string }) => <Card title={motto ?? ''} />

// A signature added to Block would hide a mistake from the build, so nobody can reach it.
// next always: TS2694
export type Hidden = import('@bifrost-modules/module-framework').Block<object, 'Card'>
export const misspelt = ifSupported(Card, { moto: 'today' }) // always: TS2561
export const always = ifSupported(Card, { title: 'Build' }) // always: TS2353
export const wrongType = ifSupported(Card, { motto: 3 }) // always: TS2322
export const notATone = ifSupported(Badge, { tone: 'pink' }) // always: TS2322
export const nothingCame = ifSupported(Stack, { motto: 'today' }) // always: TS2353
export const ownComponent = ifSupported(Mine, { motto: 'today' }) // always: TS2353
export const noBlock = ifSupported(Ribbon, { inset: true }) // until 2: TS2345
// next always: TS2322, exact TS2412
export const asAProp = <Card motto={ifSupported(Card, { motto: 'today' })} />
