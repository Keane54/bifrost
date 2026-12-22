// BF-CAP-008, the refusal of a lower-case JSX tag in the module's own code. React's types take
// <div> as they would in a web page, and Bifrost, which only draws the SDK's blocks, refuses it
// once it's drawn, so nothing else says so before a user sees it. The modules are linked to this
// framework, so the types are the ones an author's module has. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/jsx-tags.test.ts, from modules/.
import assert from 'node:assert/strict'

import { onTestFinished, test } from 'vitest'

import type { ModuleDiagnostic } from '../src/build/compiler/index.ts'
import { frameworkSdk } from '../src/build/compiler/index.ts'
import { buildModule } from '../src/build/index.ts'
import { formatText, machineReport } from '../src/format.ts'
import { answer } from '../src/reference/inspect.ts'
import { shippedKnowledge } from '../src/reference/knowledge.ts'
import { checked, linkedModule } from './linked-module.ts'
import { see } from './temp-module.ts'

const t = { onTestFinished }
const imports = `import { Panels, render, Stack, Text } from '${frameworkSdk.specifier}'\n`

// A panel that draws the JSX given, on line 3.
const panel = (drawn: string, before = '') =>
  `${imports}${before}\n` +
  `const Main = () => ${drawn}\n` +
  'render(<Panels panels={{ main: () => <Stack><Text>Hi</Text><Main /></Stack> }} />)\n'

const linked = (code: string, others: Readonly<Record<string, string>> = {}) =>
  linkedModule(t, { permissions: [], files: { 'src/module.tsx': code, ...others } })
const placed = (diagnostics: readonly ModuleDiagnostic[]) =>
  diagnostics.map(each => {
    const what = each.code === 'BF-CAP-008' ? each.tag : 'message' in each ? each.message : ''
    return `${each.file}:${each.line}:${each.column} ${each.code} ${what}`
  })
const found = async (code: string, others: Readonly<Record<string, string>> = {}) =>
  placed(await checked(linked(code, others)))

const remedy = "Use the SDK's blocks, such as Stack to lay things out and Text for words."

test('aLowerCaseTagStopsTheBuildAndNamesTheBlocks', async () => {
  const root = linked(panel('<div>Hello</div>'))
  const error = await buildModule({ root }).then(
    () => assert.fail('the build went ahead'),
    (thrown: unknown) => thrown as Error & { diagnostics: readonly ModuleDiagnostic[] },
  )
  assert.equal(error.name, 'CheckError', error.message)
  const { diagnostics } = error
  const message = "Bifrost can't draw <div>, as it isn't one of the SDK's blocks."
  const place = { file: 'src/module.tsx', line: 3, column: 21 }
  assert.deepEqual(diagnostics, [
    { code: 'BF-CAP-008', category: 'error', ...place, message, tag: 'div' },
  ])
  assert.equal(
    formatText({ diagnostics }),
    `src/module.tsx:3:21 - BF-CAP-008: ${message}\n  ${remedy}\n${see('BF-CAP-008')}`,
  )
  const [machine] = machineReport({ diagnostics }).diagnostics
  assert.equal(machine?.blocks, true)
  assert.deepEqual(machine?.remedies, [remedy])
  const asked = { form: 'entry', name: 'BF-CAP-008', full: true } as const
  const told = JSON.stringify(answer(asked, shippedKnowledge(), root))
  assert.match(told, /Stack/)
  assert.match(told, /capital letter/)
})

test.each([
  ['one that closes itself', '<br />', ['3:21 BF-CAP-008 br']],
  ['one the types have never heard of', '<stack>Hi</stack>', ['3:21 BF-CAP-008 stack']],
  ['a hyphen in it', '<My-card />', ['3:21 BF-CAP-008 My-card']],
  ['a namespace', '<svg:rect />', ['3:21 BF-CAP-008 svg:rect']],
  ['inside a block', '<Stack><span>Hi</span></Stack>', ['3:28 BF-CAP-008 span']],
  ['one inside another', '<p><b>Hi</b></p>', ['3:21 BF-CAP-008 p', '3:24 BF-CAP-008 b']],
])('%s is refused once for each', async (_, drawn, at) => {
  assert.deepEqual(
    await found(panel(drawn)),
    at.map(each => `src/module.tsx:${each}`),
  )
})

// JSX goes by the tag's first letter, so this draws an element called card and not the component.
test('aComponentWithALowerCaseNameIsRefusedWhereItsDrawn', async () => {
  const code = panel('<card />', 'const card = () => <Text>Hi</Text>')
  assert.deepEqual(await found(code), ['src/module.tsx:3:21 BF-CAP-008 card'])
})

test('anotherErrorAtTheTagStays', async () => {
  const [tag, other] = await found(panel('<div wrong={1}>Hi</div>'))
  assert.equal(tag, 'src/module.tsx:3:21 BF-CAP-008 div')
  assert.match(other ?? '', /^src\/module\.tsx:3:25 TS2322 /)
})

test.each([
  ['the blocks and components', '<Stack><Text>Hi</Text></Stack>', ''],
  ['a component on an object', '<parts.card />', 'const parts = { card: () => <Text>Hi</Text> }'],
  ['a fragment', '<><Text>Hi</Text></>', ''],
  [
    'a generic, a comparison and words',
    "<Text>{same<string>('<div>') < 'a' ? 'a<b' : 'b'}</Text>",
    'const same = <value,>(each: value) => each // <div>',
  ],
])('%s are fine', async (_, drawn, before) => {
  assert.deepEqual(await found(panel(drawn, before)), [])
})

test('aFileTheModuleNeverRunsIsLeftAlone', async () => {
  const page = 'export const page = <div>Hi</div>\nexport type Page = typeof page\n'
  const code = panel('<Text>Hi</Text>', "import type { Page } from './page.tsx'\ntype _ = Page")
  assert.deepEqual(await found(code, { 'src/page.tsx': page, 'src/other.tsx': page }), [])
})

test('aFileThatGivesJsxToSomethingElseIsLeftAlone', async () => {
  const mail =
    '/** @jsx element */\nconst element = (...all: unknown[]): any => String(all[0])\n' +
    'declare namespace element {\n  namespace JSX {\n' +
    '    interface IntrinsicElements { [name: string]: object }\n  }\n}\n' +
    'export const mail: string = <div />\n'
  const code = panel('<Text>{mail}</Text>', "import { mail } from './mail.tsx'")
  const all = await found(code, { 'src/mail.tsx': mail })
  assert.deepEqual(
    all.filter(each => each.includes('BF-CAP')),
    [],
  )
})
