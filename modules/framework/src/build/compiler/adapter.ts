// Where the build tools talk to the TypeScript compiler, through its public typescript/sync API,
// with later.ts, which reads what a module draws with from the programs made here. A session reads
// the module's own tsconfig, so its strictness, JSX, module resolution and paths all apply, finds
// the declaration file the SDK's import leads to, and checks the project with that one file
// replaced in memory by a filesystem layer over the real disk. Everything that leaves here is plain
// data, read before the snapshot it came from goes. Reads go to the disk as usual, but a write or a
// removal stops the compiler, so a check can never change the project.
import { createHash } from 'node:crypto'
import { existsSync, readdirSync, readFileSync, realpathSync, statSync } from 'node:fs'
import { createRequire } from 'node:module'
import {
  basename,
  dirname,
  isAbsolute,
  join,
  relative,
  resolve as resolvePath,
  sep,
} from 'node:path'
import type {
  CallExpression,
  ElementAccessExpression,
  JsxOpeningElement,
  JsxSelfClosingElement,
  Node,
  PropertyAccessExpression,
  SourceFile,
  VariableDeclaration,
} from 'typescript/ast'
import {
  getCombinedNodeFlags,
  getLeadingCommentRanges,
  getTokenAtPosition,
  getTrailingCommentRanges,
  isArrayLiteralExpression,
  isAsExpression,
  isBinaryExpression,
  isBindingElement,
  isCallExpression,
  isClassDeclaration,
  isClassExpression,
  isElementAccessExpression,
  isExportAssignment,
  isExportDeclaration,
  isExpressionStatement,
  isFunctionDeclaration,
  isFunctionLike,
  isIdentifier,
  isImportDeclaration,
  isImportEqualsDeclaration,
  isInterfaceDeclaration,
  isJsxAttribute,
  isJsxClosingElement,
  isJsxExpression,
  isJsxNamespacedName,
  isJsxOpeningElement,
  isJsxSelfClosingElement,
  isMethodDeclaration,
  isModuleBlock,
  isModuleDeclaration,
  isNamedExports,
  isNamedImports,
  isNonNullExpression,
  isNoSubstitutionTemplateLiteral,
  isObjectBindingPattern,
  isObjectLiteralExpression,
  isParenthesizedExpression,
  isPropertyAccessExpression,
  isPropertyAssignment,
  isShorthandPropertyAssignment,
  isStringLiteral,
  isTypeAliasDeclaration,
  isTypeAssertion,
  isTypeNode,
  isTypeOfExpression,
  isVariableDeclaration,
  isVariableStatement,
  NodeFlags,
  SyntaxKind,
} from 'typescript/ast'
import type { FileSystemCallbacks } from 'typescript/fs'
import { createFileSystemLayer, serverFS } from 'typescript/fs'
import type {
  Checker,
  Symbol as CompilerSymbol,
  Diagnostic,
  NodeHandle,
  ParsedCommandLine,
  Program,
  Snapshot,
  SyntheticProjectId,
  Type,
} from 'typescript/sync'
import {
  API,
  DiagnosticCategory,
  flattenDiagnosticMessage,
  ModuleKind,
  SymbolFlags,
  sortAndDeduplicateDiagnostics,
  TypeFlags,
} from 'typescript/sync'

import type { SdkBinding } from './catalogue.ts'
import type { JsonMemberLayout, JsonObjectLayout, JsonRange, JsonValueLayout } from './json.ts'
import type { CodeError, LaterUI, LaterUse, SdkTypes } from './later.ts'
import { errorKey, laterBlocks, laterUses } from './later.ts'
import { ModuleCompilerError } from './requirements.ts'
import type { Cause, Extra, Globals, Leak, OwnSettings, Reference } from './widening.ts'
import { callable, directDependencies, header, headOf, jsName, libFolderAt } from './widening.ts'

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
  // For a call TypeScript says might be undefined, or a read from one such as withOptions, when it
  // leads back to a call declared in the replaced client file: that call as Interface.member, and
  // where its name is in the module's code.
  readonly member?: { readonly key: string; readonly line: number; readonly column: number }
  // Set on TypeScript's second error for the same callee, "'x' is possibly 'undefined'" or "Object
  // is possibly 'undefined'", which it gives beside the call's own when it works out the type of a
  // declaration from the call, so it can go with the call's.
  readonly twin?: true
  // Set on a call a // @ts-ignore or // @ts-expect-error hid from TypeScript, to the directive
  // that hid it.
  readonly suppressedBy?: Directive
  // Set on a call a non-null assertion (!) or a cast told TypeScript was there, so it gave no
  // error, to which of the two it was.
  readonly asserted?: 'non-null' | 'cast'
  // For a property TypeScript says isn't there on an object of the SDK's client, that object's
  // interface in the replaced client file and the property's name, or the member of the object it
  // was looked for on, as with bifrost.host.version.
  readonly lacks?:
    | { readonly on: string; readonly name: string }
    | { readonly on: string; readonly member: string }
  // For one of TypeScript's errors that advise a wider lib or Node's types, or that say a name only
  // refers to a type, the API it's about as JavaScript names it, such as Math.sumPrecise or
  // process.
  readonly api?: string
  // For a name that's the object of a property, such as Atomics in Atomics.waitAsync, the
  // property's full name, which the runtime's table can name in place of the object.
  readonly apiProperty?: string
  // Set with api when TypeScript only said it can't find the name, with no advice.
  readonly unresolved?: true
  // Set on a use in the module's own files of an API only extra declarations have, which
  // TypeScript took, so it has no code or message of TypeScript's.
  readonly leak?: Leak
  // Where TypeScript puts its own error for the same use, as line:column, when it has one.
  readonly covers?: readonly string[]
  // Set on a lower-case JSX tag in the module's own code, to the tag as it's written.
  readonly tag?: string
  // Where TypeScript's own error starts and ends in its file, for one of those.
  readonly pos?: number
  readonly end?: number
  // Set on a use of a block, a prop, a choice or an icon that came after the revision of ui the
  // module counts on.
  readonly later?: LaterUse
}

export type Directive = 'ts-ignore' | 'ts-expect-error'

// A preview's answer, with what its own program read when the caller asked for it.
export type Derived = Found & {
  readonly sourceFiles?: readonly string[]
  readonly missing?: readonly string[]
  readonly inputs?: readonly Input[]
}

// A module file the type check doesn't look at, by its full path: one that turns checking off
// with // @ts-nocheck, JavaScript the settings don't check, or a file a referenced project holds,
// which the program reads but leaves to that project, so a capability call in it can't be checked
// either. For a referenced project's file, project is that project's tsconfig.
export interface UncheckedFile {
  readonly file: string
  readonly reason: 'ts-nocheck' | 'checkJs' | 'references'
  readonly project?: string
}

// The SDK's calls, hooks and blocks to look for in the module's code. A call goes by the place the
// replaced client declares it, as Interface.member, and a hook or a block by the name the SDK
// exports it under. given holds the hooks that make whatever call they're handed, and a block comes
// with each prop to look for on it, or undefined for the block itself.
export interface Wanted {
  readonly members: ReadonlySet<string>
  readonly hooks: ReadonlySet<string>
  readonly given: ReadonlySet<string>
  readonly blocks: ReadonlyMap<string, readonly (string | undefined)[]>
}

// One of them the module's code certainly uses, at the name it's used by.
export interface Use {
  readonly file: string
  readonly line: number
  readonly column: number
  readonly member?: string
  readonly hook?: string
  readonly block?: string
  readonly prop?: string
}

// What a check of a program found: TypeScript's diagnostics, the module's files it didn't check,
// which a result without diagnostics would otherwise hide, and the declarations for APIs the
// module runtime may not have that came into the program, by what brought them in.
export interface Found {
  readonly diagnostics: FoundDiagnostic[]
  readonly unchecked: UncheckedFile[]
  readonly extras: Extra[]
  // What it was asked to look for that the module uses, in the order of where it is.
  readonly uses: Use[]
}

// TypeScript's "Cannot invoke an object which is possibly 'undefined'", which an unguarded call to
// an optional function gets, and the two errors it can give the same callee again: "'x' is
// possibly 'undefined'" for a name, and "Object is possibly 'undefined'" for anything else.
const possiblyUndefinedCall = 2722
const possiblyUndefinedName = 18048
const possiblyUndefinedObject = 2532

// TypeScript's errors for a property a type hasn't got, the second when another name is close, and
// with the one for a property read by a string too.
const noSuchProperty = new Set([2339, 2551])
const missingProperty = new Set([...noSuchProperty, 7053])

// TypeScript's errors that tell an author to widen lib or add Node's types, which for a module is
// the wrong advice: "Property 'x' does not exist on type 'y'. Do you need to change your target
// library?", the same for a name, with the DOM, and "Do you need to install type definitions for
// node?" with and without the types field.
const wideningAdvice = new Set([2550, 2583, 2584, 2580, 2591])
const propertyAdvice = 2550
// TypeScript's "only refers to a type, but is being used as a value here", which a name the
// runtime lacks gets where a package declares an empty interface of that name, as React's types do
// for Blob, FormData, EventTarget and Event. It's mapped the same way as the advice, so it only
// becomes BF-CAP-006 for a name the runtime's table has.
const typeOnly = 2693
// TypeScript's errors for a name it can't find at all: "Cannot find name", the same with a guess at
// another spelling, and the one a shorthand property such as { fetch } gets. The rest are what a
// property of globalThis gets when it isn't there, by name and by a string.
const unresolvedNames = new Set([2304, 2552, 18004])
const unresolvedProperties = new Set([7017, 7053])

// The disk as the compiler sees it: read as it is, apart from a file a preview puts other text in,
// and never written to.
function readOnly(overlay?: Overlay): FileSystemCallbacks {
  return {
    directoryExists: serverFS.useOS,
    fileExists: serverFS.useOS,
    getAccessibleEntries: serverFS.useOS,
    readFile:
      overlay === undefined
        ? serverFS.useOS
        : name => (name === overlay.file ? overlay.text : serverFS.useOS),
    realpath: serverFS.useOS,
    stat: serverFS.useOS,
    writeFile: serverFS.error,
    removeFile: serverFS.error,
  }
}

// A file a preview reads with other text in it, such as the module's tsconfig with a change it
// proposes, by its full real path.
export interface Overlay {
  readonly file: string
  readonly text: string
}

// A file the check read, by a name that's the same wherever the module is, and the SHA-256 of its
// content.
export interface Input {
  readonly name: string
  readonly sha256: string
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
  // The module config's lib list, which the program's runtime declarations are checked against,
  // or nothing when they aren't checked.
  readonly libs: readonly string[] | undefined
  // The settings and inputs the program was made from, to tell whether they've changed.
  readonly settings: string
}

// The project that lists a file a referenced project holds, and the tsconfig that references it.
interface Referenced {
  readonly project: string
  readonly from: string
}

// Where extra declarations came from, as full paths: what brought them in, and the file and line
// of the reference that did, the declaration itself, or the tsconfig with no line.
interface Source {
  readonly cause: Cause
  readonly file: string
  readonly line: number | null
}

// A program's declarations beyond the module config, for the check that reported them and the
// search for their uses.
interface Scan {
  extras: Extra[]
  // The globals' names, which tell a constructor's statics from its instances' members.
  readonly globals: Globals
  // Whether a declaration, by its file's canonical path, is one the module config allows: an
  // allowed lib file, the SDK, or the module's own.
  readonly allowed: (path: string) => boolean
  // Whether a declaration is the SDK's stand-in for process, which is only there so that
  // process.env.NODE_ENV has a type, and gives a module nothing else.
  readonly standsIn: (handle: NodeHandle) => boolean
  // Whether an extra declaration of a global can't come with the global itself: it's only a type,
  // or it's in a lib file for web pages or a package that only has types.
  readonly onlyTypes: (handle: NodeHandle) => boolean
  // The names the module's own declaration files say are global.
  readonly ownGlobals: () => ReadonlySet<string>
  // The API each extra declaration is of, by handleKey, as JavaScript names it.
  readonly apis: ReadonlyMap<string, string>
  // What brought in the declaration a handle points at.
  causeOf: (handle: NodeHandle) => Source[]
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
  // Every tsconfig the settings came from, by its real path, once something has asked for them.
  configFiles?: readonly string[]
}

// One compiler process and at most one project's baseline. Nothing here is shared between
// sessions, and close releases the snapshot and the process.
export class CompilerSession {
  readonly #api: API
  readonly #root: string
  #loaded: Loaded | undefined
  #baseline: Baseline | undefined
  #closed = false

  private constructor(api: API, root: string) {
    this.#api = api
    this.#root = root
  }

  // A session for the module in a folder, reading one file with other text in it when a preview
  // gives one.
  static open(root: string, overlay?: Overlay): CompilerSession {
    // The compiler's client writes a timing report when it closes if TS_API_TIMING_DIR is set,
    // which would break the rule that a check writes nothing, so the variable is held back while
    // the client and its process start, which is when it's read.
    const timing = process.env.TS_API_TIMING_DIR
    delete process.env.TS_API_TIMING_DIR
    try {
      return new CompilerSession(new API({ cwd: root, fs: readOnly(overlay) }), root)
    } finally {
      if (timing !== undefined) process.env.TS_API_TIMING_DIR = timing
    }
  }

  // Where each member is in a JSON or JSONC text, as the compiler's parser reads it, or nothing
  // when the text isn't an object. Nothing is read from the disk.
  layout(text: string): JsonObjectLayout | undefined {
    const retained = this.#api.createSourceFile(join(this.#root, 'layout.json'), text)
    try {
      const file = retained.sourceFile
      const [statement] = file.statements
      if (statement === undefined || !isExpressionStatement(statement)) return undefined
      return isObjectLiteralExpression(statement.expression)
        ? objectLayout(file, statement.expression)
        : undefined
    } finally {
      retained.dispose()
    }
  }

