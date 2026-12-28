// The framework's own SDK for the module compiler. Its client's type, ModuleClient, is declared in
// client/module-client.ts, which the compiler replaces in the built lib/ with declarations made for
// the module's minimums, and its catalogue is the one the protocol's generator makes, read through
// the compiler's interface rather than copied, so a call, a permission or a baseline the specs gain
// reaches the compiler with nothing to change by hand. The releases come from the package's own
// package.json instead, as they're only known once it's packed for one.
import { readFileSync } from 'node:fs'

import { blocks } from '../../blocks/schema.ts'
import { blockAccess, hookCalls, hooksGivenACall } from '../../client/access.ts'
import type { Catalogue as Generated } from '../../client/generated/catalogue.ts'
import { catalogue as generated } from '../../client/generated/catalogue.ts'
import type {
  Catalogue,
  CatalogueOperation,
  CatalogueRelease,
  SdkAccess,
  SdkBinding,
} from './catalogue.ts'

export const frameworkSdk: SdkBinding = Object.freeze({
  specifier: '@bifrost-modules/module-framework',
  clientDeclaration: 'client/module-client.d.ts',
  imports: [{ from: './calls.js', names: ['BifrostClient'] }],
  client: 'BifrostClient',
})

// The catalogue the generator made, as the compiler reads it, against the framework baseline of
// the framework given, which is the only one a manifest can name today. A capability that baseline
// leaves out is one a host can lack, at 0. Each capability's title is its spec's, which the
// generator falls back to its name for.
export function catalogueFrom(
  source: Generated,
  framework = '1',
  releases: readonly CatalogueRelease[] = [],
): Catalogue {
  const baseline = source.baselines[framework] ?? {}
  const operations = Object.entries(source.calls).map(([path, call]): CatalogueOperation => {
    const [root, ...rest] = path.split('.')
    const [group, member] = rest.length === 1 ? [null, rest[0]] : rest
    if (root !== 'bifrost' || member === undefined || rest.length > 2) {
      throw new Error(`The catalogue's ${path} isn't a call on bifrost or one of its objects.`)
    }
    const type =
      group === null
        ? `NonNullable<BifrostClient['${member}']>`
        : `NonNullable<BifrostClient['${group}']['${member}']>`
    return {
      name: call.wire,
      capability: call.capability,
      group: group ?? null,
      member,
      introduced: call.since,
      type,
    }
  })
  const capabilities = Object.entries(source.capabilities)
  return {
    capabilities: capabilities.map(([name, { title, revision }]) => ({
      name,
      title,
      baseline: baseline[name] ?? 0,
      latest: revision,
    })),
    operations,
    permissions: capabilities.flatMap(([capability, { permissions }]) =>
      Object.entries(permissions).map(([id, { since }]) => ({ id, capability, introduced: since })),
    ),
    ...(source.later === undefined ? {} : { later: source.later }),
    releases,
  }
}

// Each Bifrost release with the module host, with the package's own last, which the Release
// workflow writes into package.json before it packs. A framework built from the repo names none.
const { bifrostReleases } = JSON.parse(
  readFileSync(new URL('../../../package.json', import.meta.url), 'utf8'),
) as { bifrostReleases?: readonly CatalogueRelease[] }

// The framework's catalogue, from the generated one this framework was built with.
export const frameworkCatalogue: Catalogue = catalogueFrom(generated, '1', bifrostReleases)

// Which permission the SDK's calls, hooks and blocks need, from the same generated catalogue and
// client/access.ts, which has what the catalogue can't say.
export const frameworkAccess: SdkAccess = Object.freeze({
  permissions: Object.fromEntries(
    Object.entries(generated.calls).map(([path, { permission }]) => [path, permission]),
  ),
  hookCalls,
  hooksGivenACall,
  blockAccess,
  blocks: Object.keys(blocks),
})
