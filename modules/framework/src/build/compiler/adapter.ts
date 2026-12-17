// The only place the build tools talk to the TypeScript compiler, through its public
// typescript/sync API. A session reads the module's own tsconfig, so its strictness, JSX, module
// resolution and paths all apply, finds the declaration file the SDK's import leads to, and checks
// the project with that one file replaced in memory by a filesystem layer over the real disk.
// Everything that leaves here is plain data, read before the snapshot it came from goes. Reads go
// to the disk as usual, but a write or a removal stops the compiler, so a check can never change
// the project.
import { createHash } from 'node:crypto'
import { existsSync, readFileSync, realpathSync, statSync } from 'node:fs'
import { dirname, isAbsolute, join, relative, sep } from 'node:path'

import {
  getCombinedNodeFlags,
  getLeadingCommentRanges,
  getTokenAtPosition,
  getTrailingCommentRanges,
  isBindingElement,
  isElementAccessExpression,
  isIdentifier,
  isNoSubstitutionTemplateLiteral,
  isObjectBindingPattern,
  isParenthesizedExpression,
  isPropertyAccessExpression,
  isStringLiteral,
  isVariableDeclaration,
  NodeFlags,
} from 'typescript/ast'
import type { Node, SourceFile } from 'typescript/ast'
import { createFileSystemLayer, serverFS } from 'typescript/fs'
import type { FileSystemCallbacks } from 'typescript/fs'
import {
  API,
  DiagnosticCategory,
  ModuleKind,
  SymbolFlags,
  flattenDiagnosticMessage,
  sortAndDeduplicateDiagnostics,
} from 'typescript/sync'
import type {
  Checker,
  Diagnostic,
  ParsedCommandLine,
  Program,
  Snapshot,
  Symbol as CompilerSymbol,
  SyntheticProjectId,
} from 'typescript/sync'

import type { SdkBinding } from './catalogue.ts'
import { ModuleCompilerError } from './requirements.ts'
import { header, headOf, libFolderAt } from './widening.ts'
import type { Cause, Reference, Widening } from './widening.ts'

// The module's files, as full paths, with the folder's real path, as the compiler reports real
// paths.
export interface ProjectFiles {
  readonly root: string
  readonly tsconfig: string
  readonly entry: string
}

export type Category = 'error' | 'warning' | 'suggestion' | 'message'

export interface FoundDiagnostic {
  readonly code: number
  readonly category: Category
  readonly file: string | undefined
  // Both count from 1.
  readonly line: number | undefined
  readonly column: number | undefined
  readonly message: string
  // For a call TypeScript says might be undefined, when the callee leads back to a call declared
  // in the replaced client file: that call as Interface.member, and where its name is in the
  // module's code.
  readonly member?: { readonly key: string; readonly line: number; readonly column: number }
  // Set on TypeScript's second error for the same callee, "'x' is possibly 'undefined'" or "Object
  // is possibly 'undefined'", which it gives beside the call's own when it works out the type of a
  // declaration from the call, so it can go with the call's.
  readonly twin?: true
  // Set on a call a // @ts-ignore or // @ts-expect-error hid from TypeScript, to the directive
  // that hid it.
  readonly suppressedBy?: Directive
}

export type Directive = 'ts-ignore' | 'ts-expect-error'

// A module file the type check doesn't look at, by its full path: one that turns checking off
// with // @ts-nocheck, JavaScript the settings don't check, or a file a referenced project holds,
// which the program reads but leaves to that project, so a capability call in it can't be checked
// either. For a referenced project's file, project is that project's tsconfig.
export interface UncheckedFile {
  readonly file: string
  readonly reason: 'ts-nocheck' | 'checkJs' | 'references'
  readonly project?: string
}

// What a check of a program found: TypeScript's diagnostics, and the module's files it didn't
// check, which a result without diagnostics would otherwise hide.
export interface Found {
  readonly diagnostics: FoundDiagnostic[]
  readonly unchecked: UncheckedFile[]
}

// TypeScript's "Cannot invoke an object which is possibly 'undefined'", which an unguarded call to
// an optional function gets, and the two errors it can give the same callee again: "'x' is
// possibly 'undefined'" for a name, and "Object is possibly 'undefined'" for anything else.
const possiblyUndefinedCall = 2722
const possiblyUndefinedName = 18048
const possiblyUndefinedObject = 2532

const readOnly: FileSystemCallbacks = {
  directoryExists: serverFS.useOS,
  fileExists: serverFS.useOS,
  getAccessibleEntries: serverFS.useOS,
  readFile: serverFS.useOS,
  realpath: serverFS.useOS,
  stat: serverFS.useOS,
  writeFile: serverFS.error,
  removeFile: serverFS.error,
}

const categories: Record<number, Category> = {
  [DiagnosticCategory.Error]: 'error',
  [DiagnosticCategory.Warning]: 'warning',
  [DiagnosticCategory.Suggestion]: 'suggestion',
  [DiagnosticCategory.Message]: 'message',
}

interface Loaded {
  readonly files: ProjectFiles
  // The tsconfig of the project that checks the entry, which can be one the given tsconfig
  // references, with its parsed settings.
  readonly tsconfig: string
  readonly config: ParsedCommandLine
  // The settings the program is made with: the project's own, with noCheck always off.
  readonly options: ParsedCommandLine['options']
  // Whether the settings check for null and undefined, which an unguarded optional call's error
  // needs, so a capability check means nothing without it.
  readonly nullChecks: boolean
  readonly rootFiles: readonly string[]
  // Each file of a project the checked one references, directly or through another, with that
  // project's tsconfig and the tsconfig that holds the reference to it.
  readonly referenced: ReadonlyMap<string, Referenced>
  // The SDK's types entry and the client file beside it that gets replaced, when the module's
  // entry can import the SDK at all.
  readonly sdk: { readonly entry: string; readonly client: string } | undefined
  readonly binding: SdkBinding
  // The settings and inputs the program was made from, to tell whether they've changed.
  readonly settings: string
}

