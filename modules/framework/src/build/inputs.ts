// The input rule: what goes into module.js is the module's own source and the packages it declares
// for run time, however deep, judged by which package owns each file once links are followed,
// whatever layout the package manager chose. It works on the bundler's record of what it read,
// every module and the modules that import it, and the Node built-ins it stood in for, and asks the
// bundler's own resolver where a declared name leads, through the one function the build passes
// in, so the only resolving done here is finding a file's package.json.
//
// For each module the bundle read, in the order of their ids:
// - A file inside the module's folder and outside its node_modules is the module's own, and one of
//   those in the out folder is refused.
// - Any other file belongs to the nearest folder above it whose package.json has a name, and one
//   with no such folder is outside the module's dependencies. An empty name names nothing.
// - The module's own files are the module's alone to import, so one that another package imports
//   is outside the module's dependencies, whatever that package declares.
// - Build and test tools, and the framework's Node-side code, never belong in module.js, whatever
//   a package.json says about them.
// - Each importer from another package has to declare the package: the module in dependencies or
//   optionalDependencies, any other package in those, peerDependencies or bundledDependencies. A
//   name the module only has in devDependencies is a development dependency.
// - The declared name has to lead, from the importer, to that same package's folder, so a folder
//   that calls itself react can't stand in for the real one. A package with no root export is
//   found through its package.json, or failing that the node_modules folders above the importer.
// - A module the bundler made itself passes only when it's on the closed list of the bundler's
//   own helpers. A Node built-in is refused, naming the importer and the built-in, unless the
//   importing package maps it to false in its browser field, and so is a stylesheet; their
//   stand-ins pass only for the imports the record says they stand in for.
// - A worker is refused, whether it came as an import with a worker query or as a bundle of its
//   own that Vite began, as the host has no Worker to start it with.
// - A module whose text holds new URL('<path>', import.meta.url) is refused, wherever the text
//   is, as Vite reads the file that names outside the record and puts it in the code, and so is
//   one whose code Vite was seen to rewrite that way.
//
// The rule also says whose text a finding can show, as Rolldown's errors and warnings quote the
// code they're about: a file it let in from every importer that reached it, and a file the bundle
// didn't read only when it's the module's own or belongs to a package the rule let in or a
// declared one. Anything else is refused as outside the module's dependencies in place of whatever
// would quote it.
import { existsSync, readFileSync, realpathSync } from 'node:fs'
import { dirname, isAbsolute, join, relative, sep } from 'node:path'

import type { Finding } from '../format.ts'

// One module the bundler read, by its id, with every module that imports it, statically or not.
// external is true for one it left out of the bundle, as it does an import it couldn't resolve.
export interface RecordedModule {
  readonly id: string
  readonly importers: readonly string[]
  readonly external: boolean
}

// A name a module imported, with the module: a Node built-in Vite gave its empty stand-in for, a
// name that asks for that stand-in itself, or a stylesheet, which the bundler stood in for.
export interface BuiltinImport {
  readonly importer: string
  readonly name: string
}

export interface InputRecord {
  readonly modules: readonly RecordedModule[]
  readonly builtins: readonly BuiltinImport[]
  readonly standIns: readonly BuiltinImport[]
  readonly stylesheets: readonly BuiltinImport[]
  // The entry of each worker bundle Vite began on its own, such as for new Worker(new URL(...)),
  // whose build read nothing, as the guard in it answers every import with an empty module.
  readonly workers: readonly string[]
  // Each module whose text holds the new URL('<path>', import.meta.url) form Vite's asset plugin
  // rewrites, with the path as it's written, or with an empty name when the form wasn't seen but
  // Vite's rewrite of it was.
  readonly assetUrls: readonly BuiltinImport[]
}

// Where a name leads from an importer, as the bundler's resolver finds it: the file's path, or
// null when it doesn't resolve or resolves to something outside the bundle.
export type Resolve = (name: string, importer: string) => Promise<string | null>

// What a package.json declares, as far as the rule reads it.
export interface Declarations {
  readonly name?: string
  readonly version?: string
  readonly dependencies?: Readonly<Record<string, string>>
  readonly optionalDependencies?: Readonly<Record<string, string>>
  readonly peerDependencies?: Readonly<Record<string, string>>
  readonly devDependencies?: Readonly<Record<string, string>>
  readonly bundledDependencies?: readonly string[] | boolean
  // A package's browser field, which can map a module it imports to false, an empty module.
  readonly browser?: string | Readonly<Record<string, string | false>>
  readonly bundleDependencies?: readonly string[] | boolean
}