  // What the baseline's check read, as #inputsOf gives it.
  inputs(): Input[] {
    const { program, snapshot } = this.#requireBaseline()
    return this.#inputsOf(program, snapshot)
  }

  // What a program read: every file it holds and every tsconfig its settings came from, each by a
  // name that doesn't depend on where the module is and the SHA-256 of its content, never its time.
  // Every file the program holds is hashed as the program holds it, the module's own code and its
  // dependencies alike, and each tsconfig as #configInputs gives it, so an edit that lands between
  // the check and its fingerprint isn't taken for what was checked. TypeScript's own libraries go
  // by their file names, as the same compiler's are the same files whichever platform's package
  // holds them. The snapshot is the program's own, which the tsconfigs open in.
  #inputsOf(program: Program, snapshot: Snapshot): Input[] {
    const { root } = this.#require().files
    const packages = new PackageLookup()
    const names = program.getSourceFileNames()
    // The compiler's own libraries are the lib.*.d.ts files in the folder of the first one its
    // metadata marks as a default library, as #scan finds them, which asks for one file's metadata
    // rather than every file's.
    const named = names.filter(name => /(?:^|[\\/])lib\.[^\\/]+\.d\.ts$/.test(name))
    const first = named.find(name => program.getSourceFileMetadata(name)?.isDefaultLibrary)
    const libraries = first === undefined ? undefined : dirname(first)
    const found: Input[] = []
    for (const name of names) {
      const library = libraries !== undefined && named.includes(name) && dirname(name) === libraries
      const checked = program.getSourceFile(name)?.text
      found.push({
        name: library ? `typescript/lib/${basename(name)}` : inputName(root, name, packages),
        sha256: contentHash(checked ?? name, checked !== undefined),
      })
    }
    found.push(...this.#configInputs(root, packages, snapshot))
    return found
  }

  // Where the baseline's check read from, by full path, without reading any of them again, as two
  // lists: the files its program holds as its sources, and the tsconfigs its settings came from. A
  // file can be both, such as a JSON file the code imports that's also named in an extends, and
  // it's in both lists.
  sourceFiles(): string[] {
    return [...this.#requireBaseline().program.getSourceFileNames()]
  }

  configFiles(): string[] {
    return [...this.#configFiles()]
  }

  // The local imports the baseline's program looked for and didn't find, as #missingOf gives them.
  missing(): string[] {
    return this.#missingOf(this.#requireBaseline().program)
  }

  // The local imports a program looked for and didn't find, so a caller that watches what the
  // check read can watch for them too: each import in the module's own files that starts with ./
  // or ../ and resolved to nothing, as the full path it names from its file's folder, which can be
  // without an extension, as ../shared/labels can be for labels.ts. A package import isn't one, so
  // nothing looks into node_modules, and an import whose file is there isn't asked about.
  #missingOf(program: Program): string[] {
    const { root } = this.#require().files
    const found = new Set<string>()
    for (const name of program.getSourceFileNames()) {
      if (!isModuleCode(root, name)) continue
      for (const specifier of program.getSourceFile(name)?.imports ?? []) {
        if (!isStringLiteral(specifier) && !isNoSubstitutionTemplateLiteral(specifier)) continue
        if (!/^\.\.?(?:\/|$)/.test(specifier.text)) continue
        const path = resolvePath(dirname(name), specifier.text)
        if (isFile(path) || program.getResolvedModuleFromModuleSpecifier(specifier, name)) continue
        found.add(path)
      }
    }
    return [...found]
  }

  // Reads the project's settings and finds the SDK's client file. With the module config's lib
  // list, each check also looks for declarations beyond it and their uses.
  load(files: ProjectFiles, sdk: SdkBinding, libs?: readonly string[]): void {
    this.#loaded = { ...this.#read(files, sdk), libs }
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
      stamps: stampsOf(
        program,
        loaded.files.root,
        name => program.getSourceFile(name)?.text,
        loaded.sdk?.client,
      ),
    }
    this.#confirmSdk(program, declarations)
  }

  // The baseline's diagnostics, and what it uses of what's wanted. later is what of ui it can't
  // count on, when there's anything.
  diagnostics(uses?: Wanted, later?: LaterUI): Found {
    const { snapshot, program, declarations } = this.#requireBaseline()
    return this.#found(snapshot, program, declarations, uses, later)
  }