// The project that lists a file a referenced project holds, and the tsconfig that references it.
interface Referenced {
  readonly project: string
  readonly from: string
}

// A tsconfig and its parsed settings.
interface Project {
  readonly tsconfig: string
  readonly config: ParsedCommandLine
}

interface Baseline {
  readonly snapshot: Snapshot
  readonly program: Program<SyntheticProjectId>
  // The client declarations the program was made with.
  readonly declarations: string
  // Every file the program read, with its size and time, or for the module's own files the hash
  // of the text the program holds, to tell whether the project on disk has moved on.
  readonly stamps: string
}

// One compiler process and at most one project's baseline. Nothing here is shared between
// sessions, and close releases the snapshot and the process.
export class CompilerSession {
  readonly #api: API
  #loaded: Loaded | undefined
  #baseline: Baseline | undefined
  #closed = false

  private constructor(api: API) {
    this.#api = api
  }

  static open(root: string): CompilerSession {
    // The compiler's client writes a timing report when it closes if TS_API_TIMING_DIR is set,
    // which would break the rule that a check writes nothing, so the variable is held back while
    // the client and its process start, which is when it's read.
    const timing = process.env.TS_API_TIMING_DIR
    delete process.env.TS_API_TIMING_DIR
    try {
      return new CompilerSession(new API({ cwd: root, fs: readOnly }))
    } finally {
      if (timing !== undefined) process.env.TS_API_TIMING_DIR = timing
    }
  }

  // Reads the project's settings and finds the SDK's client file.
  load(files: ProjectFiles, sdk: SdkBinding): void {
    this.#loaded = this.#read(files, sdk)
  }

  // Whether the loaded settings let a capability check work, which needs strictNullChecks.
  get nullChecks(): boolean {
    return this.#require().nullChecks
  }

  // The tsconfig of the project the check uses.
  get tsconfig(): string {
    return this.#require().tsconfig
  }

