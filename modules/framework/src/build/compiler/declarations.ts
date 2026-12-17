// Writes the client's declarations for one module: every call the module's minimums guarantee is
// a plain function, and every call that came in later is optional, so calling it without a check
// is the compiler's own possibly-undefined error, which the compiler then recognises as a
// capability problem. Only the text is made here, and it never goes to disk.
import type { Catalogue, CatalogueOperation, SdkBinding } from './catalogue.ts'

export interface ClientDeclarations {
  readonly text: string
  // Each operation by the place it's declared in the text, as Interface.member, which is how the
  // compiler knows a call reached this file's declaration rather than one of the same name.
  readonly members: ReadonlyMap<string, CatalogueOperation>
}

// The interface a capability's calls go in, such as SlackClient for slack.
export function clientInterface(capability: string): string {
  const words = capability.split(/[^A-Za-z0-9]+/).filter(word => word !== '')
  return `${words.map(word => word[0]?.toUpperCase() + word.slice(1)).join('')}Client`
}

// The declarations for the given minimums, one per capability, which have to cover every
// capability in the catalogue.
export function clientDeclarations(
  catalogue: Catalogue,
  sdk: SdkBinding,
  minimums: Readonly<Record<string, number>>,
): ClientDeclarations {
  const members = new Map<string, CatalogueOperation>()
  const lines = [
    "// Made in memory by the module compiler from this module's minimums. It's never written.",
    ...sdk.imports.map(({ from, names }) => `import type { ${names.join(', ')} } from '${from}'`),
    '',
    'export interface ModuleClient {',
    ...catalogue.capabilities.map(({ name }) => `  readonly ${name}: ${clientInterface(name)}`),
    '}',
  ]
  for (const capability of catalogue.capabilities) {
    const minimum = minimums[capability.name] ?? capability.baseline
    const name = clientInterface(capability.name)
    lines.push('', `export interface ${name} {`)
    for (const operation of catalogue.operations) {
      if (operation.capability !== capability.name) continue
      const optional = operation.introduced > minimum
      const since = `${operation.name}, in ${capability.title} ${operation.introduced} and later.`
      lines.push(`  /** ${optional ? `${since} Check it's there before calling it.` : since} */`)
      lines.push(`  readonly ${operation.member}${optional ? '?' : ''}: ${operation.type}`)
      members.set(`${name}.${operation.member}`, operation)
    }
    lines.push('}')
  }
  return { text: `${lines.join('\n')}\n`, members }
}
