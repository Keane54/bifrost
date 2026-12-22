// The type tests run in the module's own program, test/tsconfig.types.json, which extends the
// tsconfig the module-facing code is checked with, so they see only what the host gives a module.
// Each line here is a global a module can't reach and has to stay an error, and the name being
// missing is the only error a line can have, as unknown takes any value: if Vitest's types, or a
// change to the program, brought Node's or the DOM's globals in, its directive would be unused and
// fail. host-check's type tests hold the same lines, and N26D's tests the module runtime's own
// table.
import { assertType, test } from 'vitest'

test('noNodeOrDomGlobalReachesTheModuleProgram', () => {
  // process.env.NODE_ENV has a type, as the build replaces it, and nothing else of process does.
  assertType<string | undefined>(process.env.NODE_ENV)
  // @ts-expect-error Node's process
  assertType<unknown>(process.cwd)
  // @ts-expect-error Node's environment
  assertType<unknown>(process.env.HOME)
  // @ts-expect-error Node's Buffer
  assertType<unknown>(Buffer)
  // @ts-expect-error Node's setImmediate
  assertType<unknown>(setImmediate)
  // @ts-expect-error the DOM's document
  assertType<unknown>(document)
  // @ts-expect-error fetch, which Node and the DOM both have, as the host gives a module no network
  assertType<unknown>(fetch)
})