  // Makes a fresh program for the loaded project with the given client declarations, which later
  // derived checks start from.
  baseline(declarations: string): void {
    const loaded = this.#require()
    this.#dropBaseline()
    const { config, options, rootFiles } = loaded
    const snapshot = this.#api.createSnapshot({
      fileSystem: createFileSystemLayer(loaded.sdk ? [[loaded.sdk.client, declarations]] : []),
      createPrograms: [
        {
          rootFiles,
          compilerOptions: options,
          options: {
            projectReferences: config.projectReferences,
            configFileParsingDiagnostics: config.errors,
          },
        },
      ],
    })
    const [program] = snapshot.operation.createdPrograms
    this.#baseline = {
      snapshot,
      program,
      declarations,
      stamps: stampsOf(program, loaded.files.root, name => program.getSourceFile(name)?.text),
    }
    this.#confirmSdk(program, declarations)
  }

  // The baseline's diagnostics.
  diagnostics(): Found {
    const baseline = this.#requireBaseline()
    return this.#found(baseline.snapshot, baseline.program, baseline.declarations)
  }

  // The project with other client declarations, checked in a snapshot derived from the baseline,
  // which keeps its own program and answer.
  derive(declarations: string): Found {
    const loaded = this.#require()
    const baseline = this.#requireBaseline()
    // The layer marks the synthetic program dirty, and the snapshot only rebuilds a dirty program
    // it's asked to, so without ensurePrograms the derived snapshot hands back the baseline's
    // program and its stale diagnostics, both ways round, whatever change notifications say. This
    // keeps the compiler's lazy, incremental rebuild. A change of settings or root files never gets
    // here: isCurrent sees it, and the module compiler starts a fresh session rather than
    // reconfigure this program, which is simpler and costs about the same. The dirty check refuses
    // a program that wasn't rebuilt, so a stale answer can't get through unnoticed.
    //
    // The snapshot also remembers how each import resolved, lookups that found nothing included,
    // and what each package.json said, none of which the baseline's stamps cover, so a module
    // made since the check, or a package pointing its types elsewhere, would leave the preview
    // answering for the project as it was. invalidateAll makes the rebuild read the disk again,
    // and keeps the parsed files that haven't changed. The same goes when there's no SDK to
    // replace, which still rebuilds rather than repeat the baseline's answer.
    const derived = baseline.snapshot.update({
      ...(loaded.sdk === undefined ? {}
        : { fileSystem: createFileSystemLayer([[loaded.sdk.client, declarations]]) }),
      fileNotifications: { invalidateAll: true },
      ensurePrograms: [baseline.program.id],
    })
    try {
      const project = derived.getProject(baseline.program.id)
      if (project === undefined || project.dirty) {
        throw new Error("Module compiler internal error: a derived program wasn't rebuilt.")
      }
      this.#confirmSdk(project.program, declarations)
      return this.#found(derived, project.program, declarations)
    } finally {
      derived.dispose()
    }
  }

  // Whether the project on disk is still the one the baseline was made from: the same settings,
  // root files and SDK, and every file it read unchanged, with the module's own files as the
  // program read them.
  isCurrent(files: ProjectFiles, sdk: SdkBinding): boolean {
    const loaded = this.#loaded
    const baseline = this.#baseline
    if (loaded === undefined || baseline === undefined) return false
    const now = this.#read(files, sdk)
    if (now.settings !== loaded.settings) return false
    return stampsOf(baseline.program, files.root, onDisk) === baseline.stamps
  }

  // Spike for N26: how the baseline's program is wider than the given lib list, the module
  // config's, allows. A lib file outside the list's closure comes back with the /// <reference
  // lib> that brought it in, or with the tsconfig when the settings did, and a global value that
  // no allowed lib file, the SDK or the module's own files declare comes back grouped by the
  // package that declares it, with the /// <reference types> or types setting that brought that
  // package in, when there's one. It looks at what's in the program, not at what the module
  // uses, so it can't tell a leak the module leans on from one it never touches. A program with
  // nothing extra costs one look at the lib files' folder, the head of lib.es5.d.ts and one
  // request for the globals in scope; only a wider one has its files' references read.
  widening(allowed: readonly string[]): Widening[] {
    const loaded = this.#require()
    const { root } = loaded.files
    const { program } = this.#requireBaseline()
    const names = program.getSourceFileNames()
    const canonical = (file: string) => this.#api.getCanonicalFileName(file)
    // The compiler's own lib files are the lib.*.d.ts files in the folder of the first one its
    // metadata marks as a default library file, so a dependency's file that happens to be called
    // lib.something.d.ts isn't one.
    const named = names.flatMap(name => {
      const lib = /(?:^|[\\/])lib\.([^\\/]+)\.d\.ts$/.exec(name)?.[1]
      return lib === undefined ? [] : [{ lib: lib.toLowerCase(), name }]
    })
    const first = named.find(({ name }) => program.getSourceFileMetadata(name)?.isDefaultLibrary)
    if (first === undefined) return []
    const libFolder = dirname(first.name)
    const libs = new Map(named.flatMap(({ lib, name }) =>
      dirname(name) === libFolder ? [[lib, name] as const] : []))
    const folder = libFolderAt(libFolder)
    const wanted = new Set(allowed.map(lib => lib.toLowerCase()))
    const others = [...libs.keys()].filter(lib => !wanted.has(lib))
    const reached = folder.reachable(wanted, others)
    const extra = new Set(others.filter(lib => !reached.has(lib)))
    const pathsOf = (chosen: Iterable<string>) => new Set([...chosen].flatMap(lib => {
      const file = libs.get(lib)
      return file === undefined ? [] : [canonical(file)]
    }))
    const libPaths = pathsOf(libs.keys())
    const extraPaths = pathsOf(extra)

    // Every global value in scope at the top of the entry that no allowed lib file, the SDK or
    // the module's own files declare, grouped by the package declaring it.
    const packages = new PackageLookup()
    const packageOf = (file: string) => packages.of(realPath(file))
    const own = (file: string) => {
      const inside = relative(root, file)
      return !inside.startsWith('..') && !inside.split(sep).includes('node_modules')
    }
    const groups = new Map<string, { names: Set<string>; file: string }>()
    const entry = program.getSourceFile(loaded.files.entry)
    if (entry !== undefined) {
      const byPath = new Map(names.map(name => [canonical(name), name]))
      const sdk = loaded.sdk === undefined ? undefined : packageOf(loaded.sdk.entry)
      const { checker } = program.getProject()
      for (const symbol of checker.getSymbolsInScope(entry, SymbolFlags.Value)) {
        // An ambient module such as "fs" isn't a global a module's code can name.
        if (symbol.name.startsWith('"')) continue
        const paths = symbol.declarations.map(handle => handle.path as string)
        // A global only the compiler's libs declare is the lib check's: fine when one of them is
        // allowed, and an extra lib's finding, such as SharedArrayBuffer, when none is.
        if (paths.length === 0 || paths.every(path => libPaths.has(path))) continue
        if (paths.some(path => libPaths.has(path) && !extraPaths.has(path))) continue
        const files = paths.flatMap(path => {
          const file = byPath.get(path)
          return file === undefined || libPaths.has(path) ? [] : [file]
        })
        if (files.some(file => own(file) || (sdk !== undefined && packageOf(file) === sdk))) {
          continue
        }
        const [declaring] = files
        if (declaring === undefined) continue
        const where = packageOf(declaring) ?? declaring
        const group = groups.get(where) ?? { names: new Set<string>(), file: declaring }
        group.names.add(symbol.name)
        groups.set(where, group)
      }
    }
    if (extra.size === 0 && groups.size === 0) return []

    // Every reference in a file that isn't one of the compiler's own libs, read from the top of
    // the file on disk, which is where TypeScript reads them too.
    const references: (Reference & { readonly file: string })[] = []
    for (const name of names) {
      if (libPaths.has(canonical(name))) continue
      const text = headOf(name)
      if (text === undefined) continue
      for (const each of header(text).references) references.push({ ...each, file: name })
    }
    // The types reference that best explains how a package got in: one in the module's own
    // files, then one in a package the module's package.json names, then any other, as a
    // package's own dependencies often point back at it, as undici-types does at Node's types.
    const direct = directDependencies(root)
    const rank = (file: string) => {
      if (own(file)) return 0
      const at = packageOf(file)
      const name = at === undefined ? undefined : packages.name(at)
      return name !== undefined && direct.has(name) ? 1 : 2
    }
    const brought = (name: string | undefined) => {
      if (name === undefined) return undefined
      const naming = references.filter(each =>
        each.kind === 'types' && (name === each.name || name === `@types/${each.name}`))
      return naming.sort((a, b) => rank(a.file) - rank(b.file))[0]
    }
    // What brought a package in: a types reference in the module or a package it names, then
    // the tsconfig's own types, then a reference anywhere else.
    const types = (loaded.options.types ?? []) as readonly string[]
    const cause = (name: string | undefined): Cause | undefined => {
      const by = brought(name)
      const setting = types.some(each => name === each || name === `@types/${each}`)
      if (by !== undefined && (rank(by.file) < 2 || !setting)) {
        return { file: by.file, line: by.line, reference: `types="${by.name}"` }
      }
      return setting ? { file: loaded.tsconfig, line: null } : undefined
    }
    const via = (file: string): Pick<Widening, 'via'> => {
      const at = packageOf(file)
      const by = cause(at === undefined ? undefined : packages.name(at))
      return by === undefined || by.file === file ? {} : { via: by }
    }

    const found: Widening[] = []
    const explained = new Set<string>()
    for (const each of references) {
      if (each.kind !== 'lib') continue
      const adds = [...folder.closure([each.name])].filter(lib => extra.has(lib))
      if (adds.length === 0) continue
      for (const lib of adds) explained.add(lib)
      found.push({
        kind: 'lib',
        adds: adds.filter(lib => folder.declares(lib)).sort(),
        file: each.file,
        line: each.line,
        reference: `lib="${each.name}"`,
        ...via(each.file),
      })
    }
    const unexplained = [...extra].filter(lib => !explained.has(lib) && folder.declares(lib))
    if (unexplained.length > 0) {
      found.push({ kind: 'lib', adds: unexplained.sort(), file: loaded.tsconfig, line: null })
    }

    // Globals nothing brought in by name came with a declare global in a package something
    // imports, which needs no reference, so the file declaring the first of them stands in.
    for (const [where, group] of groups) {
      const adds = [...group.names].sort()
      const by = cause(packages.name(where)) ?? { file: group.file, line: null }
      found.push({ kind: 'global', adds, ...by })
    }
    return found
  }

  close(): void {
    if (this.#closed) return
    this.#closed = true
    try {
      this.#dropBaseline()
    } finally {
      this.#api.close()
    }
  }

  #dropBaseline(): void {
    const baseline = this.#baseline
    this.#baseline = undefined
    if (baseline !== undefined && !baseline.snapshot.isDisposed()) baseline.snapshot.dispose()
  }

  #require(): Loaded {
    if (this.#closed || this.#loaded === undefined) {
      throw new Error('Module compiler internal error: no project is loaded.')
    }
    return this.#loaded
  }

  #requireBaseline(): Baseline {
    if (this.#baseline === undefined) {
      throw new Error('Module compiler internal error: no baseline.')
    }
    return this.#baseline
  }

  #read(files: ProjectFiles, sdk: SdkBinding): Loaded {
    const { tsconfig, config } = this.#owner(files)
    // noCheck only says not to check the types, which is the one thing this is for, so it's always
    // off here. So is disableSourceOfProjectReferenceRedirect, which the program does honour: it
    // would put a built referenced project's declarations in place of its source, and the calls in
    // it would go unchecked without a word. strictNullChecks is left as the project has it, as
    // turning it on would add errors all over code the project's own tsc passes, so the module
    // compiler reports that instead. TypeScript 7 is strict when the settings don't say, and
    // extends is already folded in.
    const options = {
      ...config.options,
      noCheck: false,
      disableSourceOfProjectReferenceRedirect: false,
    }
    const nullChecks = config.options.strictNullChecks ?? config.options.strict ?? true
    // The entry is checked even when the tsconfig's include leaves it out, as it's what gets built.
    const rootFiles = config.fileNames.some(name => name === files.entry)
      ? [...config.fileNames]
      : [...config.fileNames, files.entry]
    const resolver = this.#api.createModuleResolver(options)
    let resolved: string | undefined
    try {
      resolved = resolver.resolveModuleName(sdk.specifier, dirname(files.entry)).resolvedModule
        ?.resolvedFileName
    } finally {
      resolver.dispose()
    }
    let found: Loaded['sdk']
    if (resolved !== undefined) {
      const client = join(dirname(resolved), sdk.clientDeclaration)
      if (!existsSync(client)) {
        const { specifier, clientDeclaration } = sdk
        const text = `${specifier} has no ${clientDeclaration}. Update ${specifier}.`
        throw new ModuleCompilerError(text)
      }
      found = { entry: resolved, client }
    }
    const referenced = this.#referenced(tsconfig, config)
    const settings = JSON.stringify([tsconfig, config, rootFiles, [...referenced], found, files])
    return {
      files,
      tsconfig,
      config,
      options,
      nullChecks,
      rootFiles,
      referenced,
      sdk: found,
      binding: sdk,
      settings,
    }
  }

  // The project that checks the entry: the given tsconfig when it includes the entry, or else the
  // first project it references, depth first, that does, as an editor picks one. A solution-style
  // tsconfig, with references and no files of its own, has no settings for the entry, so it's
  // refused when none of its projects includes the entry. Any other tsconfig checks the entry with
  // its own settings, as when its include just leaves the entry out.
  #owner(files: ProjectFiles): { tsconfig: string; config: ParsedCommandLine } {
    const given = this.#api.parseConfigFile(files.tsconfig)
    const seen = new Set([files.tsconfig])
    const visit = (tsconfig: string, config: ParsedCommandLine): Project | undefined => {
      if (config.fileNames.some(name => name === files.entry)) return { tsconfig, config }
      for (const next of this.#references(config, seen)) {
        const found = visit(next.tsconfig, next.config)
        if (found !== undefined) return found
      }
      return undefined
    }
    const found = visit(files.tsconfig, given)
    if (found !== undefined) return found
    if (given.fileNames.length === 0 && (given.projectReferences?.length ?? 0) > 0) {
      const [tsconfig, entry] = [files.tsconfig, files.entry]
        .map(file => fromRoot(files.root, file))
      throw new ModuleCompilerError(
        `No project in ${tsconfig} includes ${entry}. ` +
          'Add it to the include of the project that builds it.',
      )
    }
    return { tsconfig: files.tsconfig, config: given }
  }

  // The projects a tsconfig references that haven't been seen yet, parsed. A reference to a folder
  // means the tsconfig.json in it, as TypeScript has it, and one that can't be read is left to the
  // program's own diagnostics.
  #references(config: ParsedCommandLine, seen: Set<string>): Project[] {
    const found: Project[] = []
    for (const { path } of config.projectReferences ?? []) {
      const tsconfig = path.endsWith('.json') ? path : join(path, 'tsconfig.json')
      if (seen.has(tsconfig)) continue
      seen.add(tsconfig)
      try {
        found.push({ tsconfig, config: this.#api.parseConfigFile(tsconfig) })
      } catch {
        continue
      }
    }
    return found
  }

  // Every file of the projects the checked one references, directly or through others, with the
  // tsconfig of the first project to list it and the tsconfig that references that project. The
  // program reads them, as the bundle does, but TypeScript leaves their checking to their own
  // project, even a file the checked project includes too, the entry among them, as tsc -p does.
  #referenced(tsconfig: string, config: ParsedCommandLine): Map<string, Referenced> {
    const files = new Map<string, Referenced>()
    const seen = new Set([tsconfig])
    const pending = this.#references(config, seen).map(next => ({ next, from: tsconfig }))
    for (let each = pending.shift(); each !== undefined; each = pending.shift()) {
      const { next, from } = each
      for (const name of next.config.fileNames) {
        if (!files.has(name)) files.set(name, { project: next.tsconfig, from })
      }
      const more = this.#references(next.config, seen)
      pending.push(...more.map(inner => ({ next: inner, from: next.tsconfig })))
    }
    return files
  }

  // The SDK's import has to lead to the declarations the session gave it: when the program has
  // the SDK's types, it has the replaced client file with exactly that text, so a path mapping that
  // sends the import elsewhere can't slip past the check, and it holds no other copy of the SDK.
  #confirmSdk(program: Program, declarations: string): void {
    const { sdk, binding, files } = this.#require()
    const { specifier, clientDeclaration } = binding
    this.#confirmOneCopy(program)
    if (sdk === undefined || program.getSourceFile(sdk.entry) === undefined) return
    const fromEntry = program.getResolvedModule(files.entry, specifier, ModuleKind.ESNext)
    if (fromEntry !== undefined && fromEntry.resolvedFileName !== sdk.entry) {
      throw new ModuleCompilerError('The SDK path changed during the check. Run the check again.')
    }
    const client = program.getSourceFile(sdk.client)
    if (client === undefined) {
      throw new ModuleCompilerError(
        `${specifier} doesn't use ${clientDeclaration} for its client. Update ${specifier}.`,
      )
    }
    if (client.text !== declarations) {
      throw new Error("Module compiler internal error: the client file wasn't replaced.")
    }
  }

  // Another copy of the SDK, which any file can reach through a nested node_modules, a path
  // mapping or an alias, keeps its own client where every call is there, so calls through it would
  // pass unchecked. Every file the program holds is traced by its real path to its package, so a
  // folder reached through two links is one package, and a package with the SDK's name that isn't
  // the one the entry resolves is refused. preserveSymlinks can still make the program read the
  // SDK's own client a second time under another path, which the layer doesn't replace, so that's
  // refused too, as is a reference to the project that builds the SDK, which makes the program read
  // the SDK's source, client and all, in place of the declarations the import resolves to.
  #confirmOneCopy(program: Program): void {
    const { sdk, binding, files, tsconfig, referenced, options } = this.#require()
    const { specifier } = binding
    const packages = new PackageLookup()
    const expected = sdk === undefined ? undefined : packages.of(realPath(sdk.entry))
    const client = sdk === undefined ? undefined : realPath(sdk.client)
    for (const name of program.getSourceFileNames()) {
      if (!isAbsolute(name)) continue
      const real = realPath(name)
      if (real === client && name !== sdk?.client) {
        const inside = expected === undefined ? undefined : relative(expected, real)
        const spelled = inside !== undefined && name.endsWith(`${sep}${inside}`)
          ? name.slice(0, -inside.length - 1) : name
        const [at, settings] = [spelled, tsconfig].map(file => fromRoot(files.root, file))
        throw new ModuleCompilerError(
          `${specifier} is reached at ${at} too, where the check can't replace its client. ` +
            (options.preserveSymlinks === true
              ? `Turn off preserveSymlinks in ${settings}.`
              : 'Use one SDK path. Check your imports and tsconfig paths.'),
        )
      }
      const found = packages.of(real)
      // Source a reference puts in place of the declarations is a non-declaration file outside
      // the module's own folder, so the module's own files and declaration files don't count.
      const builder = found === expected && !isDeclaration(name) && isOutside(files.root, name)
        ? referenced.get(name) : undefined
      if (expected !== undefined && builder !== undefined) {
        const [from, to] = [builder.from, builder.project].map(file => fromRoot(files.root, file))
        throw new ModuleCompilerError(
          `${from} references ${to}, which builds ${specifier}, so capability calls can't be ` +
            'checked. Remove the reference.',
        )
      }
      if (found === undefined || found === expected || packages.name(found) !== specifier) continue
      const [copy, entry] = [found, files.entry].map(file => fromRoot(files.root, file))
      throw new ModuleCompilerError(expected === undefined
        ? `${entry} doesn't resolve ${specifier}, but another file reaches a copy at ${copy}. ` +
          'Install one copy, and check tsconfig paths.'
        : `${specifier} at ${copy} isn't the copy ${entry} resolves. ` +
          'Keep one copy installed, and check tsconfig paths.')
    }
  }

  #found(
    snapshot: Snapshot,
    program: Program<SyntheticProjectId>,
    declarations: string,
  ): Found {
    const loaded = this.#require()
    const diagnostics = this.#collect(program)
    return {
      diagnostics: merged(diagnostics, this.#hidden(snapshot, program, declarations, diagnostics)),
      unchecked: uncheckedFiles(program, loaded),
    }
  }

  // The SDK calls a // @ts-ignore or // @ts-expect-error hides: TypeScript drops the error the
  // capability check rests on, but the call still fails on a host that lacks it. TypeScript can't
  // be asked to leave its directives out, so when a module file has one, the program is checked a
  // second time with the @ of each directive swapped for a space, which keeps every position where
  // it was, and the SDK calls only that check finds are the hidden ones. Nothing else from it is
  // used, so a directive goes on hiding every other error, as TypeScript intends, and a module
  // without directives never pays for the second check.
  #hidden(
    snapshot: Snapshot,
    program: Program<SyntheticProjectId>,
    declarations: string,
    found: readonly FoundDiagnostic[],
  ): FoundDiagnostic[] {
    const loaded = this.#require()
    const files = directivesIn(program, loaded)
    if (files.size === 0) return []
    const client: [string, string][] = loaded.sdk === undefined ? []
      : [[loaded.sdk.client, declarations]]
    const texts = [...files].map(([name, { text }]): [string, string] => [name, text])
    const plain = snapshot.update({
      fileSystem: createFileSystemLayer([...client, ...texts]),
      ensurePrograms: [program.id],
    })
    try {
      const project = plain.getProject(program.id)
      if (project === undefined || project.dirty) {
        throw new Error("Module compiler internal error: a derived program wasn't rebuilt.")
      }
      this.#confirmSdk(project.program, declarations)
      const seen = new Set(found.map(callOf))
      const hidden: FoundDiagnostic[] = []
      for (const each of this.#collect(project.program)) {
        if (each.member === undefined || each.twin === true || seen.has(callOf(each))) continue
        const directives = files.get(each.file ?? '')?.directives ?? []
        const above = directives.filter(({ line }) => line < (each.line ?? 0)).at(-1)
        const suppressedBy = (above ?? directives[0])?.kind
        if (suppressedBy !== undefined) hidden.push({ ...each, suppressedBy })
      }
      return hidden
    } finally {
      plain.dispose()
    }
  }

  // The diagnostics tsc would give for the program, in the same order of precedence: settings and
  // syntax first, and the types only when those are clean.
  #collect(program: Program): FoundDiagnostic[] {
    let all: Diagnostic[] = [
      ...program.getConfigFileParsingDiagnostics(),
      ...program.getSyntacticDiagnostics(),
    ]
    if (all.length === 0) {
      all = [...program.getProgramDiagnostics(), ...program.getGlobalDiagnostics()]
    }
    if (all.length === 0) all = [...program.getSemanticDiagnostics()]
    const { checker } = program.getProject()
    const client = this.#loaded?.sdk?.client
    const clientKey = client === undefined ? undefined : this.#api.getCanonicalFileName(client)
    const sorted = sortAndDeduplicateDiagnostics(all)
    // The calls that reach the client, by the callee TypeScript's error spans, so a second error
    // for the same callee can be told apart from one about anything else.
    const members = new Map<string, NonNullable<FoundDiagnostic['member']>>()
    for (const diagnostic of sorted) {
      if (clientKey === undefined || diagnostic.code !== possiblyUndefinedCall) continue
      const member = memberOf(program, checker, diagnostic, clientKey)
      if (member !== undefined) members.set(spanOf(diagnostic), member)
    }
    return sorted.map(diagnostic => {
      const start = diagnostic.startPosition
      const found: FoundDiagnostic = {
        code: diagnostic.code,
        category: categories[diagnostic.category] ?? 'error',
        file: diagnostic.fileName,
        line: start === undefined ? undefined : start.line + 1,
        column: start === undefined ? undefined : start.character + 1,
        message: flattenDiagnosticMessage(diagnostic, '\n'),
      }
      const member = members.get(spanOf(diagnostic))
      if (member === undefined) return found
      if (diagnostic.code === possiblyUndefinedCall) return { ...found, member }
      const again = [possiblyUndefinedName, possiblyUndefinedObject].includes(diagnostic.code)
      return again ? { ...found, member, twin: true } : found
    })
  }
}

