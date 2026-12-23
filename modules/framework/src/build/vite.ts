// The bundle step, through Vite: the one file in the framework that imports Vite, and Rolldown with
// it, so moving to another bundler means rewriting this file and nothing else. It loads Vite only
// when a build runs, and gives back plain data: module.js's code, its hidden source map, the record
// of every module the bundle read, and every warning, or the errors when Rolldown refused. It also
// passes on Oxc's parser, which the syntax guard reads the final code with.
//
// The config is the SDK's own, with no config file in the module: the base a module's build and
// its tests share, the build's production settings, the release overlay (library mode, so
// module.js is one IIFE with nothing to load later and no browser preload helper, ES2026,
// minified, with a hidden map that leaves the code's bytes as they are) and, for the workspace's
// fixtures only, an overlay of aliases and plugins, merged with mergeConfig. bifrost-module test
// gives Vitest the same base with the test settings on top, through testing/vitest.config.ts, so
// this file never imports Vitest.
import { readFileSync } from 'node:fs'
import { isBuiltin } from 'node:module'
import { isAbsolute, resolve, sep } from 'node:path'

import type { InlineConfig, Logger, Plugin, Rollup } from 'vite'

import { checkVite } from './compiler/toolchain.ts'
import type { BuiltinImport, InputRecord, RecordedModule, Resolve } from './inputs.ts'
import { asksForWorker, standInIds } from './inputs.ts'
import type { Parse, SourceMap } from './syntax.ts'
import { sourcePlace } from './syntax.ts'

// The edition module.js is for. Vite 8.4.4, Rolldown 1.5.1 and Oxc all take ES2026, and the guard
// refuses the one form they keep that macOS 26.0 can't parse.
export const bundleTarget = 'es2026'

// What a warning or an error from the bundler says, with Rolldown's own code and fields as they
// came, apart from one about the module's own file, which is put back on the file as its author
// wrote it (onSource). level is error only when Rolldown refused the bundle.
export interface BundlerLog {
  readonly level: 'error' | 'warn'
  readonly message: string
  readonly code?: string
  readonly plugin?: string
  readonly pluginCode?: string
  readonly id?: string
  readonly exporter?: string
  readonly frame?: string
  readonly pos?: number
  readonly loc?: { readonly file?: string; readonly line: number; readonly column: number }
  // Rolldown's help from under its frame, a line each, kept when the frame comes off a log about
  // the module's own file (onSource), so it shows under the message as the finding's remedies.
  readonly remedies?: readonly string[]
}

// What the bundler changed without new syntax, which a classic script would run differently from
// how the code reads: import.meta emptied, a deferred import made eager, import.source() made a
// rejection. form is the guard's name for it, or null for another of Rolldown's unsupported
// features, which goes on as Rolldown's own.
export interface SemanticChange {
  readonly form: 'meta' | 'defer' | 'staticDefer' | 'source' | null
  readonly log: BundlerLog
}

// Only for the workspace's fixtures, never from the command: aliases, such as the SameBundle
// fixture's for the framework it declares, and plugins, such as its generated client.
export interface FixtureOverlay {
  readonly alias?: Readonly<Record<string, string>>
  readonly plugins?: readonly Plugin[]
}

export interface BundleRequest<T> {
  readonly root: string
  readonly entry: string
  readonly fixture?: FixtureOverlay
  // Called with the record once the bundle has read every module, or as far as it got when
  // Rolldown refused it, and with the bundler's own resolver, which only works while the bundle is
  // open.
  readonly inspect: (record: InputRecord, resolve: Resolve) => Promise<T>
}

export interface Bundled<T> {
  // module.js, or null when Rolldown refused the bundle.
  readonly code: string | null
  readonly map: SourceMap | null
  readonly record: InputRecord | null
  // What inspect gave, whether or not Rolldown refused the bundle, or null when it never ran.
  readonly inspected: T | null
  readonly logs: readonly BundlerLog[]
  readonly changes: readonly SemanticChange[]
}

type Vite = typeof import('vite')
let loaded: Promise<Vite> | undefined

// Vite as the module installed it: the framework's peer, which pnpm links to the module's own pin,
// checked before it loads.
const vite = (): Promise<Vite> => {
  loaded ??= (async () => {
    checkVite(import.meta.dirname)
    return import('vite')
  })()
  return loaded
}

