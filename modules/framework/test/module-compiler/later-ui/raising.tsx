// What an author who raises the minimum hears about: source that listed everything a block had, or
// had another use for a name it has now. None of it says a word until then, apart from the last.
// today.ts has the lists, which the tests write from the real blocks (later-ui.ts).
import {
  Badge,
  type BadgeProps,
  type Card,
  type CardProps,
  type IconName,
} from '@bifrost-modules/module-framework'
import type { ComponentProps } from 'react'

import { cardProps, colours } from './today'

interface Own {
  readonly text: string
}
type Tone = NonNullable<BadgeProps['tone']>

// next from 2: TS2739
export const everyProp: Record<keyof CardProps, true> = cardProps
// next from 2: TS2430
export interface OwnMotto extends CardProps {
  motto: Own
}
export class OwnFold implements CardProps {
  title = 'Build'
  onFold = 3 // from 2: TS2416
}
export const everyTone: Record<Tone, string> = colours // from 3: TS2741
export const isTone = (tone: Tone): tone is keyof typeof colours => tone in colours
export const notAnIcon: Exclude<'kite', IconName> = 'kite' // from 3: TS2322
export const shown = <Badge tone="accent">New</Badge>

// Card itself refuses a motto by name, so its own props have one, where CardProps hasn't.
// next always: TS2430
export interface OfTheBlock extends ComponentProps<typeof Card> {
  motto: Own
}
