// What stops a recipe from shipping. pack.ts runs scripts/recipes.ts over all of them before it
// packs, so the real ones are built and tested whenever the packages are. These are copies of
// minimal, each with one thing wrong.
import assert from 'node:assert/strict'
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { test } from 'vitest'

import { checkRecipe, checkRecipes } from '../scripts/recipes.ts'

const workspace = join(import.meta.dirname, '..')
const minimal = join(workspace, 'framework', 'recipes', 'minimal')
const vitest = "import { expect, test } from 'vitest'\n"

test.each([
  {
    wrong: 'a test that fails',
    file: 'test/module.test.ts',
    text: `${vitest}test('one', () => expect(1).toBe(2))\n`,
    says: /^The recipe minimal can't ship: its test failed\.[\s\S]*expected 1 to be 2/,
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
  // The scaffold's settings check this, and an author copies a recipe into a scaffold.
  {
    wrong: 'the first of a list that might be empty',
    file: 'src/module.tsx',
    text: 'const all: { id: string }[] = []\nexport const first = all[0].id\n',
    says: /^The recipe minimal can't ship: its build failed\.[\s\S]*TS2532/,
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

// pack.ts ends as soon as this does, so one failure mustn't cut the others off: they'd leave their
// folders behind, and their own failures unsaid.
test('everyRecipeFinishesAndEveryFailureIsNamed', async () => {
  const temp = mkdtempSync(join(tmpdir(), 'broken-recipe-'))
  try {
    const [early, late] = [join(temp, 'early'), join(temp, 'late')]
    for (const recipe of [early, late]) cpSync(minimal, recipe, { recursive: true })
    writeFileSync(join(early, 'bifrost-module.json'), '{}')
    writeFileSync(
      join(late, 'test/module.test.ts'),
      `${vitest}test('one', () => expect(1).toBe(2))\n`,
    )
    await assert.rejects(checkRecipes([early, late]), (error: Error) => {
      assert.match(error.message, /The recipe early can't ship: its build failed\./)
      assert.match(error.message, /The recipe late can't ship: its test failed\./)
      return true
    })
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
