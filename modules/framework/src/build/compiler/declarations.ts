// Writes the client's declarations for one module: every call the module's minimums guarantee is
// a plain function, and every call that came in later is optional, so calling it without a check
// is the compiler's own possibly-undefined error, which the compiler then recognises as a
// capability problem. The revisions of ui the module is sure of go in beside them, as the types of
// the SDK's blocks go by those. Only the text is made here, and it never goes to disk.
import type { Catalogue, CatalogueOperation, SdkBinding } from './catalogue.ts'

export interface ClientDeclarations {
  readonly text: string
  // Each operation by the place it's declared in the text, as Interface.member, which is how the
  // compiler knows a call reached this file's declaration rather than one of the same name.
  readonly members: ReadonlyMap<string, CatalogueOperation>
}

// The interface an object's calls go in, such as SlackClient for bifrost.slack.
export function clientInterface(group: string): string {
  const words = group.split(/[^A-Za-z0-9]+/).filter(word => word !== '')
  return `${words.map(word => word[0]?.toUpperCase() + word.slice(1)).join('')}Client`
}

// A member's name as a declaration can hold it, quoted when it isn't an identifier.
function key(name: string): string {
  return /^[A-Za-z_$][A-Za-z0-9_$]*$/.test(name) ? name : `'${name}'`
}

// A call as a module makes it, such as bifrost.slack.search or bifrost.notify, whose wire name can
// be another one.
export function callPath({ group, member }: CatalogueOperation): string {
  const read = (name: string) => (key(name) === name ? `.${name}` : `[${key(name)}]`)
  return `bifrost${group === null ? '' : read(group)}${read(member)}`
}

// What an interface extends: nothing when the SDK has no client type of its own, and otherwise
// that type without the members the interface declares, so the SDK's other members stay as it has
// them.
function extending(type: string | undefined, declared: readonly string[]): string {
  if (type === undefined) return ''
  const names = declared.map(name => `'${name}'`).join(' | ')
  return declared.length === 0 ? ` extends ${type}` : ` extends Omit<${type}, ${names}>`
}

// The declarations for the given minimums: ModuleClient with the calls on bifrost itself and one
// member for each object, an interface for each object with its calls, and GuaranteedUI, a union of
// every revision of ui the module is sure of, up to the newest the SDK has.
export function clientDeclarations(
  catalogue: Catalogue,
  sdk: SdkBinding,
  minimums: Readonly<Record<string, number>>,
): ClientDeclarations {
  const members = new Map<string, CatalogueOperation>()
  const capabilities = new Map(catalogue.capabilities.map(each => [each.name, each]))
  const calls = (operations: readonly CatalogueOperation[], owner: string) =>
    operations.flatMap(operation => {
      const capability = capabilities.get(operation.capability)
      const minimum = minimums[operation.capability] ?? capability?.baseline ?? 0
      const optional = operation.introduced > minimum
      const title = capability?.title ?? operation.capability
      const since = `${operation.name}, in ${title} ${operation.introduced} and later.`
      members.set(`${owner}.${operation.member}`, operation)
      return [
        `  /** ${optional ? `${since} Check it's there before calling it.` : since} */`,
        `  readonly ${key(operation.member)}${optional ? '?' : ''}: ${operation.type}`,
      ]
    })
  const onBifrost = catalogue.operations.filter(({ group }) => group === null)
  const groups = [
    ...new Set(catalogue.operations.flatMap(({ group }) => (group === null ? [] : [group]))),
  ]
  const declared = [...onBifrost.map(({ member }) => member), ...groups]
  const lines = [
    "// Made in memory by the module compiler from this module's minimums. It's never written.",
    ...sdk.imports.map(({ from, names }) => `import type { ${names.join(', ')} } from '${from}'`),
    '',
    `export interface ModuleClient${extending(sdk.client, declared)} {`,
    ...calls(onBifrost, 'ModuleClient'),
    ...groups.map(group => `  readonly ${key(group)}: ${clientInterface(group)}`),
    '}',
  ]
  for (const group of groups) {
    const name = clientInterface(group)
    const own = catalogue.operations.filter(each => each.group === group)
    const type = sdk.client === undefined ? undefined : `${sdk.client}['${group}']`
    const heading = `export interface ${name}${extending(
      type,
      own.map(({ member }) => member),
    )} {`
    lines.push('', heading, ...calls(own, name), '}')
  }
  const ui = capabilities.get('ui')
  if (ui !== undefined) {
    const sure = Math.max(1, Math.min(minimums.ui ?? ui.baseline, ui.latest))
    const revisions = Array.from({ length: sure }, (_, before) => before + 1)
    lines.push('', `export type GuaranteedUI = ${revisions.join(' | ')}`)
  }
  return { text: `${lines.join('\n')}\n`, members }
}
