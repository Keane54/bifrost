// The type tests run in the module's own program, test/tsconfig.types.json, which extends the
// tsconfig src is checked with, so they see only what the host gives a module. Each line here is
// a global a module can't reach and has to stay an error: if Vitest's types, or a change to the
// program, brought Node's or the DOM's globals in, its directive would be unused and fail.
import { expectTypeOf, test } from 'vitest'

test('noNodeOrDomGlobalReachesTheModuleProgram', () => {
  // @ts-expect-error Node's process
  expectTypeOf(process).toBeObject()
  // @ts-expect-error Node's Buffer
  expectTypeOf(Buffer).toBeFunction()
  // @ts-expect-error Node's setImmediate
  expectTypeOf(setImmediate).toBeFunction()
  // @ts-expect-error the DOM's document
  expectTypeOf(document).toBeObject()
  // @ts-expect-error fetch, which Node and the DOM both have
  expectTypeOf(fetch).toBeFunction()
})
