// The runtime contract: what a module can count on in Bifrost's module host and what it can't,
// from one source, as the two files HeimdallTests' RuntimeContractTests reads. contract.json lists
// every row the Swift test expects, and probe.js is the module it runs in the real host, which
// checks each row and logs what it found. The rows are every global and method the module config
// declares, found with TypeScript's own checker, which only have to be there; the probes and the
// host's globals in runtime-probes.ts, which have to be there and behave; the APIs the minimum
// macOS lacks, from module-runtime.ts, which have to be there exactly when the Mac running the
// test is at or past the macOS that brings them, and behave when they are; and everything the
// table says a module never has, which mustn't be there, each with why: the host keeps it away on
// every macOS, or JavaScriptCore keeps it behind a flag that a macOS after 26 could turn on, which
// the Swift test reports there rather than fails. runtime-contract.test.ts holds the
// committed files to what this makes now, so a table entry the Swift test hasn't got fails there.
// Once the table, the config or a probe has changed, node test/runtime-contract.ts writes them
// again.
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

import type { FileSystemCallbacks } from 'typescript/fs'
import { createFileSystemLayer, serverFS } from 'typescript/fs'
import type { Symbol as CompilerSymbol } from 'typescript/sync'
import { API, SymbolFlags } from 'typescript/sync'

import { callable, jsName } from '../src/build/compiler/widening.ts'
import {
  behindEngineFlags,
  floorLimited,
  minimumMacOS,
  withheldByHost,
} from '../src/build/module-runtime.ts'
import { moduleLibs } from './module-libs.ts'
import { builtIns, consoleLine, hostGlobals, later, syntax } from './runtime-probes.ts'

const repo = join(import.meta.dirname, '..', '..', '..')

export const fixtureFolder = join(
  repo,
  'Packages',
  'Bifrost',
  'Tests',
  'HeimdallTests',
  'Fixtures',
  'RuntimeContract',
)

// What a row is: a global or a method the module config declares, a probe of a built-in or of
// syntax, one of the host's globals, an API the minimum macOS lacks, or one a module never has.
// The last two are the table's own names.
export type Kind = 'global' | 'member' | 'probe' | 'host' | 'floorLimited' | 'hostExcluded'

export interface Row {
  readonly kind: Kind
  readonly name: string
  // The APIs the row looks up from globalThis, by their JavaScript names.
  readonly apis: readonly string[]
  // The body of the function that checks the row's behaviour, for a row that has one.
  readonly check?: string
  // The first macOS with the API, for an API the minimum macOS lacks.
  readonly macOS?: string
  // Why a module never has the API: the host keeps it away, or a JavaScriptCore flag is off.
  readonly reason?: 'host' | 'flag'
}

// The iterator protocol's methods, which TypeScript declares on the Iterator interface that every
// iterator has, but which each iterator has itself rather than Iterator.prototype.
const protocol = new Set([
  'Iterator.prototype.next',
  'Iterator.prototype.return',
  'Iterator.prototype.throw',
])

// The compiler only reads, as a check does.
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

const isValue = (symbol: CompilerSymbol) => (symbol.flags & SymbolFlags.Value) !== 0

// A global or a method TypeScript declares, by its JavaScript name, with the files that declare it
// as the checker gives them, which are canonical paths, lower-case on a Mac.
export interface Declared {
  readonly name: string
  readonly files: readonly string[]
}

