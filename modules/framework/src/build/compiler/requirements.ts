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
// none at all for a manifest that doesn't say.
export function requirementsOf(
  manifest: unknown,
  manifestName: string,
  catalogue: Catalogue,
): Record<string, number> {
  const requires =
    typeof manifest === 'object' && manifest !== null && 'requires' in manifest
      ? manifest.requires
      : undefined
  if (requires === undefined) return {}
  if (typeof requires !== 'object' || requires === null || Array.isArray(requires)) {
    const text = `${manifestName}'s requires needs to be an object of capabilities and revisions.`
    throw new ModuleCompilerError(text)
  }
  const checked: Record<string, number> = {}
  for (const [name, revision] of Object.entries(requires)) {
    const capability = catalogue.capabilities.find(each => each.name === name)
    if (capability === undefined) {
      throw new ModuleCompilerError(`${manifestName} requires ${name}, which isn't a capability.`)
    }
    const { title, latest } = capability
    if (!Number.isInteger(revision) || revision < 1 || revision > latest) {
      const asked = `${manifestName} requires ${title} ${String(revision)}`
      throw new ModuleCompilerError(`${asked}, but ${title} only goes from 1 to ${latest}.`)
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
