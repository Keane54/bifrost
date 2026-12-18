// Holds the workspace's Vitest config to what a real run can't check for itself. Vitest passes a
// run whose type project finds no files, so long as another project has some, so a type project
// whose include matches nothing would check nothing while pnpm test stayed green. Vitest's own
// search is asked, so its globbing is the one tested.
import assert from 'node:assert/strict'
import { existsSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'

import { createVitest } from 'vitest/node'

const workspace = join(import.meta.dirname, '..')

// The type projects there have to be, kept here by hand so the config can't drop one unnoticed.
// T2B and T2C add theirs as they come.
const expected = ['host-check:types']

test('everyTypeProjectFindsItsOwnTypeTests', async () => {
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
      assert.ok(existsSync(join(project.config.root, tsconfig)), `${project.name}: ${tsconfig}`)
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