  // The project with other client declarations, checked in a snapshot derived from the baseline,
  // which keeps its own program and answer. The rebuild reads the disk again, so it can find a file
  // the baseline's program didn't have, or one with other text, and what the caller asks for of
  // what it read comes from that program before its snapshot goes: with files, its sources and the
  // local imports it didn't find, and with inputs, what a fingerprint of it takes in. Its settings
  // are the baseline's, so the tsconfigs they came from are too.
  derive(
    declarations: string,
    wanted: {
      readonly files?: boolean
      readonly inputs?: boolean
      readonly uses?: Wanted | undefined
      readonly later?: LaterUI | undefined
    } = {},
  ): Derived {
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
      ...(loaded.sdk === undefined
        ? {}
        : { fileSystem: createFileSystemLayer([[loaded.sdk.client, declarations]]) }),
      fileNotifications: { invalidateAll: true },
      ensurePrograms: [baseline.program.id],
    })
    try {
      const project = derived.getProject(baseline.program.id)
      if (project === undefined || project.dirty) {
        throw new Error("Module compiler internal error: a derived program wasn't rebuilt.")
      }
      const { program } = project
      this.#confirmSdk(program, declarations)
      const found = this.#found(derived, program, declarations, wanted.uses, wanted.later)
      return {
        ...found,
        ...(wanted.files === true
          ? { sourceFiles: [...program.getSourceFileNames()], missing: this.#missingOf(program) }
          : {}),
        ...(wanted.inputs === true ? { inputs: this.#inputsOf(program, derived) } : {}),
      }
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
    return stampsOf(baseline.program, files.root, onDisk, loaded.sdk?.client) === baseline.stamps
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

  #read(files: ProjectFiles, sdk: SdkBinding): Omit<Loaded, 'libs'> {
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
      const [tsconfig, entry] = [files.tsconfig, files.entry].map(file =>
        fromRoot(files.root, file),
      )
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
      } catch {}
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
        const spelled =
          inside !== undefined && name.endsWith(`${sep}${inside}`)
            ? name.slice(0, -inside.length - 1)
            : name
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
      const builder =
        found === expected && !isDeclaration(name) && isOutside(files.root, name)
          ? referenced.get(name)
          : undefined
      if (expected !== undefined && builder !== undefined) {
        const [from, to] = [builder.from, builder.project].map(file => fromRoot(files.root, file))
        throw new ModuleCompilerError(
          `${from} references ${to}, which builds ${specifier}, so capability calls can't be ` +
            'checked. Remove the reference.',
        )
      }
      if (found === undefined || found === expected || packages.name(found) !== specifier) continue
      const [copy, entry] = [found, files.entry].map(file => fromRoot(files.root, file))
      throw new ModuleCompilerError(
        expected === undefined
          ? `${entry} doesn't resolve ${specifier}, but another file reaches a copy at ${copy}. ` +
              'Install one copy, and check tsconfig paths.'
          : `${specifier} at ${copy} isn't the copy ${entry} resolves. ` +
              'Keep one copy installed, and check tsconfig paths.',
      )
    }
  }

  #found(
    snapshot: Snapshot,
    program: Program<SyntheticProjectId>,
    declarations: string,
    wanted?: Wanted,
    later?: LaterUI,
  ): Found {
    const loaded = this.#require()
    const scan = this.#scan(program)
    const directed = directivesIn(program, loaded)
    const collected = this.#collect(program, scan)
    const plain = this.#undirected(snapshot, program, declarations, directed, scan)
    const { diagnostics, hidden } =
      later === undefined
        ? { diagnostics: collected, hidden: hiddenIn(plain, collected, directed) }
        : this.#sorted(snapshot, program, later, collected, plain, directed)
    const leaks = scan === undefined ? [] : this.#leaks(program, scan)
    const asserted = this.#asserted(program, later)
    // TypeScript's error for what process hasn't got is about the use the leak names already.
    const covered = new Set(
      leaks.flatMap(({ file, covers = [] }) => covers.map(at => `${file}\0${at}`)),
    )
    const typed = diagnostics.filter(
      ({ code, file, line, column }) =>
        !missingProperty.has(code) || !covered.has(`${file}\0${line}:${column}`),
    )
    const all = merged(merged(merged(typed, hidden), leaks), asserted)
    return {
      diagnostics: this.#tagged(program, all),
      unchecked: uncheckedFiles(program, loaded),
      extras: scan?.extras ?? [],
      uses: wanted === undefined ? [] : this.#uses(program, wanted),
    }
  }

  // What was found, with the lower-case tags in the module's own code that runs, such as <div>.
  // JSX makes one an element of a web page by its name alone, whatever the module has bound to the
  // name, and Bifrost draws none, so there's nothing to ask the compiler. A tag the types haven't
  // got is an error of TypeScript's too, at the opening tag and the closing one, and those go, as
  // they're about the same thing. A file or a tsconfig that gives JSX to something other than React
  // is left alone, as it can turn a tag into anything.
  #tagged(program: Program, found: FoundDiagnostic[]): FoundDiagnostic[] {
    const loaded = this.#require()
    const { jsxImportSource } = loaded.options
    if (jsxImportSource !== undefined && jsxImportSource !== 'react') return found
    const tags: FoundDiagnostic[] = []
    const elements = new Set<string>()
    for (const name of program.getSourceFileNames()) {
      if (!isModuleCode(loaded.files.root, name) || !/\.(?:[jt]sx|[cm]?js)$/.test(name)) continue
      const file = program.getSourceFile(name)
      if (file === undefined || !/<[a-z]|<[^\s>]*-/.test(file.text)) continue
      if (/@jsx/.test(file.text)) continue
      const at = (node: Node) => position(file, node.getStart(file))
      const visit = (node: Node): void => {
        if (
          isJsxOpeningElement(node) ||
          isJsxSelfClosingElement(node) ||
          isJsxClosingElement(node)
        ) {
          const tag = elementTag(node.tagName)
          if (tag !== undefined) {
            const { line, column } = at(node)
            elements.add(`${name}\0${line}\0${column}`)
            if (!isJsxClosingElement(node)) {
              const place = { file: name, ...at(node.tagName) }
              tags.push({ code: 0, category: 'error', ...place, message: '', tag })
            }
          }
        }
        node.forEachChild(visit)
      }
      file.forEachChild(visit)
    }
    if (tags.length === 0 || program.getSyntacticDiagnostics().length > 0) return found
    const unchecked = new Set(uncheckedFiles(program, loaded).map(({ file }) => file))
    const running = new Set<string>(
      filesRun(program, program.getProject().checker, loaded.files).flatMap(({ fileName }) =>
        unchecked.has(fileName) ? [] : [fileName],
      ),
    )
    const drawn = tags.filter(({ file = '' }) => running.has(file))
    const others = found.filter(
      ({ code, file = '', line, column }) =>
        !noSuchProperty.has(code) ||
        !running.has(file) ||
        !elements.has(`${file}\0${line}\0${column}`),
    )
    return merged(others, drawn)
  }

  // Which of the SDK's calls, hooks and blocks the module's code certainly uses. It's certain only
  // when the name leads to the SDK's own declaration, a call is made on the SDK's own bifrost
  // rather than on a client the code was handed, and the code runs: it's in a file the entry
  // imports for its values, and outside any function or in one that running code names. A name
  // worked out as the module runs, a let, a spread of props and anything else it can't be sure of
  // say nothing, as a caller tells an author to ask the user for more on the strength of this.
  //
  // Most modules use little of the SDK, so a name none of its files spells out is dropped first,
  // and with nothing left there's nothing to ask the compiler.
  #uses(program: Program, wanted: Wanted): Use[] {
    const { sdk, files: project } = this.#require()
    const entry = sdk === undefined ? undefined : program.getSourceFile(sdk.entry)
    if (sdk === undefined || entry === undefined) return []
    const unchecked = new Set(uncheckedFiles(program, this.#require()).map(({ file }) => file))
    const { checker, languageService } = program.getProject()
    const files = filesRun(program, checker, project).filter(
      ({ fileName }) => !unchecked.has(fileName),
    )
    const words = new Set(files.flatMap(({ text }) => text.match(/[\w$]+/g) ?? []))
    const members = new Set([...wanted.members].filter(key => words.has(memberName(key))))
    const hooks = new Set([...wanted.hooks].filter(name => words.has(name)))
    const given = new Set([...wanted.given].filter(name => members.size > 0 && words.has(name)))
    const blocks = new Map(
      [...wanted.blocks].flatMap(([name, props]) => {
        const spelt = props.filter(prop => prop === undefined || words.has(prop))
        return words.has(name) && spelt.length > 0 ? [[name, spelt] as const] : []
      }),
    )
    if (members.size + hooks.size + blocks.size === 0) return []
    // With syntax that doesn't parse, the tree isn't what the author wrote.
    if (program.getSyntacticDiagnostics().length > 0) return []

    const reader = new SdkReader(
      checker,
      entry,
      [client, ...hooks, ...given, ...blocks.keys()],
      this.#api.getCanonicalFileName(sdk.client),
    )
    const running = new Running(new Set(files.map(({ fileName }) => fileName)), node =>
      languageService
        .getReferencedSymbolsForNode(node, node.getStart(sourceOf(node)))
        .flatMap(({ references }) => references)
        .flatMap(handle => handle.resolve() ?? []),
    )
    const found: Use[] = []
    for (const file of files) {
      const add = (node: Node, use: Omit<Use, 'file' | 'line' | 'column'>) => {
        if (!running.runs(node)) return
        found.push({ file: file.fileName, ...position(file, node.getStart(file)), ...use })
      }
      const visit = (node: Node): void => {
        if (isCallExpression(node)) {
          const name = nameIn(node.expression)
          const { member, exported } = reader.read(node.expression)
          if (member !== undefined && members.has(member)) add(name, { member })
          if (exported !== undefined && hooks.has(exported)) add(name, { hook: exported })
          const [call] = node.arguments
          if (exported !== undefined && given.has(exported) && call !== undefined) {
            const handed = reader.read(call).member
            if (handed !== undefined && members.has(handed)) {
              add(nameIn(call), { member: handed, hook: exported })
            }
          }
        } else if (isJsxOpeningElement(node) || isJsxSelfClosingElement(node)) {
          const { exported = '' } = reader.read(node.tagName)
          for (const prop of blocks.get(exported) ?? []) {
            if (prop !== undefined && !givesProp(checker, node, prop)) continue
            add(nameIn(node.tagName), { block: exported, ...(prop === undefined ? {} : { prop }) })
          }
        }
        node.forEachChild(visit)
      }
      file.forEachChild(visit)
    }
    return found
  }

  // The declarations in the program beyond what the module config allows, found without looking
  // at what any one file can see, so a module's own binding of a name can't hide a global of the
  // same name that another file uses. TypeScript's lib files outside the config's list are extra,
  // and so is every declaration of a global, or of a member of one, that no allowed lib file, the
  // SDK or the module's own files make: a global value nothing allowed declares, or a member a
  // package adds to a global the config has, such as Math.sumPrecise through a declare global.
  // A type with no value is left alone, as there's nothing to call. Each comes back with what
  // brought it in: the /// <reference lib> or <reference types> that did, preferring one in the
  // module or a package its package.json names, the module's own lib or types setting, or the
  // declaration itself when nothing referenced it. A program with nothing extra costs a look at
  // the lib files' folder, the head of lib.es5.d.ts and one request for the globals.
  #scan(program: Program): Scan | undefined {
    const loaded = this.#require()
    if (loaded.libs === undefined) return undefined
    const { root } = loaded.files
    const names = program.getSourceFileNames()
    const canonical = (file: string) => this.#api.getCanonicalFileName(file)
    const byPath = new Map(names.map(name => [canonical(name), name]))
    // The compiler's own lib files are the lib.*.d.ts files in the folder of the first one its
    // metadata marks as a default library file, so a dependency's file that happens to be called
    // lib.something.d.ts isn't one.
    const named = names.flatMap(name => {
      const lib = /(?:^|[\\/])lib\.([^\\/]+)\.d\.ts$/.exec(name)?.[1]
      return lib === undefined ? [] : [{ lib: lib.toLowerCase(), name }]
    })
    const first = named.find(({ name }) => program.getSourceFileMetadata(name)?.isDefaultLibrary)
    if (first === undefined) return undefined
    const libFolder = dirname(first.name)
    const libs = new Map(
      named.flatMap(({ lib, name }) =>
        dirname(name) === libFolder ? [[canonical(name), lib] as const] : [],
      ),
    )
    const folder = libFolderAt(libFolder)
    const wanted = new Set(loaded.libs.map(lib => lib.toLowerCase()))
    const others = [...libs.values()].filter(lib => !wanted.has(lib))
    const reached = folder.reachable(wanted, others)
    const extra = new Set(others.filter(lib => !reached.has(lib)))

    // Each file's package and each path's answer are kept, as finding a real path is a call to
    // the disk, and Node's types alone have hundreds of declarations to ask about.
    const packages = new PackageLookup()
    const packageOf = remembered((file: string) => packages.of(realPath(file)))
    // A declaration only counts as the module's own when it's in the module's folder. Workspace
    // code beside it is checked as the module's own for problems, but a shared .d.ts there that
    // declares Node's or the web's globals for another app is still something the module didn't
    // make, so it can't make one of those globals allowed.
    const own = (file: string) => {
      const inside = relative(root, file)
      return !inside.startsWith('..') && !inside.split(sep).includes('node_modules')
    }
    const sdk = loaded.sdk === undefined ? undefined : packageOf(loaded.sdk.entry)
    const allowed = remembered((path: string) => {
      const lib = libs.get(path)
      if (lib !== undefined) return !extra.has(lib)
      const file = byPath.get(path)
      if (file === undefined) return true
      return own(file) || (sdk !== undefined && packageOf(file) === sdk)
    })

    // Every global, from a place in a lib file, which no module binding can shadow, with each
    // declaration nothing allowed makes, under the API's JavaScript name.
    const { checker } = program.getProject()
    const scope = checker.getSymbolsInScope(
      { document: first.name, position: 0 },
      SymbolFlags.Value | SymbolFlags.Type,
    )
    const standIns = new Set(
      (scope.find(({ name }) => name === 'process')?.declarations ?? [])
        .filter(({ path }) => sdk !== undefined && packageOf(byPath.get(path) ?? path) === sdk)
        .map(handleKey),
    )
    const standsIn = (handle: NodeHandle) => standIns.has(handleKey(handle))
    const hasOnlyTypes = remembered((folder: string) => packages.onlyTypes(folder, root))
    const onlyTypes = ({ kind, path }: NodeHandle) => {
      // An interface gives a name no value, as React's types do for HTMLElement, so whatever else
      // declares it is what counts.
      if (kind === SyntaxKind.InterfaceDeclaration) return true
      const lib = libs.get(path)
      if (lib !== undefined) return /^(?:dom|webworker|scripthost)(?:\.|$)/.test(lib)
      const at = packageOf(byPath.get(path) ?? path)
      return at !== undefined && hasOnlyTypes(at)
    }
    let ownNames: ReadonlySet<string> | undefined
    const ownGlobals = () => {
      ownNames ??= new Set(
        names.flatMap(name => {
          const file = own(name) && isDeclaration(name) ? program.getSourceFile(name) : undefined
          return file === undefined ? [] : globalsIn(file)
        }),
      )
      return ownNames
    }
    const globals: Globals = {
      all: new Set(scope.map(symbol => symbol.name)),
      values: new Set(
        scope.flatMap(symbol => ((symbol.flags & SymbolFlags.Value) !== 0 ? [symbol.name] : [])),
      ),
    }
    const outside = new Map<string, NodeHandle[]>()
    const apis = new Map<string, string>()
    const add = (api: string, handles: readonly NodeHandle[]) => {
      outside.set(api, [...(outside.get(api) ?? []), ...handles])
      for (const handle of handles) apis.set(handleKey(handle), api)
    }
    // A member nothing allowed declares, under the name of the global it's reached through.
    const member = (global: string, symbol: CompilerSymbol) => {
      const handles = symbol.declarations
      if (handles.length === 0 || handles.some(handle => allowed(handle.path))) return
      add(jsName(global, symbol.name, globals), handles)
    }
    const heirs: CompilerSymbol[] = []
    for (const symbol of scope) {
      // An ambient module such as "fs" isn't a global a module's code can name.
      if (symbol.name.startsWith('"')) continue
      const made = symbol.declarations.filter(handle => !standsIn(handle))
      const extraHandles = made.filter(handle => !allowed(handle.path))
      if (extraHandles.length === 0) continue
      if (extraHandles.length === made.length) {
        if ((symbol.flags & SymbolFlags.Value) !== 0) add(symbol.name, extraHandles)
        continue
      }
      // Members of an interface that's only a type, such as ArrayBufferTypes, have nothing to
      // call.
      if (!callable(symbol.name, globals)) continue
      for (const [, each] of symbol.getMembers()) member(symbol.name, each)
      if ((symbol.flags & SymbolFlags.Interface) !== 0) heirs.push(symbol)
    }
    // What an interface inherits comes once every global's own members have their names, so a
    // member keeps the name of the global that declares it, as Math.sumPrecise does when a
    // dependency makes ErrorConstructor extend Math. From version 26 Node's types make the global
    // Console extend node:console's Console, which is how console.table is found.
    for (const symbol of heirs) {
      for (const each of inherited(checker, symbol, allowed)) {
        if (each.declarations.some(handle => apis.has(handleKey(handle)))) continue
        member(symbol.name, each)
      }
    }
    const scan: Scan = {
      extras: [],
      globals,
      allowed,
      standsIn,
      onlyTypes,
      ownGlobals,
      apis,
      causeOf: () => [],
    }
    if (outside.size === 0) return scan

    // Only now are the references read, from the top of each file on disk, which is where
    // TypeScript reads them too.
    const references: (Reference & { readonly file: string })[] = []
    for (const name of names) {
      if (libs.has(canonical(name))) continue
      const text = headOf(name)
      if (text === undefined) continue
      for (const each of header(text).references) references.push({ ...each, file: name })
    }
    const direct = directDependencies(root)
    const rank = (file: string) => {
      if (own(file)) return 0
      const at = packageOf(file)
      const name = at === undefined ? undefined : packages.name(at)
      return name !== undefined && direct.has(name) ? 1 : 2
    }
    const causeIn = (file: string): Cause => {
      if (own(file)) return { kind: 'file', file }
      const at = packageOf(file)
      const name = at === undefined ? undefined : packages.name(at)
      return name === undefined ? { kind: 'file', file } : { kind: 'package', name }
    }
    const tsconfig = loaded.tsconfig
    const types = (loaded.options.types ?? []) as readonly string[]
    // A module's own lib or types on top of the module config is an override; without the
    // module config under it at all, it's the extends that's missing.
    let legacy: OwnSettings | null | undefined
    const setting = (which: 'lib' | 'types'): Cause => {
      legacy ??= this.#withoutModuleConfig(packages)
      return legacy === null
        ? { kind: 'setting', setting: which }
        : { kind: 'setting', setting: 'extends', own: legacy }
    }
    // What brought a package in: a types reference in the module or a package it names, then the
    // module's own types setting, then a types reference anywhere else, as a package's own
    // dependencies often point back at it, as undici-types does at Node's types.
    const broughtBy = remembered((name: string | undefined): Source | undefined => {
      if (name === undefined) return undefined
      const names = (each: string) => name === each || name === `@types/${each}`
      const [by] = references
        .filter(each => each.kind === 'types' && names(each.name))
        .sort((a, b) => rank(a.file) - rank(b.file))
      const named = types.some(names)
      if (by !== undefined && (rank(by.file) < 2 || !named)) {
        return { cause: causeIn(by.file), file: by.file, line: by.line }
      }
      return named ? { cause: setting('types'), file: tsconfig, line: null } : undefined
    })
    // Where a reference in a file came from: the file itself, unless a types reference brought in
    // the package it's in, as Node's types bring in their lib references.
    const rootOf = (file: string, line: number): Source => {
      const at = packageOf(file)
      const by = own(file) ? undefined : broughtBy(at === undefined ? undefined : packages.name(at))
      return by !== undefined && by.file !== file ? by : { cause: causeIn(file), file, line }
    }
    const closure = remembered((name: string) => folder.closure([name]))
    const libSources = new Map<string, Source[]>()
    for (const lib of extra) {
      const by = references.flatMap(each =>
        each.kind === 'lib' && closure(each.name).has(lib) ? [rootOf(each.file, each.line)] : [],
      )
      const fromSettings: Source = { cause: setting('lib'), file: tsconfig, line: null }
      libSources.set(lib, by.length > 0 ? by : [fromSettings])
    }
    // A package's declare globals all go under the first one found, so it's one finding.
    const declared = new Map<string, Source>()
    const causeOf = (handle: NodeHandle): Source[] => {
      const lib = libs.get(handle.path)
      if (lib !== undefined) return libSources.get(lib) ?? []
      const file = byPath.get(handle.path) ?? handle.path
      const at = packageOf(file)
      const by = broughtBy(at === undefined ? undefined : packages.name(at))
      if (by !== undefined) return [by]
      const known = declared.get(at ?? file)
      if (known !== undefined) return [known]
      const source: Source = { cause: causeIn(file), file, line: lineOf(handle) ?? null }
      declared.set(at ?? file, source)
      return [source]
    }

    const extras = new Map<string, { source: Source; names: Set<string> }>()
    for (const [api, handles] of outside) {
      for (const source of new Set(handles.flatMap(causeOf))) {
        const key = JSON.stringify([source.cause, source.file, source.line])
        const group = extras.get(key) ?? { source, names: new Set<string>() }
        group.names.add(api)
        extras.set(key, group)
      }
    }
    scan.extras = [...extras.values()]
      .map(({ source, names }) => ({ ...source, names: [...names].sort() }))
      .sort((a, b) => a.file.localeCompare(b.file) || (a.line ?? 0) - (b.line ?? 0))
    scan.causeOf = causeOf
    return scan
  }

  // Every tsconfig the settings came from, by its real path, as #openConfigs finds them.
  #configFiles(): readonly string[] {
    const baseline = this.#requireBaseline()
    baseline.configFiles ??= this.#openConfigs(false, baseline.snapshot).files
    return baseline.configFiles
  }

  // The tsconfigs as a fingerprint's inputs, each with the SHA-256 of its text as TypeScript parsed
  // it when its project opened, so a tsconfig is never read again from the disk for it. The
  // settings the program was made with were parsed earlier, when the session loaded, so the texts
  // only describe them when the opened project that checks the entry parsed to exactly those
  // settings. Otherwise a tsconfig changed in between, and each one's input is marked changed,
  // which Eir refuses (the marker compiler/index.ts exports as changedInput). The projects open in
  // the program's own snapshot, as a derived program reads a referenced project's tsconfig again,
  // and only the baseline's keeps its list for the files.
  #configInputs(root: string, packages: PackageLookup, snapshot: Snapshot): Input[] {
    const { files, texts, settled } = this.#openConfigs(true, snapshot)
    const baseline = this.#requireBaseline()
    if (snapshot === baseline.snapshot) baseline.configFiles ??= files
    return files.map(file => {
      const text = texts.get(file)
      const sha256 = !settled ? 'changed' : text === undefined ? 'gone' : contentHash(text, true)
      return { name: inputName(root, file, packages), sha256 }
    })
  }

  // Every tsconfig the settings came from, by its real path: the module's own, the project's that
  // checks the entry, each project they reference, and every file any of them extends, at any
  // depth. The extends are as TypeScript itself followed them, from the config list of a project
  // opened on each of those tsconfigs, so a folder beside a file of the same name, a link, or a
  // package's own tsconfig can't be read one way here and another by the compiler. The projects
  // open in a snapshot made from the one given, the baseline's or a derived program's, which
  // reuses the files it already parsed, and which goes once they're read, so no later check sees
  // them. A tsconfig the compiler won't give
  // a built project for stops the check rather than leave its configs out. With texts, each one's
  // text as its project's parse read it comes too, and whether the project that checks the entry
  // parsed to the settings the session loaded.
  #openConfigs(
    texts: boolean,
    snapshot: Snapshot,
  ): {
    readonly files: readonly string[]
    readonly texts: ReadonlyMap<string, string | undefined>
    readonly settled: boolean
  } {
    const { files, tsconfig, config, referenced } = this.#require()
    const roots = [
      ...new Set([
        files.tsconfig,
        tsconfig,
        ...[...referenced.values()].flatMap(({ project, from }) => [project, from]),
      ]),
    ]
    const opened = snapshot.update({ openProjects: roots })
    try {
      const found = new Map<string, string | undefined>()
      let settled = true
      for (const root of roots) {
        const project = opened.getConfiguredProject(root)
        if (project === undefined || project.dirty) {
          throw new Error("Module compiler internal error: a tsconfig's project wasn't opened.")
        }
        const { program } = project
        if (texts && root === tsconfig) settled = sameSettings(project.parsedCommandLine, config)
        for (const file of [root, ...program.getConfigFileNames()]) {
          const real = realPath(file)
          if (found.has(real)) continue
          found.set(real, texts ? program.getConfigSourceFile(file)?.text : undefined)
        }
      }
      return { files: [...found.keys()], texts: found, settled }
    } finally {
      opened.dispose()
    }
  }

  // Nothing when the tsconfig the check uses, or one it extends at any depth, is the SDK's own
  // tsconfig.module.json, and otherwise the target, lib and types that chain sets itself, as a
  // module made before the module config has them. TypeScript folds extends in without saying
  // which files it read, so the chain is followed here, a relative path from the file that names
  // it and a package path as Node resolves it, and a setting the nearest file makes wins.
  #withoutModuleConfig(packages: PackageLookup): OwnSettings | null {
    const { tsconfig, binding } = this.#require()
    const own: Record<string, unknown> = {}
    const seen = new Set<string>()
    const pending = [tsconfig]
    for (let file = pending.pop(); file !== undefined; file = pending.pop()) {
      const real = realPath(file)
      if (seen.has(real)) continue
      seen.add(real)
      const at = packages.of(real)
      const name = at === undefined ? undefined : packages.name(at)
      if (basename(real) === 'tsconfig.module.json' && name === binding.specifier) return null
      let config: unknown
      try {
        config = this.#api.readConfigFile(file).config
      } catch {
        continue
      }
      if (typeof config !== 'object' || config === null) continue
      const options = 'compilerOptions' in config ? config.compilerOptions : undefined
      for (const key of ['target', 'lib', 'types']) {
        if (key in own || typeof options !== 'object' || options === null) continue
        if (key in options) own[key] = (options as Record<string, unknown>)[key]
      }
      for (const each of extendsOf(config)) {
        const next = extended(file, each)
        if (next !== undefined) pending.push(next)
      }
    }
    return own
  }

  // The uses in the module's own files of a global, or a member of one, that only extra
  // declarations have, each at its name, with the declaration it reached and what brought that in.
  // Every name in an expression is resolved in one request, and so is the string in a literal
  // element access such as Math['sumPrecise']. A name a destructuring binds, such as sumPrecise in
  // const { sumPrecise } = Math, reads that property of what's destructured, and a shorthand
  // property such as { structuredClone } reads the value of the name it repeats, so those are
  // resolved as what they read. Types, imports and exports aren't uses, as they're gone once the
  // module's built, a name the module binds itself, such as its own fetch, is its own declaration,
  // so it's allowed, and process.env.NODE_ENV is left to the bundle, which defines it. A name
  // worked out while the module runs, such as globalThis[name], can't be seen. A program with no
  // declarations beyond the config has nothing a use could reach but process, which the SDK gives a
  // type for NODE_ENV's sake, so a file that never says process is never walked then.
  //
  // A leak is only refused when the runtime's table has it, or when the global certainly isn't
  // there. That takes a declaration that can't bring the global with it, so not one from a package
  // with code, which may well set it, and a bare name that's read in code that's bundled. A module
  // that asks whether the global's there, such as with typeof, in or a property of globalThis, may
  // have an answer for when it isn't, so that's left to the warning. One that imports a package for
  // nothing but what it does may be setting it, so its leaks say which imports could be. toString
  // and the like are there whatever declares them, as globalThis is an object.
  //
  // A global the module's own declaration files name is there because the module says so. That
  // goes by the name, as TypeScript keeps the first of two declarations that don't go together,
  // such as the DOM's var and a class of the module's, and skipLibCheck hides that it did.
  #leaks(program: Program, scan: Scan): FoundDiagnostic[] {
    const { files, binding } = this.#require()
    const only = scan.extras.length === 0 ? 'process' : undefined
    const wanted = (name: string) => only === undefined || name === only
    const places: { file: SourceFile; node: Node }[] = []
    const bindings: { file: SourceFile; node: Node; pattern: Node; property: string }[] = []
    const shorthands: { file: SourceFile; node: Node; property: Node }[] = []
    const asked = new Set<string>()
    for (const name of program.getSourceFileNames()) {
      if (!isModuleCode(files.root, name)) continue
      if (isDeclaration(name) || !/\.[cm]?[jt]sx?$/.test(name)) continue
      const file = program.getSourceFile(name)
      if (file === undefined || (only !== undefined && !file.text.includes(only))) continue
      const visit = (node: Node): void => {
        if (
          isTypeNode(node) ||
          isImportDeclaration(node) ||
          isExportDeclaration(node) ||
          isImportEqualsDeclaration(node) ||
          isInterfaceDeclaration(node) ||
          isTypeAliasDeclaration(node)
        )
          return
        if (isIdentifier(node) && wanted(node.text)) {
          const { parent } = node
          const destructured =
            parent !== undefined &&
            isBindingElement(parent) &&
            parent.propertyName === undefined &&
            isObjectBindingPattern(parent.parent)
          if (destructured && sameNode(parent.name, node)) {
            bindings.push({ file, node, pattern: parent.parent, property: node.text })
          } else if (
            parent !== undefined &&
            isShorthandPropertyAssignment(parent) &&
            sameNode(parent.name, node)
          ) {
            shorthands.push({ file, node, property: parent })
          } else if (!isNodeEnv(node)) {
            places.push({ file, node })
          }
        }
        if (isElementAccessExpression(node)) {
          const argument = node.argumentExpression
          const written = isStringLiteral(argument) || isNoSubstitutionTemplateLiteral(argument)
          if (written && wanted(argument.text)) places.push({ file, node: argument })
        }
        for (const each of namesAsked(node)) asked.add(each)
        node.forEachChild(visit)
      }
      file.forEachChild(visit)
    }
    const { checker } = program.getProject()
    const resolved: { file: SourceFile; node: Node; symbol: CompilerSymbol | undefined }[] = []
    if (places.length > 0) {
      const symbols = checker.getSymbolAtLocation(places.map(({ node }) => node))
      places.forEach((place, index) => {
        resolved.push({ ...place, symbol: symbols[index] })
      })
    }
    if (bindings.length > 0) {
      const types = checker.getTypeAtLocation(bindings.map(({ pattern }) => pattern))
      bindings.forEach(({ file, node, property }, index) => {
        const type = types[index]
        const symbol = type === undefined ? undefined : checker.getPropertyOfType(type, property)
        resolved.push({ file, node, symbol })
      })
    }
    for (const { file, node, property } of shorthands) {
      resolved.push({ file, node, symbol: checker.getShorthandAssignmentValueSymbol(property) })
    }
    const found: FoundDiagnostic[] = []
    const missing = new Set<FoundDiagnostic>()
    resolved.forEach(place => {
      const { symbol, file, node } = place
      if (symbol === undefined || symbol.declarations.length === 0) return
      const handles = symbol.declarations.filter(each => !scan.standsIn(each))
      if (handles.some(handle => scan.allowed(handle.path))) return
      const [handle] = handles
      const api = handle === undefined ? symbol.name : apiFor(symbol, scan)
      if (api === undefined || scan.ownGlobals().has(api)) return
      const [source] = handle === undefined ? [] : scan.causeOf(handle)
      if (handle !== undefined && source === undefined) return
      const line = handle === undefined ? undefined : lineOf(handle)
      const declaration =
        handle === undefined || source === undefined || line === undefined
          ? undefined
          : { file: byName(program, handle), line, cause: source.cause }
      const leaked: FoundDiagnostic = {
        code: 0,
        category: 'error',
        file: file.fileName,
        ...position(file, node.getStart(file)),
        message: '',
        leak: { api, declaration },
        ...(api === 'process' ? { covers: readsOf(file, node) } : {}),
      }
      found.push(leaked)
      if (isAsked(node)) asked.add(api)
      else if (
        isIdentifier(node) &&
        node.text === api &&
        !(api in Object.prototype) &&
        isValueUse(node) &&
        handles.length > 0 &&
        handles.every(scan.onlyTypes)
      )
        missing.add(leaked)
    })
    if (missing.size > 0) {
      const running = filesRun(program, checker, files)
      const run = new Set<string>(running.map(({ fileName }) => fileName))
      const imports = running.flatMap(file => importsForEffect(program, file, files.root, binding))
      const [first, ...rest] = new Set(imports)
      found.forEach((each, index) => {
        const { leak, file = '' } = each
        if (leak === undefined || !missing.has(each) || asked.has(leak.api)) return
        if (!run.has(file)) return
        const sets = first === undefined ? { absent: true as const } : { imports: [first, ...rest] }
        found[index] = { ...each, leak: { ...leak, ...sets } }
      })
    }
    return found.sort((a, b) => (comesAfter(a, b) ? 1 : comesAfter(b, a) ? -1 : 0))
  }

  // Everything TypeScript would say with no // @ts-ignore or // @ts-expect-error in the module's
  // code, for what those hide: TypeScript drops the error the capability check rests on, but the
  // call still fails on a host that lacks it. TypeScript can't be asked to leave its directives
  // out, so when a module file has one, the program is checked a second time with the @ of each
  // directive swapped for a space, which keeps every position where it was. A module without
  // directives never pays for the second check, and gets nothing.
  #undirected(
    snapshot: Snapshot,
    program: Program<SyntheticProjectId>,
    declarations: string,
    directed: ReadonlyMap<string, Directed>,
    scan?: Scan,
  ): FoundDiagnostic[] | undefined {
    if (directed.size === 0) return undefined
    return this.#redone(snapshot, program, declarations, directed, plain =>
      this.#collect(plain, scan),
    )
  }

  // What read makes of the program checked again with other client declarations and with the
  // module's directives taken out. Only those texts change: everything else is what the snapshot
  // already read, so a file saved since then can't be in one check and not the other.
  #redone<T>(
    snapshot: Snapshot,
    program: Program<SyntheticProjectId>,
    declarations: string,
    directed: ReadonlyMap<string, Directed>,
    read: (program: Program) => T,
  ): T {
    const { sdk } = this.#require()
    const client: [string, string][] = sdk === undefined ? [] : [[sdk.client, declarations]]
    const texts = [...directed].map(([name, { text }]): [string, string] => [name, text])
    const redone = snapshot.update({
      fileSystem: createFileSystemLayer([...client, ...texts]),
      ensurePrograms: [program.id],
    })
    try {
      const project = redone.getProject(program.id)
      if (project === undefined || project.dirty) {
        throw new Error("Module compiler internal error: a derived program wasn't rebuilt.")
      }
      this.#confirmSdk(project.program, declarations)
      return read(project.program)
    } finally {
      redone.dispose()
    }
  }

  // The diagnostics and what a directive hides, with each error in the module's own code that a
  // later ui mends as a use of what that brought (later.ts), and the others as TypeScript gave
  // them. One that's about the type a later prop has until then is in TypeScript's words at the
  // latest ui, as the value is wrong whichever Bifrost it is and asking first wouldn't help. A
  // directive can hide a use from the first check, and an unused // @ts-expect-error is an error
  // only while it's there, so for a module with one it's the errors without them that count.
  #sorted(
    snapshot: Snapshot,
    program: Program<SyntheticProjectId>,
    later: LaterUI,
    found: readonly FoundDiagnostic[],
    plain: readonly FoundDiagnostic[] | undefined,
    directed: ReadonlyMap<string, Directed>,
  ): { diagnostics: FoundDiagnostic[]; hidden: FoundDiagnostic[] } {
    const loaded = this.#require()
    const types = this.#sdkTypes()
    const hidden = hiddenIn(plain, found, directed)
    if (types === undefined) return { diagnostics: [...found], hidden }
    const every = plain ?? found
    const own = every.filter(
      ({ file, pos, member }) =>
        file !== undefined &&
        pos !== undefined &&
        member === undefined &&
        isModuleCode(loaded.files.root, file),
    )
    const latest = Math.max(...later.items.values())
    let worded: readonly (CodeError & { readonly message: string })[] = []
    const uses = laterUses(own, every, later, types, (revision, read) =>
      this.#redone(snapshot, program, later.at(revision), directed, revised => {
        const errors = everyError(revised).map(each => {
          const { fileName: file, pos, end, code } = each
          return { file, pos, end, code, message: flattenDiagnosticMessage(each, '\n') }
        })
        if (revision === latest) worded = errors
        return read({
          program: revised,
          errors,
          nodeOf: ({ file, pos, end }) => {
            const source = file === undefined ? undefined : revised.getSourceFile(file)
            if (source === undefined || pos === undefined || end === undefined) return undefined
            const node = spanned(source, pos, end)
            return node === undefined || isOwnChild(node) ? node : node.parent
          },
        })
      }),
    )
    const drawn = (each: FoundDiagnostic): FoundDiagnostic[] | undefined =>
      uses.get(errorKey(each))?.map(use => ({ ...each, later: use }))
    const atLatest = (each: FoundDiagnostic): FoundDiagnostic => {
      if (!untilThen.test(each.message)) return each
      const { file, pos, end } = each
      const there = worded.filter(its => its.file === file && its.pos === pos && its.end === end)
      const { code, message } = there.find(its => its.code === each.code) ?? there[0] ?? each
      return { ...each, code, message }
    }
    const shown = new Set(found.map(errorKey))
    const under = (plain ?? []).flatMap(each => {
      if (shown.has(errorKey(each))) return []
      const suppressedBy = directiveOver(directed, each)
      return (drawn(each) ?? []).map(use => ({ ...use, suppressedBy }))
    })
    return {
      diagnostics: found.flatMap(each => drawn(each) ?? [atLatest(each)]),
      hidden: merged(hidden, under),
    }
  }

  // Where the SDK's types are, for telling them from the module's own.
  #sdkTypes(): SdkTypes | undefined {
    const entry = this.#require().sdk?.entry
    if (entry === undefined) return undefined
    const folder = this.#api.getCanonicalFileName(`${dirname(entry)}/`)
    return { entry, holds: ({ path }) => path.startsWith(folder) }
  }

  // The non-null assertions and casts in the module's own code on an SDK call its minimums don't
  // guarantee, such as bifrost.slack.search!(query) or (bifrost.slack.search as Search)(query):
  // the call is optional in the replaced client, so TypeScript would refuse it, but the ! or the
  // cast tells TypeScript it's there, so it says nothing, though the call still fails on an older
  // host. Each comes back as the call it asserts, at the call's name, which the module compiler
  // makes BF-CAP-001, so the check doesn't rest on a linter refusing the !. A call a guard has
  // narrowed asserts nothing away, and nor does a cast to a type that takes undefined, so neither
  // counts. A const alias or a destructured const is followed as memberOf follows one. A block a
  // later ui brought is undefined on an older host in the same way, so one of those comes back too,
  // however the expression got it. A file with no ! or cast in it is never walked.
  #asserted(program: Program, later?: LaterUI): FoundDiagnostic[] {
    const loaded = this.#require()
    const client = loaded.sdk?.client
    if (client === undefined) return []
    const types = this.#sdkTypes()
    const clientKey = this.#api.getCanonicalFileName(client)
    const { checker, languageService } = program.getProject()
    const found: FoundDiagnostic[] = []
    for (const name of program.getSourceFileNames()) {
      if (!isModuleCode(loaded.files.root, name) || isDeclaration(name)) continue
      if (!/\.[cm]?[jt]sx?$/.test(name) || loaded.referenced.has(name)) continue
      const file = program.getSourceFile(name)
      if (file === undefined || !/!|\bas\b|<|@type/.test(file.text)) continue
      // Every use of a const, in any file, as the nodes that name it.
      const uses = (declaration: VariableDeclaration): Node[] =>
        languageService
          .getReferencedSymbolsForNode(declaration.name, declaration.name.getStart(file))
          .flatMap(entry => entry.references)
          .flatMap(handle => handle.resolve() ?? [])
      const visit = (node: Node): void => {
        // Each chain of assertions is judged once, by its outermost, on what's under them all.
        if (isAssertion(node) && !isAssertion(outside(node))) {
          const inner = unasserted(node)
          const member = assertedMember(checker, file, inner, clientKey)
          const blocks =
            member !== undefined || later === undefined || types === undefined
              ? []
              : laterBlocks(checker, checker.getTypeAtLocation(inner), types, later.items)
          const missing = member === undefined ? blocks.map(use => ({ later: use })) : [{ member }]
          // Only where it can still be undefined, as a guard around it narrows that away.
          const open =
            missing.length > 0 && canBeUndefined(checker, checker.getTypeAtLocation(inner))
          if (open && hidesUndefined(checker, node, uses)) {
            const { line, column } = member ?? position(file, inner.getStart(file))
            for (const each of missing) {
              found.push({
                code: possiblyUndefinedCall,
                category: 'error',
                file: file.fileName,
                line,
                column,
                message: '',
                ...each,
                asserted: isNonNullExpression(node) ? 'non-null' : 'cast',
              })
            }
          }
        }
        node.forEachChild(visit)
      }
      file.forEachChild(visit)
    }
    return found.sort((a, b) => (comesAfter(a, b) ? 1 : comesAfter(b, a) ? -1 : 0))
  }

  // The diagnostics tsc would give for the program, in the same order of precedence: settings and
  // syntax first, and the types only when those are clean. With a scan of the program's runtime
  // declarations, each of TypeScript's errors that advises a wider lib or Node's types says
  // which API it's about.
  #collect(program: Program, scan?: Scan): FoundDiagnostic[] {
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
    // for the same callee can be told apart from one about anything else. A possibly-undefined
    // error with no call's error beside it is a read from the call instead, such as
    // bifrost.slack.search.withOptions('since'), which fails on an older host just as the call
    // does, so it reaches the client too.
    const members = new Map<string, NonNullable<FoundDiagnostic['member']>>()
    const reads = new Map<string, NonNullable<FoundDiagnostic['member']>>()
    const root = this.#loaded?.files.root
    const reaching = (diagnostic: Diagnostic) => {
      const file = diagnostic.fileName
      if (clientKey === undefined || root === undefined || file === undefined) return undefined
      return isModuleCode(root, file)
        ? memberOf(program, checker, diagnostic, clientKey)
        : undefined
    }
    for (const diagnostic of sorted) {
      if (diagnostic.code !== possiblyUndefinedCall) continue
      const member = reaching(diagnostic)
      if (member !== undefined) members.set(spanOf(diagnostic), member)
    }
    for (const diagnostic of sorted) {
      const read = [possiblyUndefinedName, possiblyUndefinedObject].includes(diagnostic.code)
      if (!read || members.has(spanOf(diagnostic))) continue
      const member = reaching(diagnostic)
      if (member !== undefined) reads.set(spanOf(diagnostic), member)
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
        pos: diagnostic.pos,
        end: diagnostic.end,
      }
      if (
        scan !== undefined &&
        (wideningAdvice.has(diagnostic.code) || diagnostic.code === typeOnly)
      ) {
        const api = apiOf(program, checker, diagnostic, scan.globals, root ?? '')
        return api === undefined ? found : { ...found, ...api }
      }
      const unresolved = unresolvedGlobal(program, checker, diagnostic, root ?? '')
      if (unresolved !== undefined) return { ...found, api: unresolved, unresolved: true }
      const lacks = lackedBy(program, checker, diagnostic, clientKey, root ?? '')
      if (lacks !== undefined) return { ...found, lacks }
      const read = reads.get(spanOf(diagnostic))
      if (read !== undefined) return { ...found, member: read }
      const member = members.get(spanOf(diagnostic))
      if (member === undefined) return found
      if (diagnostic.code === possiblyUndefinedCall) return { ...found, member }
      const again = [possiblyUndefinedName, possiblyUndefinedObject].includes(diagnostic.code)
      return again ? { ...found, member, twin: true } : found
    })
  }
}

