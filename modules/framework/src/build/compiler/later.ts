// What a module draws with that came later than the Bifrost it counts on: a block, a prop, a choice
// or an icon that a later revision of ui brought. The SDK's types leave each of them out at the
// revision the module's minimums guarantee, so using one is an error of TypeScript's there and
// isn't one at the latest, which is how it's told from a mistake of the author's own. That takes
// one more check, however many revisions lie between, and only once something's wrong.
//
// What was used is read from the types at the latest and never from how the code looks, so an
// alias, a spread or a variable does as well as the tag itself. A use the types can't put a name to
// is found by halving the revisions until the one that mends it is left.
//
// adapter.ts runs the checks and hands their programs to this file, and the two are the only ones
// in the compiler that import TypeScript.
import type { Node } from 'typescript/ast'
import {
  isCallExpression,
  isConditionalExpression,
  isIdentifier,
  isJsxAttribute,
  isJsxElement,
  isJsxOpeningElement,
  isJsxSelfClosingElement,
  isJsxSpreadAttribute,
  isParenthesizedExpression,
  isPropertyAssignment,
  isReturnStatement,
  isSatisfiesExpression,
  isShorthandPropertyAssignment,
  isVariableDeclaration,
} from 'typescript/ast'
import type { Checker, Symbol as CompilerSymbol, NodeHandle, Program, Type } from 'typescript/sync'
import { SymbolFlags } from 'typescript/sync'

import { laterThing } from './catalogue.ts'

// What of ui the module's minimums don't guarantee.
export interface LaterUI {
  // Each thing by its path in the catalogue's later, with the revision that brought it.
  readonly items: ReadonlyMap<string, number>
  // The client's declarations with ui at a revision, and everything else as the module has it.
  readonly at: (revision: number) => string
}

// A use of one of them.
export interface LaterUse {
  // The revision that brought it.
  readonly since: number
  // Its path in the catalogue's later, left out when the types can't say what it was.
  readonly path?: string
  // The prop a later icon was given to, such as Button.icon, when that's one of a block's own.
  readonly on?: string
  // Whether it's a choice or an icon that isn't given to an element here, as in a typed table.
  readonly held?: true
}

// One of TypeScript's errors, by where it is in its file and its code, which is the same error in
// two programs when all of them are.
export interface CodeError {
  readonly file?: string | undefined
  readonly pos?: number | undefined
  readonly end?: number | undefined
  readonly code: number
}

export const errorKey = ({ file, pos, end, code }: CodeError): string =>
  `${file}\0${pos}\0${end}\0${code}`

// The project checked with ui at one revision: every error TypeScript has there, and the node one
// of the module's own is about.
export interface Revised {
  readonly program: Program
  readonly errors: readonly CodeError[]
  readonly nodeOf: (error: CodeError) => Node | undefined
}

// The files the SDK's types come from: its entry, and whether a declaration is in one of them.
export interface SdkTypes {
  readonly entry: string
  readonly holds: (declaration: NodeHandle) => boolean
}

// What each error a later ui mends is a use of, by errorKey, with nothing for one that only comes
// from a use another error has named. The errors that aren't in it are the author's to fix.
export type LaterUses = ReadonlyMap<string, readonly LaterUse[]>

// Which of the errors in the module's own code are later uses, and what of, given every error it
// has at its own revision. at checks the project with ui at a revision and gives what read makes of
// it, and the program goes after that.
export function laterUses(
  own: readonly CodeError[],
  every: readonly CodeError[],
  { items }: LaterUI,
  sdk: SdkTypes,
  at: <T>(revision: number, read: (revised: Revised) => T) => T,
): LaterUses {
  const uses = new Map<string, readonly LaterUse[]>()
  const revisions = [...new Set(items.values())].sort((one, other) => one - other)
  const latest = revisions.at(-1)
  if (latest === undefined || own.length === 0) return uses
  const known = new Set(every.map(errorKey))
  const unnamed = at(latest, revised => {
    const left = new Set(revised.errors.map(errorKey))
    const gone = own.filter(each => !left.has(errorKey(each)))
    const rest = named(gone, new LaterNames(revised.program, sdk, items), revised, uses)
    return rest.filter(mendedBy(revised.errors, known))
  })
  // One check of each revision asked about, however many errors ask.
  const checked = new Map<number, readonly CodeError[]>()
  const errorsAt = (revision: number) => {
    const errors = checked.get(revision) ?? at(revision, revised => revised.errors)
    checked.set(revision, errors)
    return errors
  }
  const places = new Set<string>()
  for (const each of unnamed) {
    let [low, high] = [0, revisions.length - 1]
    while (low < high) {
      const middle = Math.floor((low + high) / 2)
      if (mendedBy(errorsAt(revisions[middle] as number), known)(each)) high = middle
      else low = middle + 1
    }
    const since = revisions[low] as number
    const place = `${each.file}\0${each.pos}\0${since}`
    uses.set(errorKey(each), places.has(place) ? [] : [{ since }])
    places.add(place)
  }
  return uses
}

