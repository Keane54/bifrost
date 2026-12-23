// The guides the framework ships, for an author who has only the package: that inspect lists them,
// finds them and prints them whole, that what's written in them from the registry and the specs is
// what tools/tables.ts would write now, and that each name and command a guide gives is a real one.
// It reads the reference the build wrote, so pnpm build has to have run. Vitest runs this file as
// it is: pnpm exec vitest run framework/test/guides.test.ts, from modules/.
import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { describe, onTestFinished, test } from 'vitest'

import { diagnostics } from '../src/build/diagnostics.ts'
import { permissionIds } from '../src/build/manifest.ts'
import { commands, parse } from '../src/commands.ts'
import { readGuides } from '../src/reference/guides.ts'
import { answer } from '../src/reference/inspect.ts'
import { shippedKnowledge } from '../src/reference/knowledge.ts'
import { blocksSection, outOfDate, withTables } from '../tools/tables.ts'

const folder = join(import.meta.dirname, '..', 'guides')
const files = readdirSync(folder).sort()
const guides = readGuides(folder)
const knowledge = shippedKnowledge()

function ask(...args: string[]) {
  const command = parse(['inspect', ...args])
  assert.ok(command?.name === 'inspect' && command.asked.form !== 'project', args.join(' '))
  return answer(command.asked, knowledge, tmpdir())
}

test('everyFileIsAGuide', () => {
  const names = guides.map(({ name }) => `${name}.md`)
  assert.deepEqual(files, names.sort())
  assert.ok(guides.length >= 8)
  // Making a module comes first, as that's where an author starts.
  assert.match(ask('guide').text, /^start +\S/)
  for (const { name } of guides) assert.match(ask('guide').text, new RegExp(`^${name} +\\S`, 'm'))
})

