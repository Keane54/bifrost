// B3's prototype emitter: what emit-ts would write beside the generated client for each of the
// four candidates, read from the catalogue the real generator makes for the fixture. It writes
// three files for the SDK and the catalogue the module compiler checks a module against:
//
// - b3-surface.ts, the types bifrost has: each call's type, each call with later options as a
//   generic of the options it can take, the candidate's own types and the Bifrost interface;
// - b3-tables.ts, what the framework baseline has, for a host that sends no inventory;
// - b3-client.ts, which builds bifrost from the generated calls, with each call above the baseline
//   only when the host has it, as C2 has it, and the candidate's helper;
// - compilerCatalogue, the real module compiler's input for given minimums, whose declarations
//   also give module-client.ts, the file the SDK publishes and the compiler replaces.
//
// None of this is the framework's client: it's only built into a test SDK in a temporary folder.

import { clientDeclarations } from '../../../framework/src/build/compiler/declarations.ts'
import type {
  Catalogue,
  CatalogueOperation,
  SdkBinding,
} from '../../../framework/src/build/compiler/index.ts'
import type { Variant } from './fixture.ts'
import { baselineRevisions, generate } from './fixture.ts'

export const candidates = ['supports', 'with-options', 'revision', 'separate'] as const
export type Candidate = (typeof candidates)[number]

export const variantOf = (candidate: Candidate): Variant =>
  candidate === 'separate' ? 'separate' : 'args'

interface CatalogueArg {
  readonly name: string
  readonly since: number
  readonly optional: boolean
  readonly options: boolean
}

interface CatalogueJson {
  readonly capabilities: { readonly [name: string]: { readonly revision: number } }
  readonly calls: {
    readonly [path: string]: {
      readonly wire: string
      readonly capability: string
      readonly since: number
      readonly args: readonly CatalogueArg[]
    }
  }
}

export interface CallModel {
  readonly path: string
  readonly wire: string
  readonly capability: string
  readonly since: number
  // The object on bifrost the call sits in, such as slack, or undefined for one straight on it.
  readonly group: string | undefined
  readonly member: string
  readonly args: readonly CatalogueArg[]
  // The options that came after the call did, and after the baseline.
  readonly later: readonly CatalogueArg[]
  // Whether the call came after the baseline, so it's only there on a host that has it.
  readonly aboveBaseline: boolean
}

export interface CapabilityModel {
  readonly name: string
  readonly baseline: number
  readonly latest: number
}

export interface Model {
  readonly candidate: Candidate
  readonly capabilities: readonly CapabilityModel[]
  readonly calls: readonly CallModel[]
  // The generated client files the model came from, by their name in client/generated.
  readonly generated: ReadonlyMap<string, string>
}

export function model(candidate: Candidate): Model {
  const generated = generate(variantOf(candidate)).files
  const catalogue = JSON.parse(generated.get('catalogue.json') ?? '') as CatalogueJson
  const baselines = baselineRevisions()
  const capabilities = Object.entries(catalogue.capabilities).map(([name, { revision }]) => ({
    name,
    baseline: baselines[name] ?? 1,
    latest: revision,
  }))
  const calls = Object.entries(catalogue.calls).map(([path, call]): CallModel => {
    const parts = path.split('.').slice(1)
    const baseline = baselines[call.capability] ?? 1
    const later = call.args.filter(arg => arg.since > Math.max(call.since, baseline))
    for (const arg of later) {
      if (!arg.options) {
        throw new Error(`${call.wire}'s ${arg.name} is positional, which B3 doesn't gate.`)
      }
    }
    return {
      path,
      wire: call.wire,
      capability: call.capability,
      since: call.since,
      group: parts.length > 1 ? parts[0] : undefined,
      member: parts.at(-1) ?? '',
      args: call.args,
      later,
      aboveBaseline: call.since > baseline,
    }
  })
  return { candidate, capabilities, calls, generated }
}

const pascal = (name: string) =>
  name
    .split(/[^A-Za-z0-9]+/)
    .filter(word => word !== '')
    .map(word => `${word[0]?.toUpperCase()}${word.slice(1)}`)
    .join('')
