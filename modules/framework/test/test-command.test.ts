// Tests bifrost-module test as Node runs it: Vitest's own command in the module's folder, with the
// config the SDK ships and none of the module's, what it passes on to Vitest and what it doesn't,
// and the status it exits with. Each module here has the workspace's Vitest linked in, as an
// install would give it one.
// Vitest runs this file as it is: pnpm exec vitest run framework/test/test-command.test.ts, from
// modules/.
import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { realpathSync } from 'node:fs'
import { join } from 'node:path'

import { onTestFinished, test } from 'vitest'

import { linkVitest, stops, tempModule, usageLine } from './temp-module.ts'

const cli = join(import.meta.dirname, '..', 'src', 'cli.ts')
const t = { onTestFinished }

// This run's environment less Vitest's own variables and the NODE_PATH pnpm exec sets, which would
// find the workspace's Vitest from anywhere, as a module's tests start from an author's shell, not
// from inside another Vitest. And without colours, as Vitest prints them on GitHub's runners.
const env = {
  ...Object.fromEntries(
    Object.entries(process.env).filter(([key]) => !/^(?:vitest|node_path$)/i.test(key)),
  ),
  NO_COLOR: '1',
}

function command(root: string, ...args: string[]) {
  const done = spawnSync(process.execPath, [cli, 'test', ...args], {
    cwd: root,
    env,
    encoding: 'utf8',
    timeout: 60_000,
  })
  return { status: done.status, stdout: done.stdout, stderr: done.stderr }
}

// A module with Vitest installed and the test files given.
const withTests = (files: Record<string, string>) => linkVitest(tempModule(t, files))

const passing = [
  "import { expect, test } from 'vitest'",
  "test('adds', () => expect(1 + 1).toBe(2))",
  '',
].join('\n')

// The module has no config file of its own that Vitest would use, and one there anyway changes
// nothing, as the SDK's is the one the command names. That config keeps Vitest's functions out of
// the globals, runs each file in Node, and puts stubbed env and globals and spies back after each
// test, so the second test of each pair sees none of what the first did.
test('aModuleRunsItsTestsWithTheSDKsConfigAndNoneOfItsOwn', () => {
  const root = withTests({
    'vitest.config.ts': 'export default { test: { globals: true, unstubEnvs: false } }\n',
    'test/settings.test.ts': [
      "import { expect, test, vi } from 'vitest'",
      'const shared = { answer: () => 42 }',
      "test('globals stay off and it runs in Node', () => {",
      "  expect('describe' in globalThis).toBe(false)",
      "  expect(typeof process.versions.node).toBe('string')",
      "  expect('window' in globalThis).toBe(false)",
      '})',
      "test('stubs and spies', () => {",
      "  vi.stubEnv('BIFROST_TRY', 'yes')",
      "  vi.stubGlobal('bifrostTry', 1)",
      '  vi.spyOn(shared, "answer").mockReturnValue(1)',
      '  expect(shared.answer()).toBe(1)',
      '})',
      "test('go back after each test', () => {",
      '  expect(process.env.BIFROST_TRY).toBeUndefined()',
      "  expect('bifrostTry' in globalThis).toBe(false)",
      '  expect(shared.answer()).toBe(42)',
      '})',
      '',
    ].join('\n'),
  })
  const done = command(root)
  assert.equal(done.status, 0, `${done.stdout}${done.stderr}`)
  assert.match(done.stdout, /Tests {2}3 passed \(3\)/)
  // Vitest names the module's folder, by its real path, as its root.
  const ran = /RUN {2}v\S+ (.*)\n/.exec(done.stdout)?.[1]
  assert.equal(ran, realpathSync(root))
})

// A failing test exits with Vitest's own status.
test('aFailingTestExitsWithVitestsStatus', () => {
  const root = withTests({
    'test/fails.test.ts': [
      "import { expect, test } from 'vitest'",
      "test('fails', () => expect(1).toBe(2))",
      '',
    ].join('\n'),
  })
  const done = command(root)
  assert.equal(done.status, 1, `${done.stdout}${done.stderr}`)
  assert.match(done.stdout, /Tests {2}1 failed \(1\)/)
})