// Oxc's parser, as Vite carries it.
export async function parser(): Promise<Parse> {
  return (await vite()).parseSync
}

// What a module's build and its tests share: the module's folder as the root, no .env files or
// public folder read from it, as module.js has no use for either, and JSX through React's automatic
// runtime, as the scaffold's tsconfig has it.
export function sharedConfig(root: string): InlineConfig {
  return {
    root,
    envDir: false,
    publicDir: false,
    clearScreen: false,
    oxc: { jsx: { runtime: 'automatic' } },
  }
}

// The config bifrost-module test runs Vitest with: the shared base, with each test file in Node,
// Vitest's functions imported rather than global, and spies, stubbed globals and stubbed env put
// back after every test, so nothing one test does reaches the next. Vitest's own defaults hold
// for the rest, such as which files are tests. It's plain data for Vitest's config loader, so this
// file still imports nothing of Vitest's.
export async function testConfig(root: string): Promise<Record<string, unknown>> {
  const { mergeConfig } = await vite()
  return mergeConfig(sharedConfig(root), {
    test: {
      environment: 'node',
      globals: false,
      restoreMocks: true,
      unstubGlobals: true,
      unstubEnvs: true,
    },
  })
}

// The stand-in Vite gives a Node built-in in a browser build, and the warning it gives with it.
const builtinStandIn = standInIds.builtin
const externalized = (each: BuiltinImport) =>
  `Module "${each.name}" has been externalized for browser compatibility, imported by ` +
  `"${each.importer}".`

// A stylesheet, by its extension, which Vite would compile into a CSS file beside module.js that
// Bifrost never loads. The plugin takes each one out of Vite's hands, as an empty module under
// the rule's stand-in id, so the input rule can refuse it by name rather than Vite failing on it
// in its own words.
const styleLanguages = /\.(?:css|less|sass|scss|styl|stylus|pcss|postcss|sss)$/

// What a module whose id asks for a worker loads as, in place of the worker Vite would build.
const emptyModule = 'export default undefined\n'