export interface InputRuleOptions {
  // The module's folder.
  readonly root: string
  // The out folder, when the build has one.
  readonly out?: string
  // What the module declares when its folder has no package.json of its own. Only the
  // workspace's own fixtures pass it, never the public build.
  readonly declared?: Declarations
}

// The package a file belongs to, or the module itself.
export interface Owner {
  readonly name: string
  readonly version: string | null
  readonly dir: string
  readonly module: boolean
}

export interface Judged {
  // What the rule refuses, as findings.
  readonly findings: readonly Finding[]
  // The owner of every file the bundle read, by the file's path as the bundler gave it.
  readonly owners: ReadonlyMap<string, Owner>
  // What to give in place of a log or a finding about a file, by its path or the bundler's id for
  // it, when the file's text mustn't show: BF-INP-001 for the file, or null when it can show, as
  // it can for a name that isn't a file's path, such as a bundler helper's id.
  readonly outside: (name: string) => Finding | null
}

// The codes the rule refuses with.
export const inputCodes = Object.freeze({
  outside: 'BF-INP-001',
  undeclared: 'BF-INP-002',
  otherCopy: 'BF-INP-003',
  development: 'BF-INP-004',
  tool: 'BF-INP-005',
  outFolder: 'BF-INP-006',
  builtin: 'BF-INP-007',
  // A stylesheet, which module.js has no use for, as the host has no page to style. Its words
  // aren't approved yet, so its message is empty and its fields say which file.
  stylesheet: 'BF-INP-008',
  // A worker, which the host has no way to start. file is where it's imported, which the formatter
  // shows as the place, so the message only names the worker. When Vite began the worker from a
  // URL there's no import to name, so file is the worker itself. input is the worker's file.
  worker: 'BF-INP-009',
  // new URL('<path>', import.meta.url), which has Vite read the file the path names outside what
  // the rule judges. file is the module whose text holds it, which the formatter shows as the
  // place, so the words only say what to do. input is the path as written, or that module again
  // when only Vite's rewrite of it was seen.
  assetUrl: 'BF-INP-010',
})

// The queries that make Vite build a file as a worker of its own, in whatever order the query has
// its parts in: worker and sharedworker, which an import asks for, and worker_file, which Vite
// gives a worker's own entry. A part with a value counts too, as nothing else should ever name it.
const workerQuery = /(?:^|&)(?:worker|sharedworker|worker_file)(?:[=&]|$)/

// Whether a module id's query asks for a worker.
export function asksForWorker(id: string): boolean {
  const query = id.indexOf('?')
  return query !== -1 && workerQuery.test(id.slice(query + 1))
}

// The bundler's own helpers, by id, which the bundle may read without an owner: Rolldown's
// runtime, its helper for an import() of a template literal, which it resolves to the files the
// template can name, and the helpers of the Oxc runtime Rolldown carries that lower TypeScript's
// legacy decorators, which a module's tsconfig can ask for with experimentalDecorators, in their
// ES module form and the CommonJS one a file with no import or export gets. Their ids name the Oxc
// runtime's version, so a Vite that brings another refuses them until the list follows. Library
// mode leaves out Vite's browser preload helper, so it's not here, and nothing else without an
// owner passes.
const oxcHelpers = ['decorate', 'decorateMetadata', 'decorateParam'].flatMap(name => [
  `\0@oxc-project+runtime@0.163.0/helpers/esm/${name}.js`,
  `\0@oxc-project+runtime@0.163.0/helpers/${name}.js`,
])
export const bundlerHelpers: readonly string[] = Object.freeze([
  '\0rolldown/runtime.js',
  '\0rolldown_dynamic_import_helper.js',
  ...oxcHelpers,
])

// The ids the bundler stands in under: Vite's for every Node built-in in a browser build, which is
// that id alone in production and that id with the built-in's name after a colon otherwise, and
// the Vite layer's for a stylesheet. Each passes only for the imports the record says it stands
// in for.
export const standInIds = Object.freeze({
  builtin: '__vite-browser-external',
  stylesheet: '\0bifrost:stylesheet',
})
const builtinStandIn = standInIds.builtin