// What comes after test goes to Vitest: a file filter runs only the files it names, and -t only
// the tests whose names it matches. Options that share a first letter with one the command keeps,
// such as --retry and --reporter, or a short one beside it, such as -u, pass. After a --, even an
// option the command keeps is Vitest's.
test('whatComesAfterTestGoesToVitest', () => {
  const root = withTests({
    'test/first.test.ts': passing,
    'test/second.test.ts': passing.replace("'adds'", "'adds again'"),
  })
  const files = (args: string[]) => {
    const done = command(root, ...args)
    assert.equal(done.status, 0, `${done.stdout}${done.stderr}`)
    return /Test Files {2}(.*)\n/.exec(done.stdout)?.[1]
  }
  assert.equal(files([]), '2 passed (2)')
  assert.equal(files(['second']), '1 passed (1)')
  const named = command(root, '-t', 'again')
  assert.equal(named.status, 0, named.stderr)
  assert.match(named.stdout, /Tests {2}1 passed \| 1 skipped \(2\)/)
  assert.equal(files(['--retry', '0', '--reporter=default', '-u']), '2 passed (2)')
  assert.equal(files(['--', '--config', 'elsewhere.ts']), '2 passed (2)')
})

// An option that would swap the SDK's config, the way Vitest loads it or the module's folder for
// another is a usage the command doesn't take, in every form Vitest's parser reads: the long name,
// the one-letter alias with one dash or two, either one with no-, a value or a field, and the alias
// in a cluster. A shorter start of a long name is refused too, though today's parser ignores one,
// and so is --json, which gives the usage as JSON as every command does. Vitest never starts.
test.each([
  { args: '--config elsewhere.ts' },
  { args: '--config=elsewhere.ts' },
  { args: '-c elsewhere.ts' },
  { args: '-c=elsewhere.ts' },
  { args: '--c elsewhere.ts' },
  { args: '--c=elsewhere.ts' },
  { args: '--no-config' },
  { args: '--no-c' },
  { args: '--conf elsewhere.ts' },
  { args: '--configLoader bundle' },
  { args: '--config-loader bundle' },
  { args: '--configL bundle' },
  { args: '--root ..' },
  { args: '--root=..' },
  { args: '-r ..' },
  { args: '--r ..' },
  { args: '--r=..' },
  { args: '--r.x ..' },
  { args: '--no-root' },
  { args: '--no-r' },
  { args: '--roo ..' },
  { args: '--dir ..' },
  { args: '--dir=..' },
  { args: '--di ..' },
  { args: '--project other' },
  { args: '--project=other' },
  { args: '-p other' },
  { args: '-p=other' },
  { args: '--p other' },
  { args: '--no-project' },
  { args: '--proj other' },
  { args: '-uc elsewhere.ts' },
  { args: '-wr ..' },
  { args: '-up other' },
  { args: 'second --root=..' },
  { args: '--js' },
])('test $args is a usage it does not take', ({ args }) => {
  const done = command(withTests({ 'test/first.test.ts': passing }), ...args.split(' '))
  assert.deepEqual([done.status, done.stdout], [2, ''])
  assert.match(done.stderr, usageLine)
})

test('testWithJsonGivesTheUsageAsJson', () => {
  const done = command(withTests({ 'test/first.test.ts': passing }), '--json')
  assert.equal(done.status, 2)
  assert.match(done.stderr, usageLine)
  assert.deepEqual(JSON.parse(done.stdout), {
    schemaVersion: 1,
    outcome: 'usage',
    diagnostics: [{ message: done.stderr.trimEnd(), ...stops }],
  })
})

// A module with no Vitest of its own is the tools' failure, with Node's own reason.
test('aModuleWithoutVitestExits3', () => {
  const done = command(tempModule(t, { 'test/first.test.ts': passing }))
  assert.equal(done.status, 3)
  assert.equal(done.stdout, '')
  assert.match(done.stderr, /^Cannot find module 'vitest\/package\.json'/)
})

// A TERM sent to the command alone reaches Vitest, so a watching Vitest stops with it rather than
// running on with nothing to wait for it, and the command exits as a TERM ended Vitest.
test('aTermStopsVitestToo', async () => {
  const root = withTests({ 'test/first.test.ts': passing })
  const child = spawn(process.execPath, [cli, 'test', '--watch'], { cwd: root, env })
  t.onTestFinished(() => void child.kill('SIGKILL'))
  let output = ''
  child.stdout.on('data', data => {
    output += String(data)
  })
  const ended = new Promise<number | null>(resolve => child.on('exit', code => resolve(code)))
  const end = Date.now() + 30_000
  while (!output.includes('Waiting for file changes')) {
    if (Date.now() > end) assert.fail(`Vitest never started watching:\n${output}`)
    await new Promise(resolve => setTimeout(resolve, 20))
  }
  child.kill('SIGTERM')
  assert.equal(await ended, 128 + 15)
})
