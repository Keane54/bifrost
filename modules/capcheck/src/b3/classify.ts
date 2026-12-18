// Which of TypeScript's errors in a module are a later option the module can't count on, for the
// withOptions candidate, found with the checker and the catalogue rather than from TypeScript's
// wording. withOptions' gate is never, so TypeScript's own error only says "Type 'string' is not
// assignable to type 'undefined'", and nothing in it names the call or the option.
//
// The program is made as the module compiler's was: the module's own tsconfig, with the client
// file replaced by the same declarations. For an error on an argument of a call, or on a property
// of an object written as one, the checker gives the parameter that argument goes to. When that's
// the SDK's Gated type, its second type argument is the call's interface of later options, which
// the catalogue ties to the call, and the parameter's own properties say which of those options
// are closed at this minimum. The error is about one of them when the property it's on is one, or
// when the argument has one with a value. A generic wrapper that keeps the call's parameters
// keeps Gated too, so an option through it is found as well.
//
// It's the smallest classification that does the job for the prototype, and it builds a second
// program beside the module compiler's. D1's belongs in the compiler's adapter, as the TS2722 one
// does, and has to settle what this one leaves alone: an option in an object that isn't written
// as a call's argument stays TypeScript's error, and an argument that has an option and another
// error at once is reported for the option only.
import { dirname, isAbsolute, join, relative, sep } from 'node:path'

import {
  getTokenAtPosition,
  isCallExpression,
  isIdentifier,
  isObjectLiteralExpression,
  isParenthesizedExpression,
  isPropertyAssignment,
  isShorthandPropertyAssignment,
} from 'typescript/ast'
import type { Node, SourceFile } from 'typescript/ast'
import { createFileSystemLayer, serverFS } from 'typescript/fs'
import type { FileSystemCallbacks } from 'typescript/fs'
import { API, DiagnosticCategory, TypeFlags } from 'typescript/sync'
import type { Checker, Diagnostic, Program, Symbol as CompilerSymbol, Type } from 'typescript/sync'

import type { CallModel } from './emit.ts'

export interface OptionError {
  // The error as TypeScript gave it, by its file, line and column (both from 1) and code.
  readonly file: string
  readonly line: number
  readonly column: number
  readonly code: number
  // The call and the later option it's about.
  readonly call: CallModel
  readonly option: string
  readonly introduced: number
}

export interface ClassifyInput {
  // The module's folder, tsconfig and entry, as full real paths.
  readonly root: string
  readonly tsconfig: string
  readonly entry: string
  // The SDK's import and the client file the module compiler replaces, from the file the import
  // resolves to, with the declarations it put there.
  readonly specifier: string
  readonly clientDeclaration: string
  readonly declarations: string
  // Each call with later options, by the interface the SDK lists them in, such as
  // SlackHistoryLater.
  readonly calls: ReadonlyMap<string, CallModel>
}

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

export function optionErrors(input: ClassifyInput): OptionError[] {
  const api = new API({ cwd: input.root, fs: readOnly })
  try {
    const config = api.parseConfigFile(input.tsconfig)
    const options = { ...config.options, noCheck: false }
    const resolver = api.createModuleResolver(options)
    let sdk: string | undefined
    try {
      sdk = resolver.resolveModuleName(input.specifier, dirname(input.entry)).resolvedModule
        ?.resolvedFileName
    } finally {
      resolver.dispose()
    }
    if (sdk === undefined) return []
    const client = join(dirname(sdk), input.clientDeclaration)
    const rootFiles = config.fileNames.some(name => name === input.entry)
      ? [...config.fileNames]
      : [...config.fileNames, input.entry]
    const snapshot = api.createSnapshot({
      fileSystem: createFileSystemLayer([[client, input.declarations]]),
      createPrograms: [{ rootFiles, compilerOptions: options }],
    })
    try {
      const [program] = snapshot.operation.createdPrograms
      const { checker } = program.getProject()
      const sdkFolder = `${api.getCanonicalFileName(dirname(sdk))}/`
      const fromSdk = (symbol: CompilerSymbol | undefined) =>
        symbol !== undefined &&
        symbol.declarations.length > 0 &&
        symbol.declarations.every(handle => handle.path.startsWith(sdkFolder))
      const found: OptionError[] = []
      for (const diagnostic of program.getSemanticDiagnostics()) {
        if (diagnostic.category !== DiagnosticCategory.Error) continue
        const name = diagnostic.fileName
        if (name === undefined || !ownFile(input.root, name)) continue
        const error = classify(program, checker, diagnostic, input.calls, fromSdk)
        if (error !== undefined) found.push(error)
      }
      return found
    } finally {
      snapshot.dispose()
    }
  } finally {
    api.close()
  }
}

