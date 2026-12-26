// The two AGENTS.md files, for whoever writes a module with an agent's help: the SDK's, which ships
// with the framework, and the module's own, which the scaffold writes once. Each command, name and
// refusal they give is held to the real one, and the lifetime rule is in the same words here, in
// the guide and in inspect. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/agents.test.ts, from modules/.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import { describe, test } from 'vitest'

import { commands, parse } from '../src/commands.ts'
import { lifetime } from '../src/reference/boundaries.ts'
import { answer } from '../src/reference/inspect.ts'
import { shippedKnowledge } from '../src/reference/knowledge.ts'
import { runModule } from '../src/testing/index.ts'

const repo = join(import.meta.dirname, '..', '..', '..')
const read = (path: string) => readFileSync(join(repo, path), 'utf8')
const flat = (text: string) => text.replaceAll('**', '').replace(/\s+/g, ' ')

const sdk = 'modules/framework/AGENTS.md'
const own = 'modules/create-module/template/AGENTS.md'
const files = [sdk, own]
// The scripts the scaffold gives a module, and pnpm's own.
const scripts = ['build', 'dev', 'test', 'typecheck', 'lint', 'format', 'install', 'exec']

const codeIn = (path: string) => [...read(path).matchAll(/`([^`]+)`/g)].map(([, code = '']) => code)

describe.each(files)('%s', path => {
  test('everyCommandItGivesIsReal', () => {
    let given = 0
    for (const code of codeIn(path)) {
      const [, script] = /^pnpm (\S+)/.exec(code) ?? []
      if (script !== undefined) assert.ok(scripts.includes(script), code)
      const [, line] = /^(?:pnpm exec )?bifrost-module (.+)$/.exec(code) ?? []
      if (line === undefined) continue
      given += 1
      const args = line
        .replace('<capability>@<revision>', 'slack@1')
        .replace('<planId>', 'a'.repeat(64))
        .replace(/<(\w+)>/g, '$1')
        .split(' ')
      assert.ok(parse(args) !== undefined, code)
    }
    assert.ok(given >= 3, `${given} commands`)
  })

  test('everyNameItGivesIsInTheSDK', () => {
    const { entries } = shippedKnowledge()
    const run = entries['type.ModuleRun']?.fields as readonly { name: string }[]
    for (const code of codeIn(path)) {
      const [, field] = /^run\.(\w+)/.exec(code) ?? []
      if (field !== undefined)
        assert.ok(
          run.some(({ name }) => name === field),
          code,
        )
      if (/^use[A-Z]\w+$/.test(code)) assert.ok(entries[code] !== undefined, code)
      if (/^(?:llm|slack|open)-[a-z-]+$/.test(code)) {
        const known = [`permission.${code}`, `refusal.${code}`]
        assert.ok(
          known.some(id => entries[id] !== undefined),
          code,
        )
      }
    }
  })

  test('itFitsOnAPage', () => {
    assert.ok(read(path).split('\n').length <= (path === sdk ? 90 : 40))
  })
})

test('claudeReadsTheSameFile', () => {
  assert.equal(read('modules/create-module/template/CLAUDE.md'), '@AGENTS.md\n')
})

test('theModulesFilePointsAtTheSDKs', () => {
  assert.ok(codeIn(own).includes('node_modules/@bifrost-modules/module-framework/AGENTS.md'))
  assert.ok(codeIn(own).includes('pnpm install'))
})

// An agent that reads one of them and looks the rule up in another shouldn't have to work out
// whether they mean the same thing.
test('theLifetimeRuleIsInTheSameWordsEverywhere', () => {
  const { rule, detail } = lifetime
  assert.ok(flat(read('modules/framework/guides/panels.md')).includes(`${rule} ${detail}`))
  assert.ok(flat(read(sdk)).includes(`${rule} ${detail}`))
  assert.ok(flat(read(own)).includes(rule))
  const asked = { form: 'entry', name: 'background', full: false } as const
  const card = answer(asked, shippedKnowledge(), import.meta.dirname).text
  assert.ok(flat(card).startsWith(`${rule} ${detail}`), card)
  const manifest = {
    id: 'demo',
    name: 'Demo',
    version: '1.0.0',
    framework: 1,
    panels: [{ id: 'main', title: 'Demo', icon: 'list' }],
    permissions: [],
  }
  assert.throws(
    () => runModule('', { manifest, openPanels: [] }),
    (error: Error) => error.message.includes(rule),
  )
})

test('theSDKsFileNamesEveryCommandAnAgentNeeds', () => {
  const text = read(sdk)
  // dev is there to say it's for the person, and release to say it's never the agent's.
  for (const { name } of commands) assert.ok(text.includes(name), name)
})