// What the SDK exports its client as.
const client = 'bifrost'

const memberName = (key: string): string => key.slice(key.lastIndexOf('.') + 1)

function sourceOf(node: Node): SourceFile {
  let top = node
  while (top.parent !== undefined) top = top.parent
  return top as SourceFile
}

// The module's own files that run when its entry does: the entry, and each one a file that runs
// imports for more than its types.
function filesRun(program: Program, checker: Checker, { root, entry }: ProjectFiles): SourceFile[] {
  const found = new Map<string, SourceFile>()
  const pending = [entry]
  for (let name = pending.pop(); name !== undefined; name = pending.pop()) {
    const file = found.has(name) ? undefined : program.getSourceFile(name)
    if (file === undefined || isDeclaration(name) || !isModuleCode(root, name)) continue
    if (!/\.[cm]?[jt]sx?$/.test(name)) continue
    found.set(name, file)
    for (const specifier of file.imports) {
      if (!isStringLiteral(specifier) && !isNoSubstitutionTemplateLiteral(specifier)) continue
      const to = program.getResolvedModuleFromModuleSpecifier(specifier, name)?.resolvedFileName
      if (to === undefined || found.has(to) || !isModuleCode(root, to)) continue
      if (importsValues(checker, specifier.parent)) pending.push(to)
    }
  }
  return [...found.values()]
}

