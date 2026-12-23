// The command table (src/commands.ts), which the parser, the usage and the help all read, so none
// of them can name a command or a flag the others don't have. The words of the help are held here
// and nowhere else, and cli.test.ts runs the command itself. Vitest runs this file as it is: pnpm
// exec vitest run framework/test/commands.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { join } from 'node:path'

import { describe, test } from 'vitest'

import { commands, helpFor, parse, usageFor } from '../src/commands.ts'

const names = ['build', 'dev', 'test', 'analyze', 'fix', 'inspect', 'release']

// Args each command takes with nothing optional, and a value for each flag that wants one.
const least: Record<string, string[]> = {
  build: [],
  dev: [],
  test: [],
  analyze: [],
  fix: ['--require', 'slack@1', '--dry-run'],
  inspect: ['useSlack'],
  release: ['v1.2.0'],
}

const values: Record<string, string[]> = {
  '--require': ['slack@1'],
  '--plan': ['a'.repeat(64)],
}

const cli = join(import.meta.dirname, '..', 'src', 'cli.ts')
function run(...args: string[]) {
  const done = spawnSync(process.execPath, [cli, ...args], { encoding: 'utf8', timeout: 60_000 })
  return { status: done.status, stdout: done.stdout, stderr: done.stderr }
}

test('theTableHasTheSevenCommandsThatExist', () => {
  assert.deepEqual(
    commands.map(each => each.name),
    names,
  )
  for (const name of names) {
    const parsed = parse([name, ...(least[name] ?? [])])
    assert.ok(parsed !== undefined && parsed.name === name, name)
  }
  assert.equal(parse(['project']), undefined)
})

describe('theParserTakesEveryFlagTheHelpListsAndNoOther', () => {
  const flags = [...new Set(commands.flatMap(each => each.options.map(option => option.name)))]
  test.each(commands.filter(each => each.name !== 'test'))('$name', command => {
    const help = helpFor(command)
    const base = least[command.name] ?? []
    for (const flag of flags) {
      const option = command.options.find(each => each.name === flag)
      assert.equal(
        new RegExp(`^ {2}${flag} `, 'm').test(help),
        option !== undefined,
        `${flag} in the help`,
      )
      if (option === undefined) {
        assert.equal(parse([command.name, ...base, flag]), undefined, `${flag} was taken`)
        continue
      }
      const value = values[flag] ?? []
      assert.equal(option.value !== undefined, value.length > 0, `${flag}'s value`)
      // inspect takes --all only with find and --check only with project.
      const only = { '--all': ['find', 'a'], '--check': ['project'] }[flag as string]
      if (only !== undefined) {
        assert.equal(parse([command.name, ...base, flag]), undefined)
        assert.ok(parse([command.name, ...only, flag]) !== undefined)
        continue
      }
      // fix takes one of --dry-run and --apply, and --plan only with --apply.
      const rest = ['--apply', '--plan'].includes(flag)
        ? ['--require', 'slack@1', ...(flag === '--plan' ? ['--apply'] : [])]
        : base.filter((arg, at) => arg !== flag && base[at - 1] !== flag)
      const args = [command.name, ...rest, flag, ...value]
      assert.ok(parse(args) !== undefined, args.join(' '))
      assert.equal(parse([...args, flag, ...value]), undefined, `${flag} twice`)
    }
  })
})

// Vitest reads what comes after test, so its flags are Vitest's to list, --help among them.
test('testHandsItsArgsToVitest', () => {
  const args = ['--watch', '-t', 'a name', '--help']
  assert.deepEqual(parse(['test', ...args]), { name: 'test', json: false, args })
})

test('helpListsEachCommandOnceWithWhatItDoes', () => {
  assert.equal(
    helpFor(),
    `Usage: bifrost-module <command>

Run it in a module's folder.

  build     Checks the module and builds dist, the folder Bifrost loads.
  dev       Builds the module, then again each time you save, until you press Ctrl-C.
  test      Runs the module's tests with Vitest.
  analyze   Shows how big module.js is and what's in it. Writes nothing.
  fix       Raises the revision of a capability the module requires.
  inspect   Looks up a call, a hook, a block or anything else the SDK has.
  release   Builds the module and adds its files to a GitHub release.

Run bifrost-module help <command> for a command's options.`,
  )
})

const fixUsage =
  'Usage: bifrost-module fix --require <capability>@<revision> --dry-run|--apply ' +
  '[--plan <planId>] [--json]'