// Whether an error is gone at a revision for good. TypeScript can give one mistake another code or
// a smaller place when the types around it grow, as a table with a key missing has several missing
// later on, so an error with a new one over it isn't mended. That leaves it as TypeScript's own,
// which it was anyway, and no use is ever claimed that isn't one.
function mendedBy(errors: readonly CodeError[], known: ReadonlySet<string>) {
  const left = new Set(errors.map(errorKey))
  const fresh = errors.filter(each => !known.has(errorKey(each)))
  return (error: CodeError): boolean =>
    !left.has(errorKey(error)) && !fresh.some(each => overlap(each, error))
}

const overlap = (one: CodeError, other: CodeError): boolean =>
  one.file === other.file && (one.pos ?? 0) < (other.end ?? 0) && (other.pos ?? 0) < (one.end ?? 0)

// Puts what the types can name into uses, and gives the errors they can't. Two errors at one place
// can be about the same thing, and one inside an element that's already named, such as a handler's
// argument with no type on a block that isn't there, goes with the element.
function named(
  gone: readonly CodeError[],
  names: LaterNames,
  { nodeOf }: Revised,
  uses: Map<string, readonly LaterUse[]>,
): CodeError[] {
  const unnamed: CodeError[] = []
  const covered: CodeError[] = []
  const seen = new Set<string>()
  for (const each of gone) {
    const { file } = each
    const node = nodeOf(each)
    const { found, around } = node === undefined ? { found: [], around: node } : names.at(node)
    if (found.length === 0 || around === undefined) {
      unnamed.push(each)
      continue
    }
    covered.push({ file, pos: around.pos, end: around.end, code: each.code })
    const fresh = found.filter(({ path }) => {
      const key = `${file}\0${each.pos}\0${path}`
      return seen.has(key) ? false : seen.add(key)
    })
    uses.set(errorKey(each), fresh)
  }
  return unnamed.filter(each => {
    const inside = covered.some(by => overlap(by, each) && (each.end ?? 0) <= (by.end ?? 0))
    if (inside) uses.set(errorKey(each), [])
    return !inside
  })
}

// The later blocks a type can be, by the name each block's type carries as its first argument. Only
// the SDK's own Block counts, as a module can have a type of that name too.
export function laterBlocks(
  checker: Checker,
  type: Type,
  sdk: SdkTypes,
  items: ReadonlyMap<string, number>,
): LaterUse[] {
  const paths = partsOf(type).flatMap(each => blockName(checker, each, sdk) ?? [])
  return [...new Set(paths)].flatMap(path => {
    const since = items.get(path)
    return since === undefined ? [] : [{ path, since }]
  })
}

function blockName(checker: Checker, type: Type, sdk: SdkTypes): string | undefined {
  const symbol = type.getSymbol()
  if (symbol?.name !== 'Block' || !type.isTypeReference()) return undefined
  if (!symbol.declarations.every(sdk.holds)) return undefined
  // The other argument is the block's props, which are never a string.
  return checker.getTypeArguments(type).find(each => each.isStringLiteralType())?.value
}

// The types a union or an intersection is made of, or the type on its own.
function partsOf(type: Type): readonly Type[] {
  if (!type.isUnionType() && !type.isIntersectionType()) return [type]
  return type.getTypes().flatMap(partsOf)
}

// Each expression a conditional can come to, or the expression on its own.
function outcomes(node: Node): Node[] {
  if (isParenthesizedExpression(node)) return outcomes(node.expression)
  if (!isConditionalExpression(node)) return [node]
  return [...outcomes(node.whenTrue), ...outcomes(node.whenFalse)]
}