// Whether an import, or an export from another file, still brings that file in once the types are
// gone: one for a type, or for names that are only types, doesn't.
function importsValues(checker: Checker, node: Node | undefined): boolean {
  if (node === undefined || isCallExpression(node)) return node !== undefined
  if (isExportDeclaration(node)) return !node.isTypeOnly
  if (!isImportDeclaration(node)) return false
  const clause = node.importClause
  if (clause === undefined || takesNothing(node)) return true
  if (clause.phaseModifier === SyntaxKind.TypeKeyword) return false
  const bindings = clause.namedBindings
  if (bindings !== undefined && !isNamedImports(bindings)) return true
  const names = [
    ...(clause.name === undefined ? [] : [clause.name]),
    ...(bindings?.elements ?? []).flatMap(each => (each.isTypeOnly ? [] : [each.name])),
  ]
  return names.some(name => {
    const symbol = checker.getSymbolAtLocation(name)
    if (symbol === undefined || (symbol.flags & SymbolFlags.Alias) === 0) return false
    return (checker.getAliasedSymbol(symbol).flags & SymbolFlags.Value) !== 0
  })
}

// Whether an import, or an export from elsewhere, brings the code in for what it does and names
// nothing of it, as import 'some-polyfill' does, with empty braces or an export *.
function takesNothing(node: Node): boolean {
  if (isExportDeclaration(node)) {
    const names = node.exportClause
    if (node.isTypeOnly) return false
    return names === undefined || (isNamedExports(names) && names.elements.length === 0)
  }
  if (!isImportDeclaration(node)) return false
  if (node.importClause === undefined) return true
  const { name, namedBindings: names, phaseModifier } = node.importClause
  if (name !== undefined || phaseModifier !== undefined || names === undefined) return false
  return isNamedImports(names) && names.elements.length === 0
}

// The name an expression goes by where it's used, which is where a reader looks for it.
function nameIn(expression: Node): Node {
  const inner = unasserted(expression)
  if (isPropertyAccessExpression(inner)) return inner.name
  if (isElementAccessExpression(inner)) return inner.argumentExpression
  return inner
}

// The string an element access is written with, or nothing for one worked out as the module runs.
function writtenName(node: ElementAccessExpression): Node | undefined {
  const argument = node.argumentExpression
  return isStringLiteral(argument) || isNoSubstitutionTemplateLiteral(argument)
    ? argument
    : undefined
}

// The name of a tag JSX takes for an element of a web page, as TypeScript and the bundler both read
// one: it starts with a small letter or has a hyphen or a namespace in it.
function elementTag(name: Node): string | undefined {
  if (isJsxNamespacedName(name)) return name.getText()
  return isIdentifier(name) && /^[a-z]|-/.test(name.text) ? name.text : undefined
}

// Whether an element certainly gives a prop: it's written out, nothing spread over the element can
// change it, and its value can't be missing.
function givesProp(
  checker: Checker,
  element: JsxOpeningElement | JsxSelfClosingElement,
  prop: string,
): boolean {
  const given = element.attributes.properties
  const properties = given.filter(isJsxAttribute)
  if (properties.length < given.length) return false
  const value = properties.find(each => each.name.getText() === prop)?.initializer
  if (value === undefined) return false
  if (!isJsxExpression(value)) return isStringLiteral(value)
  if (value.expression === undefined) return false
  const type = checker.getTypeAtLocation(value.expression)
  if ((type.flags & (TypeFlags.Any | TypeFlags.Unknown)) !== 0) return false
  return ![checker.getUndefinedType(), checker.getNullType()].some(missing =>
    checker.isTypeAssignableTo(missing, type),
  )
}

// What an expression is of the SDK's: a call on its client, as Interface.member, or one of its
// exports, by the name it's exported under.
interface OfSdk {
  readonly member?: string
  readonly exported?: string
}

const nothing: OfSdk = {}

// Reads what an expression leads to by symbol, through imports, a namespace, consts and
// destructuring, so a name of the module's own is never taken for the SDK's.
class SdkReader {
  readonly #checker: Checker
  readonly #clientKey: string
  // Each export asked for, by its declaration.
  readonly #exports = new Map<string, string>()

  constructor(checker: Checker, entry: SourceFile, names: readonly string[], clientKey: string) {
    this.#checker = checker
    this.#clientKey = clientKey
    const module = checker.getSymbolAtLocation(entry)
    for (const name of module === undefined ? [] : names) {
      const symbol = checker.getMemberInModuleExports(module as CompilerSymbol, name)
      const [handle] = this.#target(symbol)?.declarations ?? []
      if (handle !== undefined) this.#exports.set(handleKey(handle), name)
    }
  }