// Bundlers, test runners, compilers and their parts, which never belong in module.js.
const toolNames = [
  'vite',
  'vitest',
  'rolldown',
  'esbuild',
  'typescript',
  'react-refresh',
  'lightningcss(?:-.+)?',
  'postcss',
  '@vitest/.+',
  '@rolldown/.+',
  '@esbuild/.+',
  '@vitejs/.+',
  '@oxc-project/.+',
  '@types/.+',
  '@biomejs/.+',
]
const tools = new RegExp(`^(?:${toolNames.join('|')})$`)
const framework = '@bifrost-modules/module-framework'
// The framework's code that runs in Node: the build, the test harness, the release, Eir, the dev
// command, the bifrost-module command and the formatter, which are what tsconfig.build-node.json
// compiles with Node's types, as inputs.test.ts holds them to be.
const frameworkTools =
  /^(?:lib|src)\/(?:(?:build|testing|release|eir|dev)\/|(?:cli|format)\.[jt]s$)/

export async function checkInputs(
  record: InputRecord,
  options: InputRuleOptions,
  resolve: Resolve,
): Promise<Judged> {
  const root = realPath(options.root) ?? options.root
  const out = options.out === undefined ? null : realPath(options.out)
  const own = readPackage(root) ?? options.declared ?? {}
  const { packages, ownerOf } = ownership(root, own)
  const owners = new Map<string, Owner>()
  const found = new Map<string, Finding>()
  const shown = (path: string) => relative(root, path).split(sep).join('/')
  // One finding for each text, so a package an importing package doesn't declare is named once
  // however many of its files it reads, and one for each place and file when the text doesn't say
  // which, as when there's no text yet or BF-INP-010's, which reads the same wherever it is.
  const refuse = (finding: Finding, byPlace = finding.message === '') => {
    const { code, file, message, input } = finding
    const key = byPlace ? `${code}\n${file}\n${input}` : `${code}\n${message}`
    if (!found.has(key)) found.set(key, finding)
  }
  // Each file the bundle read, by its real path, with whether the rule let it in from every
  // importer, and the folders of the packages, the module's among them, it let a file in from.
  const letIn = new Map<string, boolean>()
  const judge = (file: string, passed: boolean) =>
    letIn.set(file, (letIn.get(file) ?? true) && passed)
  const letInFrom = new Set<string>([root])

  // The file a module id names, with any query left off, or null for one that isn't a file.
  const fileOf = (id: string): string | null => {
    const path = id.split('?')[0] ?? id
    return isAbsolute(path) ? realPath(path) : null
  }
  const judged = new Map<string, Owner | null>()
  const ownerOfId = (id: string): Owner | null => {
    if (!judged.has(id)) {
      const file = fileOf(id)
      judged.set(id, file === null ? null : ownerOf(file))
    }
    return judged.get(id) ?? null
  }

  // Where a package's name leads from a file of another, cached by the importing package.
  const located = new Map<string, string | null>()
  const leadsTo = async (name: string, importer: string, from: Owner): Promise<string | null> => {
    const key = `${from.dir}\n${name}`
    if (!located.has(key)) {
      const real =
        realPath((await resolve(name, importer)) ?? '') ??
        realPath((await resolve(`${name}/package.json`, importer)) ?? '') ??
        realPath(installed(name, importer) ?? '')
      located.set(key, real === null ? null : (ownerOf(real)?.dir ?? null))
    }
    return located.get(key) ?? null
  }

  // A stand-in passes only for imports the record says it stands in for: Vite's for a built-in
  // the importer imported, by name when the id has one, and the stylesheet one for a stylesheet.
  const standsIn = (id: string, importers: readonly string[]): boolean => {
    const named = id.startsWith(`${builtinStandIn}:`) ? id.slice(builtinStandIn.length + 1) : null
    const accounted = (list: readonly BuiltinImport[]) =>
      importers.length > 0 &&
      importers.every(importer =>
        list.some(each => each.importer === importer && (named === null || each.name === named)),
      )
    if (id === standInIds.stylesheet) return accounted(record.stylesheets)
    return (id === builtinStandIn || named !== null) && accounted(record.builtins)
  }

  for (const { id, importers, external } of [...record.modules].sort(byId)) {
    const first = [...importers].sort(compare).find(each => fileOf(each) !== null)
    const at = first === undefined ? null : shown(fileOf(first) ?? first)
    if (asksForWorker(id)) {
      const file = fileOf(id)
      const input = file === null ? id.replace('\0', '') : shown(file)
      refuse({
        code: inputCodes.worker,
        file: at ?? input,
        message: cantBundleWorker(input),
        input,
      })
      continue
    }
    if (bundlerHelpers.includes(id) || standsIn(id, importers)) continue
    const file = external ? null : fileOf(id)
    const owner = file === null ? null : ownerOf(file)
    if (file === null || owner === null) {
      const input = file === null ? id.replace('\0', '') : shown(file)
      refuse({ code: inputCodes.outside, file: at ?? input, message: cantBundle(input), input })
      if (file !== null) judge(file, false)
      continue
    }
    owners.set(id.split('?')[0] ?? id, owner)
    const input = shown(file)
    const where = at ?? input
    if (owner.module && out !== null && inside(out, file)) {
      const message = `Can't bundle ${input}. It's in the output folder.`
      refuse({ code: inputCodes.outFolder, file: where, message, input })
      judge(file, false)
      continue
    }
    const inPackage = relative(owner.dir, file).split(sep).join('/')
    if (!owner.module && (tools.test(owner.name) || isFrameworkTool(owner, inPackage))) {
      const message = `Can't bundle ${owner.name}/${inPackage}. It's a build or test tool.`
      refuse({ code: inputCodes.tool, file: where, message, package: owner.name, input })
      judge(file, false)
      continue
    }
    let passed = true
    for (const importer of [...importers].sort(compare)) {
      const from = ownerOfId(importer)
      const importerFile = fileOf(importer)
      if (from === null || importerFile === null || from.dir === owner.dir) continue
      if (owner.module) {
        refuse({
          code: inputCodes.outside,
          file: shown(importerFile),
          message: cantBundle(input),
          input,
        })
        passed = false
        continue
      }
      const declarations = packages.get(from.dir) ?? {}
      const fields = { file: shown(importerFile), package: owner.name, input }
      if (!declares(declarations, owner.name, from.module)) {
        if (from.module && Object.hasOwn(declarations.devDependencies ?? {}, owner.name)) {
          const message = `Can't bundle ${owner.name}/${inPackage}. It's a development dependency.`
          refuse({ code: inputCodes.development, ...fields, message })
        } else {
          const importing = from.name === '' ? shown(importerFile) : from.name
          const message = `${importing} doesn't declare ${owner.name} as a dependency.`
          refuse({ code: inputCodes.undeclared, ...fields, importer: importing, message })
        }
        passed = false
        continue
      }
      if ((await leadsTo(owner.name, importer, from)) !== owner.dir) {
        const message = `${input} resolves to a different copy of ${owner.name}.`
        refuse({ code: inputCodes.otherCopy, ...fields, message })
        passed = false
      }
    }
    judge(file, passed)
    if (letIn.get(file) === true) letInFrom.add(owner.dir)
  }
  const importingFile = (importer: string) => {
    const file = fileOf(importer)
    return file === null ? importer.replace('\0', '') : shown(file)
  }
  for (const { importer, name } of [...record.builtins].sort(byImporter)) {
    // A built-in the importing package maps to false in its browser field is one it says it does
    // without in a browser build, and the bundler gives it an empty module, so no Node API runs.
    if (mapsToFalse(ownerOfId(importer), packages, name)) continue
    const importing = importingFile(importer)
    const message = `${importing} imports ${name}. Bifrost modules can't use Node.js APIs.`
    refuse({ code: inputCodes.builtin, file: importing, message, builtin: name })
  }
  for (const { importer, name } of [...record.standIns].sort(byImporter)) {
    const input = name.replace('\0', '')
    refuse({
      code: inputCodes.outside,
      file: importingFile(importer),
      message: cantBundle(input),
      input,
    })
  }
  for (const { importer, name } of [...record.stylesheets].sort(byImporter)) {
    const file = fileOf(name)
    const input = file === null ? name.replace('\0', '') : shown(file)
    refuse({ code: inputCodes.stylesheet, file: importingFile(importer), message: '', input })
  }
  // A worker Vite began as a bundle of its own has no import in the record to name it by, so the
  // worker's own file is where it's refused.
  for (const entry of [...record.workers].sort(compare)) {
    const input = importingFile(entry)
    refuse({ code: inputCodes.worker, file: input, message: cantBundleWorker(input), input })
  }
  for (const { importer, name } of [...record.assetUrls].sort(byImporter)) {
    const file = importingFile(importer)
    const input = name === '' ? file : name
    refuse({ code: inputCodes.assetUrl, file, message: newUrlUnsupported, input }, true)
  }
  // A file the bundle read shows only when the rule let it in. One it didn't read, such as the
  // package.json the resolver failed on, shows only when it belongs to the module, to a package
  // the rule let a file in from, or to one that the module or such a package declares and that's
  // where Node would find it from there.
  const declaredBy = (owner: Owner) =>
    [...letInFrom].some(dir => {
      const json = packages.get(dir)
      if (json == null || !declares(json, owner.name, dir === root)) return false
      const found = installed(owner.name, join(dir, 'package.json'))
      return found !== null && realPath(dirname(found)) === owner.dir
    })
  const outside = (name: string): Finding | null => {
    const path = name.split('?')[0] ?? name
    if (!isAbsolute(path)) return null
    const file = realPath(path) ?? path
    const owner = ownerOf(file)
    const known = letIn.get(file)
    if (known ?? (owner !== null && (letInFrom.has(owner.dir) || declaredBy(owner)))) return null
    const input = shown(file)
    return { code: inputCodes.outside, file: input, message: cantBundle(input), input }
  }
  return { findings: [...found.values()], owners, outside }
}