// The call a possibly-undefined error is about, when its callee leads back to a member declared in
// the replaced client file: a property access such as bifrost.slack.search, an element access with
// the name written out, such as bifrost.slack['search'], either in parentheses, or a const that
// holds one, directly or destructured. Anything else, such as a let, a parameter or a
// conditional, keeps TypeScript's own error, as the callee's source can't be pinned down.
function memberOf(
  program: Program,
  checker: Checker,
  diagnostic: Diagnostic,
  clientKey: string,
): FoundDiagnostic['member'] {
  if (diagnostic.fileName === undefined) return
  const file = program.getSourceFile(diagnostic.fileName)
  if (file === undefined) return
  let callee = spanned(file, diagnostic.pos, diagnostic.end)
  while (callee !== undefined && isParenthesizedExpression(callee)) callee = callee.expression
  if (callee === undefined) return
  let name: Node
  let symbol: CompilerSymbol | undefined
  if (isPropertyAccessExpression(callee)) {
    name = callee.name
    symbol = checker.getSymbolAtLocation(callee.name)
  } else if (isElementAccessExpression(callee)) {
    const argument = callee.argumentExpression
    if (!isStringLiteral(argument) && !isNoSubstitutionTemplateLiteral(argument)) return
    name = argument
    symbol = checker.getSymbolAtLocation(argument)
  } else if (isIdentifier(callee)) {
    name = callee
    symbol = heldBy(checker, checker.getSymbolAtLocation(callee))
  } else {
    return
  }
  const key = declaredIn(symbol, clientKey)
  if (key === undefined) return
  return { key, ...position(file, name.getStart(file)) }
}