describe.each(guides)('$name', ({ name, title, summary }) => {
  const text = readFileSync(join(folder, `${name}.md`), 'utf8')

  test('itPrintsWholeInATerminal', () => {
    for (const args of [['guide', name], [`guide.${name}`]]) {
      const { outcome, code, fields, text: shown } = ask(...args)
      assert.deepEqual([outcome, code], ['found', 0])
      assert.equal((fields.entry as { id: string }).id, `guide.${name}`)
      assert.equal(fields.text, text)
      assert.ok(shown.startsWith(`# ${title}\n\n`), shown.slice(0, 80))
      for (const line of shown.split('\n')) assert.ok(line.length <= 100, line)
      assert.ok(!/[^\n -~]/.test(shown))
      // Its tables are lined up, and the markers the tool writes between are left out.
      assert.ok(!/^\||<!--/m.test(shown))
      const said = (all: string) => all.replace(/[|\s-]+/g, ' ').replace(/<!.*?>/g, '')
      for (const heading of text.match(/^#+ .*$/gm) ?? []) {
        assert.ok(said(shown).includes(said(heading)), heading)
      }
    }
  })

  test('itIsPlainAsciiAndShort', () => {
    assert.doesNotMatch(text, /[^\n -~]/)
    assert.ok(text.split('\n').length <= 140)
    assert.ok(summary.length <= 120, summary)
  })

  test('everyNameItGivesIsInTheSDK', () => {
    const { entries } = knowledge
    const fields = (type: string) =>
      ((entries[type]?.fields ?? []) as { name: string }[]).map(field => field.name)
    // The guide to older Bifrosts makes a call up to stand in for a later one, and says so.
    const invented = ['bifrost.slack.search']
    // The code blocks go first, as what's left then pairs its backticks up.
    const inline = [...text.replace(/^ *```[\s\S]*?^ *```$/gm, '').matchAll(/`([^`]+)`/g)]
    const names = [
      ...inline.map(([, code = '']) => code),
      ...(text.match(/\bbifrost(?:\.\w+)+/g) ?? []),
      ...(text.match(/\bBF-[A-Z]+-\d+/g) ?? []),
    ]
    for (const each of names) {
      const known = /^(?:use[A-Z]\w+|bifrost(?:\.\w+)+|BF-[A-Z]+-\d+)$/.test(each)
      const optioned = each.replace(/\.withOptions$/, '')
      if (known && !invented.includes(optioned)) assert.equal(ask(optioned).code, 0, each)
      const [, field] = /^run\.(\w+)/.exec(each) ?? []
      if (field !== undefined) assert.ok(fields('type.ModuleRun').includes(field), each)
      // A block, a permission or a refusal.
      if (/^[a-z]+(?:-[a-z]+)+$/.test(each) && !['my-module', 'node-version'].includes(each)) {
        const ids = [`permission.${each}`, `refusal.${each}`]
        assert.ok(
          ids.some(id => entries[id] !== undefined),
          each,
        )
      }
    }
  })

  test('everyCommandItGivesIsReal', () => {
    const [all, inspects] = [
      text.matchAll(/bifrost-module ([^`\n]+)/g),
      text.matchAll(/`(inspect [^`]+)`/g),
    ]
    for (const [, line = ''] of [...all, ...inspects]) {
      const args = line.replace('<planId>', 'a'.repeat(64)).split(' ')
      // A sentence or a package.json can go on after bifrost-module's own name.
      if (!commands.some(({ name }) => name === args[0])) continue
      if (line.includes('"')) continue
      assert.ok(parse(args) !== undefined || parse([...args, '--dry-run']) !== undefined, line)
      const [command, first, second] = args
      if (command !== 'inspect' || first === undefined) continue
      // test/examples.test.ts runs these two in a real module.
      if (['recipe', 'project'].includes(first)) continue
      if (first === 'list') assert.equal(ask('list', second ?? '').code, 0, line)
      else if (!['find', 'guide'].includes(first)) assert.equal(ask(first).code, 0, line)
    }
  })
})

test('aGuideNobodyWroteIsSaidPlainly', () => {
  for (const args of [['guide', 'nothing'], ['guide.nothing']]) {
    const { outcome, code, text } = ask(...args)
    assert.deepEqual([outcome, code], ['no-match', 1])
    assert.match(text, /^There's no guide called nothing\. There are start, /)
  }
})

test('whatSomebodyWantsToDoFindsItsGuide', () => {
  for (const [query, name] of [
    ['release a module', 'releasing'],
    ['how do I test my module', 'testing'],
    ['update the framework', 'releasing'],
    ['upgrade from 1.7.0', 'upgrading'],
    ['what do the build codes mean', 'build'],
    ['getting started', 'start'],
  ] as const) {
    const { matches } = ask('find', ...query.split(' ')).fields as { matches: { id: string }[] }
    const ids = matches.map(({ id }) => id)
    assert.ok(ids.includes(`guide.${name}`), `${query}: ${ids.join(' ')}`)
  }
})

test('aFileThatIsntAGuideIsTheSDKsFault', () => {
  const root = mkdtempSync(join(tmpdir(), 'guides-'))
  onTestFinished(() => rmSync(root, { recursive: true, force: true }))
  mkdirSync(join(root, 'guides'))
  for (const text of ['', 'No title.\n', '# Only a title\n', '# A title\n\n## A heading\n']) {
    writeFileSync(join(root, 'guides', 'bad.md'), text)
    assert.throws(
      () => readGuides(join(root, 'guides')),
      /^GuideError: The guide bad can't be read/,
    )
  }
})

describe('theTables', () => {
  test('areWhatTheToolWouldWrite', () => {
    assert.deepEqual(outOfDate(), [], 'run node modules/framework/tools/tables.ts')
  })

  test('haveEveryCodeAndEveryPermission', () => {
    const rows = (name: string) =>
      [
        ...readFileSync(join(folder, name), 'utf8').matchAll(
          /^\| `?([a-z][a-z-]+|BF-[A-Z]+-\d+)`? \|/gm,
        ),
      ].map(([, first]) => first)
    assert.deepEqual(rows('build.md'), Object.keys(diagnostics))
    assert.deepEqual(rows('permissions.md'), [...permissionIds])
  })

  // The first thing to come later turns the guide's few words on blocks into how to ask for one,
  // and that has to be a guide like the rest on the day.
  test('sayHowToAskForABlockOnceOneIsLater', () => {
    const now = blocksSection({})
    assert.match(now, /every block, prop, choice and icon so far is on every\sBifrost/)
    assert.doesNotMatch(now, /ifSupported|Divider/)

    const guide = readFileSync(join(folder, 'older-bifrosts.md'), 'utf8')
    const page = withTables(guide, { blocks: blocksSection({ later: { Ribbon: 2 } }) })
    assert.match(page, /\.\.\.ifSupported\(Badge, \{ tone/)
    assert.doesNotMatch(page, /so far is on every\sBifrost|[^\n -~]/)
    assert.ok(page.split('\n').length <= 140, `${page.split('\n').length} lines`)
  })

  test('replaceOnlyWhatsBetweenTheirMarkers', () => {
    const page = 'Before.\n\n<!-- codes -->\nold\n<!-- /codes -->\n\nAfter.\n'
    const made = withTables(page, { codes: '| new |' })
    assert.equal(made, 'Before.\n\n<!-- codes -->\n| new |\n<!-- /codes -->\n\nAfter.\n')
    assert.equal(withTables(made, { codes: '| new |' }), made)
    assert.throws(() => withTables('<!-- codes -->\n', { codes: '' }), /codes/)
  })
})