// What a check of the module's types may show. The check reads more than the bundle does, such as
// TypeScript's libs and every declaration file a package's types lead to, and its diagnostics quote
// the code they're about, so a file can show only when the module owns it, or when it belongs to
// the framework or the TypeScript doing the check, to a package the module declares, its
// devDependencies among them, as a type-only import of one never reaches the bundle, to one those
// declare in turn, or to the type package of any of them, each where Node would find it from the
// package that declares it. A file outside every package is never in it. The check gives no
// importers, so it's judged by owner alone.
export interface TypeView {
  // BF-INP-001 for a file outside the view, by its full path, or null for one in it.
  readonly outside: (file: string) => Finding | null
}

export function typeView(options: {
  readonly root: string
  readonly framework: string
  readonly typescript: string | null
}): TypeView {
  const root = realPath(options.root) ?? options.root
  const own = readPackage(root) ?? {}
  const { ownerOf } = ownership(root, own)
  const inView = new Set<string>()
  const pending = [root, options.framework, options.typescript].flatMap(dir => {
    const real = dir === null ? null : realPath(dir)
    return real === null ? [] : [real]
  })
  for (let dir = pending.pop(); dir !== undefined; dir = pending.pop()) {
    if (inView.has(dir)) continue
    inView.add(dir)
    const json = dir === root ? own : (readPackage(dir) ?? {})
    const development = dir === root ? Object.keys(own.devDependencies ?? {}) : []
    for (const name of [...declaredNames(json, dir === root), ...development]) {
      for (const each of [name, typePackageOf(name)]) {
        const found = each === null ? null : installed(each, join(dir, 'package.json'))
        const real = found === null ? null : realPath(dirname(found))
        if (real !== null && !inView.has(real)) pending.push(real)
      }
    }
  }
  return {
    outside(path) {
      const file = realPath(path) ?? path
      const owner = ownerOf(file)
      // A file in the module's node_modules that no package there names is no package's, though
      // the nearest package.json above it is the module's.
      const shows =
        owner !== null && (owner.module || (owner.dir !== root && inView.has(owner.dir)))
      if (shows) return null
      const input = relative(root, file).split(sep).join('/')
      return { code: inputCodes.outside, file: input, message: cantBundle(input), input }
    },
  }
}

