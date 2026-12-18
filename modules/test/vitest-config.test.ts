// Holds the workspace's Vitest config to what a real run can't check for itself. Vitest passes a
// run whose type project finds no files, so long as another project has some, so a type project
// whose include matches nothing would check nothing while pnpm test stayed green. And it finds a
// type project's files with its own include but checks them by running tsc on the project's
// tsconfig, so a file the tsconfig leaves out is found, never checked, and reported as passed.
// Vitest's own search is asked for the files, and tsc for the program, so theirs are the rules
// tested.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, realpathSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'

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
