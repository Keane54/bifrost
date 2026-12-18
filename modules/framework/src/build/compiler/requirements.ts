// The minimum revision of each capability a module can count on: its manifest's requires, or a
// proposed change to it, checked against the catalogue, and never lower than the baseline every
// host has. check and simulate both come through here, so a proposed change gets exactly the
// checks the saved manifest does.
import type { Catalogue } from './catalogue.ts'

// Inputs the compiler can't check a module with, with the reason in plain words.
export class ModuleCompilerError extends Error {
  constructor(message: string) {
    super(message)
    this.name = 'ModuleCompilerError'
  }
}

// The manifest's requires as it stands: capability names and the revision each one needs, with
// none at all for a manifest that doesn't say. The subject starts each error, so it names the
// manifest for a saved one and the proposed change for a preview.
export function requirementsOf(
  manifest: unknown,
  subject: string,
  catalogue: Catalogue,
): Record<string, number> {
  const requires =
    typeof manifest === 'object' && manifest !== null && 'requires' in manifest
      ? manifest.requires
      : undefined
  if (requires === undefined) return {}
  if (typeof requires !== 'object' || requires === null || Array.isArray(requires)) {
    const example = catalogue.capabilities[0]
    const like = example === undefined ? '' : `, such as { "${example.name}": ${example.latest} }`
    throw new ModuleCompilerError(`${subject}: requires must be an object of revisions${like}.`)
  }
  const checked: Record<string, number> = {}
  for (const [name, revision] of Object.entries(requires)) {
    const capability = catalogue.capabilities.find(each => each.name === name)
    if (capability === undefined) {
      const names = catalogue.capabilities.map(each => each.name)
      const known = names.length === 0 ? '' : ` Known: ${names.join(', ')}.`
      throw new ModuleCompilerError(`${subject}: requires.${name} isn't a capability.${known}`)
    }
    const { latest } = capability
    if (!Number.isInteger(revision) || revision < 1 || revision > latest) {
      const given = typeof revision === 'number' ? String(revision) : JSON.stringify(revision)
      const range = `an integer from 1 to ${latest}`
      throw new ModuleCompilerError(`${subject}: requires.${name} must be ${range}, not ${given}.`)
    }
    checked[name] = revision
  }
  return checked
}

// What the module can count on for every capability in the catalogue.
export function minimumsFor(
  requires: Readonly<Record<string, number>>,
  catalogue: Catalogue,
): Record<string, number> {
  return Object.fromEntries(
    catalogue.capabilities.map(({ name, baseline }) => [
      name,
      Math.max(baseline, requires[name] ?? baseline),
    ]),
  )
}