const cantBundle = (input: string) =>
  `Can't bundle ${input}. It's outside the module's dependencies.`

const cantBundleWorker = (input: string) =>
  `Can't bundle ${input}. Bifrost modules don't support workers.`

const newUrlUnsupported =
  "Bifrost modules don't support new URL(\u2026, import.meta.url). Remove it from code, comments " +
  'and strings.'

// Who owns a file: the module, for one inside its folder and outside its node_modules, and
// otherwise the nearest folder above it whose package.json has a name, or no one. Each package.json
// read on the way is kept by its folder, the module's own among them.
function ownership(root: string, own: Declarations) {
  const self: Owner = {
    name: own.name ?? '',
    version: own.version ?? null,
    dir: root,
    module: true,
  }
  const packages = new Map<string, Declarations | null>([[root, own]])
  const named = new Map<string, Owner | null>()
  const packageOf = (file: string): Owner | null => {
    const seen: string[] = []
    let dir = dirname(file)
    let owner: Owner | null | undefined
    for (;;) {
      owner = named.get(dir)
      if (owner !== undefined) break
      seen.push(dir)
      const json = readPackage(dir)
      packages.set(dir, json)
      if (json?.name !== undefined && json.name !== '') {
        owner = { name: json.name, version: json.version ?? null, dir, module: false }
        break
      }
      if (dirname(dir) === dir) {
        owner = null
        break
      }
      dir = dirname(dir)
    }
    for (const each of seen) named.set(each, owner)
    return owner
  }
  const ownerOf = (file: string): Owner | null =>
    inside(root, file) && !inside(join(root, 'node_modules'), file) ? self : packageOf(file)
  return { packages, ownerOf }
}