const camel = (name: string) => `${pascal(name)[0]?.toLowerCase()}${pascal(name).slice(1)}`
const quoted = (names: readonly string[]) =>
  names.length === 0 ? 'never' : names.map(name => `'${name}'`).join(' | ')

// The names the generated files give things.
const factory = (capability: string) => `${camel(capability)}Calls`
const callsType = (capability: string) => `${pascal(capability)}Calls`
const typeName = (call: CallModel) => `${pascal(call.group ?? '')}${pascal(call.member)}`
const atName = (group: string, revision: number) => `${pascal(group)}At${revision}`
const gated = (model: Model) => model.candidate !== 'separate'

// Each call with later options, by the interface b3-surface.ts lists them in, such as
// SlackHistoryLater, which is how the withOptions candidate's classifier finds the call an option
// error is about.
export function laterInterfaces(model: Model): ReadonlyMap<string, CallModel> {
  const calls = gated(model) ? model.calls.filter(call => call.later.length > 0) : []
  return new Map(calls.map(call => [`${typeName(call)}Later`, call]))
}

// The capabilities with calls, in the catalogue's order.
function withCalls(model: Model): string[] {
  return [...new Set(model.calls.map(call => call.capability))]
}

// Each object on bifrost and the calls in it, and each call straight on bifrost, in the
// catalogue's order, which is the order the real client lists them in.
function layout(model: Model): ({ group: string; calls: CallModel[] } | { call: CallModel })[] {
  const out: ({ group: string; calls: CallModel[] } | { call: CallModel })[] = []
  for (const call of model.calls) {
    if (call.group === undefined) {
      out.push({ call })
      continue
    }
    const found = out.find(each => 'group' in each && each.group === call.group)
    if (found !== undefined && 'group' in found) found.calls.push(call)
    else out.push({ group: call.group, calls: [call] })
  }
  return out
}

// A call's type at a minimum: a call with later options as the generic that takes the ones the
// minimum guarantees, and any other as the generated function's own type.
function callType(model: Model, call: CallModel, minimum: number): string {
  if (gated(model) && call.later.length > 0) {
    const guaranteed = call.later.filter(arg => arg.since <= minimum).map(arg => arg.name)
    return `${typeName(call)}<${quoted(guaranteed)}>`
  }
  return `${callsType(call.capability)}['${call.member}']`
}

// The revisions above the baseline that a capability's own object can be asked for.
function revisionsAbove(model: Model, group: string): number[] {
  const capability = model.capabilities.find(each => each.name === group)
  if (capability === undefined) return []
  const out: number[] = []
  for (let revision = capability.baseline + 1; revision <= capability.latest; revision += 1) {
    out.push(revision)
  }
  return out
}

const titles: Record<string, string> = {
  storage: 'Storage',
  notify: 'Notifications',
  'bifrost-data': 'Bifrost Data',
  jobs: 'Jobs',
  discuss: 'Discuss',
  slack: 'Slack',
  links: 'Links',
}

export const sdkSpecifier = '@bifrost-modules/module-framework'