// The node that runs exactly from start to end, which is what a diagnostic about an expression
// spans, found from the last token in it upwards.
function spanned(file: SourceFile, start: number, end: number): Node | undefined {
  for (let node: Node | undefined = getTokenAtPosition(file, end - 1); node !== undefined;
    node = node.parent) {
    if (node.end > end) return undefined
    if (node.end === end && node.getStart(file) === start) return node
  }
  return undefined
}

// A diagnostic's file and the stretch of it the diagnostic covers.
function spanOf(diagnostic: Diagnostic): string {
  return `${diagnostic.fileName ?? ''}\0${diagnostic.pos}\0${diagnostic.end}`
}

// What a const holds, when it's set straight from a property access or destructured from one.
function heldBy(checker: Checker, symbol: CompilerSymbol | undefined): CompilerSymbol | undefined {
  const [handle, ...more] = symbol?.declarations ?? []
  if (handle === undefined || more.length > 0) return
  const declaration = handle.resolve()
  if (declaration === undefined) return
  if (isVariableDeclaration(declaration)) {
    const initializer = declaration.initializer
    if (!isConst(declaration) || initializer === undefined) return
    if (!isPropertyAccessExpression(initializer)) return
    return checker.getSymbolAtLocation(initializer.name)
  }
  if (isBindingElement(declaration) && declaration.dotDotDotToken === undefined) {
    const pattern = declaration.parent
    const variable = pattern.parent
    if (!isObjectBindingPattern(pattern) || !isVariableDeclaration(variable)) return
    if (!isConst(variable) || variable.initializer === undefined) return
    const property = declaration.propertyName ?? declaration.name
    if (property === undefined || !isIdentifier(property)) return
    const type = checker.getTypeAtLocation(variable.initializer)
    return checker.getPropertyOfType(type, property.text)
  }
  return undefined
}