// Whether a package.json declares a name: the module's dependencies and optionalDependencies, and
// for any other package those, its peerDependencies and its bundledDependencies too. The empty
// name is never declared, as no package has it.
function declares(json: Declarations, name: string, module: boolean): boolean {
  return name !== '' && declaredNames(json, module).includes(name)
}

// Every name a package.json declares, as declares reads it.
function declaredNames(json: Declarations, module: boolean): string[] {
  const lists = [json.dependencies, json.optionalDependencies]
  if (!module) lists.push(json.peerDependencies)
  const named = lists.flatMap(list => Object.keys(list ?? {}))
  const bundled = module
    ? []
    : [json.bundledDependencies, json.bundleDependencies].flatMap(list =>
        Array.isArray(list) ? list : [],
      )
  return [...new Set([...named, ...bundled])].filter(name => name !== '')
}

// The package that holds a package's types when it doesn't ship its own, as @types/react does
// react's, or null for a type package itself.
function typePackageOf(name: string): string | null {
  if (name.startsWith('@types/')) return null
  return `@types/${name.startsWith('@') ? name.slice(1).replace('/', '__') : name}`
}

// Whether the importing package's browser field maps the built-in, as it was written or without
// node:, to false.
function mapsToFalse(
  owner: Owner | null,
  packages: ReadonlyMap<string, Declarations | null>,
  name: string,
): boolean {
  const browser = owner === null ? undefined : packages.get(owner.dir)?.browser
  if (typeof browser !== 'object' || browser === null) return false
  const bare = name.startsWith('node:') ? name.slice('node:'.length) : name
  return browser[name] === false || browser[bare] === false
}

function isFrameworkTool(owner: Owner, inPackage: string): boolean {
  return owner.name === framework && frameworkTools.test(inPackage)
}

// The folder of a package a file would get from the node_modules folders above it, as Node looks.
function installed(name: string, importer: string): string | null {
  for (let dir = dirname(importer); ; dir = dirname(dir)) {
    const json = join(dir, 'node_modules', name, 'package.json')
    if (existsSync(json)) return json
    if (dirname(dir) === dir) return null
  }
}

function readPackage(dir: string): Declarations | null {
  try {
    const json: unknown = JSON.parse(readFileSync(join(dir, 'package.json'), 'utf8'))
    return typeof json === 'object' && json !== null && !Array.isArray(json)
      ? (json as Declarations)
      : null
  } catch {
    return null
  }
}

function realPath(path: string): string | null {
  try {
    return realpathSync.native(path)
  } catch {
    return null
  }
}

const inside = (dir: string, path: string) => path === dir || path.startsWith(dir + sep)

// By code point, as the formatter orders, so the order never depends on the locale.
const byId = (one: RecordedModule, other: RecordedModule) => compare(one.id, other.id)
const byImporter = (one: BuiltinImport, other: BuiltinImport) =>
  compare(one.importer, other.importer) || compare(one.name, other.name)
const compare = (one: string, other: string) => (one < other ? -1 : one > other ? 1 : 0)