test('aCommandsHelpIsItsUsageWhatItDoesAndItsOptions', () => {
  const [build, , tests, , fix, inspect, release] = commands
  assert.ok(build && tests && fix && inspect && release)
  assert.equal(
    helpFor(build),
    `Usage: bifrost-module build [--allow-unchecked] [--json]

Checks the module and builds dist, the folder Bifrost loads.

  --allow-unchecked   Builds even when the type check can't look at some files.
  --json              Prints the result as JSON.`,
  )
  assert.equal(
    helpFor(fix),
    `${fixUsage}

Raises the revision of a capability the module requires.

  --require <capability>@<revision>   The capability and the revision, such as slack@1.
  --dry-run                           Shows the change without making it.
  --apply                             Makes the change in bifrost-module.json.
  --plan <planId>                     Applies only the change with this id, from a dry run's JSON.
  --json                              Prints the result as JSON.`,
  )
  assert.equal(
    helpFor(tests),
    `Usage: bifrost-module test [<Vitest's options>]

Runs the module's tests with Vitest.

Anything after test goes to Vitest, such as a file's name, -t <name> or --watch.`,
  )
  assert.equal(
    helpFor(inspect),
    `Usage: bifrost-module inspect [<name>] [--full] [--all] [--check] [--json]

Looks up a call, a hook, a block or anything else the SDK has.

  --full    Shows everything about the one you named.
  --all     Shows every match for find, not only the first five.
  --check   Checks the module's code too, for project.
  --json    Prints the result as JSON.

Without a name it says what the SDK has. Instead of a name it also takes:

  find <words>               Searches by name or by what you want to do. So does search.
  list [<kind>]              Lists every entry of a kind, such as hook.
  guide [<name>]             Lists the guides, or prints one.
  recipe [<name> [<file>]]   Shows the recipes, one recipe or one of its files.
  project                    Says what this module asks for and needs, and with --check what to fix.

It works in any folder, and in a module's it also says what the module is missing.`,
  )
  assert.equal(usageFor(release), 'Usage: bifrost-module release <tag> [--allow-unchecked]')
})

describe('inspectTakesANameOrOneOfItsOwnForms', () => {
  test.each([
    { args: [], asked: { form: 'overview' } },
    { args: ['useSlack'], asked: { form: 'entry', name: 'useSlack', full: false } },
    { args: ['useSlack', '--full'], asked: { form: 'entry', name: 'useSlack', full: true } },
    { args: ['find', 'a', 'b'], asked: { form: 'find', words: ['a', 'b'], all: false } },
    { args: ['search', 'a', 'b'], asked: { form: 'find', words: ['a', 'b'], all: false } },
    // Words with none of its own in front are a search as well.
    { args: ['a', 'b'], asked: { form: 'find', words: ['a', 'b'], all: false } },
    { args: ['a', 'b', '--all'], asked: { form: 'find', words: ['a', 'b'], all: true } },
    { args: [''], asked: { form: 'overview' } },
    { args: [' '], asked: { form: 'overview' } },
    { args: ['', '--full'], asked: undefined },
    { args: ['list'], asked: { form: 'list', kind: undefined } },
    { args: ['recipe', 'a', 'b'], asked: { form: 'recipe', recipe: 'a', file: 'b' } },
    { args: ['project'], asked: { form: 'project', check: false } },
    { args: ['project', '--check'], asked: { form: 'project', check: true } },
    {
      args: ['project', 'board'],
      asked: { form: 'find', words: ['project', 'board'], all: false },
    },
  ])('$args', ({ args, asked }) => {
    const command = asked && { name: 'inspect', json: false, asked }
    assert.deepEqual(parse(['inspect', ...args]), command)
  })

  test.each([
    ['find'],
    ['search'],
    ['find', ''],
    ['a', 'b', '--full'],
    ['list', 'a', 'b'],
    ['recipe', 'a', 'b', 'c'],
    ['useSlack', '--check'],
    ['project', '--full'],
    ['--full'],
  ])('and not %s %s', (...args) => {
    assert.equal(parse(['inspect', ...args]), undefined)
  })
})

describe('askingForHelpPrintsItAndExits0', () => {
  const all = { status: 0, stdout: `${helpFor()}\n`, stderr: '' }
  const [build] = commands
  const one = { status: 0, stdout: `${helpFor(build)}\n`, stderr: '' }
  test.each([
    { args: ['help'], done: all },
    { args: ['--help'], done: all },
    { args: ['-h'], done: all },
    { args: ['help', 'build'], done: one },
    { args: ['build', '--help'], done: one },
    { args: ['build', '-h'], done: one },
  ])('$args', ({ args, done }) => {
    assert.deepEqual(run(...args), done)
  })
})

// A usage it doesn't take names the command it was for, when there's one, and is on one line.
test.each([
  { args: [], usage: usageFor() },
  { args: ['project'], usage: usageFor() },
  { args: ['help', 'project'], usage: usageFor() },
  { args: ['help', 'build', 'dev'], usage: usageFor() },
  { args: ['fix', '--dry-run'], usage: usageFor(commands[4]) },
  { args: ['inspect', 'find'], usage: usageFor(commands[5]) },
  { args: ['release'], usage: usageFor(commands[6]) },
])('$args is a usage it does not take', ({ args, usage }) => {
  assert.deepEqual(run(...args), { status: 2, stdout: '', stderr: `${usage}\n` })
  assert.doesNotMatch(usage, /\n/)
})

test('theUsageNamesEveryCommand', () => {
  assert.equal(
    usageFor(),
    'Usage: bifrost-module <command>, which is build, dev, test, analyze, fix, inspect or ' +
      'release. Run bifrost-module help for what each one does.',
  )
})