function isConst(declaration: Node): boolean {
  return (getCombinedNodeFlags(declaration) & NodeFlags.Const) !== 0
}

// The member as Interface.member when every declaration of it is in the replaced client file.
function declaredIn(symbol: CompilerSymbol | undefined, clientKey: string): string | undefined {
  if (symbol === undefined || symbol.declarations.length === 0) return
  if (!symbol.declarations.every(handle => handle.path === clientKey)) return
  const owner = symbol.getParent()
  return owner === undefined ? undefined : `${owner.name}.${symbol.name}`
}

// The line and column of an offset in a file, both from 1. The offset and the column count UTF-16
// code units, as TypeScript's positions and editors do, so a character outside the Basic
// Multilingual Plane, such as an emoji, counts as two.
function position(file: SourceFile, offset: number): { line: number; column: number } {
  const { line, character } = file.getLineAndCharacterOfPosition(offset)
  return { line: line + 1, column: character + 1 }
}

// A call that reaches the client, by its file, member and place, which is the same in a program
// whose directives were taken out, as that keeps every position.
function callOf(found: FoundDiagnostic): string {
  const { member } = found
  return member === undefined ? ''
    : `${found.file ?? ''}\0${member.key}\0${member.line}\0${member.column}`
}

// The hidden calls in among the others, each before the first diagnostic that comes after it in
// TypeScript's order, by file and then by place.
function merged(found: FoundDiagnostic[], hidden: FoundDiagnostic[]): FoundDiagnostic[] {
  const all = [...found]
  for (const each of hidden) {
    const later = all.findIndex(other => comesAfter(other, each))
    all.splice(later === -1 ? all.length : later, 0, each)
  }
  return all
}

