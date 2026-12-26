// Makes a new module's folder: the template's files, a starter's code, test and sample data, and a
// package.json and bifrost-module.json with the module's id and name in. Everything is checked
// before anything is written, so a refusal leaves the disk as it was, and a write that fails part
// way takes out the folder the scaffold made. It doesn't run pnpm install or git init, as those
// are the author's to run.
import { existsSync, readdirSync, realpathSync, statSync } from 'node:fs'
import { mkdir, readdir, readFile, rm, writeFile } from 'node:fs/promises'
import { basename, dirname, join, relative, resolve, sep } from 'node:path'

import { FRAMEWORK, packageManager, versions } from './versions.ts'

// What a module can start from, the default first: every one of the framework's recipes, so
// --starter and inspect recipe go by the same names. tools/starters.ts copies them into
// template/starters/ when this package is built.
export const starters = ['minimal', 'notes', 'monitor', 'service-watch', 'slack-reader'] as const

export interface ScaffoldOptions {
  // Where the module goes, as the author typed it, which has to be a new or an empty folder.
  folder: string
  // The module's id, the folder's own name when it's left out.
  id?: string
  // The module's name, made from the id when it's left out, so hello-module is "Hello module".
  name?: string
  // The starter to copy, minimal when it's left out.
  starter?: string
  // The framework's version in the module's package.json: this package's own version for a
  // release, or a file: spec when trying a framework that hasn't been released.
  framework: string
  // The template to copy, this package's own when it's left out. The tests pass a copy.
  template?: string
}

export interface Scaffolded {
  // The module's folder as a full path.
  folder: string
  id: string
  name: string
}

// A module the scaffold won't make, with the reason in plain words.
export class ScaffoldError extends Error {
  constructor(message: string) {
    super(message)
    this.name = 'ScaffoldError'
  }
}

// Bifrost's rules for a module's id and name, copied from the framework's checkManifest (and from
// there ModuleManifest.swift), as this package has no dependencies to take them from.
// test/scaffold.test.ts holds every value here to the framework's, and checks that the two take
// exactly the same ids and names.
export const nameRules = Object.freeze({
  idLength: { min: 2, max: 40 },
  nameLength: { min: 1, max: 40 },
  // The names Bifrost's own parts go by, which no module can take as its id or name.
  reserved: ['bifrost', 'heimdall'],
  // The side bar's own names, which no module can take as its name.
  builtInNames: [
    'Overview',
    'New Overview',
    'Selected Item',
    'Watchlist',
    'Event log',
    'Usage HUD',
    'Service status',
    'Reviews',
    'Daily update',
    'Performance',
    'New session',
    'Resume all',
    'Layouts',
    'Settings',
  ],
  // The dashes that make a name read as a side bar button's dot tooltip.
  dashes: [
    '\u{2D}',
    '\u{2010}',
    '\u{2011}',
    '\u{2012}',
    '\u{2013}',
    '\u{2014}',
    '\u{2015}',
    '\u{2212}',
    '\u{FE58}',
    '\u{FE63}',
    '\u{FF0D}',
  ],
  // The characters Bifrost refuses in a name (isUnsafeInText), each range from and to a code
  // point, both included.
  hiddenRanges: [
    [0x00, 0x1f],
    [0x7f, 0x9f],
    [0x00ad, 0x00ad],
    [0x034f, 0x034f],
    [0x061c, 0x061c],
    [0x115f, 0x115f],
    [0x1160, 0x1160],
    [0x17b4, 0x17b5],
    [0x180e, 0x180e],
    [0x200b, 0x200b],
    [0x200e, 0x200f],
    [0x2028, 0x2029],
    [0x202a, 0x202e],
    [0x2060, 0x206f],
    [0x3164, 0x3164],
    [0xfeff, 0xfeff],
    [0xffa0, 0xffa0],
    [0xfff9, 0xfffb],
    [0x1bca0, 0x1bca3],
    [0x1d173, 0x1d17a],
    [0xe0000, 0xe007f],
  ] as readonly (readonly [number, number])[],
  // Letters that draw as an empty space: the Hangul fillers and the blank braille pattern.
  blankLetters: ['\u{115F}', '\u{1160}', '\u{2800}', '\u{3164}', '\u{FFA0}'],
  // The most combining marks one character can carry.
  maxMarksPerCharacter: 4,
})

