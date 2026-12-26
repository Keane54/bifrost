// Builds each of the framework's recipes and runs its tests, as the module an author would have: in
// a folder outside the repo, with the package.json and settings a new module gets and the
// workspace's own packages linked in, so it needs no network. pack.ts runs it before it packs, as
// an agent copies a recipe as it is, so one that's broken, or whose tests are missing or skipped,
// never ships.
//
// Usage: node scripts/recipes.ts [<recipe>...], after a pnpm build
import { execFile } from 'node:child_process'
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
  symlinkSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { basename, dirname, join } from 'node:path'
import { promisify } from 'node:util'

import { scaffold } from '../create-module/src/scaffold.ts'
import { FRAMEWORK } from '../create-module/src/versions.ts'

const workspace = join(import.meta.dirname, '..')
const framework = join(workspace, 'framework')
const cli = join(framework, 'lib', 'cli.js')
const shipped = join(framework, 'recipes')

// Vitest's own variables would have the recipe's Vitest run as part of one that's packing.
const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !/^vitest/i.test(key)))

export async function checkRecipe(recipe: string): Promise<void> {
  const name = basename(recipe)
  const temp = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-recipe-')))
  try {
    const folder = await moduleFrom(recipe, join(temp, name))
    await run(name, ['build'], folder)
    const results = join(temp, 'results.json')
    // The default reporter says what failed, in the output run passes on, and the JSON is counted.
    const reporters = ['--reporter=default', '--reporter=json', `--outputFile.json=${results}`]
    await run(name, ['test', ...reporters], folder)
    const { numTotalTests: total, numPassedTests: passed } = JSON.parse(
      readFileSync(results, 'utf8'),
    ) as { numTotalTests: number; numPassedTests: number }
    if (total === 0 || passed < total) {
      throw new Error(`The recipe ${name} can't ship: ${passed} of its ${total} tests passed.`)
    }
  } finally {
    rmSync(temp, { recursive: true, force: true })
  }
}

// The recipe as a module of its own in the folder, which is new, and the folder's full path.
export async function moduleFrom(recipe: string, to: string): Promise<string> {
  const { folder } = await scaffold({ folder: to, framework: 'workspace' })
  for (const each of ['src', 'test']) rmSync(join(folder, each), { recursive: true })
  cpSync(recipe, folder, { recursive: true })
  linkPackages(folder)
  return folder
}

// Every package the module's package.json names, from wherever the workspace has it.
function linkPackages(folder: string): void {
  const { dependencies, devDependencies } = JSON.parse(
    readFileSync(join(folder, 'package.json'), 'utf8'),
  ) as Record<'dependencies' | 'devDependencies', Record<string, string>>
  for (const name of Object.keys({ ...dependencies, ...devDependencies })) {
    const link = join(folder, 'node_modules', name)
    mkdirSync(dirname(link), { recursive: true })
    symlinkSync(name === FRAMEWORK ? framework : installed(name), link)
  }
}

function installed(name: string): string {
  const own = join(framework, 'node_modules', name)
  return realpathSync(existsSync(own) ? own : join(workspace, 'node_modules', name))
}

async function run(name: string, args: string[], folder: string): Promise<void> {
  try {
    await promisify(execFile)(process.execPath, [cli, ...args], { cwd: folder, env })
  } catch (error) {
    const { stdout = '', stderr = '' } = error as { stdout?: string; stderr?: string }
    throw new Error(`The recipe ${name} can't ship: its ${args[0]} failed.\n${stdout}${stderr}`)
  }
}

// Only the folders, as Finder can leave a .DS_Store beside them.
const everyRecipe = () =>
  readdirSync(shipped, { withFileTypes: true })
    .filter(each => each.isDirectory())
    .map(each => join(shipped, each.name))

export async function checkRecipes(recipes = everyRecipe()): Promise<void> {
  // Every one finishes first, so none is cut off with its folder left behind.
  const done = await Promise.allSettled(recipes.map(checkRecipe))
  const failed = done.flatMap(each => (each.status === 'rejected' ? [each.reason.message] : []))
  if (failed.length > 0) throw new Error(failed.join('\n'))
}

if (import.meta.main) {
  const names = process.argv.slice(2)
  await checkRecipes(names.length > 0 ? names.map(name => join(shipped, name)) : undefined)
}