// Every global value a program with the module config's libs and the files given declares, and
// every method of one, by its JavaScript name: the statics a constructor's interface holds, what
// its instances have on their prototype, the members of an object such as Math, and the functions
// and classes of a namespace such as Intl. globalThis is a namespace too, of every global, so it
// adds nothing of its own. The globals come from a place in a lib file, as the compiler's own
// search for extra declarations reads them. With no files, the program has one empty file in
// memory, so it's the config's libs alone.
export function declaredIn(files: readonly string[] = []): {
  globals: Declared[]
  members: Declared[]
} {
  const empty = join(import.meta.dirname, 'runtime-contract-scope.ts')
  const api = new API({ cwd: import.meta.dirname, fs: readOnly })
  try {
    const snapshot = api.createSnapshot({
      fileSystem: createFileSystemLayer(files.length === 0 ? [[empty, 'export {}\n']] : []),
      createPrograms: [
        {
          rootFiles: files.length === 0 ? [empty] : [...files],
          compilerOptions: {
            lib: moduleLibs().map(name => `lib.${name}.d.ts`),
            types: [],
            noEmit: true,
          },
          options: {},
        },
      ],
    })
    const [program] = snapshot.operation.createdPrograms
    const lib = program?.getSourceFileNames().find(name => /(?:^|[\\/])lib\.es5\.d\.ts$/.test(name))
    if (program === undefined || lib === undefined) {
      throw new Error("TypeScript made no program with the module config's libs.")
    }
    const scope = program
      .getProject()
      .checker.getSymbolsInScope(
        { document: lib, position: 0 },
        SymbolFlags.Value | SymbolFlags.Type,
      )
    const names = {
      all: new Set(scope.map(symbol => symbol.name)),
      values: new Set(scope.filter(isValue).map(symbol => symbol.name)),
    }
    const pathsOf = (symbol: CompilerSymbol) => symbol.declarations.map(handle => handle.path)
    const members = new Map<string, Set<string>>()
    const add = (name: string, symbol: CompilerSymbol) => {
      if (protocol.has(name)) return
      members.set(name, new Set([...(members.get(name) ?? []), ...pathsOf(symbol)]))
    }
    for (const symbol of scope) {
      if (!callable(symbol.name, names)) continue
      // A member TypeScript names __@iterator@12 or the like has a symbol for its key.
      for (const [, member] of symbol.getMembers()) {
        if (member.name.startsWith('__') || (member.flags & SymbolFlags.Method) === 0) continue
        add(jsName(symbol.name, member.name, names), member)
      }
      const namespace = isValue(symbol) && (symbol.flags & SymbolFlags.ValueModule) !== 0
      if (namespace && symbol.name !== 'globalThis') {
        for (const [, each] of symbol.getExports()) {
          if (isValue(each)) add(`${symbol.name}.${each.name}`, each)
        }
      }
    }
    const byName = (a: Declared, b: Declared) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0)
    return {
      globals: scope
        .filter(isValue)
        .map(symbol => ({ name: symbol.name, files: pathsOf(symbol) }))
        .sort(byName),
      members: [...members].map(([name, paths]) => ({ name, files: [...paths] })).sort(byName),
    }
  } finally {
    api.close()
  }
}

// Every row of the contract, in the order the probe checks them.
export function contractRows(): Row[] {
  const { globals, members } = declaredIn()
  const behaviour = (name: string) => {
    const check = later[name]
    if (check === undefined) {
      throw new Error(`runtime-probes.ts has no behaviour for ${name}, which the table lists.`)
    }
    return check
  }
  return [
    ...globals.map(({ name }) => ({ kind: 'global' as const, name, apis: [name] })),
    ...members.map(({ name }) => ({ kind: 'member' as const, name, apis: [name] })),
    ...[...builtIns, ...syntax].map(probe => ({ kind: 'probe' as const, ...probe })),
    ...hostGlobals.map(probe => ({ kind: 'host' as const, ...probe })),
    ...floorLimited.map(({ name, macOS }) => ({
      kind: 'floorLimited' as const,
      name,
      apis: [name],
      check: behaviour(name),
      macOS,
    })),
    ...withheldByHost.map(name => ({
      kind: 'hostExcluded' as const,
      name,
      apis: [name],
      reason: 'host' as const,
    })),
    ...behindEngineFlags.map(name => ({
      kind: 'hostExcluded' as const,
      name,
      apis: [name],
      reason: 'flag' as const,
    })),
  ]
}

// The lines the probe sends with the console's methods, which the run's log has to have.
const consoleLines = () =>
  hostGlobals.flatMap(probe => (probe.name.startsWith('console.') ? [consoleLine(probe.name)] : []))

const header = [
  '// Generated by node modules/framework/test/runtime-contract.ts from module-runtime.ts, the',
  "// module config and runtime-probes.ts. Don't edit it by hand: change those and generate it",
  '// again.',
]

function contractJson(rows: readonly Row[]): string {
  const about =
    'Generated by node modules/framework/test/runtime-contract.ts for RuntimeContractTests, ' +
    'with probe.js. Do not edit it by hand.'
  const row = ({ kind, name, macOS, reason }: Row) =>
    `    ${JSON.stringify({ kind, name, macOS, reason })}`
  return [
    '{',
    `  "about": ${JSON.stringify(about)},`,
    `  "minimumMacOS": ${JSON.stringify(minimumMacOS)},`,
    `  "logs": ${JSON.stringify(consoleLines())},`,
    '  "rows": [',
    rows.map(row).join(',\n'),
    '  ]',
    '}',
    '',
  ].join('\n')
}

