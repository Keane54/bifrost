// Everything `bifrost-module inspect` answers from: the reference the build wrote, with what's
// kept beside it: the boundaries, the built-ins the runtime lacks, the BF codes, the commands, the
// recipes and the guides. It reads files of the package's own and nothing else, and loads neither
// TypeScript, Vite nor Vitest.
import { existsSync, readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'

import type { Catalogue } from '../build/compiler/catalogue.ts'
import { frameworkCatalogue } from '../build/compiler/sdk.ts'
import { boundaries } from './boundaries.ts'
import type { Entry, Reference } from './format.ts'
import { referenceVersion } from './format.ts'
import type { Guide } from './guides.ts'
import { readGuides } from './guides.ts'
import { commandEntries, diagnosticEntries } from './printed.ts'
import type { Recipe, RecipeError } from './recipes.ts'
import { readRecipes } from './recipes.ts'
import { runtimeEntries } from './runtime.ts'

export interface Knowledge
  extends Pick<Reference, 'sdk' | 'coverage' | 'anyCallRefusals' | 'entries' | 'aliases'> {
  readonly catalogue: Catalogue
  readonly recipes: readonly Recipe[]
  readonly recipesFolder: string
  // The ones that can't be read, by name, which only asking for that recipe fails over.
  readonly unreadRecipes: ReadonlyMap<string, RecipeError>
  readonly guides: readonly Guide[]
  // Whether the package's own declarations export a name, for one the reference hasn't got.
  exports(name: string): boolean
}

// This file is two folders into the package both as source and once it's built, so the package's
// root is the same way up from either.
const root = join(import.meta.dirname, '..', '..')
const entryPoints = ['index', 'testing/index', 'build/index', 'release/index']
const declared = (entry: string) => exportsOf(join(root, 'lib', `${entry}.d.ts`))

// Every name an author can import, for a test to hold the reference to.
export const publicNames = (): readonly string[] =>
  entryPoints.flatMap(entry => [...declared(entry)])

// The reference is part of the SDK, so one that isn't there or can't be read is the SDK's fault.
class ReferenceUnreadable extends Error {
  constructor(why: string) {
    super(`The SDK's reference can't be read: ${why} Install the SDK again.`)
    this.name = 'ReferenceUnreadable'
  }
}

export function shippedKnowledge({
  reference = join(root, 'lib', 'reference', 'reference.json'),
  recipes = join(root, 'recipes'),
  guides = join(root, 'guides'),
}: {
  readonly reference?: string
  readonly recipes?: string
  readonly guides?: string
} = {}): Knowledge {
  const { sdk, coverage, anyCallRefusals, entries, aliases } = readReference(reference)
  const { recipes: made, unread } = readRecipes(recipes, id => Object.hasOwn(entries, id))
  const written = readGuides(guides)
  return {
    sdk,
    coverage,
    anyCallRefusals,
    entries: {
      ...entries,
      ...Object.fromEntries(boundaries.map(boundaryEntry)),
      ...runtimeEntries,
      ...diagnosticEntries,
      ...commandEntries,
      ...Object.fromEntries(made.map(recipeEntry)),
      ...Object.fromEntries(written.map(guideEntry)),
    },
    aliases,
    catalogue: frameworkCatalogue,
    recipes: made,
    recipesFolder: recipes,
    unreadRecipes: unread,
    guides: written,
    exports: exported,
  }
}

function readReference(path: string): Reference {
  if (!existsSync(path)) throw new ReferenceUnreadable("it isn't there.")
  let read: Partial<Reference> | null
  try {
    read = JSON.parse(readFileSync(path, 'utf8')) as Partial<Reference> | null
  } catch {
    throw new ReferenceUnreadable("it isn't JSON.")
  }
  if (read?.referenceVersion !== referenceVersion || read.entries === undefined) {
    throw new ReferenceUnreadable("it isn't in the form this version of the SDK reads.")
  }
  return read as Reference
}

function boundaryEntry({ id, ...boundary }: (typeof boundaries)[number]): [string, Entry] {
  return [id, { kind: 'boundary', ...boundary, sources: [boundary.settled.path] }]
}

function recipeEntry({ name, summary, title, uses, covers }: Recipe): [string, Entry] {
  const sources = [`modules/framework/recipes/${name}/README.md`]
  return [`recipe.${name}`, { kind: 'recipe', summary, title, covers, related: uses, sources }]
}

function guideEntry({ name, summary, title, sections }: Guide): [string, Entry] {
  const sources = [`modules/framework/guides/${name}.md`]
  return [`guide.${name}`, { kind: 'guide', summary, title, sections, related: [], sources }]
}

// Read from the declarations rather than the reference, so a name the reference missed is never
// taken for one the SDK hasn't got.
function exported(name: string): boolean {
  return entryPoints.some(entry => declared(entry).has(name))
}

// The names a declaration file exports, those it passes on from another file included. It only
// knows the forms tsc writes, which inspect.test.ts holds it to.
function exportsOf(path: string, seen = new Set<string>()): Set<string> {
  const names = new Set<string>()
  if (seen.has(path) || !existsSync(path)) return names
  seen.add(path)
  const code = readFileSync(path, 'utf8').replace(/\/\*[\s\S]*?\*\//g, '')
  const declarations =
    /^export (?:declare )?(?:abstract )?(?:const|function|class|interface|type|enum) ([\w$]+)/gm
  for (const [, name = ''] of code.matchAll(declarations)) names.add(name)
  for (const [, list = ''] of code.matchAll(/^export (?:type )?\{([^}]*)\}/gm)) {
    for (const each of list.split(',')) {
      const name = each.trim().split(/\s+/).at(-1)
      if (name !== undefined && name !== '') names.add(name)
    }
  }
  for (const [, from = ''] of code.matchAll(/^export (?:type )?\* from '(\.[^']*)'/gm)) {
    const next = join(dirname(path), from.replace(/\.[jt]s$/, '.d.ts'))
    for (const name of exportsOf(next, seen)) names.add(name)
  }
  return names
}
