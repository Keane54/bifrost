// From an idea to a working module, with nothing but the two packed packages, in a folder outside
// the repo and with the network closed: a new module, inspect to find what reads Slack, a panel
// that uses it once the permission's declared, and then the Slack reader and the monitor as inspect
// prints them. It's the path an author or an agent takes, so everything it knows comes from a
// command it ran in the module.
import assert from 'node:assert/strict'
import { cpSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

import { afterAll, beforeAll, describe, inject, test } from 'vitest'

import {
  environment,
  holdsNoTools,
  makeRoot,
  removeRoot,
  run,
  scaffoldFrom,
  tarballs,
} from './packed-module.ts'

const workspace = join(import.meta.dirname, '..', '..')

describe('aNewModuleFromThePackedPackages', () => {
  let root = ''
  let folder = ''
  let env: NodeJS.ProcessEnv = {}
  const inspect = (...args: string[]) =>
    run('pnpm', ['exec', 'bifrost-module', 'inspect', ...args], folder, env)
  const write = (file: string, text: string) => writeFileSync(join(folder, file), text)

  beforeAll(async () => {
    root = makeRoot()
    env = environment(root)
    folder = join(root, 'my-module')
    await scaffoldFrom(tarballs(inject('packed')), root, folder, env)
    await run('pnpm', ['install', '--offline'], folder, env)
  }, 120_000)
  afterAll(() => removeRoot(root))

  test('inspectLeadsFromTheIdeaToTheHookAndItsPermission', async () => {
    const found = await inspect('find', 'slack', 'messages')
    assert.match(found, /^useSlack +hook /m)
    assert.match(found, /^bifrost\.slack\.history +call /m)
    const hook = await inspect('useSlack')
    assert.match(hook, /^Calls +bifrost\.slack\.history$/m)
    assert.match(hook, /^ +Add slack-read to bifrost-module\.json\.$/m)
    assert.match(await inspect('permission.slack-read'), /^Unlocks .*bifrost\.slack\.history/m)
  })

  test('theStarterShowsSlackMessagesOnceItHasThePermission', {
    timeout: 60_000,
  }, async () => {
    const recipe = JSON.parse(await inspect('recipe', 'slack-reader', 'bifrost-module.json'))
    write('sample-data.json', await inspect('recipe', 'slack-reader', 'sample-data.json'))
    write(
      'src/module.tsx',
      [
        "import { Panels, render, Stack, Text, useSlack } from '@bifrost-modules/module-framework'",
        '',
        'function Messages() {',
        "  const { page, error } = useSlack('C0GENERAL1', { limit: 10 })",
        '  if (error) return <Text>{error.code}</Text>',
        '  return (',
        '    <Stack>',
        '      {page?.messages.map(message => (',
        '        <Text key={message.ts}>{message.text}</Text>',
        '      ))}',
        '    </Stack>',
        '  )',
        '}',
        '',
        'render(<Panels panels={{ main: () => <Messages /> }} />)',
        '',
      ].join('\n'),
    )
    // The starter's own set-up, then one test that the panel shows the words given.
    const starter = readFileSync(join(folder, 'test/module.test.ts'), 'utf8')
    const setUp = starter.slice(0, starter.indexOf('\ntest('))
    const shows = async (words: string) => {
      write(
        'test/module.test.ts',
        [
          setUp,
          "test('shows what it should', async () => {",
          '  const run = runModule(code, { manifest, answer: sampleAnswers(sample) })',
          '  await run.settle()',
          `  run.find('Text', '${words}')`,
          '  expect(run.refusals).toEqual([])',
          '})',
          '',
        ].join('\n'),
      )
      assert.match(await run('pnpm', ['test'], folder, env), /Tests {2}1 passed \(1\)/)
    }

    await shows('not-allowed')
    const manifest = JSON.parse(readFileSync(join(folder, 'bifrost-module.json'), 'utf8'))
    const { permissions } = recipe
    write('bifrost-module.json', JSON.stringify({ ...manifest, permissions }, null, 2))
    await shows('The new build is out.')
  })

  test.each(['slack-reader', 'monitor'])(
    'theRecipe %s buildsAndPassesItsTestsAsInspectPrintsIt',
    { timeout: 60_000 },
    async name => {
      const { recipe } = JSON.parse(await inspect('recipe', name, '--json'))
      assert.ok(recipe.files.includes('src/module.tsx'), recipe.files)
      for (const file of recipe.files) {
        const text = await inspect('recipe', name, file)
        const own = join(workspace, 'framework', 'recipes', name, file)
        assert.equal(text, readFileSync(own, 'utf8'), file)
        write(file, text)
      }
      await run('pnpm', ['lint'], folder, env)
      assert.match(await run('pnpm', ['test'], folder, env), /Tests {2}\d+ passed \(\d+\)/)
    },
  )

  // The notes starter pins just what minimal does, so its files go into the module that's already
  // installed, rather than installing it all again.
  test('theNotesStarterTestsAndBuildsToo', { timeout: 60_000 }, async () => {
    const notes = join(root, 'notes')
    const starter = ['--id', 'my-module', '--starter', 'notes']
    await scaffoldFrom(tarballs(inject('packed')), root, notes, env, starter)
    const pins = (at: string) => readFileSync(join(at, 'package.json'), 'utf8')
    assert.equal(pins(notes), pins(folder))
    cpSync(notes, folder, { recursive: true })
    await run('pnpm', ['lint'], folder, env)
    assert.match(await run('pnpm', ['test'], folder, env), /Tests {2}2 passed \(2\)/)
    holdsNoTools(folder)
  })
})
