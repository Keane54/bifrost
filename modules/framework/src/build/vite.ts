// The bundle step, through Vite: the one file in the framework that imports Vite, and Rolldown with
// it, so moving to another bundler means rewriting this file and nothing else. It loads Vite only
// when a build runs, and gives back plain data: module.js's code, its hidden source map, the record
// of every module the bundle read, and every warning, or the errors when Rolldown refused. It also
// passes on Oxc's parser, which the syntax guard reads the final code with.
//
// The config is the SDK's own, with no config file in the module: a base, the release overlay
// (library mode, so module.js is one IIFE with nothing to load later and no browser preload
// helper, ES2026, minified, with a hidden map that leaves the code's bytes as they are) and, for
// the workspace's fixtures only, an overlay of aliases and plugins, merged with mergeConfig.
import { readFileSync } from 'node:fs'
import { isBuiltin } from 'node:module'
import { resolve } from 'node:path'

import type { InlineConfig, Logger, Plugin, Rollup } from 'vite'

import type { BuiltinImport, InputRecord, RecordedModule, Resolve } from './inputs.ts'
import type { Parse, SourceMap } from './syntax.ts'

// The edition module.js is for. Vite 8.4.4, Rolldown 1.5.1 and Oxc all take ES2026, and the guard
// refuses the one form they keep that macOS 26.0 can't parse.
export const bundleTarget = 'es2026'

// What a warning or an error from the bundler says, with Rolldown's own code and fields as they
// came. level is error only when Rolldown refused the bundle.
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
  // Called with the record once the bundle has read every module, and with the bundler's own
  // resolver, which only works while the bundle is open.
  readonly inspect: (record: InputRecord, resolve: Resolve) => Promise<T>
}

export interface Bundled<T> {
  // module.js, or null when Rolldown refused the bundle.
  readonly code: string | null
  readonly map: SourceMap | null
  readonly record: InputRecord | null
  readonly inspected: T | null
  readonly logs: readonly BundlerLog[]
  readonly changes: readonly SemanticChange[]
}

type Vite = typeof import('vite')
let loaded: Promise<Vite> | undefined

// Vite as the module installed it: the framework's peer, which pnpm links to the module's own pin.
const vite = (): Promise<Vite> => {
  loaded ??= import('vite')
  return loaded
}

// Oxc's parser, as Vite carries it.
export async function parser(): Promise<Parse> {
  return (await vite()).parseSync
}

// The stand-in Vite gives a Node built-in in a browser build, and the warning it gives with it.
const builtinStandIn = '__vite-browser-external'
const externalized = (each: BuiltinImport) =>
  `Module "${each.name}" has been externalized for browser compatibility, imported by ` +
  `"${each.importer}".`

export async function bundleWithVite<T>(request: BundleRequest<T>): Promise<Bundled<T>> {
  const { mergeConfig, build } = await vite()
  const root = resolve(request.root)
  const logs: BundlerLog[] = []
  const builtins: BuiltinImport[] = []
  // What the plugin's hooks found, kept in one place as they run inside the build.
  const found: { record?: InputRecord; inspected?: T; failure?: { error: unknown } } = {}

  const recorder: Plugin = {
    name: 'bifrost:inputs',
    // Ahead of Vite's own resolver, which would otherwise answer for a built-in first.
    enforce: 'pre',
    // A Node built-in Vite stands in for is noted with its importer, as the stand-in's id names
    // neither. Only a name that is a built-in is looked at, and the hook answers nothing, so the
    // name then resolves exactly as it would without it and module.js comes out the same.
    async resolveId(source, importer, options) {
      if (importer === undefined || !isBuiltin(source)) return null
      const resolved = await this.resolve(source, importer, { ...options, skipSelf: true })
      if (resolved?.id.startsWith(builtinStandIn)) builtins.push({ importer, name: source })
      return null
    },
    async buildEnd(error) {
      if (error !== undefined) return
      const modules: RecordedModule[] = [...this.getModuleIds()].map(id => {
        const info = this.getModuleInfo(id)
        const importers = new Set([...(info?.importers ?? []), ...(info?.dynamicImporters ?? [])])
        return { id, importers: [...importers].sort(byCodePoint), external: info?.code == null }
      })
      const sorted = modules.sort((one, other) => byCodePoint(one.id, other.id))
      const record = { modules: sorted, builtins: [...builtins].sort(byImport) }
      found.record = record
      const resolveName: Resolve = async (name, importer) => {
        const found = await this.resolve(name, importer, { skipSelf: true })
        return found === null || found.external !== false ? null : (found.id.split('?')[0] ?? null)
      }
      try {
        found.inspected = await request.inspect(record, resolveName)
      } catch (error) {
        found.failure = { error }
      }
    },
  }

  const base: InlineConfig = {
    configFile: false,
    root,
    envDir: false,
    publicDir: false,
    logLevel: 'silent',
    customLogger: logger(logs),
    clearScreen: false,
    // Production whatever NODE_ENV says: Vite reads it, and a build inside a Vitest worker sees
    // test, which would otherwise turn on the development export condition, JSX's development
    // runtime and import.meta.env.DEV, so module.js would differ from the command's.
    mode: 'production',
    define: {
      'process.env.NODE_ENV': '"production"',
      'import.meta.env.DEV': 'false',
      'import.meta.env.PROD': 'true',
    },
    resolve: { conditions: ['module', 'browser', 'production'] },
    oxc: { jsx: { runtime: 'automatic', development: false } },
  }
  const release: InlineConfig = {
    plugins: [recorder],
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
      },
    },
  }
  const fixture: InlineConfig = {
    resolve: { alias: { ...request.fixture?.alias } },
    plugins: [...(request.fixture?.plugins ?? [])],
  }

  let output: Rollup.RollupOutput
  try {
    const built = await build(mergeConfig(mergeConfig(base, release), fixture))
    output = (Array.isArray(built) ? built[0] : built) as Rollup.RollupOutput
  } catch (error) {
    const errors = (error as { errors?: unknown }).errors
    if (found.failure !== undefined) throw found.failure.error
    if (!Array.isArray(errors)) throw error
    const refused = errors.map(each => plain('error', each as Rollup.RollupLog))
    const logged = [...refused, ...logs].sort(byLog)
    return { ...nothing, record: found.record ?? null, logs: logged }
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
  const kept = logs.filter(log => {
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
