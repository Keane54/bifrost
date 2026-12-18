// The type tests run in the module's own program, test/tsconfig.types.json, which extends the
// tsconfig src is checked with, so they see only what the host gives a module. Each line here is
// a global a module can't reach and has to stay an error, and the name being missing is the only
// error a line can have, as unknown takes any value: if Vitest's types, or a change to the
// program, brought Node's or the DOM's globals in, its directive would be unused and fail.
import { assertType, test } from 'vitest'

test('noNodeOrDomGlobalReachesTheModuleProgram', () => {
  // @ts-expect-error Node's process
  assertType<unknown>(process)
  // @ts-expect-error Node's Buffer
  assertType<unknown>(Buffer)
  // @ts-expect-error Node's setImmediate
  assertType<unknown>(setImmediate)
  // @ts-expect-error the DOM's document
  assertType<unknown>(document)
  // @ts-expect-error fetch, which Node and the DOM both have
  assertType<unknown>(fetch)
})