// The probe runs as a sloppy classic script, as a module's bundle does, which the eval and Annex B
// rows need. It looks each API up from globalThis without reading the last part, so an accessor
// isn't run, and keeps its own names inside one function, so the globals it reports are the
// runtime's. A lookup that throws reports present as null, which fails its row whatever the kind,
// so a getter that throws can't pass as missing. A check that gives a promise has ten seconds to
// settle before the report goes out without it. The report is JSON with anything outside printable
// ASCII escaped, in parts that fit the host's 4 KB log lines whatever they hold, numbered so the
// test can put them back together.
const runner = String.raw`  var rows = []
  var waiting = []
  var sent = false
  function same(a, b) {
    return JSON.stringify(a) === JSON.stringify(b)
  }
  function throws(f, C) {
    try {
      f()
      return false
    } catch (error) {
      return error instanceof C
    }
  }
  function parses(source) {
    try {
      Function(source)
      return true
    } catch (error) {
      return false
    }
  }
  function has(path) {
    var parts = path.split('.')
    var value = globalThis
    for (var i = 0; i < parts.length; i += 1) {
      if (value === null || value === undefined || !(parts[i] in Object(value))) return false
      if (i < parts.length - 1) value = value[parts[i]]
    }
    return true
  }
  function row(kind, name, apis, check) {
    var found = { kind: kind, name: name, present: false, behaves: null, detail: null }
    rows.push(found)
    try {
      found.present = apis.every(has)
    } catch (error) {
      found.present = null
      found.detail = String(error)
      return
    }
    if (!found.present || check === undefined) return
    try {
      var result = check()
      if (result !== null && typeof result === 'object' && typeof result.then === 'function') {
        found.detail = 'It never settled.'
        waiting.push(Promise.resolve(result).then(function (value) {
          found.behaves = value === true
          found.detail = null
        }, function (error) {
          found.behaves = false
          found.detail = String(error)
        }))
      } else {
        found.behaves = result === true
      }
    } catch (error) {
      found.behaves = false
      found.detail = String(error)
    }
  }
  function send() {
    if (sent) return
    sent = true
    var globals = Object.getOwnPropertyNames(globalThis).sort()
    var json = JSON.stringify({ rows: rows, globals: globals })
    var ascii = json.replace(/[^ -~]/g, function (c) {
      return '\\u' + ('000' + c.charCodeAt(0).toString(16)).slice(-4)
    })
    var size = 3000
    var parts = Math.ceil(ascii.length / size)
    for (var i = 0; i < parts; i += 1) {
      console.log('runtime-contract-report ' + (i + 1) + '/' + parts + ' ' +
        ascii.slice(i * size, (i + 1) * size))
    }
  }
`

function probeJs(rows: readonly Row[]): string {
  const indent = (text: string, by: string) =>
    text
      .split('\n')
      .map(line => (line === '' ? line : by + line))
      .join('\n')
  const call = ({ kind, name, apis, check }: Row) => {
    const head = `  row(${JSON.stringify(kind)}, ${JSON.stringify(name)}, ${JSON.stringify(apis)}`
    return check === undefined
      ? `${head})`
      : `${head}, function () {\n${indent(check, '    ')}\n  })`
  }
  return [
    ...header,
    '//',
    "// The runtime contract's probe, which RuntimeContractTests runs as a module in the real",
    '// host. It checks every row of contract.json and logs what it found.',
    ';(function () {',
    runner,
    ...rows.map(call),
    '',
    '  Promise.all(waiting).then(send, send)',
    '  setTimeout(send, 10000)',
    '})()',
    '',
  ].join('\n')
}

// The fixture's files by name, as they should be now.
export function contractFiles(): Map<string, string> {
  const rows = contractRows()
  return new Map([
    ['contract.json', contractJson(rows)],
    ['probe.js', probeJs(rows)],
  ])
}

if (import.meta.main) {
  mkdirSync(fixtureFolder, { recursive: true })
  for (const [name, text] of contractFiles()) writeFileSync(join(fixtureFolder, name), text)
  console.log(`Wrote ${fixtureFolder}.`)
}