function comesAfter(other: FoundDiagnostic, each: FoundDiagnostic): boolean {
  const [a, b] = [other.file ?? '', each.file ?? '']
  if (a !== b) return a > b
  const [lineA, lineB] = [other.line ?? 0, each.line ?? 0]
  return lineA > lineB || (lineA === lineB && (other.column ?? 0) > (each.column ?? 0))
}

// A module file's text with its directives taken out, and where they were.
interface Directed {
  readonly text: string
  readonly directives: { readonly line: number; readonly kind: Directive }[]
}

// The module's own files whose comments hold a // @ts-ignore or // @ts-expect-error, each with
// its text with the @ of each directive swapped for a space, and the directives by line. A
// directive counts when it's in a comment with nothing but slashes, asterisks and spaces before
// it on its line, which covers every form TypeScript reads; a mention in a string, or in the
// middle of a comment, doesn't.
function directivesIn(program: Program, loaded: Loaded): Map<string, Directed> {
  const found = new Map<string, Directed>()
  for (const name of program.getSourceFileNames()) {
    const inside = relative(loaded.files.root, name)
    if (inside.startsWith('..') || inside.split(sep).includes('node_modules')) continue
    if (/\.d\.[cm]?ts$/.test(name) || !/\.[cm]?[jt]sx?$/.test(name)) continue
    if (loaded.referenced.has(name)) continue
    const file = program.getSourceFile(name)
    if (file === undefined || !/@ts-(?:ignore|expect-error)/.test(file.text)) continue
    let text = file.text
    const directives: Directed['directives'] = []
    for (const match of file.text.matchAll(/@ts-(ignore|expect-error)/g)) {
      if (!isDirective(file, match.index)) continue
      text = `${text.slice(0, match.index)} ${text.slice(match.index + 1)}`
      const { line } = file.getLineAndCharacterOfPosition(match.index)
      const kind = match[1] === 'ignore' ? 'ts-ignore' : 'ts-expect-error'
      directives.push({ line: line + 1, kind })
    }
    if (directives.length > 0) found.set(name, { text, directives })
  }
  return found
}