function classify(
  program: Program,
  checker: Checker,
  diagnostic: Diagnostic,
  calls: ReadonlyMap<string, CallModel>,
  fromSdk: (symbol: CompilerSymbol | undefined) => boolean,
): OptionError | undefined {
  const file = program.getSourceFile(diagnostic.fileName ?? '')
  const start = diagnostic.startPosition
  if (file === undefined || start === undefined) return
  const node = spanned(file, diagnostic.pos, diagnostic.end)
  if (node === undefined) return
  // The property of an object written as the argument, when the error is on its name.
  let property: string | undefined
  let argument: Node = node
  const holder = node.parent
  if (
    isIdentifier(node) &&
    holder !== undefined &&
    (isPropertyAssignment(holder) || isShorthandPropertyAssignment(holder)) &&
    holder.name.pos === node.pos &&
    holder.name.end === node.end &&
    holder.parent !== undefined &&
    isObjectLiteralExpression(holder.parent)
  ) {
    property = node.text
    argument = holder.parent
  }
  while (argument.parent !== undefined && isParenthesizedExpression(argument.parent)) {
    argument = argument.parent
  }
  const callNode = argument.parent
  if (callNode === undefined || !isCallExpression(callNode)) return
  const index = [...callNode.arguments].findIndex(
    each => each.pos === argument.pos && each.end === argument.end,
  )
  if (index === -1) return
  const signature = checker.getResolvedSignature(callNode)
  if (checker.isUnknownSignature(signature)) return
  // The parameter the argument goes to has to be the SDK's Gated<Options, Later, P>.
  const parameter = checker.getNonNullableType(checker.getParameterType(signature, index))
  const gate = parameter.getAliasSymbol()
  if (gate?.name !== 'Gated' || !fromSdk(gate)) return
  const later = parameter.getAliasTypeArguments()[1]?.getSymbol()
  const call = later === undefined || !fromSdk(later) ? undefined : calls.get(later.name)
  if (call === undefined) return
  // The later options this parameter takes nothing for.
  const closed = call.later.filter(each => isClosed(checker, parameter.getProperty(each.name)))
  const option =
    property === undefined
      ? closed.find(each => hasValue(checker, checker.getTypeAtLocation(argument), each.name))
      : closed.find(each => each.name === property)
  if (option === undefined) return
  return {
    file: diagnostic.fileName ?? '',
    line: start.line + 1,
    column: start.character + 1,
    code: diagnostic.code,
    call,
    option: option.name,
    introduced: option.since,
  }
}

// Whether a property is there and takes nothing, which is never, or undefined when it's optional
// and exactOptionalPropertyTypes is off.
function isClosed(checker: Checker, property: CompilerSymbol | undefined): boolean {
  if (property === undefined) return false
  return isNever(checker.getNonNullableType(checker.getTypeOfSymbol(property)))
}

// Whether a type has the property with something other than undefined in it.
function hasValue(checker: Checker, type: Type, name: string): boolean {
  const property = checker.getPropertyOfType(type, name)
  if (property === undefined) return false
  return !isNever(checker.getNonNullableType(checker.getTypeOfSymbol(property)))
}

const isNever = (type: Type) => (type.flags & TypeFlags.Never) !== 0

// The node that runs exactly from start to end, which is what a diagnostic about an expression
// spans, found from the last token in it upwards, as the module compiler's adapter does.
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

// A module's own file, inside its folder and outside node_modules.
function ownFile(root: string, name: string): boolean {
  const inside = relative(root, name)
  if (isAbsolute(inside) || inside.startsWith('..')) return false
  return !inside.split(sep).includes('node_modules')
}