// What the module compiler checks a module against for the given minimums. The lab's SDK declares
// only bifrost's objects in its module-client.ts, so only the calls on an object named after their
// capability go in, which are storage and slack, and a capability whose name isn't an identifier,
// bifrost-data, is left out, as none of its calls is on an object. Every call straight on bifrost
// is in the baseline, so none of them needs the compiler's check. The revision candidate's
// atRevision goes in as a member of the capability's object. The lab asks for no permissions, so
// its minimums come from the baseline and requires alone, as the compiler's do here.
export function compilerCatalogue(
  model: Model,
  minimums: Readonly<Record<string, number>> = {},
): { catalogue: Catalogue; sdk: SdkBinding } {
  const capabilities = model.capabilities
    .filter(each => /^[a-z][A-Za-z0-9]*$/.test(each.name))
    .map(each => ({ ...each, title: titles[each.name] ?? each.name }))
  const minimum = (name: string) =>
    Math.max(minimums[name] ?? 0, capabilities.find(each => each.name === name)?.baseline ?? 1)
  const operations: CatalogueOperation[] = []
  const names = new Set<string>()
  for (const call of model.calls) {
    if (call.group === undefined) {
      if (call.aboveBaseline) {
        throw new Error(`${call.path} is above the baseline outside an object.`)
      }
      continue
    }
    if (call.group !== call.capability) throw new Error(`${call.path} isn't under its capability.`)
    const type = callType(model, call, minimum(call.capability))
    names.add(type.replace(/[<[].*$/, ''))
    operations.push({
      name: call.wire,
      capability: call.capability,
      group: call.capability,
      member: call.member,
      introduced: call.since,
      type,
    })
  }
  if (model.candidate === 'revision') {
    for (const { name, baseline } of capabilities) {
      const revisions = revisionsAbove(model, name)
      if (revisions.length === 0) continue
      const guaranteed = revisions.filter(revision => revision <= minimum(name))
      const covered = guaranteed.length === 0 ? 'never' : guaranteed.join(' | ')
      names.add(`${pascal(name)}AtRevision`)
      operations.push({
        name: `${name}.atRevision`,
        capability: name,
        group: name,
        member: 'atRevision',
        introduced: baseline,
        type: `${pascal(name)}AtRevision<${covered}>`,
      })
    }
  }
  return {
    catalogue: { capabilities, operations, permissions: [], releases: [] },
    sdk: {
      specifier: sdkSpecifier,
      clientDeclaration: 'client/module-client.d.ts',
      imports: [{ from: './b3-surface.js', names: [...names].sort() }],
    },
  }
}

// module-client.ts as the SDK publishes it: the module compiler's own declarations for the
// baseline, so an editor and a plain tsc see what every host has.
export function moduleClientText(model: Model): string {
  const { catalogue, sdk } = compilerCatalogue(model)
  const minimums = Object.fromEntries(
    catalogue.capabilities.map(each => [each.name, each.baseline]),
  )
  return [
    "// B3 prototype: the module compiler's declarations for the framework baseline, which the",
    '// SDK publishes so an editor and a plain tsc see what every host has. The compiler swaps',
    "// the file for one made from the module's own minimums.",
    clientDeclarations(catalogue, sdk, minimums).text,
  ].join('\n')
}

// b3-surface.ts.
export function surfaceText(model: Model): string {
  const { candidate } = model
  const lines = [
    `// Generated by the B3 prototype emitter from catalogue.json, for the ${candidate} candidate:`,
    '// the types bifrost has. Each call keeps its generated type, and one with later options is a',
    '// generic of the later options it can take, which module-client.ts picks for the module.',
    "import type { JobCall } from './calls.ts'",
    ...withCalls(model).map(
      name => `import type { ${factory(name)} } from './generated/${name}.ts'`,
    ),
    "import type { ModuleClient } from './module-client.ts'",
  ]
  const withLater = gated(model) ? model.calls.filter(call => call.later.length > 0) : []
  if (candidate === 'with-options') {
    lines.push("import type { Gated, Requested } from './b3-with-options.ts'")
  } else if (withLater.length > 0) {
    lines.push("import type { Gated } from './b3-options.ts'")
  }
  if (candidate === 'supports') {
    lines.push("import type { Operation, ProvenOf } from './b3-supports.ts'")
  }
  lines.push('')
  for (const name of withCalls(model)) {
    lines.push(`export type ${callsType(name)} = ReturnType<typeof ${factory(name)}>`)
  }
  lines.push(
    '',
    '// The capabilities bifrost.host.revision answers for.',
    `export type CapabilityName = ${quoted(model.capabilities.map(each => each.name))}`,
  )

  for (const call of withLater) {
    const name = typeName(call)
    const own = `${callsType(call.capability)}['${call.member}']`
    const positional = call.args.filter(arg => !arg.options)
    const options = call.args.filter(arg => arg.options)
    const group = options.every(arg => arg.optional) ? 'options?' : 'request'
    // withOptions' gate is never, which needs no call name, and the others' is Unavailable.
    const gate =
      candidate === 'with-options'
        ? `Gated<${name}Options, ${name}Later, P>`
        : `Gated<'${call.wire}', ${name}Options, ${name}Later, P>`
    lines.push(
      '',
      `// ${call.wire}'s options that came after it, with the ${call.capability} revision of each.`,
      `export interface ${name}Later {`,
      ...call.later.map(arg => `  readonly ${arg.name}: ${arg.since}`),
      '}',
      '',
      `type ${name}Options = NonNullable<Parameters<${own}>[${positional.length}]>`,
      '',
      `// ${call.wire} taking the later options in P.`,
      `export type ${name}Call<P extends keyof ${name}Later> = (`,
      ...positional.map(
        (arg, place) => `  ${arg.name}${arg.optional ? '?' : ''}: Parameters<${own}>[${place}],`,
      ),
      `  ${group}: ${gate},`,
      `) => ReturnType<${own}>`,
      '',
    )
    const generic = `${name}<P extends keyof ${name}Later = never>`
    if (candidate === 'supports') {
      lines.push(
        `export interface ${generic}`,
        `  extends ${name}Call<P>, Operation<'${call.wire}', P> {}`,
      )
    } else if (candidate === 'with-options') {
      // An intersection, not an interface that extends the call, so the function withOptions
      // hands back fits wherever the baseline's is asked for (b3-with-options.ts says why).
      lines.push(
        `export type ${generic} = ${name}Call<P> & {`,
        '  // This call typed to take the options named, when the host takes all of them, or',
        "  // undefined when it doesn't.",
        `  withOptions<const A extends readonly (keyof ${name}Later)[]>(`,
        '    ...options: A',
        `  ): ${name}<P | Requested<keyof ${name}Later, A>> | undefined`,
        '}',
      )
    } else {
      lines.push(`export interface ${generic} extends ${name}Call<P> {}`)
    }
  }

  if (candidate === 'revision') {
    for (const entry of layout(model)) {
      if (!('group' in entry)) continue
      const revisions = revisionsAbove(model, entry.group)
      if (revisions.length === 0) continue
      const group = pascal(entry.group)
      lines.push(
        '',
        `// ${entry.group}'s object as a host with at least that revision has it.`,
        `export interface ${group}Revisions {`,
        ...revisions.map(revision => `  readonly ${revision}: ${atName(entry.group, revision)}`),
        '}',
        '',
        `// The object for a revision, which is always there for one the module's minimum covers.`,
        `export type ${group}AtRevision<G extends keyof ${group}Revisions> = <`,
        `  R extends keyof ${group}Revisions,`,
        `>(revision: R) => ${group}Revisions[R] | (R extends G ? never : undefined)`,
      )
      for (const revision of revisions) {
        lines.push('', `export interface ${atName(entry.group, revision)} {`)
        for (const call of entry.calls) {
          const optional = call.since > revision ? '?' : ''
          lines.push(`  readonly ${call.member}${optional}: ${callType(model, call, revision)}`)
        }
        const covered = revisions.filter(each => each <= revision).join(' | ')
        lines.push(`  readonly atRevision: ${group}AtRevision<${covered}>`, '}')
      }
    }
  }

  lines.push(
    '',
    '// What bifrost.host tells a module about the host it runs on.',
    'export interface Host {',
    "  // The host's revision of the capability, or undefined when it doesn't have it.",
    '  revision(capability: CapabilityName): number | undefined',
  )
  if (candidate === 'supports') {
    for (const call of withLater) {
      const name = typeName(call)
      const brand = `Operation<'${call.wire}', never>`
      lines.push(`  // Whether the host takes the option on ${call.wire}, which narrows the call.`)
      for (const arg of call.later) {
        lines.push(
          `  supports<F extends ${brand}>(`,
          '    call: F,',
          `    option: '${arg.name}',`,
          `  ): call is F & ${name}<ProvenOf<F, keyof ${name}Later> | '${arg.name}'>`,
        )
      }
      lines.push(`  supports(call: ${brand}, option: keyof ${name}Later): boolean`)
    }
  }
  lines.push('}', '', '// What bifrost is for a module.', 'export interface Bifrost {')
  for (const entry of layout(model)) {
    if ('group' in entry) {
      lines.push(`  readonly ${entry.group}: ModuleClient['${entry.group}']`)
      continue
    }
    const { call } = entry
    const type =
      call.path === 'bifrost.job' ? 'JobCall' : `${callsType(call.capability)}['${call.member}']`
    lines.push(`  readonly ${call.member}${call.aboveBaseline ? '?' : ''}: ${type}`)
  }
  lines.push('  readonly host: Host', '}')
  return `${lines.join('\n')}\n`
}

// b3-tables.ts.
export function tablesText(model: Model): string {
  const lines = [
    '// Generated by the B3 prototype emitter from catalogue.json: what the framework baseline',
    "// has, each capability's revision and each call with the args it takes, which the SDK",
    '// assumes for a host that sends no inventory.',
    'export const baseline: {',
    '  readonly [capability: string]: {',
    '    readonly revision: number',
    '    readonly calls: { readonly [wire: string]: readonly string[] }',
    '  }',
    '} = {',
  ]
  for (const capability of model.capabilities) {
    lines.push(`  '${capability.name}': {`, `    revision: ${capability.baseline},`, '    calls: {')
    for (const call of model.calls) {
      if (call.capability !== capability.name || call.since > capability.baseline) continue
      const args = call.args
        .filter(arg => arg.since <= capability.baseline)
        .map(arg => `'${arg.name}'`)
      lines.push(`      '${call.wire}': [${args.join(', ')}],`)
    }
    lines.push('    },', '  },')
  }
  lines.push('}')
  return `${lines.join('\n')}\n`
}

// b3-client.ts.
export function clientText(model: Model): string {
  const { candidate } = model
  const imports = [
    "import type { JobCall, Json } from './calls.ts'",
    ...withCalls(model)
      .filter(name => name !== 'jobs')
      .map(name => `import { ${factory(name)} } from './generated/${name}.ts'`),
    "import { has, revision, supportFor } from './b3-support.ts'",
  ]
  if (candidate === 'supports') {
    imports.push("import { register, supports } from './b3-supports.ts'")
  }
  if (candidate === 'with-options') {
    imports.push("import { withOptions } from './b3-with-options.ts'")
  }
  if (candidate === 'revision') imports.push("import { atRevision } from './b3-revision.ts'")
  imports.push("import type { Bifrost } from './b3-surface.ts'")
  const value = (call: CallModel, from: string) => {
    if (candidate === 'supports') return `register(${from}, '${call.capability}', '${call.wire}')`
    if (candidate === 'with-options' && call.later.length > 0) {
      return `withOptions(${from}, '${call.capability}', '${call.wire}')`
    }
    return from
  }
  const source = (call: CallModel) =>
    call.path === 'bifrost.job' ? 'job' : `${camel(call.capability)}.${call.member}`
  const set = (target: string, call: CallModel) => {
    const line = `${target}.${call.member} = ${value(call, source(call))}`
    if (!call.aboveBaseline) return [`  ${line}`]
    return [`  if (has('${call.capability}', '${call.wire}')) {`, `    ${line}`, '  }']
  }
  const body = [
    ...withCalls(model)
      .filter(name => name !== 'jobs')
      .map(name => `  const ${camel(name)} = ${factory(name)}(call, supportFor('${name}'))`),
    '  const client: Record<string, unknown> = {}',
  ]
  for (const entry of layout(model)) {
    if (!('group' in entry)) {
      body.push(...set('client', entry.call))
      continue
    }
    const group = `${entry.group}Group`
    body.push(`  const ${group}: Record<string, unknown> = {}`)
    for (const call of entry.calls) body.push(...set(group, call))
    if (candidate === 'revision' && revisionsAbove(model, entry.group).length > 0) {
      body.push(`  ${group}.atRevision = atRevision('${entry.group}', () => client.${entry.group})`)
    }
    body.push(`  client.${entry.group} = Object.freeze(${group})`)
  }
  body.push(
    `  client.host = Object.freeze({ revision${candidate === 'supports' ? ', supports' : ''} })`,
    '  return Object.freeze(client) as unknown as Bifrost',
  )
  return [
    `// Generated by the B3 prototype emitter from catalogue.json, for the ${candidate} candidate:`,
    '// bifrost, built from the generated calls once, when the SDK is evaluated. A call in the',
    '// baseline is always there, and any other only when the host has it.',
    ...imports,
    '',
    'type Call = <T>(name: string, args?: Record<string, Json | undefined>) => Promise<T>',
    '',
    'export function clientFor(call: Call, job: JobCall): Bifrost {',
    ...body,
    '}',
    '',
  ].join('\n')
}
