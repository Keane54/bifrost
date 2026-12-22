// Runs the commands the guides, the two AGENTS.md files and docs/writing-modules.md give, in a
// module made the way pnpm create makes one, so an author who copies one gets what the page says.
// Where a page shows what a command prints, in a text block straight after it, that's compared with
// what it did print. It runs the built command, so pnpm build has to have run. Vitest runs this
// file as it is: pnpm exec vitest run test/examples.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, readdirSync, readFileSync, realpathSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { afterAll, beforeAll, test } from 'vitest'

import { commands } from '../framework/src/commands.ts'
import { moduleFrom } from '../scripts/recipes.ts'

const modules = join(import.meta.dirname, '..')
const guides = join(modules, 'framework', 'guides')
const pages = [
  ...readdirSync(guides).map(name => join('framework', 'guides', name)),
  join('framework', 'AGENTS.md'),
  join('create-module', 'template', 'AGENTS.md'),
  join('..', 'docs', 'writing-modules.md'),
]

// What an author puts in each gap.
const filled: Readonly<Record<string, string>> = {
  '<words>': 'slack messages',
  '<name>': 'useSlack',
  '<capability>@<revision>': 'slack@1',
}
// dev runs until it's stopped, release sends the module to GitHub, and a plan is only made for a
// capability that some Bifrost hasn't got, which there isn't one of yet. Their own tests have them.
const notRun = /^(?:dev|release)\b|<planId>/

interface Example {
  readonly line: string
  // What the page says it prints, when it does.
  readonly prints?: string
}

// The commands in a page's code, with a guide's plain `inspect ...` as one too. A name on its own,
// such as `inspect`, and a script in a package.json aren't.
function examplesIn(text: string): Example[] {
  const found: Example[] = []
  const fence = /^ *```(\w*)\n([\s\S]*?)^ *```$(?:\n\n^ *```text\n([\s\S]*?)^ *```$)?/gm
  for (const [, language, code = '', prints] of text.matchAll(fence)) {
    if (language !== 'sh') continue
    const lines = [...code.matchAll(/^ *pnpm exec bifrost-module (.+)$/gm)].map(([, line]) => line)
    lines.forEach((line = '', index) => {
      const last = index === lines.length - 1 && prints !== undefined
      found.push(last ? { line, prints } : { line })
    })
  }
  const inline = text.replace(/^ *```[\s\S]*?^ *```$/gm, '').matchAll(/`([^`]+)`/g)
  for (const [, code = ''] of inline) {
    const flat = code.replace(/\s+/g, ' ')
    const [, line] = /^(?:pnpm exec )?bifrost-module (.+)$|^(?=inspect )/.exec(flat) ?? []
    const given = line ?? (flat.startsWith('inspect ') ? flat : undefined)
    if (given !== undefined) found.push({ line: given })
  }
  return found.filter(({ line }) => commands.some(({ name }) => name === line.split(' ')[0]))
}

let temp = ''
let root = ''
beforeAll(async () => {
  temp = realpathSync(mkdtempSync(join(tmpdir(), 'module-examples-')))
  const recipe = join(modules, 'framework', 'recipes', 'slack-reader')
  root = await moduleFrom(recipe, join(temp, 'my-module'))
})
afterAll(() => rmSync(temp, { recursive: true, force: true }))

const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !/^vitest/i.test(key)))
function run(line: string) {
  const args = Object.entries(filled)
    .reduce((text, [gap, words]) => text.replace(gap, words), line)
    .split(' ')
  const cli = join(modules, 'framework', 'lib', 'cli.js')
  return spawnSync(process.execPath, [cli, ...args], {
    cwd: root,
    encoding: 'utf8',
    env,
    timeout: 60_000,
  })
}

const given = pages.flatMap(page => {
  const examples = examplesIn(readFileSync(join(modules, page), 'utf8'))
  const once = [...new Map(examples.map(each => [each.line, each])).values()]
  const runs = once.filter(({ line }) => !notRun.test(line))
  return runs.length === 0 ? [] : [{ page, runs }]
})

test.each(given)('everyCommandWorksIn $page', ({ runs }) => {
  for (const { line, prints } of runs) {
    const { status, stdout, stderr } = run(line)
    assert.equal(status, 0, `${line}\n${stdout}${stderr}`)
    if (prints !== undefined) assert.equal(stdout, prints, line)
  }
})

test('aPagesCommandsAreAllFound', () => {
  const page = [
    'Run `pnpm exec bifrost-module inspect find',
    '<words>`, or `inspect useSlack`, never plain `inspect` or `bifrost-module dev`.',
    '',
    '```sh',
    'pnpm test',
    'pnpm exec bifrost-module build',
    'pnpm exec bifrost-module fix --require slack@1 --dry-run',
    '```',
    '',
    '```text',
    'Said.',
    '```',
    '',
  ].join('\n')
  assert.deepEqual(examplesIn(page), [
    { line: 'build' },
    { line: 'fix --require slack@1 --dry-run', prints: 'Said.\n' },
    { line: 'inspect find <words>' },
    { line: 'inspect useSlack' },
    { line: 'dev' },
  ])
  const all = pages.flatMap(each => examplesIn(readFileSync(join(modules, each), 'utf8')))
  assert.ok(all.length >= 25, `${all.length} commands`)
  assert.ok(all.some(({ prints }) => prints !== undefined))
})