  read(expression: Node, depth = aliasesFollowed): OfSdk {
    const inner = unasserted(expression)
    if (depth === 0) return nothing
    if (isPropertyAccessExpression(inner) || isElementAccessExpression(inner)) {
      const name = isPropertyAccessExpression(inner) ? inner.name : writtenName(inner)
      if (name === undefined) return nothing
      return this.#held(this.#checker.getSymbolAtLocation(name), inner.expression)
    }
    if (!isIdentifier(inner)) return nothing
    const symbol = this.#target(this.#checker.getSymbolAtLocation(inner))
    const exported = this.#exportOf(symbol)
    if (exported !== undefined) return { exported }
    const declaration = constOf(symbol)
    if (declaration === undefined) return nothing
    if (isVariableDeclaration(declaration)) {
      return declaration.initializer === undefined
        ? nothing
        : this.read(declaration.initializer, depth - 1)
    }
    const from = destructured(declaration)
    if (from === undefined) return nothing
    const type = this.#checker.getTypeAtLocation(from.value)
    return this.#held(this.#checker.getPropertyOfType(type, from.property), from.value)
  }

  // A property as what it is of the SDK's, where a call only counts on the SDK's own client.
  #held(property: CompilerSymbol | undefined, on: Node): OfSdk {
    const symbol = this.#target(property)
    const exported = this.#exportOf(symbol)
    if (exported !== undefined) return { exported }
    const member = declaredIn(symbol, this.#clientKey)
    return member !== undefined && this.#onClient(on) ? { member } : nothing
  }

  // Whether an expression is the SDK's bifrost, or an object on it.
  #onClient(expression: Node, depth = aliasesFollowed): boolean {
    if (depth === 0) return false
    if (this.read(expression).exported === client) return true
    const inner = unasserted(expression)
    if (isPropertyAccessExpression(inner) || isElementAccessExpression(inner)) {
      return this.#onClient(inner.expression, depth - 1)
    }
    if (!isIdentifier(inner)) return false
    const declaration = constOf(this.#target(this.#checker.getSymbolAtLocation(inner)))
    if (declaration === undefined) return false
    const from = isVariableDeclaration(declaration)
      ? declaration.initializer
      : destructured(declaration)?.value
    return from !== undefined && this.#onClient(from, depth - 1)
  }

  #exportOf(symbol: CompilerSymbol | undefined): string | undefined {
    const [handle] = symbol?.declarations ?? []
    return handle === undefined ? undefined : this.#exports.get(handleKey(handle))
  }

  // What an import leads to, or the symbol itself for anything else.
  #target(symbol: CompilerSymbol | undefined): CompilerSymbol | undefined {
    if (symbol === undefined || (symbol.flags & SymbolFlags.Alias) === 0) return symbol
    return this.#checker.getAliasedSymbol(symbol)
  }
}

// The one const, or name destructured into a const, that declares a symbol.
function constOf(symbol: CompilerSymbol | undefined): Node | undefined {
  if (symbol === undefined || (symbol.flags & SymbolFlags.BlockScopedVariable) === 0) return
  const [handle, ...more] = symbol.declarations
  const declaration = more.length > 0 ? undefined : handle?.resolve()
  if (declaration === undefined) return
  if (!isVariableDeclaration(declaration) && !isBindingElement(declaration)) return
  return isConst(declaration) ? declaration : undefined
}

// The property a destructured const reads and what it reads it from, unless it's the rest of the
// object, comes from deeper in it, or has a value of its own to fall back on.
function destructured(node: Node): { readonly property: string; readonly value: Node } | undefined {
  if (!isBindingElement(node) || node.dotDotDotToken !== undefined) return
  if (node.initializer !== undefined || !isObjectBindingPattern(node.parent)) return
  const variable = node.parent.parent
  if (!isVariableDeclaration(variable) || variable.initializer === undefined) return
  const property = node.propertyName ?? node.name
  if (property === undefined || !isIdentifier(property)) return
  return { property: property.text, value: variable.initializer }
}

// Whether code runs once the module's loaded, as far as names can say: what isn't in a function
// does, and what's in one does when code that runs names the function, or the const or class it's
// in. A function that's only exported, or that only unused ones name, doesn't.
class Running {
  readonly #files: ReadonlySet<string>
  readonly #references: (name: Node) => readonly Node[]
  // The declarations that are used and the ones that aren't. A yes is certain once it's found. A no
  // can come from a pair of functions that name each other and are still being worked out, so it's
  // only kept once the question that began it all is answered no, when it holds for every
  // declaration that was asked about on the way.
  readonly #yes = new Set<string>()
  readonly #no = new Set<string>()
  // The declarations asked about for the question being answered, null between questions.
  #asked: Set<string> | null = null

  constructor(files: ReadonlySet<string>, references: (name: Node) => readonly Node[]) {
    this.#files = files
    this.#references = references
  }