// Bifrost's own text for a name it won't take (ManifestRefusal.badName).
export const badNameText =
  'bifrost-module.json needs a name of 1 to 40 characters, with no hidden characters.'

// Bifrost's own text for a name that reads as one of its side bar's (ManifestRefusal.reservedName),
// which names the side bar's own spelling.
export const reservedNameText = (name: string) =>
  `bifrost-module.json can't use the name of one of Bifrost's own panels: ${name}`

// For a name nobody typed, as it's made from the id, which can only be one that's taken.
export const madeNameText = (id: string, name: string) =>
  `The id "${id}" would make the module's name "${name}", which is kept for one of Bifrost's own ` +
  'parts, so pass another name with --name.'

const isHidden = (code: number) =>
  nameRules.hiddenRanges.some(([from, to]) => code >= from && code <= to)

// White space and line breaks, format characters such as joiners and bidi marks, anything a font
// can skip, and the letters that look blank.
const drawsNothingPattern = /^[\p{White_Space}\p{Cf}\p{Default_Ignorable_Code_Point}]$/u
const drawsNothing = (character: string) =>
  drawsNothingPattern.test(character) || nameRules.blankLetters.includes(character)

// The text as it reads, with everything that draws as nothing taken out and in lower case.
const shown = (text: string) =>
  Array.from(text)
    .filter(character => !drawsNothing(character))
    .join('')
    .toLowerCase()

// Bifrost or Heimdall in any case once everything that draws as nothing is taken out, so a space
// or a joiner can't sneak one of them past.
function isReserved(text: string): boolean {
  return nameRules.reserved.includes(shown(text))
}

// The side bar name the text reads as, matched as isReserved matches, as Bifrost writes it, and
// a side bar name with a space and then a dash after it, as that reads as the button's dot
// tooltip. A dash straight after the name, as in "Settings-sync", is fine.
function builtInName(text: string): string | undefined {
  const name = shown(text)
  const characters = Array.from(text)
  const tooltipDashes = characters.flatMap((character, index) =>
    nameRules.dashes.includes(character) && hasSpaceBefore(index, characters) ? [index] : [],
  )
  const before = (index: number) => shown(characters.slice(0, index).join(''))
  return nameRules.builtInNames.find(each => {
    const start = shown(each)
    return name === start || tooltipDashes.some(index => before(index) === start)
  })
}

const whiteSpace = /^\p{White_Space}$/u

// True when what draws as nothing just before index holds a white space or a blank letter.
function hasSpaceBefore(index: number, characters: readonly string[]): boolean {
  for (const character of characters.slice(0, index).reverse()) {
    if (!drawsNothing(character)) return false
    if (whiteSpace.test(character) || nameRules.blankLetters.includes(character)) return true
  }
  return false
}

const marks = /[\p{Mn}\p{Me}]/gu
const characters = new Intl.Segmenter(undefined, { granularity: 'grapheme' })

function hasStackedMarks(text: string): boolean {
  for (const { segment } of characters.segment(text)) {
    if ((segment.match(marks)?.length ?? 0) > nameRules.maxMarksPerCharacter) return true
  }
  return false
}

// 2 to 40 lower-case letters, digits and hyphens, starting with a letter, and not reserved.
export function isModuleID(id: string): boolean {
  const { min, max } = nameRules.idLength
  return id.length >= min && id.length <= max && /^[a-z][a-z0-9-]*$/.test(id) && !isReserved(id)
}

// 1 to 40 UTF-16 units on one line, with no hidden character, not blank, no character piled
// with marks, and not reserved.
export function isModuleName(name: string): boolean {
  const { min, max } = nameRules.nameLength
  if (name.length < min || name.length > max) return false
  for (const character of name) {
    if (isHidden(character.codePointAt(0) ?? 0)) return false
  }
  const blank = Array.from(name).every(drawsNothing)
  return !blank && !hasStackedMarks(name) && !isReserved(name)
}

