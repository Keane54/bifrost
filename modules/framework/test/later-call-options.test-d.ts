// Type tests of an optional whole operation that later gains an option, which tsc checks in the
// module's own program with exactOptionalPropertyTypes off (framework:types) and on
// (framework:types-exact). In the protocol fixture's next step (fixtures/generated/notes-later.ts,
// the generator's later-client-notes.ts.golden) notes.list came with notes 2, above the framework
// baseline's notes 1, so a module can't count on the call at all, and its after option came with
// notes 3. The call needs its own guard before anything else, after needs withOptions even once
// the call is there, and optional chaining asks for both at once. Every line marked to expect an
// error has to fail the check, or the test it's in fails.
import { assertType, expectTypeOf, test } from 'vitest'

import type { Json } from './fixtures/calls.ts'
import type { Note } from './fixtures/generated/notes-later.ts'
import { notesCalls } from './fixtures/generated/notes-later.ts'

declare const call: <T>(name: string, args?: Record<string, Json | undefined>) => Promise<T>
declare const support: {
  readonly has: (wire: string) => boolean
  readonly hasArg: (wire: string, arg: string) => boolean
}
const notes = notesCalls(call, support)

declare const after: string

test('theCallItselfMayBeMissing', () => {
  expectTypeOf(notes).toHaveProperty('list')
  // @ts-expect-error notes.list may not be there, so it can't be called unguarded.
  void notes.list({ limit: 5 })
  // @ts-expect-error Nor can its withOptions be asked for unguarded.
  void notes.list.withOptions('after')
})

test('theOptionNeedsWithOptionsOnceTheCallIsThere', () => {
  const list = notes.list
  if (list === undefined) return
  assertType<Promise<Note[]>>(list({ limit: 5 }))
  // @ts-expect-error after came after the call, so only withOptions('after') takes it.
  void list({ after })
})

test('optionalChainingAsksForTheCallAndTheOptionAtOnce', () => {
  const listing = notes.list?.withOptions('after')
  // @ts-expect-error The call or the option may be missing, so listing may be undefined.
  void listing({ after })
  if (listing === undefined) return
  assertType<Promise<Note[]>>(listing({ after, limit: 5 }))
})

test('anOptionTheCallNeverHadIsRefused', () => {
  // @ts-expect-error notes.list has no option called before.
  void notes.list?.withOptions('before')
})