  runs(node: Node): boolean {
    let inside = false
    let child = node
    let declared: Node | undefined
    for (let at = node.parent; at !== undefined && at.parent !== undefined; at = at.parent) {
      inside ||= isFunctionLike(child) || isClass(child)
      if (isVariableDeclaration(at)) declared = at
      child = at
    }
    // child is the statement at the top of the file now.
    inside ||= isFunctionLike(child) || isClass(child)
    if (!this.#files.has(sourceOf(child).fileName)) return false
    if (!inside) return true
    if (isVariableStatement(child)) return declared !== undefined && this.#used(declared)
    if (isFunctionDeclaration(child) || isClass(child)) return this.#used(child)
    // An expression, a condition or a loop at the top of a file runs, and so may whatever's in it,
    // but a default export with no name can't be followed.
    return !isExportAssignment(child)
  }

  #used(declaration: Node): boolean {
    const { name } = declaration as Node & { readonly name?: Node }
    if (name === undefined || !isIdentifier(name)) return false
    const key = `${sourceOf(name).fileName}\0${name.pos}`
    if (this.#yes.has(key)) return true
    if (this.#no.has(key) || this.#asked?.has(key)) return false
    const first = this.#asked === null
    const asked = this.#asked ?? new Set()
    this.#asked = asked.add(key)
    try {
      const used = this.#references(name).some(
        each =>
          !sameNode(each, name) && isValueUse(each) && !isDefaultExport(each) && this.runs(each),
      )
      if (used) this.#yes.add(key)
      else if (first) for (const each of asked) this.#no.add(each)
      return used
    } finally {
      if (first) this.#asked = null
    }
  }
}

// Whether a name is only looked for: by typeof, or as a property of an object such as globalThis.
function isAsked(name: Node): boolean {
  const { parent } = name
  if (parent === undefined) return false
  if (isPropertyAccessExpression(parent)) return sameNode(parent.name, name)
  if (isElementAccessExpression(parent)) return sameNode(parent.argumentExpression, name)
  const around = outside(name)
  return isBindingElement(parent) || (around !== undefined && isTypeOfExpression(around))
}

// The names a node looks for, or sets, by a string or a key: 'alert' in globalThis, any call that's
// about globalThis, such as Reflect.has(globalThis, 'alert') or Object.assign(globalThis,
// { alert }), and a property of globalThis under a cast, which hides from the checker whose it is.
function namesAsked(node: Node): string[] {
  const written = (each: Node) =>
    isStringLiteral(each) || isNoSubstitutionTemplateLiteral(each) ? [each.text] : []
  if (isBinaryExpression(node) && node.operatorToken.kind === SyntaxKind.InKeyword) {
    return written(unasserted(node.left))
  }
  const isGlobal = (each: Node) => {
    const inner = unasserted(each)
    return isIdentifier(inner) && inner.text === 'globalThis'
  }
  if (isPropertyAccessExpression(node)) return isGlobal(node.expression) ? [node.name.text] : []
  if (isElementAccessExpression(node)) {
    return isGlobal(node.expression) ? written(node.argumentExpression) : []
  }
  if (isVariableDeclaration(node)) {
    const { name, initializer } = node
    if (!isObjectBindingPattern(name) || initializer === undefined || !isGlobal(initializer))
      return []
    return [...name.elements].flatMap(each => {
      const from = each.propertyName ?? each.name
      return from !== undefined && isIdentifier(from) ? [from.text] : []
    })
  }
  if (!isCallExpression(node)) return []
  const callee = unasserted(node.expression)
  const args = [...node.arguments]
  if (!args.some(isGlobal) && !(isPropertyAccessExpression(callee) && isGlobal(callee.expression)))
    return []
  return args.map(unasserted).flatMap(arg => {
    if (!isObjectLiteralExpression(arg)) return written(arg)
    return [...arg.properties].flatMap(each => {
      if (
        !isShorthandPropertyAssignment(each) &&
        !isPropertyAssignment(each) &&
        !isMethodDeclaration(each)
      )
        return []
      return isIdentifier(each.name) ? [each.name.text] : written(each.name)
    })
  })
}

// What a file imports without taking anything from it, as import 'some-polyfill' does, by the
// import as it's written, for the ones that could set a global. JSON and the SDK can't, and the
// bundler leaves out a package whose own package.json has sideEffects false, whatever one further
// inside it says. A sideEffects list counts, as only the bundler matches it. Code of the module's
// own is read for what it sets instead, apart from JavaScript the check doesn't take in.
function importsForEffect(
  program: Program,
  file: SourceFile,
  root: string,
  sdk: SdkBinding,
): string[] {
  const packageIn = (specifier: string) => /^(?:@[^/]+\/)?[^/]+/.exec(specifier)?.[0] ?? specifier
  const packages = new PackageLookup()
  return file.imports.flatMap(specifier => {
    const { parent } = specifier
    if (parent === undefined || !takesNothing(parent) || !isStringLiteral(specifier)) return []
    const { text } = specifier
    if (packageIn(text) === packageIn(sdk.specifier)) return []
    const to = program.getResolvedModuleFromModuleSpecifier(
      specifier,
      file.fileName,
    )?.resolvedFileName
    if (to?.endsWith('.json') === true) return []
    if (to !== undefined && isModuleCode(root, to)) {
      const read = !isDeclaration(to) && program.getSourceFile(to) !== undefined
      return read ? [] : [text]
    }
    if (/^[./]/.test(text)) return []
    const folder =
      to !== undefined && text.startsWith('#')
        ? packages.of(to)
        : installedAt(packageIn(text), dirname(file.fileName))
    return folder !== undefined && packageJson(folder).sideEffects === false ? [] : [text]
  })
}

// The vars, functions and classes a declaration file makes global: the ones at the top of a file
// that isn't a module, and the ones in a declare global.
function globalsIn(file: SourceFile): string[] {
  const named = (statement: Node): string[] => {
    if (isVariableStatement(statement)) {
      return [...statement.declarationList.declarations].flatMap(({ name }) =>
        isIdentifier(name) ? [name.text] : [],
      )
    }
    const one = isFunctionDeclaration(statement) || isClassDeclaration(statement)
    return one && statement.name !== undefined ? [statement.name.text] : []
  }
  return [...file.statements].flatMap(statement => {
    if (isModuleDeclaration(statement)) {
      const { name, body } = statement
      const global = isIdentifier(name) && name.text === 'global'
      return global && body !== undefined && isModuleBlock(body)
        ? [...body.statements].flatMap(named)
        : []
    }
    return file.externalModuleIndicator === undefined ? named(statement) : []
  })
}

// Whether a name is all there is to an export default, which only passes it on, so whoever imports
// it is what uses it.
function isDefaultExport(name: Node): boolean {
  const { parent } = name
  return parent !== undefined && isExportAssignment(parent) && !parent.isExportEquals
}

const isClass = (node: Node) => isClassDeclaration(node) || isClassExpression(node)

// Whether a name is used for its value, rather than in a type or to pass it on.
function isValueUse(node: Node): boolean {
  for (let at: Node | undefined = node; at !== undefined; at = at.parent) {
    if (isTypeNode(at) || isImportDeclaration(at) || isExportDeclaration(at)) return false
    if (isInterfaceDeclaration(at) || isTypeAliasDeclaration(at)) return false
  }
  return true
}

// The call a possibly-undefined error is about, when its callee leads back to a member declared in
// the replaced client file: a property access such as bifrost.slack.search, an element access with
// the name written out, such as bifrost.slack['search'], either in parentheses or under a cast
// that keeps its undefined, or a const that holds one, directly or destructured. Anything else,
// such as a let, a parameter or a conditional, keeps TypeScript's own error, as the callee's
// source can't be pinned down.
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
  while (
    callee !== undefined &&
    (isParenthesizedExpression(callee) || isAsExpression(callee) || isTypeAssertion(callee))
  ) {
    callee = callee.expression
  }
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

// Whether undefined can be a value of the type, as it can for an optional call TypeScript hasn't
// narrowed, and for unknown and any.
function canBeUndefined(checker: Checker, type: Type): boolean {
  return checker.isTypeAssignableTo(checker.getUndefinedType(), type)
}

// A non-null assertion or a cast, as or angle-bracket, which is what TypeScript makes of a JSDoc
// @type cast in checked JavaScript too.
function isAssertion(node: Node | undefined): boolean {
  if (node === undefined) return false
  return isNonNullExpression(node) || isAsExpression(node) || isTypeAssertion(node)
}

// What a node sits in, past any parentheses.
function outside(node: Node): Node | undefined {
  let parent = node.parent
  while (parent !== undefined && isParenthesizedExpression(parent)) parent = parent.parent
  return parent
}

// The expression under a chain of assertions and parentheses.
function unasserted(node: Node): Node {
  let inner = node
  for (;;) {
    if (isParenthesizedExpression(inner)) inner = inner.expression
    else if (isNonNullExpression(inner) || isAsExpression(inner) || isTypeAssertion(inner)) {
      inner = inner.expression
    } else return inner
  }
}

// Whether the outermost assertion of a chain takes the undefined away from what's under it: a !
// always does, and so does a cast to a type that doesn't take undefined, unless optional chaining
// reads it, as ?. still checks for undefined when the module runs. A cast to any takes it away
// from whatever reads it, so it counts where its result is called or has a property read from it,
// or where a const holds it and any use of that const, in any file, does the same, but not where
// it's only passed on. A cast to unknown, or to a type that keeps undefined, takes nothing away,
// and a cast over one of those is judged on its own as the chain's outermost.
function hidesUndefined(
  checker: Checker,
  node: Node,
  uses: (declaration: VariableDeclaration) => readonly Node[],
): boolean {
  if (readFrom(node)?.questionDotToken !== undefined) return false
  if (isNonNullExpression(node)) return true
  if (!isAsExpression(node) && !isTypeAssertion(node)) return false
  const type = checker.getTypeFromTypeNode(node.type)
  if ((type.flags & TypeFlags.Any) === 0) return !canBeUndefined(checker, type)
  return readsAway(node, uses, aliasesFollowed)
}

// How many consts holding consts a cast to any is followed through, which only stops a chain
// that loops back on itself.
const aliasesFollowed = 8

type Read = CallExpression | PropertyAccessExpression | ElementAccessExpression

// The call, property read or element read an expression is the object of, as opposed to an
// argument of or anything else, which is where its undefined would be taken away.
function readFrom(node: Node): Read | undefined {
  const around = outside(node)
  if (around === undefined) return undefined
  const reads =
    isCallExpression(around) ||
    isPropertyAccessExpression(around) ||
    isElementAccessExpression(around)
  return reads && unasserted(around.expression) === unasserted(node) ? around : undefined
}

// Whether a value of type any is read without optional chaining, where it is or, when a const
// holds it, wherever that const is used, following a const that holds the const in turn. Drawing it
// as a tag reads it too.
function readsAway(
  node: Node,
  uses: (declaration: VariableDeclaration) => readonly Node[],
  depth: number,
): boolean {
  const read = readFrom(node)
  if (read !== undefined) return read.questionDotToken === undefined
  const around = outside(node)
  if (around !== undefined && (isJsxOpeningElement(around) || isJsxSelfClosingElement(around))) {
    return true
  }
  if (depth === 0 || around === undefined || !isVariableDeclaration(around)) return false
  if (!isConst(around) || around.initializer === undefined || !isIdentifier(around.name)) {
    return false
  }
  const name = around.name
  return uses(around).some(use => !sameNode(use, name) && readsAway(use, uses, depth - 1))
}

// The client member a non-null assertion or a cast is on, when it's one the replaced client
// declares optional, which is one the module's minimums don't guarantee: a property access, an
// element access with the name written out, either in parentheses, or a const that holds one.
function assertedMember(
  checker: Checker,
  file: SourceFile,
  expression: Node,
  clientKey: string,
): FoundDiagnostic['member'] {
  let inner = expression
  while (isParenthesizedExpression(inner)) inner = inner.expression
  let name: Node
  let symbol: CompilerSymbol | undefined
  if (isPropertyAccessExpression(inner)) {
    name = inner.name
    symbol = checker.getSymbolAtLocation(inner.name)
  } else if (isElementAccessExpression(inner)) {
    const argument = inner.argumentExpression
    if (!isStringLiteral(argument) && !isNoSubstitutionTemplateLiteral(argument)) return
    name = argument
    symbol = checker.getSymbolAtLocation(argument)
  } else if (isIdentifier(inner)) {
    name = inner
    symbol = heldBy(checker, checker.getSymbolAtLocation(inner))
  } else {
    return
  }
  if (symbol === undefined || (symbol.flags & SymbolFlags.Optional) === 0) return
  const key = declaredIn(symbol, clientKey)
  if (key === undefined) return
  return { key, ...position(file, name.getStart(file)) }
}

// The API one of TypeScript's errors advising a wider lib or Node's types is about, as JavaScript
// names it: the name it couldn't find, or for a missing property, the property on the global its
// object is, such as Math.sumPrecise for Math, or Map.prototype.getOrInsert for a Map. A name it
// couldn't find that's the object of a property, such as Atomics in Atomics.waitAsync, also gives
// that property's full name, as the runtime's table can name the property rather than the object.
// For "only refers to a type", the name has to be declared only outside the module's own code.
function apiOf(
  program: Program,
  checker: Checker,
  diagnostic: Diagnostic,
  globals: Globals,
  root: string,
): Pick<FoundDiagnostic, 'api' | 'apiProperty'> | undefined {
  if (diagnostic.fileName === undefined) return undefined
  const file = program.getSourceFile(diagnostic.fileName)
  if (file === undefined) return undefined
  const name = spanned(file, diagnostic.pos, diagnostic.end)
  if (name === undefined || !isIdentifier(name) || isNodeEnv(name)) return undefined
  // "Only refers to a type" is about the runtime's global only when nothing in the module's own
  // code declares the name, as React's empty interfaces don't count but the module's own Event
  // type does, and that one is TypeScript's error to explain.
  if (diagnostic.code === typeOnly) {
    // The name has no value to resolve, so it's looked up as the type it is, where it's used.
    const declared = checker.resolveName(name.text, SymbolFlags.Type, name)?.declarations ?? []
    if (declared.some(handle => isModuleCode(root, handle.path))) return undefined
  }
  const access = name.parent
  if (diagnostic.code !== propertyAdvice) {
    const property =
      access !== undefined && isPropertyAccessExpression(access) && access.expression === name
        ? `${name.text}.${access.name.text}`
        : undefined
    return { api: name.text, ...(property === undefined ? {} : { apiProperty: property }) }
  }
  if (access === undefined || !isPropertyAccessExpression(access)) return undefined
  const container = checker.getTypeAtLocation(access.expression).getSymbol()
  const api = container === undefined ? undefined : jsName(container.name, name.text, globals)
  return api === undefined ? undefined : { api }
}

// The global a name in the module's own code would have to be, when TypeScript can't find it: one
// used for its value that nothing in reach declares, or a property the code reads from globalThis
// itself. A name in a type is gone once the module's built, and a property the code sets is how it
// brings its own, so those stay as TypeScript has them.
function unresolvedGlobal(
  program: Program,
  checker: Checker,
  { code, fileName, pos, end }: Diagnostic,
  root: string,
): string | undefined {
  const bare = unresolvedNames.has(code)
  if (!bare && !unresolvedProperties.has(code)) return undefined
  if (fileName === undefined || !isModuleCode(root, fileName) || isDeclaration(fileName)) return
  const file = program.getSourceFile(fileName)
  const node = file === undefined ? undefined : spanned(file, pos, end)
  if (node === undefined || !isValueUse(node)) return undefined
  if (bare) {
    if (!isIdentifier(node) || isNodeEnv(node)) return undefined
    const declared = checker.resolveName(node.text, SymbolFlags.Value, node)
    return declared === undefined ? node.text : undefined
  }
  const access = isElementAccessExpression(node) ? node : node.parent
  if (access === undefined) return undefined
  if (!isPropertyAccessExpression(access) && !isElementAccessExpression(access)) return undefined
  const name = isPropertyAccessExpression(access) ? access.name : writtenName(access)
  const object = unasserted(access.expression)
  if (name === undefined || !isIdentifier(object) || object.text !== 'globalThis') return undefined
  // The real globalThis has no declaration, and one the module declares has.
  const declarations = checker.getSymbolAtLocation(object)?.declarations ?? []
  if (declarations.length > 0 || isAssigned(access)) return undefined
  return (name as Node & { readonly text: string }).text
}

// Whether an expression is what an assignment sets.
function isAssigned(node: Node): boolean {
  const around = outside(node)
  if (around === undefined || !isBinaryExpression(around)) return false
  const { kind } = around.operatorToken
  if (kind < SyntaxKind.FirstAssignment || kind > SyntaxKind.LastAssignment) return false
  return sameNode(unasserted(around.left), unasserted(node))
}

// Whether two parses of a tsconfig give the same settings and files, whichever order the files
// come in, as a project opened on it can list them in another order than a plain parse does.
function sameSettings(one: ParsedCommandLine, other: ParsedCommandLine): boolean {
  const settled = (config: ParsedCommandLine) =>
    JSON.stringify({ ...config, fileNames: [...config.fileNames].sort() })
  return settled(one) === settled(other)
}

// What a tsconfig's extends names, one file or a list of them.
function extendsOf(config: unknown): string[] {
  if (typeof config !== 'object' || config === null || !('extends' in config)) return []
  const value = config.extends
  const named = typeof value === 'string' ? [value] : Array.isArray(value) ? value : []
  return named.filter(each => typeof each === 'string')
}

// The file a tsconfig's extends names: a relative or absolute path from the file it's in, with
// .json added when the file isn't there as written, or a package path, as Node resolves it.
function extended(from: string, name: string): string | undefined {
  if (name.startsWith('.') || isAbsolute(name)) {
    const path = resolvePath(dirname(from), name)
    return [path, `${path}.json`].find(each => existsSync(each))
  }
  const require = createRequire(from)
  for (const each of [name, `${name}.json`]) {
    try {
      return require.resolve(each)
    } catch {}
  }
  return undefined
}

// Whether two nodes are the same stretch of the same file, as the tree can hand back a new
// object for a node it gave before.
function sameNode(a: Node | undefined, b: Node): boolean {
  return a !== undefined && a.pos === b.pos && a.end === b.end && a.kind === b.kind
}

// Whether a name is the process in process.env.NODE_ENV, which the bundle step defines for Vite
// to replace, so that chain runs in Bifrost whatever process is. Vite reads it through parentheses,
// types, a ?. and a string in brackets, and leaves one that's being set.
function isNodeEnv(name: Node): boolean {
  if (!isIdentifier(name) || name.text !== 'process') return false
  const env = readOf(name)
  const nodeEnv = env?.name === 'env' ? readOf(env.access) : undefined
  return nodeEnv?.name === 'NODE_ENV' && !isAssigned(nodeEnv.access)
}

// The property read straight from an expression, with its name as it's written.
function readOf(object: Node): { access: Node; at: Node; name: string } | undefined {
  let access = outside(object)
  while (isAssertion(access)) access = outside(access as Node)
  if (access === undefined) return undefined
  const at = isPropertyAccessExpression(access)
    ? access.name
    : isElementAccessExpression(access)
      ? writtenName(access)
      : undefined
  if (at === undefined || !('expression' in access)) return undefined
  if (!sameNode(unasserted(access.expression as Node), unasserted(object))) return undefined
  return { access, at, name: (at as Node & { readonly text: string }).text }
}

// Where TypeScript puts its error for what's read from process, or from its env, when it hasn't
// got it: at the property's name, or at the whole of a read by a string.
function readsOf(file: SourceFile, process: Node): string[] {
  const found: string[] = []
  let read = readOf(process)
  for (let depth = 0; read !== undefined && depth < 2; depth += 1) {
    for (const node of [read.at, read.access]) {
      const { line, column } = position(file, node.getStart(file))
      found.push(`${line}:${column}`)
    }
    read = read.name === 'env' ? readOf(read.access) : undefined
  }
  return found
}

// A function of one argument that works out each answer once.
function remembered<A, R>(work: (argument: A) => R): (argument: A) => R {
  const answers = new Map<A, R>()
  return argument => {
    if (answers.has(argument)) return answers.get(argument) as R
    const answer = work(argument)
    answers.set(argument, answer)
    return answer
  }
}

// A declaration by its file and its place in that file's tree, the same from every symbol that
// reaches it.
function handleKey(handle: NodeHandle): string {
  return `${handle.path}\0${handle.index}`
}

// The API a symbol only extra declarations make is, as the scan named it: a global or a member it
// found, by the declarations they share, as a global a declare global adds isn't a global by its
// parent, or a member of a global only extra declarations make, such as Atomics.waitAsync when a
// lib brings Atomics in, by its parent's. A member of anything else, such as a dependency's own
// class, isn't one of the runtime's APIs.
function apiFor(symbol: CompilerSymbol, scan: Scan): string | undefined {
  for (const handle of symbol.declarations) {
    const api = scan.apis.get(handleKey(handle))
    if (api !== undefined) return api
  }
  const parent = symbol.getParent()
  if (parent === undefined) return undefined
  for (const handle of parent.declarations) {
    const container = scan.apis.get(handleKey(handle))
    if (container !== undefined) return jsName(container, symbol.name, scan.globals)
  }
  return undefined
}

// What an interface inherits rather than declares itself, less any name one of its bases declares
// somewhere allowed: a module that gives console a method through a base interface of its own
// declares that method, whichever base's declaration TypeScript happens to pick when Node's types
// have one of the same name.
function inherited(
  checker: Checker,
  symbol: CompilerSymbol,
  allowed: (path: string) => boolean,
): CompilerSymbol[] {
  const declared = checker.getDeclaredTypeOfSymbol(symbol)
  if (!declared.isClassOrInterface()) return []
  const skipped = new Set([...symbol.getMembers().values()].map(member => member.name))
  for (const base of checker.getBaseTypes(declared)) {
    for (const property of checker.getPropertiesOfType(base)) {
      if (property.declarations.some(handle => allowed(handle.path))) skipped.add(property.name)
    }
  }
  return checker.getPropertiesOfType(declared).filter(property => !skipped.has(property.name))
}

// The line, from 1, of the declaration a handle points at, which means reading its file's tree.
function lineOf(handle: NodeHandle): number | undefined {
  const declaration = handle.resolve()
  if (declaration === undefined) return undefined
  let node: Node = declaration
  while (node.parent !== undefined) node = node.parent
  if (node.kind !== SyntaxKind.SourceFile) return undefined
  const file = node as SourceFile
  return file.getLineAndCharacterOfPosition(declaration.getStart(file)).line + 1
}

// The file a handle's declaration is in, by the name the program gives it.
function byName(program: Program, handle: NodeHandle): string {
  return program.getSourceFileByPath(handle.path)?.fileName ?? handle.path
}

// The node that runs exactly from start to end, which is what a diagnostic about an expression
// spans, found from the last token in it upwards.
function spanned(file: SourceFile, start: number, end: number): Node | undefined {
  for (
    let node: Node | undefined = getTokenAtPosition(file, end - 1);
    node !== undefined;
    node = node.parent
  ) {
    if (node.end > end) return undefined
    if (node.end === end && node.getStart(file) === start) return node
  }
  return undefined
}

// Whether a node is one of the tree's own. Some errors are on a word of the syntax, such as return
// or satisfies, which isn't in the tree. getTokenAtPosition makes a token of it, and asking the
// compiler about one of those throws.
function isOwnChild(node: Node): boolean {
  let own = false
  node.parent?.forEachChild(each => {
    own ||= each === node
    return undefined
  })
  return own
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
    if (!isConst(declaration) || declaration.initializer === undefined) return
    // Under any casts and parentheses, as a const can hold a call with a cast on it.
    const initializer = unasserted(declaration.initializer)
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

// What a property TypeScript can't find was looked for on, when that's an object of the client or
// one of its members, by a read or by destructuring.
function lackedBy(
  program: Program,
  checker: Checker,
  { code, fileName, pos, end }: Diagnostic,
  clientKey: string | undefined,
  root: string,
): FoundDiagnostic['lacks'] {
  if (!noSuchProperty.has(code) || clientKey === undefined || fileName === undefined) return
  const file = isModuleCode(root, fileName) ? program.getSourceFile(fileName) : undefined
  const name = file === undefined ? undefined : spanned(file, pos, end)
  if (name === undefined || !isIdentifier(name)) return
  const clientInterface = (node: Node): string | undefined => {
    const symbol = checker.getTypeAtLocation(node).getSymbol()
    const declarations = symbol?.declarations ?? []
    const all = declarations.every(handle => handle.path === clientKey)
    return all && declarations.length > 0 ? symbol?.name : undefined
  }
  const object = isPropertyAccessExpression(name.parent)
    ? unasserted(name.parent.expression)
    : name.parent.parent
  const on = clientInterface(object)
  if (on !== undefined) return { on, name: name.text }
  if (!isPropertyAccessExpression(object)) return
  const holder = clientInterface(object.expression)
  return holder === undefined ? undefined : { on: holder, member: object.name.text }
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
  return member === undefined
    ? ''
    : `${found.file ?? ''}\0${member.key}\0${member.line}\0${member.column}`
}

// A use one of TypeScript's advice errors is about, by its file, API and place.
function apiCallOf(found: FoundDiagnostic): string {
  return found.api === undefined
    ? ''
    : `${found.file ?? ''}\0${found.api}\0${found.line}\0${found.column}`
}

// Everything TypeScript has to say of a program, whatever stage it stops at for an author, so an
// error only counts as gone when it's in none of them.
const everyError = (program: Program): Diagnostic[] => [
  ...program.getSyntacticDiagnostics(),
  ...program.getProgramDiagnostics(),
  ...program.getGlobalDiagnostics(),
  ...program.getSemanticDiagnostics(),
]

// What TypeScript calls the type a later prop has until its revision (blocks/later.ts).
const untilThen = /\b(?:NeedsBlocks|NotYet)</

// The SDK calls a directive hides, and the uses of an API the runtime lacks, which fail on macOS
// 26.0 whatever the directive says: what only the check without the directives finds. Nothing else
// from it is used, so a directive goes on hiding every other error, as TypeScript intends.
function hiddenIn(
  plain: readonly FoundDiagnostic[] | undefined,
  found: readonly FoundDiagnostic[],
  directed: ReadonlyMap<string, Directed>,
): FoundDiagnostic[] {
  const seen = new Set(found.map(callOf))
  const advised = new Set(found.map(apiCallOf))
  return (plain ?? []).flatMap(each => {
    // One TypeScript just can't find builds today with a directive over it, and the author wrote
    // that directive knowing the name isn't there, so it goes on hiding it.
    if (each.unresolved === true) return []
    const unseen =
      each.api !== undefined
        ? !advised.has(apiCallOf(each))
        : each.member !== undefined && each.twin !== true && !seen.has(callOf(each))
    const suppressedBy = directiveOver(directed, each)
    return unseen && suppressedBy !== undefined ? [{ ...each, suppressedBy }] : []
  })
}

// The directive that hides an error: the last one above it, or the file's first.
function directiveOver(
  directed: ReadonlyMap<string, Directed>,
  { file = '', line = 0 }: FoundDiagnostic,
): Directive | undefined {
  const directives = directed.get(file)?.directives ?? []
  return (directives.filter(each => each.line < line).at(-1) ?? directives[0])?.kind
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

// The module's own code whose comments hold a // @ts-ignore or // @ts-expect-error, each with
// its text with the @ of each directive swapped for a space, and the directives by line. A
// directive counts when it's in a comment with nothing but slashes, asterisks and spaces before
// it on its line, which covers every form TypeScript reads; a mention in a string, or in the
// middle of a comment, doesn't.
function directivesIn(program: Program, loaded: Loaded): Map<string, Directed> {
  const found = new Map<string, Directed>()
  for (const name of program.getSourceFileNames()) {
    if (!isModuleCode(loaded.files.root, name)) continue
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

// Whether a file is the module's own code rather than a dependency's: anything outside a
// node_modules folder, whether it's in the module's folder or not, so workspace source the module
// imports, or a project its tsconfig references, is the module's own, as the build bundles it as
// such. It's the one line BF-CAP-001, the directive check, BF-CAP-004 and the runtime checks all
// draw, so none of them can stop at a place the others look past.
const isModuleCode = (root: string, file: string): boolean =>
  !relative(root, file).split(sep).includes('node_modules')

// The module's own code in the program, in its folder or not, that TypeScript doesn't check: any
// file a referenced project holds, any with // @ts-nocheck, and JavaScript, which allowJs brings
// in, unless checkJs is on or the file says // @ts-check. Declaration files hold no calls, so
// they're left out.
function uncheckedFiles(program: Program, loaded: Loaded): UncheckedFile[] {
  const { files, referenced, options } = loaded
  const found: UncheckedFile[] = []
  for (const name of program.getSourceFileNames()) {
    if (!isModuleCode(files.root, name)) continue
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
// was checked. The SDK's client file the program holds with other text in place of the file on
// disk goes by size and time wherever it is, as its text in the program never matches the disk.
// An SDK outside any node_modules, such as one a workspace links in, counts as the module's own,
// so going by its text left every session out of date and every preview started afresh.
function stampsOf(
  program: Program,
  root: string,
  textOf: (name: string) => string | undefined,
  replaced: string | undefined,
): string {
  const hash = createHash('sha256')
  for (const name of program.getSourceFileNames()) {
    if (isModuleCode(root, name) && name !== replaced) {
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

// Whether there's a file at the path, through a link if it's one.
function isFile(path: string): boolean {
  try {
    return statSync(path).isFile()
  } catch {
    return false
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
    const found =
      this.name(folder) !== undefined ? folder : parent === folder ? undefined : this.of(folder)
    this.#folders.set(folder, found)
    return found
  }

  // The name in a folder's package.json, when it has one.
  name(folder: string): string | undefined {
    if (this.#names.has(folder)) return this.#names.get(folder)
    const { name: given } = packageJson(folder)
    const name = typeof given === 'string' ? given : undefined
    this.#names.set(folder, name)
    return name
  }

  // Whether a package has types and nothing that could run: one of @types whose own package isn't
  // installed where the module or the types can reach it, or one with no code in it at all,
  // wherever its package.json says any is.
  onlyTypes(folder: string, root: string): boolean {
    const typed = /^@types\/(.+)$/.exec(this.name(folder) ?? '')?.[1]
    if (typed === undefined) return !hasCode(folder)
    const name = typed.includes('__') ? `@${typed.replace('__', '/')}` : typed
    return [root, folder].every(from => installedAt(name, from) === undefined)
  }
}

// The folder of the package that code in the given folder gets by the name, if there is one.
function installedAt(name: string, from: string): string | undefined {
  for (let at = from; ; at = dirname(at)) {
    const folder = join(at, 'node_modules', name)
    if (existsSync(folder)) return folder
    if (dirname(at) === at) return undefined
  }
}

// Whether a package's folder has a file of JavaScript or TypeScript in it that isn't only types,
// leaving out the packages inside it. A folder that can't be read might.
function hasCode(folder: string): boolean {
  try {
    return readdirSync(folder, { withFileTypes: true }).some(each => {
      if (each.isDirectory()) {
        return each.name !== 'node_modules' && hasCode(join(folder, each.name))
      }
      return /\.[cm]?[jt]sx?$/.test(each.name) && !isDeclaration(each.name)
    })
  } catch {
    return true
  }
}

// What a folder's package.json holds, nothing when there isn't one that can be read.
function packageJson(folder: string): Readonly<Record<string, unknown>> {
  try {
    const json: unknown = JSON.parse(readFileSync(join(folder, 'package.json'), 'utf8'))
    return typeof json === 'object' && json !== null ? (json as Record<string, unknown>) : {}
  } catch {
    return {}
  }
}

// A file the check read, named the same wherever the module is: the module's own files from its
// folder, a package's files as node_modules/<package>/<path in it> wherever the package really is,
// and anything else from the module's folder, all with / between folders.
function inputName(root: string, file: string, packages: PackageLookup): string {
  const inside = fromRoot(root, file)
  if (!inside.startsWith('../') && !inside.split('/').includes('node_modules')) return inside
  const real = realPath(file)
  if (real.split(sep).includes('node_modules')) {
    const folder = packages.of(real)
    const name = folder === undefined ? undefined : packages.name(folder)
    if (folder !== undefined && name !== undefined) {
      return `node_modules/${name}/${relative(folder, real).split(sep).join('/')}`
    }
  }
  return inside
}

// The SHA-256 of a text the program holds, or of a file's bytes on disk, or gone when it can't be
// read.
function contentHash(source: string, isText: boolean): string {
  if (isText) return createHash('sha256').update(source).digest('hex')
  try {
    return createHash('sha256').update(readFileSync(source)).digest('hex')
  } catch {
    return 'gone'
  }
}

// An object literal's members, where each one is and what taking it out removes, with the members
// of any object or array in it.
function objectLayout(file: SourceFile, object: Node): JsonObjectLayout {
  const { text } = file
  const properties = isObjectLiteralExpression(object) ? [...object.properties] : []
  const members = properties.flatMap(property => {
    if (!isPropertyAssignment(property)) return []
    const { name, initializer } = property
    const key = isStringLiteral(name) || isIdentifier(name) ? name.text : undefined
    return key === undefined
      ? []
      : [{ key, start: property.getStart(file), end: property.end, initializer }]
  })
  return {
    start: object.getStart(file),
    end: object.end,
    members: members.map((member, index): JsonMemberLayout => {
      const comma = commaAfter(text, member.end)
      return {
        name: member.key,
        start: member.start,
        end: member.end,
        value: valueLayout(file, member.initializer),
        ...(comma === undefined ? {} : { comma }),
        removal: removal(text, members, index),
      }
    }),
  }
}

function valueLayout(file: SourceFile, value: Node): JsonValueLayout {
  const range = { start: value.getStart(file), end: value.end }
  if (isObjectLiteralExpression(value)) return { ...range, object: objectLayout(file, value) }
  if (isArrayLiteralExpression(value)) {
    return {
      ...range,
      elements: [...value.elements].map(each => ({ start: each.getStart(file), end: each.end })),
    }
  }
  return range
}

// What taking out the member at index removes, so the members around it and every comment stay:
// the member and the comma after it, or for the last one the comma before it. A member on a line
// of its own with nothing after it there goes with its whole line, line break and all, whichever
// line break the text uses, and one with a comment after it leaves the comment where it was, at
// the member's indentation.
function removal(
  text: string,
  members: readonly { readonly start: number; readonly end: number }[],
  index: number,
): JsonRange[] {
  const member = members[index]
  if (member === undefined) return []
  const lineStart = text.lastIndexOf('\n', member.start - 1) + 1
  const ownLine = /^[ \t]*$/.test(text.slice(lineStart, member.start))
  const comma = commaAfter(text, member.end)
  // Where the member, with its comma if it has one, stops, and what's after that on its line.
  const stop = comma === undefined ? member.end : comma + 1
  const lineEnd = text.indexOf('\n', stop)
  const rest = text.slice(stop, lineEnd === -1 ? text.length : lineEnd)
  const space = /^[ \t]*/.exec(rest)?.[0].length ?? 0
  const alone = ownLine && lineEnd !== -1 && /^[ \t\r]*$/.test(rest)
  const own = alone
    ? { start: lineStart, end: lineEnd + 1 }
    : { start: member.start, end: stop + space }
  if (comma !== undefined) return [own]
  const previous = members[index - 1]
  const before = previous === undefined ? undefined : commaAfter(text, previous.end)
  if (before === undefined) return [own]
  // On the same line as the comma before it, the two go together, with the space between them.
  if (!text.slice(before, member.start).includes('\n')) {
    return [{ start: before, end: member.end }]
  }
  return [{ start: before, end: before + 1 }, own]
}

// Where the comma after a value is, past any space and comments, or nothing when the next thing
// isn't one.
function commaAfter(text: string, from: number): number | undefined {
  let at = from
  for (;;) {
    while (at < text.length && /\s/.test(text[at] ?? '')) at += 1
    if (text.startsWith('//', at)) {
      const end = text.indexOf('\n', at)
      at = end === -1 ? text.length : end
    } else if (text.startsWith('/*', at)) {
      const end = text.indexOf('*/', at + 2)
      at = end === -1 ? text.length : end + 2
    } else {
      return text[at] === ',' ? at : undefined
    }
  }
}