// The name a module gets from its id, with the hyphens as spaces and a capital to start.
export function nameFromID(id: string): string {
  const words = id.replaceAll('-', ' ')
  return words.charAt(0).toUpperCase() + words.slice(1)
}

// What a bad id needs to be, for the refusal's text.
const idRule = '2 to 40 lower-case letters, digits and hyphens, starting with a letter'

// A lower-case, hyphenated form of something that isn't an id, such as my-module for MyModule or
// My Module, when that form is a good id.
function suggestedID(text: string): string | null {
  const id = text
    .normalize('NFD')
    .replace(/\p{M}/gu, '')
    .replace(/([a-z0-9])([A-Z])/g, '$1-$2')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
  return id !== text && isModuleID(id) ? id : null
}

// Why an id won't do, naming where it came from, as an author who left out --id may not know the
// folder's name is used.
function badIDText(id: string, fromFolder: boolean): string {
  const rule = `An id is ${idRule}.`
  if (id === '') return `The id can't be empty, so pass one with --id. ${rule}`
  const given = fromFolder ? `The folder's name, "${id}",` : `"${id}"`
  if (/^[a-z][a-z0-9-]*$/.test(id) && isReserved(id)) {
    return `${given} is kept for Bifrost's own parts, so pick another id with --id.`
  }
  const hint = suggestedID(id)
  const example = hint === null ? '' : `, such as --id ${hint}`
  const ask = fromFolder ? 'pass one with --id' : 'pass another with --id'
  return `${given} can't be a module id, so ${ask}${example}. ${rule}`
}

// The marker build.sh looks for at the top of a Bifrost checkout.
const checkoutMarker = join('Bifrost.xcodeproj', 'project.pbxproj')

// Walks up from the path as it's written and from where it really is, so neither a folder in a
// checkout nor a symlink that leads into one gets past. The real path is the nearest folder
// that's there, as the rest of the path doesn't exist yet.
function isInsideCheckout(path: string): boolean {
  let there = path
  while (!existsSync(there) && dirname(there) !== there) there = dirname(there)
  for (const start of [path, realpathSync(there)]) {
    for (let folder = start; ; folder = dirname(folder)) {
      if (existsSync(join(folder, checkoutMarker))) return true
      if (dirname(folder) === folder) break
    }
  }
  return false
}

// The folder above this one that's a Git repo, or null when there's none. GitHub never reads the
// release workflow of a module in a repo that holds more than the module.
export function outerRepo(folder: string): string | null {
  for (let at = dirname(folder); ; at = dirname(at)) {
    if (existsSync(join(at, '.git'))) return at
    if (dirname(at) === at) return null
  }
}

// What a folder that looks empty can hold: the .git of a repo that's just been made or cloned, and
// Finder's own file.
const emptyEnough = ['.git', '.DS_Store']

// Something's there already: a file, or a folder that isn't empty.
function hasFiles(path: string): boolean {
  if (!existsSync(path)) return false
  if (!statSync(path).isDirectory()) return true
  return readdirSync(path).some(name => !emptyEnough.includes(name))
}

// npm leaves .gitignore out of a package, and a dot folder is easy to lose on the way, so the
// template keeps them as gitignore and github/ and they get their dots back here.
function destination(path: string): string {
  const [first = '', ...rest] = path.split(sep)
  const renamed = first === 'gitignore' ? '.gitignore' : first === 'github' ? '.github' : first
  return join(renamed, ...rest)
}

// Every file under a folder, by its path from there, less Finder's .DS_Store, which can turn up in
// a checkout's template and is no part of a module.
async function filesIn(folder: string): Promise<string[]> {
  const entries = await readdir(folder, { recursive: true, withFileTypes: true })
  return entries
    .filter(entry => entry.isFile() && entry.name !== '.DS_Store')
    .map(entry => relative(folder, join(entry.parentPath, entry.name)))
}

const json = (value: unknown) => `${JSON.stringify(value, null, 2)}\n`

// An error from the disk, which carries the code Node gives it, such as ENOTDIR.
const isDiskError = (error: unknown): error is NodeJS.ErrnoException =>
  error instanceof Error && typeof (error as NodeJS.ErrnoException).code === 'string'

