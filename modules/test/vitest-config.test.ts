// Holds the workspace's Vitest config to what a real run can't check for itself. Vitest passes a
// run whose type project finds no files, so long as another project has some, so a type project
// whose include matches nothing would check nothing while pnpm test stayed green. And it finds a
// type project's files with its own include but checks them by running tsc on the project's
// tsconfig, so a file the tsconfig leaves out is found, never checked, and reported as passed.
// Vitest's own search is asked for the files, and tsc for the program, so theirs are the rules
// tested. The same goes for the tests that rebuild lib/, which have to run after every test that
// reads it.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, realpathSync } from 'node:fs'
import { join, relative } from 'node:path'

import { test } from 'vitest'
import type { TestSpecification, Vitest } from 'vitest/node'
import { createVitest } from 'vitest/node'

const workspace = join(import.meta.dirname, '..')
const tsc = join(workspace, 'node_modules', '.bin', 'tsc')

// Every file in a tsconfig's program, as tsc lists it without checking anything, by real path.
function programFiles(tsconfig: string): Set<string> {
  const listed = spawnSync(tsc, ['-p', tsconfig, '--listFilesOnly'], { encoding: 'utf8' })
  assert.equal(listed.status, 0, listed.stdout + listed.stderr)
  const files = listed.stdout.split('\n').filter(line => line !== '')
  return new Set(files.map(file => realpathSync(file)))
}

// The type projects there have to be, kept here by hand so the config can't drop one unnoticed.
// T2B and T2C add theirs as they come.
const expected = ['host-check:types']

test('everyTypeProjectFindsAndChecksItsOwnTypeTests', async () => {
  const vitest = await createVitest('test', {
    root: workspace,
    config: join(workspace, 'vitest.config.ts'),
    watch: false,
  })
  try {
    const found = await vitest.globTestSpecifications()
    const projects = vitest.projects.filter(project => project.name.endsWith(':types'))
    assert.deepEqual(projects.map(project => project.name).sort(), expected)
    for (const project of projects) {
      const { include, tsconfig = 'tsconfig.json' } = project.config.typecheck
      const files = found.filter(each => each.project.name === project.name)
      assert.ok(files.length > 0, `${project.name} finds no type tests in ${include.join(', ')}.`)
      const config = join(project.config.root, tsconfig)
      assert.ok(existsSync(config), `${project.name}: ${tsconfig}`)
      // Each file Vitest found has to be in the program tsc checks, or it's never checked.
      const program = programFiles(config)
      const unchecked = files
        .map(each => each.moduleId)
        .filter(file => !program.has(realpathSync(file)))
      assert.deepEqual(unchecked, [], `${project.name}: ${tsconfig} leaves out ${unchecked}`)
      // Type tests can hold JSX, as the framework's hooks and blocks need.
      assert.ok(
        include.every(glob => glob.endsWith('.test-d.ts?(x)')),
        include.join(', '),
      )
    }
  } finally {
    await vitest.close()
  }
})

// Asks Vitest itself, with the workspace's config, for its projects and every test file they find.
async function withSearch(check: (vitest: Vitest, found: TestSpecification[]) => void) {
  const vitest = await createVitest('test', {
    root: workspace,
    config: join(workspace, 'vitest.config.ts'),
    watch: false,
  })
  try {
    check(vitest, await vitest.globTestSpecifications())
  } finally {
    await vitest.close()
  }
}

const fileOf = (each: TestSpecification) => relative(workspace, each.moduleId)

// pack.ts clears the framework's lib/ and builds it again, and host-check's tests and the
// framework's SDK tests read it, so each test that runs pack.ts is in a project that runs one file
// at a time, in a group of its own after every project that doesn't pack. A new test that packs
// goes on this list and in one of those projects.
const packers = ['test/packages.test.ts', 'create-module/test/clean-machine.test.ts']

test('theTestsThatPackRunAloneAfterTheTestsThatReadLib', async () => {
  await withSearch((vitest, found) => {
    const packing = found.filter(each => packers.includes(fileOf(each)))
    assert.deepEqual(packing.map(fileOf).sort(), [...packers].sort())
    const projects = new Set(packing.map(each => each.project))
    const groups = [...projects].map(project => project.config.sequence.groupOrder)
    assert.equal(new Set(groups).size, groups.length, `packing projects share a group: ${groups}`)
    for (const project of projects) {
      assert.equal(project.config.maxWorkers, 1, `${project.name} runs files side by side`)
    }
    const first = Math.min(...groups)
    for (const project of vitest.projects.filter(each => !projects.has(each))) {
      const group = project.config.sequence.groupOrder
      assert.ok(group < first, `${project.name} runs in group ${group}, with or after pack.ts`)
    }
  })
})
