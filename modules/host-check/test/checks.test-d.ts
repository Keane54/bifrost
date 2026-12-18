// Type tests of what checks.ts lets app.tsx and the tests pass in, which Vitest checks with tsc
// rather than runs. Every probe start takes is optional, so app.tsx passes none and the host's
// own globals are used, and a stand-in has to have the shape of what it stands in for.
import { assertType, expectTypeOf, test } from 'vitest'
import type { Call, Environment, OnSignal, Probes } from '../src/checks.ts'
import { logCallChecks, logEnvironment, logImportCheck, start } from '../src/checks.ts'

test('startTakesARenderAndProbesThatAreAllOptional', () => {
  expectTypeOf(start).parameters.toEqualTypeOf<[render: () => void, probes?: Probes]>()
  expectTypeOf(start).returns.toBeVoid()
  assertType<Probes>({})
  expectTypeOf<Probes>().toEqualTypeOf<{
    readonly load?: (specifier: string) => Promise<unknown>
    readonly call?: Call
    readonly environment?: Environment
  }>()
})

test('eachCheckFallsBackToTheHostWhenGivenNothing', () => {
  expectTypeOf(logImportCheck).toBeCallableWith()
  expectTypeOf(logCallChecks).toBeCallableWith()
  expectTypeOf(logEnvironment).toBeCallableWith()
  expectTypeOf(logCallChecks).returns.toEqualTypeOf<Promise<void>>()
})

test('aStandInHasTheShapeOfWhatItStandsInFor', () => {
  expectTypeOf<Call>().toEqualTypeOf<
    (name: string, args: Record<string, unknown>) => Promise<unknown>
  >()
  expectTypeOf<OnSignal>().toEqualTypeOf<(name: string, value: unknown) => void>()
  expectTypeOf<Environment>().toEqualTypeOf<{
    readonly locale: string
    readonly timeZone: string
    readonly inventory?: unknown
  }>()
  // @ts-expect-error A call answers with a promise, never straight away.
  assertType<Call>(() => 'answer')
  // @ts-expect-error The environment needs its time zone as well as its locale.
  assertType<Environment>({ locale: 'en-GB' })
  // @ts-expect-error A loader is handed the specifier to import.
  start(() => {}, { load: (specifier: number) => Promise.resolve(specifier) })
})
