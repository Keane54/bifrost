// What stops a recipe from shipping. pack.ts runs scripts/recipes.ts over all of them before it
// packs, so the real ones are built and tested whenever the packages are. These are copies of
// minimal, each with one thing wrong.
import assert from 'node:assert/strict'
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { test } from 'vitest'

import { checkRecipe } from '../scripts/recipes.ts'

const workspace = join(import.meta.dirname, '..')
const minimal = join(workspace, 'framework', 'recipes', 'minimal')
const vitest = "import { expect, test } from 'vitest'\n"

test.each([
  {
    wrong: 'a test that fails',
    file: 'test/module.test.ts',
    text: `${vitest}test('one', () => expect(1).toBe(2))\n`,
    says: /^The recipe minimal can't ship: its test failed\./,
  },
  {
    wrong: 'a test that is skipped',
    file: 'test/module.test.ts',
    text: `${vitest}test('one', () => expect(1).toBe(1))\ntest.skip('two', () => {})\n`,
    says: /^The recipe minimal can't ship: 1 of its 2 tests passed\.$/,
  },
  {
    wrong: 'no tests',
    file: 'test/module.test.ts',
    text: '',
    says: /^The recipe minimal can't ship: its test failed\./,
  },
  {
    wrong: 'a type error',
    file: 'src/module.tsx',
    text: 'export const count: number = "two"\n',
    says: /^The recipe minimal can't ship: its build failed\.[\s\S]*TS2322/,
  },
])('aRecipeWith $wrong cantShip', async ({ file, text, says }) => {
  const temp = mkdtempSync(join(tmpdir(), 'broken-recipe-'))
  try {
    const recipe = join(temp, 'minimal')
    cpSync(minimal, recipe, { recursive: true })
    writeFileSync(join(recipe, file), text)
    await assert.rejects(checkRecipe(recipe), (error: Error) => says.test(error.message))
  } finally {
    rmSync(temp, { recursive: true, force: true })
  }
})

// Only reads the script, as no test may run it: it rebuilds the lib/ the other tests are using.
test('packingWaitsForEveryRecipe', () => {
  const pack = readFileSync(new URL('../scripts/pack.ts', import.meta.url), 'utf8')
  const [build, recipes, packs] = ["run(['build']", 'await checkRecipes()', "run(['pack'"].map(
    each => pack.indexOf(each),
  )
  assert.ok(build !== undefined && recipes !== undefined && packs !== undefined)
  assert.ok(build !== -1 && build < recipes && recipes < packs)
})
