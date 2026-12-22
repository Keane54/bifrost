// What a module's code uses of the SDK's that needs a permission, worked out from the catalogue,
// which says what each call needs, and the SDK's own access data, which says what each hook calls
// and what each block needs. It says what to look for in the code, and turns what the compiler
// found there into BF-CAP-007 for each permission the manifest doesn't ask for.
import { say } from '../diagnostics.ts'
import type { Manifest } from '../manifest.ts'
import { byCodePoint } from '../manifest.ts'
import type { Use, Wanted } from './adapter.ts'
import type { Catalogue, CatalogueOperation, SdkAccess } from './catalogue.ts'
import { callPath, clientInterface } from './declarations.ts'
import type { PermissionDiagnostic } from './index.ts'

// What of the SDK's a module's code uses, as far as the walk could follow it, each once and in code
// point order.
export interface Uses {
  readonly calls: readonly string[]
  readonly hooks: readonly string[]
  readonly blocks: readonly string[]
}

// One permission something in the code needs, and what needs it.
interface Need {
  readonly permission: string
  readonly operation?: CatalogueOperation
  readonly hook?: string
  readonly block?: string
  readonly prop?: string
}

export class Access {
  readonly #catalogue: Catalogue
  readonly #access: SdkAccess
  readonly #byMember: ReadonlyMap<string, CatalogueOperation>
  readonly #byPath: ReadonlyMap<string, CatalogueOperation>

  constructor(catalogue: Catalogue, access: SdkAccess) {
    this.#catalogue = catalogue
    this.#access = access
    this.#byMember = new Map(catalogue.operations.map(each => [memberKey(each), each]))
    this.#byPath = new Map(catalogue.operations.map(each => [callPath(each), each]))
  }

  // What to look for: whatever needs a permission the manifest doesn't ask for, or nothing when it
  // asks for them all. An optional permission is asked for like any other.
  missingFrom(manifest: Manifest): Wanted | undefined {
    const asked = asks(manifest)
    const lacks = (permission: string | undefined) =>
      permission !== undefined && !asked.has(permission)
    const { hookCalls, hooksGivenACall, blockAccess } = this.#access
    const members = [...this.#byMember].filter(([, each]) => lacks(this.#permissionOf(each)))
    const hooks = Object.keys(hookCalls).filter(hook =>
      this.#callsOf(hook).some(each => lacks(this.#permissionOf(each))),
    )
    const blocks = Object.entries(blockAccess).flatMap(([block, needs = []]) => {
      const props = needs.filter(each => lacks(each.permission)).map(({ prop }) => prop)
      return props.length === 0 ? [] : [[block, props] as const]
    })
    if (members.length + hooks.length + blocks.length === 0) return undefined
    return {
      members: new Set(members.map(([key]) => key)),
      hooks: new Set(hooks),
      given: new Set(hooksGivenACall),
      blocks: new Map(blocks),
    }
  }

  // Everything there is to look for, for a check that's asked what the module uses. What the
  // manifest doesn't ask for is all in here too, so the one walk answers both.
  everything(): Wanted {
    const { hookCalls, hooksGivenACall, blockAccess, blocks } = this.#access
    return {
      members: new Set(this.#byMember.keys()),
      hooks: new Set([...Object.keys(hookCalls), ...hooksGivenACall]),
      given: new Set(hooksGivenACall),
      blocks: new Map(
        blocks.map(name => {
          const props = (blockAccess[name] ?? []).flatMap(({ prop }) => prop ?? [])
          return [name, [undefined, ...props]] as const
        }),
      ),
    }
  }

  usesOf(uses: readonly Use[]): Uses {
    const calls = uses.flatMap(({ member }) => {
      const operation = member === undefined ? undefined : this.#byMember.get(member)
      return operation === undefined ? [] : [callPath(operation)]
    })
    return {
      calls: each(calls),
      hooks: each(uses.flatMap(({ hook }) => hook ?? [])),
      blocks: each(uses.flatMap(({ block }) => block ?? [])),
    }
  }

  // The warnings for what the code uses, one at each place for each permission it needs there.
  warnings(uses: readonly Use[], manifest: Manifest, name: string): PermissionDiagnostic[] {
    const asked = asks(manifest)
    return uses.flatMap(use => {
      const needs = this.#needsOf(use).filter(({ permission }) => !asked.has(permission))
      const lacking = new Map(needs.map(need => [need.permission, need]))
      return [...lacking.values()].map(need => this.#warning(use, need, name))
    })
  }

  #warning(use: Use, need: Need, manifest: string): PermissionDiagnostic {
    const { permission, operation, hook, block, prop } = need
    const capability =
      operation?.capability ??
      this.#catalogue.permissions.find(({ id }) => id === permission)?.capability ??
      ''
    const used = operation === undefined ? (block ?? '') : this.#nameOf(operation)
    const { file, line, column } = use
    return {
      code: 'BF-CAP-007',
      category: 'warning',
      file,
      line,
      column,
      message: say('BF-CAP-007', 'missing', { used, permission }),
      permission,
      capability,
      ...(operation === undefined ? {} : { operation: operation.name, call: callPath(operation) }),
      ...(hook === undefined ? {} : { hook }),
      ...(block === undefined ? {} : { block }),
      ...(prop === undefined ? {} : { prop }),
      manifest,
    }
  }

  // A call in words, such as Slack history for bifrost.slack.history, or the call itself for one
  // that's on bifrost directly, such as bifrost.usage.
  #nameOf(operation: CatalogueOperation): string {
    if (operation.group === null) return callPath(operation)
    const titled = this.#catalogue.capabilities.find(({ name }) => name === operation.capability)
    return `${titled?.title ?? operation.capability} ${operation.member}`
  }

  #needsOf({ member, hook, block, prop }: Use): Need[] {
    if (block !== undefined) {
      const needs = this.#access.blockAccess[block] ?? []
      return needs.filter(each => each.prop === prop).map(each => ({ ...each, block }))
    }
    const own = member === undefined ? undefined : this.#byMember.get(member)
    const operations = own !== undefined ? [own] : hook === undefined ? [] : this.#callsOf(hook)
    return operations.flatMap(operation => {
      const permission = this.#permissionOf(operation)
      if (permission === undefined) return []
      return [{ permission, operation, ...(hook === undefined ? {} : { hook }) }]
    })
  }

  #permissionOf(operation: CatalogueOperation): string | undefined {
    return this.#access.permissions[callPath(operation)] ?? undefined
  }

  #callsOf(hook: string): CatalogueOperation[] {
    const paths = this.#access.hookCalls[hook] ?? []
    return paths.flatMap(path => this.#byPath.get(path) ?? [])
  }
}

const each = (names: readonly string[]): string[] => [...new Set(names)].sort(byCodePoint)

const asks = ({ permissions = [] }: Manifest): ReadonlySet<string> =>
  new Set(permissions.map(({ id }) => id))

// Where the replaced client declares a call, as Interface.member.
function memberKey({ group, member }: CatalogueOperation): string {
  return `${group === null ? 'ModuleClient' : clientInterface(group)}.${member}`
}