// What a disk error means, in plain words for the ones an author is likely to hit, and Node's own
// text for anything rarer.
function reasonFor(error: NodeJS.ErrnoException): string {
  switch (error.code) {
    case 'ENOTDIR':
      return 'part of the path is a file, not a folder'
    case 'EACCES':
    case 'EPERM':
      return `you haven't got permission for ${error.path ?? 'part of the path'}`
    case 'ENOSPC':
      return 'the disk is full'
    case 'EROFS':
      return 'the disk is read-only'
    case 'ENAMETOOLONG':
      return 'the path is too long'
    default:
      return error.message
  }
}

export async function scaffold(options: ScaffoldOptions): Promise<Scaffolded> {
  const folder = resolve(options.folder)
  const { id, name } = check(options, folder)
  // Worked out here rather than as the file loads, as a Node too old to have import.meta.dirname
  // still has to get as far as main.ts's text about it.
  const template = resolve(options.template ?? join(import.meta.dirname, '..', 'template'))
  const starter = join(template, 'starters', options.starter ?? starters[0])
  // The top folder mkdir made, if it made any, which is the one thing a failed write may remove.
  let made: string | undefined
  try {
    made = await mkdir(folder, { recursive: true })
    const shared = (await filesIn(template)).filter(path => path.split(sep)[0] !== 'starters')
    // The starter's README and manifest go into the module's own below.
    const own = (await filesIn(starter)).filter(
      path => path !== 'README.md' && path !== 'bifrost-module.json',
    )
    for (const from of [
      ...shared.map(path => ({ root: template, path })),
      ...own.map(path => ({ root: starter, path })),
    ]) {
      const to = join(folder, destination(from.path))
      await mkdir(dirname(to), { recursive: true })
      await writeFile(to, await readFile(join(from.root, from.path), 'utf8'))
    }
    // Only the README names the module, as its code reads the name from the manifest. The functions
    // keep a $ in the text as it is, where a replacement string would read it.
    const about = (await readFile(join(starter, 'README.md'), 'utf8')).trim()
    const readme = await readFile(join(folder, 'README.md'), 'utf8')
    const written = readme.replace('{{about}}', () => about).replace('{{name}}', () => name)
    await writeFile(join(folder, 'README.md'), written)
    const manifest: StarterManifest = JSON.parse(
      await readFile(join(starter, 'bifrost-module.json'), 'utf8'),
    )
    await writeFile(join(folder, 'package.json'), json(packageJSON(id, options.framework)))
    await writeFile(join(folder, 'biome.json'), json(biomeJSON()))
    await writeFile(join(folder, 'bifrost-module.json'), json(moduleManifest(manifest, id, name)))
  } catch (error) {
    if (!isDiskError(error)) throw error
    const failed = `Couldn't write the module to ${options.folder}: ${reasonFor(error)}.`
    if (made !== undefined) {
      try {
        await rm(made, { recursive: true, force: true })
      } catch {
        throw new ScaffoldError(
          `${failed} The new folder couldn't be removed either, so delete ${made} before you ` +
            'try again.',
        )
      }
      throw new ScaffoldError(`${failed} The new folder's been removed, so nothing's left behind.`)
    }
    if (holdsSomething(folder)) {
      throw new ScaffoldError(
        `${failed} Part of the module may be in there already, so empty the folder before you ` +
          'try again.',
      )
    }
    throw new ScaffoldError(failed)
  }
  return { folder, id, name }
}

// The folder was there and empty before the write, so anything in it now is the scaffold's. A
// folder that can't be read might hold some of it too.
function holdsSomething(folder: string): boolean {
  try {
    return hasFiles(folder)
  } catch {
    return true
  }
}