interface Named {
  readonly found: readonly LaterUse[]
  // The code whose other errors go with this one.
  readonly around: Node
}

// What the errors a later ui mends are about, from the types of the program at the latest.
class LaterNames {
  readonly #program: Program
  readonly #checker: Checker
  readonly #sdk: SdkTypes
  readonly #items: ReadonlyMap<string, number>
  readonly #exports: CompilerSymbol | undefined
  readonly #props = new Map<string, Type | undefined>()

  constructor(program: Program, sdk: SdkTypes, items: ReadonlyMap<string, number>) {
    this.#program = program
    this.#checker = program.getProject().checker
    this.#sdk = sdk
    this.#items = items
    const entry = program.getSourceFile(sdk.entry)
    this.#exports = entry === undefined ? undefined : this.#checker.getSymbolAtLocation(entry)
  }

  at(node: Node): Named {
    const { parent } = node
    const tag = isJsxOpeningElement(parent) || isJsxSelfClosingElement(parent) ? parent : undefined
    // What a return gives back, or what's held to a type by satisfies, is what's inside.
    const inside = isReturnStatement(node) || isSatisfiesExpression(node) ? node.expression : node
    const value = inside ?? node
    const blocks = this.#blocksAt(value)
    if (blocks.length > 0) {
      return { found: blocks, around: tag ?? (isCallExpression(parent) ? parent : node) }
    }
    if (tag !== undefined) {
      const given = this.#attributes(tag.attributes, this.#blockOf(tag.tagName))
      const element = tag.parent
      if (given.length > 0 || !isJsxElement(element)) return { found: given, around: tag }
      return { found: this.#children(element.openingElement), around: tag }
    }
    if (isJsxElement(parent)) {
      return { found: this.#children(parent.openingElement), around: node }
    }
    if (isJsxAttribute(parent)) {
      const attributes = parent.parent
      const taker = this.#checker.getContextualType(attributes as never)
      const element = attributes.parent
      const drawn = isJsxOpeningElement(element) || isJsxSelfClosingElement(element)
      const on = drawn ? this.#blockOf(element.tagName) : undefined
      const type = this.#checker.getTypeAtLocation(node)
      return { found: this.#given(taker, node.getText(), type, on), around: parent }
    }
    const { found, around } = this.#held(node, value)
    return { found: found.map(use => (isWord(use) ? { ...use, held: true } : use)), around }
  }

  // The same for a value that isn't given to an element here: one in a table or a variable, one a
  // function returns or takes, or one that satisfies a type.
  #held(node: Node, value: Node): Named {
    const { parent } = node
    const type = this.#checker.getTypeAtLocation(value)
    if (isSatisfiesExpression(node)) {
      const found = this.#compared(this.#checker.getTypeAtLocation(node.type), type)
      if (found.length > 0) return { found, around: node }
    }
    if (isPropertyAssignment(parent) || isShorthandPropertyAssignment(parent)) {
      const taker = this.#checker.getContextualType(parent.parent as never)
      const given = this.#given(taker, node.getText(), type)
      if (given.length > 0 || !isPropertyAssignment(parent)) return { found: given, around: parent }
      // A table's keys are its own, so what takes the value is all there is to go by.
      const own = this.#checker.getContextualType(parent.initializer as never)
      return { found: this.#compared(own, type), around: parent }
    }
    if (isVariableDeclaration(parent) && parent.initializer !== undefined) {
      const initial = this.#checker.getTypeAtLocation(parent.initializer)
      return { found: this.#compared(type, initial), around: parent }
    }
    const taker = this.#checker.getContextualType(value as never)
    return { found: this.#compared(taker, type), around: node }
  }

  // The later blocks an expression can be. A union of two blocks can keep only the wider one, so
  // for a conditional, or a constant that holds one, such as const Rule = wide ? Ribbon : Text,
  // it's each block the conditional can come to.
  #blocksAt(node: Node): LaterUse[] {
    const found = this.#laterBlocks(node)
    if (found.length > 0) return found
    const from = isIdentifier(node) ? this.#initializerOf(node) : node
    if (from === undefined || !isConditionalExpression(from)) return []
    return outcomes(from).flatMap(each => this.#laterBlocks(each))
  }

  #laterBlocks(node: Node): LaterUse[] {
    const type = this.#checker.getTypeAtLocation(node)
    return laterBlocks(this.#checker, type, this.#sdk, this.#items)
  }

  #initializerOf(name: Node): Node | undefined {
    const [handle] = this.#checker.getSymbolAtLocation(name)?.declarations ?? []
    const declaration = handle?.resolve(this.#program.getProject())
    if (declaration === undefined || !isVariableDeclaration(declaration)) return undefined
    return declaration.initializer
  }

  // The block a tag is, when it's one of the SDK's own and not a component around it.
  #blockOf(tag: Node): string | undefined {
    return blockName(this.#checker, this.#checker.getTypeAtLocation(tag), this.#sdk)
  }

  // What an element's attributes give it that's later, one by one and through each spread.
  #attributes(attributes: Node, on: string | undefined): LaterUse[] {
    const taker = this.#checker.getContextualType(attributes as never)
    const found: LaterUse[] = []
    attributes.forEachChild(each => {
      if (isJsxAttribute(each)) {
        const value = this.#checker.getTypeAtLocation(each.name)
        found.push(...this.#given(taker, each.name.getText(), value, on))
      } else if (isJsxSpreadAttribute(each)) {
        const value = this.#checker.getTypeAtLocation(each.expression)
        found.push(...this.#compared(taker, value, on))
      }
      return undefined
    })
    return once(found)
  }

  // Children on a block that only takes them on a later ui.
  #children({ attributes, tagName }: { readonly attributes: Node; readonly tagName: Node }) {
    const taker = this.#checker.getContextualType(attributes as never)
    const property = taker === undefined ? undefined : this.#property(taker, 'children')
    const path = property === undefined ? undefined : this.#pathOf(property, this.#blockOf(tagName))
    return path === undefined ? [] : this.#use(path)
  }

  // What's later in a value for a type: one of the type's choices or icons, or for an object, what
  // each of its properties gives. A property that only the SDK declares is what a block takes
  // already, as in a spread of CardProps & { motto: string }. The latest types have everything that
  // came since in there, but at the module's own revision it isn't there to be wrong.
  #compared(taker: Type | undefined, value: Type, on?: string): LaterUse[] {
    if (taker === undefined) return []
    const words = this.#words(taker, value)
    if (words.length > 0) return words
    const parts = value.isUnionType() ? value.getTypes() : [value]
    const properties = parts
      .filter(part => part.isObjectType() || part.isIntersectionType())
      .flatMap(part => this.#checker.getPropertiesOfType(part))
      .filter(({ declarations: by }) => by.length === 0 || !by.every(this.#sdk.holds))
    return once(
      properties.flatMap(property =>
        this.#given(taker, property.name, this.#checker.getTypeOfSymbol(property), on),
      ),
    )
  }

  // What's later in a value given for a property: a block, the property itself, or a choice or an
  // icon the property takes.
  #given(taker: Type | undefined, name: string, value: Type, on?: string): LaterUse[] {
    const property = taker === undefined ? undefined : this.#property(taker, name)
    if (property === undefined) return []
    const blocks = laterBlocks(this.#checker, value, this.#sdk, this.#items)
    if (blocks.length > 0) return blocks
    const path = this.#pathOf(property, on)
    const own = path === undefined ? [] : this.#use(path)
    return own.length > 0 ? own : this.#words(this.#checker.getTypeOfSymbol(property), value, path)
  }

  // The later choices and icons among a value's words. The same word can be a choice of two props,
  // or a choice and an icon, so one only counts when the type that takes it is the one the word
  // came to, and when two still fit it's left for the halving. path is the prop it's given to, if
  // that's a block's own. A value of the very type that takes it, such as an IconName, has every
  // later word at the latest and none at the module's own revision, so it isn't what's wrong.
  #words(taker: Type, value: Type, path?: string): LaterUse[] {
    const wanted = this.#checker.getNonNullableType(taker)
    if (wanted !== undefined && this.#checker.isTypeAssignableTo(wanted, value)) return []
    return once(
      partsOf(value).flatMap(part => {
        if (!part.isStringLiteralType()) return []
        const own = path === undefined ? [] : this.#use(`${path}.${part.value}`)
        if (own.length > 0) return own
        const fitting = [...this.#items.keys()].filter(each => {
          const { choice, icon } = laterThing(each)
          const word = icon ?? (path === undefined ? choice : undefined)
          return word === part.value && this.#takes(taker, each)
        })
        const [only, ...more] = fitting
        if (only === undefined || more.length > 0) return []
        const icon = laterThing(only).icon !== undefined && path !== undefined
        return this.#use(only).map(use => (icon ? { ...use, on: path } : use))
      }),
    )
  }

  // Whether a type is the one that a later choice or icon is a word of.
  #takes(taker: Type, path: string): boolean {
    const { block, prop } = laterThing(path)
    const words =
      block === undefined || prop === undefined ? this.#iconName() : this.#typeOfProp(block, prop)
    if (words === undefined) return false
    const [one, other] = [taker, words].map(each => this.#checker.getNonNullableType(each))
    if (one === undefined || other === undefined) return false
    return (
      this.#checker.isTypeAssignableTo(one, other) && this.#checker.isTypeAssignableTo(other, one)
    )
  }

  #iconName(): Type | undefined {
    const name = this.#exported('IconName')
    return name === undefined ? undefined : this.#checker.getDeclaredTypeOfSymbol(name)
  }

  #typeOfProp(block: string, prop: string): Type | undefined {
    const props = this.#propsOf(block)
    const property = props === undefined ? undefined : this.#property(props, prop)
    return property === undefined ? undefined : this.#checker.getTypeOfSymbol(property)
  }

  #use(path: string): LaterUse[] {
    const since = this.#items.get(path)
    return since === undefined ? [] : [{ path, since }]
  }

  // A property, or for a union the first of its types to have one, as a block that needs exactly
  // one of a few props has a union of props.
  #property(type: Type, name: string): CompilerSymbol | undefined {
    const own = this.#checker.getPropertyOfType(type, name)
    if (own !== undefined || !type.isUnionType()) return own
    for (const each of type.getTypes()) {
      const found = this.#checker.getPropertyOfType(each, name)
      if (found !== undefined) return found
    }
    return undefined
  }

  // The path of a property that's a prop of a block's own, such as Card.motto, by the declaration
  // they share, so it's found through whatever a wrapper makes of the block's props and a prop of
  // the same name on something else isn't taken for it. on is a block to try as well as the ones
  // with something later under that name.
  #pathOf(property: CompilerSymbol, on: string | undefined): string | undefined {
    const blocks = new Set(on === undefined ? [] : [on])
    for (const path of this.#items.keys()) {
      const { block, prop } = laterThing(path)
      if (block !== undefined && prop === property.name) blocks.add(block)
    }
    for (const block of blocks) {
      const props = this.#propsOf(block)
      const own = props === undefined ? undefined : this.#property(props, property.name)
      const shared = own?.declarations.some(one =>
        property.declarations.some(({ path, index }) => one.path === path && one.index === index),
      )
      if (shared === true) return `${block}.${property.name}`
    }
    return undefined
  }

  // What a block takes, as its own type in the SDK has it.
  #propsOf(block: string): Type | undefined {
    if (this.#props.has(block)) return this.#props.get(block)
    const symbol = this.#exported(block)
    const signature =
      symbol === undefined
        ? undefined
        : this.#checker.getTypeOfSymbol(symbol).getCallSignatures()[0]
    const props = signature === undefined ? undefined : this.#checker.getParameterType(signature, 0)
    this.#props.set(block, props)
    return props
  }

  #exported(name: string): CompilerSymbol | undefined {
    if (this.#exports === undefined) return undefined
    const symbol = this.#checker.getMemberInModuleExports(this.#exports, name)
    if (symbol === undefined || (symbol.flags & SymbolFlags.Alias) === 0) return symbol
    return this.#checker.getAliasedSymbol(symbol)
  }
}

const isWord = ({ path }: LaterUse): boolean => {
  const { choice, icon } = path === undefined ? {} : laterThing(path)
  return choice !== undefined || icon !== undefined
}

// Each use once, by its path.
const once = (uses: readonly LaterUse[]): LaterUse[] => [
  ...new Map(uses.map(use => [use.path, use])).values(),
]
