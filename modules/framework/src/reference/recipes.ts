// The recipes the SDK ships, read from their folders for `bifrost-module inspect recipe`. A recipe
// is recipes/<name>/ with src/module.tsx, test/module.test.ts, sample-data.json,
// bifrost-module.json and a README.md that opens with front matter:
//
//   ---
//   title: Slack reader
//   summary: One sentence on what it makes.
//   uses:
//     - useSlack
//   covers:
//     - slack-not-connected
//   ---
//
// title and summary are a line each. uses lists the ids of the entries it shows, and covers the
// situations it handles, in a few words each. All four have to be there, and no others. Its name
// is its folder's, and what it asks for comes from its manifest, so neither is written twice.
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs'
import { join } from 'node:path'

import { readManifest } from '../build/manifest.ts'

export interface Recipe {
  readonly name: string
  readonly title: string
  readonly summary: string
  readonly permissions: readonly string[]
  readonly uses: readonly string[]
  readonly covers: readonly string[]
  // Every file it has, by path from its folder.
  readonly files: readonly string[]
}

// What a recipe's folder can hold, so nothing an author's own run leaves there is ever listed.
const files = ['README.md', 'bifrost-module.json', 'sample-data.json']
const folders = ['src', 'test']

const lines = ['title', 'summary'] as const
const lists = ['uses', 'covers'] as const

// A recipe the SDK got wrong, which is the SDK's fault and never the module's.
export class RecipeError extends Error {
  constructor(name: string, why: string) {
    super(`The recipe ${name} can't be read: ${why}`)
    this.name = 'RecipeError'
  }
}

// Every recipe in the folder, and the error for each that can't be read, by its name. known says
// whether an id in a recipe's uses is an entry of the reference.
export function readRecipes(
  folder: string,
  known: (id: string) => boolean,
): { recipes: Recipe[]; unread: Map<string, RecipeError> } {
  const recipes: Recipe[] = []
  const unread = new Map<string, RecipeError>()
  if (!existsSync(folder)) return { recipes, unread }
  const names = readdirSync(folder, { withFileTypes: true })
    .filter(each => each.isDirectory())
    .map(each => each.name)
    .sort()
  for (const name of names) {
    try {
      const recipe = readRecipe(join(folder, name), name)
      const unknown = recipe.uses.find(id => !known(id))
      if (unknown !== undefined) throw new RecipeError(name, `its uses has no entry ${unknown}.`)
      recipes.push(recipe)
    } catch (error) {
      if (!(error instanceof RecipeError)) throw error
      unread.set(name, error)
    }
  }
  return { recipes, unread }
}

function readRecipe(root: string, name: string): Recipe {
  const readme = join(root, 'README.md')
  if (!existsSync(readme)) throw new RecipeError(name, 'it has no README.md.')
  const matter = frontMatter(readFileSync(readme, 'utf8'), name)
  return { name, ...matter, permissions: permissionsOf(root, name), files: filesOf(root) }
}

function permissionsOf(root: string, name: string): string[] {
  try {
    return (readManifest(root).permissions ?? []).map(({ id }) => id)
  } catch (error) {
    throw new RecipeError(name, error instanceof Error ? error.message : String(error))
  }
}

function filesOf(root: string): string[] {
  const inside = folders
    .filter(folder => existsSync(join(root, folder)))
    .flatMap(folder =>
      readdirSync(join(root, folder), { recursive: true, encoding: 'utf8' })
        .map(path => `${folder}/${path}`)
        .filter(path => statSync(join(root, path)).isFile()),
    )
  return [...files.filter(file => existsSync(join(root, file))), ...inside].sort()
}

// The four keys a README opens with. It takes only the form above rather than all of YAML, so a
// key that's misspelt, missing or there twice is a failure and never a recipe that says less.
function frontMatter(text: string, name: string) {
  const block = /^---\n([\s\S]*?)\n---\n/.exec(text)?.[1]
  if (block === undefined) throw new RecipeError(name, 'its README.md has no front matter.')
  const found = new Map<string, string | string[]>()
  let list: string[] | undefined
  for (const line of block.split('\n')) {
    const item = /^ {2}- (\S.*)$/.exec(line)?.[1]
    if (item !== undefined && list !== undefined) {
      list.push(item)
      continue
    }
    const [, key = '', value] = /^([a-z]+):(?: (\S.*))?$/.exec(line) ?? []
    const known = [...lines, ...lists].some(each => each === key)
    if (!known || found.has(key)) throw new RecipeError(name, `its front matter has "${line}".`)
    list = value === undefined ? [] : undefined
    found.set(key, value ?? list ?? [])
  }
  const line = (key: (typeof lines)[number]): string => {
    const value = found.get(key)
    if (typeof value !== 'string') throw new RecipeError(name, `its ${key} isn't a line of text.`)
    return value
  }
  const listed = (key: (typeof lists)[number]): readonly string[] => {
    const value = found.get(key)
    if (!Array.isArray(value) || value.length === 0) {
      throw new RecipeError(name, `its ${key} isn't a list.`)
    }
    return value
  }
  return {
    title: line('title'),
    summary: line('summary'),
    uses: listed('uses'),
    covers: listed('covers'),
  }
}