// The comments around an offset are in the leading trivia of the node that starts after it, found
// by walking up from the token there, as that token can be inside a JSDoc comment.
function isDirective(file: SourceFile, at: number): boolean {
  const { text } = file
  let node = getTokenAtPosition(file, at)
  while (node.parent !== undefined && !(node.pos <= at && at < node.getStart(file))) {
    node = node.parent
  }
  const { pos } = node
  const comments = [
    ...(getTrailingCommentRanges(text, pos) ?? []),
    ...(getLeadingCommentRanges(text, pos) ?? []),
  ]
  const comment = comments.find(range => range.pos <= at && at < range.end)
  if (comment === undefined) return false
  const start = Math.max(comment.pos, text.lastIndexOf('\n', at - 1) + 1)
  return /^[/*\s]*$/.test(text.slice(start, at))
}

const isDeclaration = (file: string): boolean => /\.d\.[cm]?ts$/.test(file)

// Whether a file is outside a folder, which is what a path that starts with .. says.
const isOutside = (folder: string, file: string): boolean => relative(folder, file).startsWith('..')

// The module's own files in the program, outside node_modules, that TypeScript doesn't check:
// any a referenced project holds, any with // @ts-nocheck, and JavaScript, which allowJs brings in,
// unless checkJs is on or the file says // @ts-check. Declaration files hold no calls, so they're
// left out.
function uncheckedFiles(program: Program, loaded: Loaded): UncheckedFile[] {
  const { files, referenced, options } = loaded
  const found: UncheckedFile[] = []
  for (const name of program.getSourceFileNames()) {
    const inside = relative(files.root, name)
    if (inside.startsWith('..') || inside.split(sep).includes('node_modules')) continue
    if (isDeclaration(name)) continue
    const script = /\.[cm]?jsx?$/.test(name)
    if (!script && !/\.[cm]?tsx?$/.test(name)) continue
    const holder = referenced.get(name)
    if (holder !== undefined) {
      found.push({ file: name, reason: 'references', project: holder.project })
      continue
    }
    const directive = checkDirective(program.getSourceFile(name)?.text ?? '')
    if (directive === 'nocheck') found.push({ file: name, reason: 'ts-nocheck' })
    else if (script && options.checkJs !== true && directive !== 'check') {
      found.push({ file: name, reason: 'checkJs' })
    }
  }
  return found
}

// The last // @ts-check or // @ts-nocheck in the comments a file starts with, which is where
// TypeScript reads them, as /// or // comments, in any case.
function checkDirective(text: string): 'check' | 'nocheck' | undefined {
  let rest = text.replace(/^\uFEFF/, '').replace(/^#![^\n]*/, '')
  let found: 'check' | 'nocheck' | undefined
  for (;;) {
    rest = rest.replace(/^\s+/, '')
    const line = /^\/\/([^\n]*)/.exec(rest)
    if (line !== null) {
      const pragma = /^\/?\s*@ts-(no)?check(?![\w-])/i.exec(line[1])
      if (pragma !== null) found = pragma[1] === undefined ? 'check' : 'nocheck'
      rest = rest.slice(line[0].length)
      continue
    }
    const block = /^\/\*[\s\S]*?\*\//.exec(rest)
    if (block === null) return found
    rest = rest.slice(block[0].length)
  }
}

// The files a program read, stamped so a change to any of them shows: the module's own files by
// their text, anything else, such as the SDK and the compiler's libraries, by size and time. A
// baseline stamps its own files from the text the program holds rather than read them again, so
// an edit that lands while the check runs leaves the session out of date, never taken for what
// was checked.
function stampsOf(
  program: Program,
  root: string,
  textOf: (name: string) => string | undefined,
): string {
  const hash = createHash('sha256')
  for (const name of program.getSourceFileNames()) {
    const inside = relative(root, name)
    const own = !inside.startsWith('..') && !inside.split(sep).includes('node_modules')
    if (own) {
      const text = textOf(name)?.replace(/^\uFEFF/, '')
      const stamp = text === undefined ? 'gone' : createHash('sha256').update(text).digest('hex')
      hash.update(`${name}\0${stamp}\n`)
      continue
    }
    try {
      const { size, mtimeMs } = statSync(name)
      hash.update(`${name}\0${size}\0${mtimeMs}\n`)
    } catch {
      hash.update(`${name}\0gone\n`)
    }
  }
  return hash.digest('hex')
}

// A file's text as it is on disk now, or nothing when it's gone.
function onDisk(name: string): string | undefined {
  try {
    return readFileSync(name, 'utf8')
  } catch {
    return undefined
  }
}

// The packages a module's package.json names as its own dependencies of any kind.
function directDependencies(root: string): Set<string> {
  const text = onDisk(join(root, 'package.json'))
  if (text === undefined) return new Set()
  try {
    const json: unknown = JSON.parse(text)
    if (typeof json !== 'object' || json === null) return new Set()
    const fields = ['dependencies', 'devDependencies', 'peerDependencies', 'optionalDependencies']
    return new Set(fields.flatMap(field => {
      const value = (json as Record<string, unknown>)[field]
      return typeof value === 'object' && value !== null ? Object.keys(value) : []
    }))
  } catch {
    return new Set()
  }
}

// A file as the module's folder sees it, with / between folders.
function fromRoot(root: string, file: string): string {
  return relative(root, file).split(sep).join('/')
}

// A file's real path, or the path as given when it can't be resolved.
function realPath(file: string): string {
  try {
    return realpathSync(file)
  } catch {
    return file
  }
}

// The package a file belongs to, as the folder of the nearest package.json above it that has a
// name, and that package's name, each read once. A package can keep a nameless package.json
// further in, such as lib/package.json saying only that its files are modules, which doesn't
// start another package. Give it the file's real path, so one folder is one package however it's
// reached.
class PackageLookup {
  readonly #folders = new Map<string, string | undefined>()
  readonly #names = new Map<string, string | undefined>()

  of(file: string): string | undefined {
    const folder = dirname(file)
    if (this.#folders.has(folder)) return this.#folders.get(folder)
    const parent = dirname(folder)
    const found = this.name(folder) !== undefined ? folder
      : parent === folder ? undefined
        : this.of(folder)
    this.#folders.set(folder, found)
    return found
  }

  // The name in a folder's package.json, when it has one.
  name(folder: string): string | undefined {
    if (this.#names.has(folder)) return this.#names.get(folder)
    let name: string | undefined
    try {
      const json: unknown = JSON.parse(readFileSync(join(folder, 'package.json'), 'utf8'))
      if (typeof json === 'object' && json !== null && 'name' in json) {
        name = typeof json.name === 'string' ? json.name : undefined
      }
    } catch {
      name = undefined
    }
    this.#names.set(folder, name)
    return name
  }
}