// The form Vite's asset plugin (vite:asset-import-meta-url) rewrites: it reads the file the path
// names, outside the bundle's record, and puts it in the code as a data URL, or emits it. This is
// the filter it runs with, as Vite 8.4.4 has it, which vite.test.ts holds to Vite's own. The filter
// reads the module's text as it is, so a module whose text matches it anywhere, in code, a string
// or a comment, is one the plugin looks at, and its own tokeniser can be led to take text in a
// template string or a comment for code.
export const assetUrlForm =
  /\bnew\s+URL\s*\(\s*('[^']+'|"[^"]+"|`[^`]+`)\s*,\s*import\.meta\.url\s*(?:,\s*)?\)/g
// What Vite's rewrite of that form, and of new Worker(new URL(...)), always leaves in the code.
export const rewriteMark = "'' + import.meta.url"
const marks = (code: string) => code.split(rewriteMark).length - 1

// The code with each match of the form changed where it names import.meta.url, so Vite's filter,
// and the worker plugin's, which needs the same text, no longer match anywhere in it and neither
// plugin looks at the module. Every character keeps its place, so the module's map still holds.
function defused(code: string): string {
  let text = code
  while (text.search(assetUrlForm) !== -1) {
    text = text.replace(assetUrlForm, match => {
      const at = match.lastIndexOf('import.meta.url')
      return `${match.slice(0, at)}import.meta.URL${match.slice(at + 'import.meta.url'.length)}`
    })
  }
  return text
}

// A worker is a bundle Vite builds on its own, with only the plugins worker.plugins gives it, so
// the recorder never sees what goes into it. This is the one plugin every such build gets, as a
// second guard behind the recorder, which stands in for an import that asks for a worker before
// Vite can build it: it notes the worker's entry for the rule to refuse and answers every import,
// the entry's own included, with an empty module, so the worker's build reads nothing at all.
function workerGuard(workers: string[]): Plugin {
  const empty = '\0bifrost:worker'
  return {
    name: 'bifrost:workers',
    enforce: 'pre',
    resolveId(source, importer) {
      if (importer === undefined) workers.push(source.split('?')[0] ?? source)
      return { id: empty, moduleSideEffects: false }
    },
    load: id => (id === empty ? emptyModule : null),
  }
}

export async function bundleWithVite<T>(request: BundleRequest<T>): Promise<Bundled<T>> {
  const { mergeConfig, build } = await vite()
  const root = resolve(request.root)
  const logs: BundlerLog[] = []
  const builtins: BuiltinImport[] = []
  const standIns: BuiltinImport[] = []
  const stylesheets: BuiltinImport[] = []
  const workers: string[] = []
  const assetUrls: BuiltinImport[] = []
  // Every module the recorder saw loaded, so one Rolldown read but then couldn't parse, which has
  // no code either, isn't taken for an import it left out.
  const loaded = new Set<string>()
  // What the plugin's hooks found, kept in one place as they run inside the build.
  const found: { record?: InputRecord; inspected?: T; failure?: { error: unknown } } = {}

  const recorder: Plugin = {
    name: 'bifrost:inputs',
    // Ahead of Vite's own resolver, which would otherwise answer for a built-in first.
    enforce: 'pre',
    // A Node built-in Vite stands in for is noted with its importer, as the stand-in's id names
    // neither. Only a name that is a built-in is looked at, and the hook answers nothing, so the
    // name then resolves exactly as it would without it and module.js comes out the same. A name
    // that asks for the stand-in itself is noted too, and a stylesheet is noted and stood in for.
    async resolveId(source, importer, options) {
      if (importer === undefined) return null
      if (source.startsWith(builtinStandIn)) standIns.push({ importer, name: source })
      if (styleLanguages.test(source.split('?')[0] ?? source)) {
        const resolved = await this.resolve(source, importer, { ...options, skipSelf: true })
        stylesheets.push({ importer, name: resolved?.id.split('?')[0] ?? source })
        return { id: standInIds.stylesheet, moduleSideEffects: false }
      }
      if (!isBuiltin(source)) return null
      const resolved = await this.resolve(source, importer, { ...options, skipSelf: true })
      if (resolved?.id.startsWith(builtinStandIn)) builtins.push({ importer, name: source })
      return null
    },
    // A module whose id asks for a worker, however it got that id, loads as an empty module here,
    // ahead of Vite's own worker plugin, so the worker is never built and the rule refuses it by
    // its id.
    load(id) {
      loaded.add(id)
      return id === standInIds.stylesheet || asksForWorker(id) ? emptyModule : null
    },
    // The rule judges what the bundle read even when Rolldown refused it, as Rolldown's errors
    // quote the files they're about and the rule says which of those can show.
    async buildEnd() {
      const ids = [...this.getModuleIds()]
      // Each module's importers, from both ends of each import, as Rolldown gives a module it
      // left out of the bundle no importers of its own, only the importer's importedIds.
      const importersOf = new Map<string, Set<string>>(ids.map(id => [id, new Set<string>()]))
      for (const id of ids) {
        const info = this.getModuleInfo(id)
        for (const each of [...(info?.importers ?? []), ...(info?.dynamicImporters ?? [])]) {
          importersOf.get(id)?.add(each)
        }
        for (const each of [
          ...(info?.importedIds ?? []),
          ...(info?.dynamicallyImportedIds ?? []),
        ]) {
          importersOf.get(each)?.add(id)
        }
      }
      const modules: RecordedModule[] = ids.map(id => ({
        id,
        importers: [...(importersOf.get(id) ?? [])].sort(byCodePoint),
        external: this.getModuleInfo(id)?.code == null && !loaded.has(id),
      }))
      const record = {
        modules: modules.sort((one, other) => byCodePoint(one.id, other.id)),
        builtins: [...builtins].sort(byImport),
        standIns: [...standIns].sort(byImport),
        stylesheets: [...stylesheets].sort(byImport),
        workers: [...new Set(workers)].sort(byCodePoint),
        assetUrls: [...assetUrls].sort(byImport),
      }
      found.record = record
      const resolveName = nameResolver((name, importer) =>
        this.resolve(name, importer, { skipSelf: true }),
      )
      try {
        found.inspected = await request.inspect(record, resolveName)
      } catch (error) {
        found.failure = { error }
      }
    },
  }

  const production: InlineConfig = {
    configFile: false,
    logLevel: 'silent',
    customLogger: logger(logs),
    // Production whatever NODE_ENV says: Vite reads it, and a build inside a Vitest worker sees
    // test, which would otherwise turn on the development export condition, JSX's development
    // runtime and import.meta.env.DEV, so module.js would differ from the command's.
    mode: 'production',
    define: {
      'process.env.NODE_ENV': '"production"',
      'import.meta.env.DEV': 'false',
      'import.meta.env.PROD': 'true',
    },
    // Vite puts every variable of the build's own environment whose name starts with the prefix
    // into import.meta.env, VITE_ unless it's told otherwise, where any dependency can read it.
    // No variable's name can start with =, as the first = in each entry ends its name, so none
    // gets in, and import.meta.env is BASE_URL, MODE, DEV, PROD and SSR and nothing else.
    envPrefix: '=',
    resolve: { conditions: ['module', 'browser', 'production'] },
    oxc: { jsx: { development: false } },
  }
  // The module's own files as Vite's transforms left them, each with the map back to what the
  // author wrote, so a log Rolldown places in that code can be put back in the file (onSource).
  // The module's own files are the ones outside node_modules by their real path, as the type check
  // counts them, so shared source in a workspace beside the module, or a package linked from one,
  // is the author's own here too. The filter keeps every installed dependency's code on
  // Rolldown's side, so the hook costs nothing there.
  const transformed = new Map<string, Transformed>()
  const sources: Plugin = {
    name: 'bifrost:sources',
    transform: {
      order: 'post',
      filter: { id: { exclude: /\/node_modules\// } },
      handler(code, id) {
        if (isAbsolute(id) && !id.includes('?') && !id.split(sep).includes('node_modules')) {
          const { sources, mappings } = this.getCombinedSourcemap()
          transformed.set(id, { code, map: { sources: sources.map(each => each ?? ''), mappings } })
        }
        return null
      },
    },
  }

  // Two guards on Vite's rewrite of new URL('<path>', import.meta.url). The first is a plain
  // plugin, so its transform runs after Vite's TypeScript one and right before the worker and
  // asset plugins' own, on the code they're given: it notes every match of the asset plugin's
  // filter, with the path, wherever the text is, and changes the match so Vite never reads the
  // file at all, as a rewrite it then can't parse would put the file in the error Rolldown shows.
  // The second runs after every transform and notes a module whose code has more of the rewrite's
  // mark than the first saw, so a rewrite of text the first didn't match is caught too. The rule
  // refuses both.
  const seenMarks = new Map<string, number>()
  const urlsBefore: Plugin = {
    name: 'bifrost:asset-urls',
    transform: {
      filter: { code: /import\.meta\.url/ },
      handler(code, id) {
        seenMarks.set(id, marks(code))
        const found = [...code.matchAll(assetUrlForm)]
        if (found.length === 0) return null
        for (const [, path = ''] of found) assetUrls.push({ importer: id, name: path.slice(1, -1) })
        return { code: defused(code), map: null }
      },
    },
  }
  const urlsAfter: Plugin = {
    name: 'bifrost:asset-urls-after',
    transform: {
      order: 'post',
      filter: { code: /import\.meta\.url/ },
      handler(code, id) {
        const seen = assetUrls.some(each => each.importer === id)
        if (!seen && marks(code) > (seenMarks.get(id) ?? 0))
          assetUrls.push({ importer: id, name: '' })
        return null
      },
    },
  }

  const release: InlineConfig = {
    plugins: [recorder, sources, urlsBefore, urlsAfter],
    worker: { plugins: () => [workerGuard(workers)] },
    build: {
      write: false,
      outDir: 'dist',
      emptyOutDir: false,
      copyPublicDir: false,
      reportCompressedSize: false,
      // The build's own 4 MiB limit applies instead.
      chunkSizeWarningLimit: Number.POSITIVE_INFINITY,
      modulePreload: false,
      target: bundleTarget,
      minify: true,
      sourcemap: 'hidden',
      watch: null,
      lib: {
        entry: resolve(root, request.entry),
        formats: ['iife'],
        // An entry that exports anything puts its exports on this global, as an IIFE needs a name
        // for them. A module's entry normally exports nothing, and then there's no global at all.
        name: '__bifrostModule',
        fileName: () => 'module.js',
      },
      rolldownOptions: {
        onLog(level, log) {
          if (level === 'warn') logs.push(plain('warn', log))
        },
        // Off, as it warns when plugins took a while, which is about how busy the Mac is and not
        // the module. Every other check keeps Rolldown's default.
        checks: { bundlerTimings: false },
        // Licence notices stay in module.js, as React's MIT licence asks of every copy, and the
        // guard never sees a comment.
        output: { comments: { legal: true } },
      },
    },
  }
  const fixture: InlineConfig = {
    resolve: { alias: { ...request.fixture?.alias } },
    plugins: [...(request.fixture?.plugins ?? [])],
  }

  let output: Rollup.RollupOutput
  try {
    const merged = mergeConfig(mergeConfig(sharedConfig(root), production), release)
    const built = await build(mergeConfig(merged, fixture))
    output = (Array.isArray(built) ? built[0] : built) as Rollup.RollupOutput
  } catch (error) {
    const errors = (error as { errors?: unknown }).errors
    if (found.failure !== undefined) throw found.failure.error
    if (!Array.isArray(errors)) throw error
    const refused = errors.map(each => plain('error', each as Rollup.RollupLog))
    const logged = [...refused, ...logs].map(log => onSource(log, transformed)).sort(byLog)
    const inspected = found.inspected ?? null
    return { ...nothing, record: found.record ?? null, inspected, logs: logged }
  }
  if (found.failure !== undefined) throw found.failure.error

  const chunks = output.output.filter(each => each.type === 'chunk')
  const [chunk] = chunks
  if (chunk === undefined || chunks.length !== 1) {
    throw new Error(`Vite made ${chunks.length} scripts, where a module is one.`)
  }
  const asset = output.output.find(each => each.type === 'asset' && each.fileName.endsWith('.map'))
  const raw = asset?.type === 'asset' ? (JSON.parse(String(asset.source)) as SourceMap) : null
  // The map names its sources from the out folder Vite would have written to.
  const map =
    raw === null ? null : { ...raw, sources: raw.sources.map(each => resolve(root, 'dist', each)) }
  const changes: SemanticChange[] = []
  const located = logs.map(log => onSource(log, transformed))
  const kept = located.filter(log => {
    const form = changedForm(log)
    if (form !== undefined) changes.push({ form, log })
    const covered = builtins.some(
      each => log.plugin === 'rolldown:vite-resolve' && log.message.startsWith(externalized(each)),
    )
    return form === undefined && !covered
  })
  return {
    code: chunk.code,
    map,
    record: found.record ?? null,
    inspected: found.inspected ?? null,
    logs: kept.sort(byLog),
    changes,
  }
}

const nothing = { code: null, map: null, inspected: null, changes: [] } as const

// The input rule's resolver over Rolldown's: the file a name leads to, or null. Rolldown's throws,
// rather than giving null, for a package whose exports have no root, such as @babel/runtime, so
// a name that doesn't resolve either way is null, and the rule looks elsewhere for the package.
export function nameResolver(
  resolveId: (name: string, importer: string) => Promise<{ id: string; external: unknown } | null>,
): Resolve {
  return async (name, importer) => {
    const found = await resolveId(name, importer).catch(() => null)
    return found === null || found.external !== false ? null : (found.id.split('?')[0] ?? null)
  }
}

// Which change a warning is, by Rolldown's code, or undefined for any other warning.
function changedForm(log: BundlerLog): SemanticChange['form'] | undefined {
  if (log.level !== 'warn') return undefined
  switch (log.code) {
    case 'EMPTY_IMPORT_META':
      return 'meta'
    case 'NON_EXTERNAL_SOURCE_PHASE_IMPORT':
      return 'source'
    case 'UNSUPPORTED_FEATURE':
      return /^`import defer`/.test(log.message) ? deferForm(log) : null
    default:
      return undefined
  }
}

// A deferred import, static or called: which one, read from the source where Rolldown says it is.
function deferForm(log: BundlerLog): 'defer' | 'staticDefer' {
  try {
    const { file, line, column } = log.loc ?? { line: 0, column: 0 }
    const text = readFileSync(file ?? log.id ?? '', 'utf8').split('\n')[line - 1] ?? ''
    return /^import\s+defer\b/.test(text.slice(column)) ? 'staticDefer' : 'defer'
  } catch {
    return 'defer'
  }
}

// Vite's own warnings, which don't go through Rolldown's log, collected rather than printed. Its
// progress lines aren't warnings, and an error always comes back as the build's own failure.
function logger(logs: BundlerLog[]): Logger {
  const warn = (message: string) => logs.push({ level: 'warn', message, plugin: 'vite' })
  const warned = new Set<string>()
  return {
    info: () => {},
    warn,
    warnOnce: message => {
      if (!warned.has(message)) warn(message)
      warned.add(message)
    },
    error: () => {},
    clearScreen: () => {},
    hasErrorLogged: () => false,
    hasWarned: false,
  }
}

// A log as plain data: Rolldown's fields as they came, less its own prefix on the message, which
// repeats the code or the plugin.
function plain(level: BundlerLog['level'], log: Rollup.RollupLog): BundlerLog {
  const { code, plugin, pluginCode, id, exporter, frame, pos, loc } = log
  const prefix = /^\[[^\]\n]+\] /
  const fields = { code, plugin, pluginCode, id, exporter, frame, pos, loc }
  const kept = Object.fromEntries(Object.entries(fields).filter(([, value]) => value !== undefined))
  return { level, ...kept, message: String(log.message).replace(prefix, '') }
}

// A file of the module's own after Vite's transforms, with the map back to the file as written.
interface Transformed {
  readonly code: string
  readonly map: SourceMap
}

// A log about one of the module's own files that Vite transformed, put back on the file as its
// author wrote it. Rolldown places a log in the transformed code, where TypeScript's types and the
// comments have gone and the lines have moved, so its line and column go back through the
// transform's map, or are left off when the map has nothing there, and its code frame, which
// shows that code with its own line numbers, is left off the message and the fields, as the place
// in front of the message says where it is. Rolldown's help from under the frame stays, as the
// log's remedies. Any other log is as Rolldown gave it.
function onSource(log: BundlerLog, transformed: ReadonlyMap<string, Transformed>): BundlerLog {
  const file = log.loc?.file ?? log.id
  const seen = file === undefined ? undefined : transformed.get(file)
  if (file === undefined || seen === undefined || log.loc === undefined) return log
  let written: string
  try {
    written = readFileSync(file, 'utf8')
  } catch {
    return log
  }
  if (written === seen.code) return log
  const { frame: _, pos: __, loc, ...rest } = log
  const place = sourcePlace(seen.map, loc.line - 1, loc.column)
  const [message = '', ...framed] = log.message.split('\n')
  const help = helpOf(framed)
  const kept = { ...rest, message, ...(help.length === 0 ? {} : { remedies: help }) }
  if (place === null) return { ...kept, id: file }
  return { ...kept, loc: { file, line: place.line, column: place.column - 1 } }
}

// The help under a code frame, from its line starting Help: to the end of the frame or a blank
// line in it, with the frame's gutter taken off each line, so the import path some of it lists
// keeps its own indentation.
function helpOf(framed: readonly string[]): string[] {
  const inside = framed.map(line => /^\s*\u2502 ?(.*)$/.exec(line)?.[1]?.trimEnd())
  const start = inside.findIndex(line => line?.startsWith('Help: '))
  if (start === -1) return []
  const help: string[] = []
  for (const line of inside.slice(start)) {
    if (line === undefined || line.trim() === '') break
    help.push(line)
  }
  return help
}

const byCodePoint = (one: string, other: string) => (one < other ? -1 : one > other ? 1 : 0)
const byImport = (one: BuiltinImport, other: BuiltinImport) =>
  byCodePoint(one.importer, other.importer) || byCodePoint(one.name, other.name)

// Warnings in the order of where they are and what they say, as Rolldown gives them in whatever
// order its parallel work finished.
function byLog(one: BundlerLog, other: BundlerLog): number {
  const key = (log: BundlerLog) =>
    [log.loc?.file ?? log.id ?? '', String(log.loc?.line ?? 0).padStart(9, '0'), log.code ?? '']
      .concat(String(log.loc?.column ?? 0).padStart(9, '0'), log.message)
      .join('\n')
  return byCodePoint(key(one), key(other))
}
