// Type tests of the calls on bifrost, against the catalogue the generator writes beside the client,
// which tsc checks in the module's own program rather than Node runs. A call the framework
// baseline has is a plain function, and one that came after it is optional, so a module tests for
// it before calling it. Every real call is in the baseline today, so the calls that came later are
// the protocol fixture's notes, made against a baseline with notes at 1, where notes.list came at
// notes 2. Every line marked to expect an error has to fail the check, or the test it's in fails.
import { assertType, expectTypeOf, test } from 'vitest'

import type { catalogue } from '../src/client/generated/catalogue.ts'
import type { Json, Session, Usage } from '../src/index.ts'
import { bifrost, useCall } from '../src/index.ts'
import type { Note } from './fixtures/generated/notes.ts'
import { notesCalls } from './fixtures/generated/notes.ts'

declare const call: <T>(name: string, args?: Record<string, Json | undefined>) => Promise<T>
const notes = notesCalls(call, { has: () => true })

// Every revision from 0 to N, so a revision is at or below N when it's one of them.
type UpTo<N extends number, Counted extends number[] = []> = Counted['length'] extends N
  ? Counted[number] | N
  : UpTo<N, [...Counted, Counted['length']]>

// Whether K is optional on T, which it is when {} fits Pick<T, K>.
// biome-ignore lint/complexity/noBannedTypes: {} is the usual way to tell an optional key
type IsOptional<T, K extends keyof T> = {} extends Pick<T, K> ? true : false

// Whether the member at a path such as 'slack.history' is optional on T, or 'missing'.
type OptionalAt<T, Path extends string> = Path extends `${infer Head}.${infer Rest}`
  ? Head extends keyof T
    ? OptionalAt<NonNullable<T[Head]>, Rest>
    : 'missing'
  : Path extends keyof T
    ? IsOptional<T, Path>
    : 'missing'

// The keys of an object type that are optional.
type OptionalKeys<T> = { [K in keyof T]-?: IsOptional<T, K> extends true ? K : never }[keyof T]

test('aCallIsDirectAtOrBelowTheBaselineAndOptionalPastIt', () => {
  type Calls = (typeof catalogue)['calls']
  type Baseline = (typeof catalogue)['baselines']['1']
  // A call is optional when the revision that brought it is past the baseline's revision of its
  // capability, as the catalogue has them both.
  type Past<P extends keyof Calls> =
    Calls[P]['since'] extends UpTo<Baseline[Calls[P]['capability']]> ? false : true
  // Each path whose member on bifrost isn't as the catalogue says, or isn't there at all.
  type Wrong = {
    [P in keyof Calls]: P extends `bifrost.${infer Path}`
      ? OptionalAt<typeof bifrost, Path> extends Past<P>
        ? never
        : P
      : P
  }[keyof Calls]
  expectTypeOf<Wrong>().toBeNever()
  // bifrost.host isn't a call, and it's always there.
  expectTypeOf<OptionalKeys<(typeof bifrost)['host']>>().toBeNever()
})

test('aGuaranteedCallIsCallableStraightAwayAndALaterOneOnlyOnceChecked', () => {
  expectTypeOf(bifrost.slack.history('C0123ABCD', { limit: 5 })).resolves.toHaveProperty('messages')
  expectTypeOf(notes.write('A title')).toEqualTypeOf<Promise<void>>()
  expectTypeOf<undefined>().toExtend<typeof notes.list>()
  // @ts-expect-error notes.list may not be there, so it can't be called as it is.
  void notes.list()
  // A guard lets it through, and the fallback makes no call.
  const list = notes.list
  const listed = list ? list({ limit: 5 }) : Promise.resolve([])
  expectTypeOf(listed).toEqualTypeOf<Promise<Note[]>>()
})

// useCall takes a call that's there on every Bifrost, one that may not be, and one with its args
// given once a constant has checked it, and the value keeps the call's own type.
test('useCallTakesACallWhetherOrNotItMayBeAbsent', () => {
  expectTypeOf(useCall(bifrost.sessions).value).toEqualTypeOf<Session[] | null>()
  expectTypeOf(useCall(bifrost.usage, { every: 60_000 }).value).toEqualTypeOf<Usage | null>()
  expectTypeOf(useCall(notes.list).value).toEqualTypeOf<Note[] | null>()
  const list = notes.list
  expectTypeOf(useCall(list && (() => list({ limit: 5 }))).value).toEqualTypeOf<Note[] | null>()
  // @ts-expect-error A call that may not be there has to be checked before it's made.
  useCall(() => notes.list({ limit: 5 }))
  // @ts-expect-error A call that needs args goes in a function that gives them.
  useCall(bifrost.slack.history)
  expectTypeOf(useCall(bifrost.usage, { deps: ['a', 1] as const })).toHaveProperty('reload')
  // @ts-expect-error deps is a list, even of one.
  useCall(bifrost.sessions, { deps: 'channel' })
  // @ts-expect-error every is a number of milliseconds.
  useCall(bifrost.sessions, { every: '1m' })
})

// undefined is a call this Bifrost hasn't got, and null is nothing to ask yet, which a && gives
// with whatever's missing in front, so an empty string and false stand for it too.
test('useCallTakesNothingToAskYet', () => {
  type Page = Awaited<ReturnType<typeof bifrost.slack.thread>>
  const channel = 'C0123ABCD' as string | null
  const ready = true as boolean
  expectTypeOf(useCall<Page>(null).value).toEqualTypeOf<Page | null>()
  expectTypeOf(useCall<Page>(undefined).value).toEqualTypeOf<Page | null>()
  expectTypeOf(
    useCall(channel && (() => bifrost.slack.thread(channel, '1')), { deps: [channel] }).value,
  ).toEqualTypeOf<Page | null>()
  expectTypeOf(useCall(ready && bifrost.sessions).value).toEqualTypeOf<Session[] | null>()
  const list = notes.list
  expectTypeOf(
    useCall(channel && list && (() => list({ limit: 5 })), { deps: [channel] }).value,
  ).toEqualTypeOf<Note[] | null>()
  // @ts-expect-error It asks through a function, so it can't be handed what to ask with.
  useCall('C0123ABCD')
  // @ts-expect-error A promise is a call that's been made already.
  useCall(bifrost.sessions())
})

test('onlyTheCallThatCamePastTheBaselineIsOptional', () => {
  // The fixture's catalogue has notes.write and notes.tidy at notes 1 and notes.list at notes 2,
  // against a baseline with notes at 1.
  expectTypeOf<OptionalKeys<typeof notes>>().toEqualTypeOf<'list'>()
})

test('hostRevisionTakesOnlyACapabilityThisSdkKnows', () => {
  // A host may not have the capability at all, so the revision may be undefined.
  expectTypeOf(bifrost.host.revision('bifrost-data')).toEqualTypeOf<number | undefined>()
  // @ts-expect-error github isn't a capability this SDK knows.
  bifrost.host.revision('github')
  // @ts-expect-error A host may not have the capability at all.
  assertType<number>(bifrost.host.revision('slack'))
  // @ts-expect-error bifrost.host has no arg check, as withOptions is that.
  bifrost.host.supports('slack.history', 'limit')
  // It takes exactly the capabilities the catalogue has, so none is missing from it.
  type Capability = keyof (typeof catalogue)['capabilities']
  expectTypeOf(bifrost.host.revision).parameter(0).toEqualTypeOf<Capability>()
})