// Every refusal, before anything's written. A disk error while looking, such as a folder that
// can't be read, is a refusal too.
function check(options: ScaffoldOptions, folder: string): { id: string; name: string } {
  try {
    if (hasFiles(folder)) {
      throw new ScaffoldError(
        `${options.folder} already has files in it, so pick a new or empty folder.`,
      )
    }
    if (isInsideCheckout(folder)) {
      throw new ScaffoldError(
        `${options.folder} is inside a Bifrost checkout. A module lives in a repo of its own, ` +
          'so pick a folder outside it.',
      )
    }
  } catch (error) {
    if (!isDiskError(error)) throw error
    throw new ScaffoldError(`Couldn't read ${options.folder}: ${reasonFor(error)}.`)
  }
  const { starter } = options
  if (starter !== undefined && !starters.some(each => each === starter)) {
    throw new ScaffoldError(
      `There's no starter called "${starter}", so pick one of ${starters.join(', ')}.`,
    )
  }
  const id = options.id ?? basename(folder)
  if (!isModuleID(id)) throw new ScaffoldError(badIDText(id, options.id === undefined))
  const name = options.name ?? nameFromID(id)
  const builtIn = builtInName(name)
  // Bifrost's own texts are about a name the author gave, so one that was made says so.
  if (options.name === undefined && (builtIn !== undefined || !isModuleName(name))) {
    throw new ScaffoldError(madeNameText(id, name))
  }
  if (!isModuleName(name)) throw new ScaffoldError(badNameText)
  if (builtIn !== undefined) throw new ScaffoldError(reservedNameText(builtIn))
  return { id, name }
}

// private keeps a module off npm by accident, and every version is exact, so the module builds
// with what it was tested with until the author changes one. The name has a prefix so a module
// whose id is react or vite doesn't share a name with one of its own dependencies. The tests run
// through bifrost-module test, which gives Vitest the framework's own config, so the module has no
// config file for Vite or Vitest.
function packageJSON(id: string, framework: string) {
  return {
    name: `bifrost-module-${id}`,
    private: true,
    type: 'module',
    packageManager,
    engines: { node: '>=26.13' },
    scripts: {
      build: 'bifrost-module build',
      dev: 'bifrost-module dev',
      test: 'bifrost-module build && bifrost-module test',
      typecheck: 'tsc --noEmit',
      lint: 'biome check',
      format: 'biome format --write',
    },
    dependencies: { [FRAMEWORK]: framework, react: versions.react },
    devDependencies: {
      '@biomejs/biome': versions['@biomejs/biome'],
      '@types/react': versions['@types/react'],
      typescript: versions.typescript,
      vite: versions.vite,
      vitest: versions.vitest,
    },
  }
}

// The module's own Biome config, with the rules the module workspace lints with: Biome's
// recommended set, with a non-null assertion and an explicit any as errors rather than the
// warnings Biome makes them by default. The formatter's on with the workspace's layout, so the
// module's code starts out formatted and stays that way if its author runs `biome format`, with
// its JSON files left as the scaffold writes them. It's written here rather than kept in the
// template, as a biome.json in the template would be a second root config inside the workspace,
// which Biome refuses, and this way its schema follows the pinned Biome.
function biomeJSON() {
  return {
    $schema: `https://biomejs.dev/schemas/${versions['@biomejs/biome']}/schema.json`,
    files: { includes: ['**/*.ts', '**/*.tsx'] },
    formatter: {
      enabled: true,
      indentStyle: 'space',
      indentWidth: 2,
      lineWidth: 100,
      lineEnding: 'lf',
    },
    javascript: {
      formatter: {
        quoteStyle: 'single',
        jsxQuoteStyle: 'double',
        semicolons: 'asNeeded',
        trailingCommas: 'all',
        arrowParentheses: 'asNeeded',
      },
    },
    json: { formatter: { enabled: false } },
    assist: { enabled: false },
    linter: {
      enabled: true,
      rules: {
        preset: 'recommended',
        style: { noNonNullAssertion: 'error' },
        suspicious: { noExplicitAny: 'error' },
      },
    },
  }
}

export interface StarterManifest {
  id: string
  name: string
  panels: { id: string; title: string }[]
}

// The manifest of a new module, which the tests also check with the framework's checkManifest: its
// starter's, under the module's own id and name, with the name as the title of its one panel.
export function moduleManifest(starter: StarterManifest, id: string, name: string) {
  const panels = starter.panels.map(panel => ({ ...panel, title: name }))
  return { ...starter, id, name, panels }
}
