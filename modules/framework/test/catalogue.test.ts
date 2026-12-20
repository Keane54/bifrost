// Tests the generated catalogue against the bifrost a module is handed, which client/calls.ts puts
// together by hand, for a host whose inventory is the catalogue's own, so every call this build has
// is there: every call on bifrost is in the catalogue under its path, every path the catalogue has
// is a function on bifrost, and calling one sends the catalogue's wire name with exactly the args
// it lists, by position or in the call's { } group as it says. With no inventory bifrost has the
// baseline's calls and no others, and only a call with later options has withOptions. Then it holds
// the catalogue, its JSON copy and the harness to modules/protocol/wire.lock.json and to each
// other, so a revision, a call, an arg or when one came can't differ between what the SDK, the
// tools and the harness read, and the catalogue's release table to releases.json. Vitest runs this
// file as it is: pnpm exec vitest run framework/test/catalogue.test.ts, from modules/.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import { test } from 'vitest'

import { bifrost, bifrostFor } from '../src/client/calls.ts'
import { baseline } from '../src/client/generated/baseline.ts'
import type {
  CatalogueCall,
  CatalogueCapability,
  CatalogueInventory,
  CatalogueRelease,
} from '../src/client/generated/catalogue.ts'
import { catalogue } from '../src/client/generated/catalogue.ts'
import { readSupport } from '../src/client/support.ts'
import { callPermissions, hostInventory, parseCall } from '../src/testing/generated/index.ts'

type Call = (name: string, args: Record<string, unknown>) => Promise<unknown>
type SdkFunction = (...args: unknown[]) => Promise<unknown>

const host = globalThis as typeof globalThis & { __bifrostCall?: Call }

// Every function an object holds, however deep, by its path from bifrost.
function functions(value: object, path = 'bifrost'): Map<string, SdkFunction> {
  const found = new Map<string, SdkFunction>()
  for (const [key, item] of Object.entries(value)) {
    if (typeof item === 'function') found.set(`${path}.${key}`, item as SdkFunction)
    else if (item !== null && typeof item === 'object') {
      for (const [inner, each] of functions(item as object, `${path}.${key}`)) {
        found.set(inner, each)
      }
    }
  }
  return found
}

const calls = Object.entries(catalogue.calls) as [string, CatalogueCall][]

// bifrost's calls for a host that hands the module the inventory a build made from these specs
// has, as Bifrost's code line does. host tells a module about the Bifrost it runs on rather than
// calling it, so it isn't one.
const { host: _host, ...bifrostCalls } = bifrostFor(readSupport({ inventory: catalogue.inventory }))

test('everyFunctionOnBifrostIsInTheCatalogueAndNothingElse', () => {
  assert.deepEqual([...functions(bifrostCalls).keys()].sort(), calls.map(([path]) => path).sort())
})

// With no inventory, as in this process, bifrost has exactly the calls the framework baseline
// has, so a call that came after it, generated or put together by hand, isn't there.
test('withNoInventoryBifrostHasTheBaselinesCalls', () => {
  const { host: _ownHost, ...baselineCalls } = bifrost
  const listed = new Set(Object.values(baseline).flatMap(each => Object.keys(each.calls)))
  const expected = calls.filter(([, call]) => listed.has(call.wire)).map(([path]) => path)
  assert.deepEqual([...functions(baselineCalls).keys()].sort(), expected.sort())
})

// Only a call with an option that came after it has withOptions, and every such call has it,
// whatever the baseline, so a guard a module wrote keeps compiling once the baseline has the
// option. No real call has one yet, so today none has it.
test('onlyACallWithLaterOptionsHasWithOptions', () => {
  const sdk = functions(bifrostCalls)
  let gated = 0
  for (const [path, call] of calls) {
    const later = call.args.some(arg => arg.since > call.since)
    assert.equal('withOptions' in (sdk.get(path) ?? {}), later, path)
    if (later) gated += 1
  }
  assert.equal(gated, 0)
})

test('theHandWrittenNamesMapToTheirWireNames', () => {
  const wire = (path: string) => catalogue.calls[path as keyof typeof catalogue.calls].wire
  assert.equal(wire('bifrost.sessions'), 'sessions.list')
  assert.equal(wire('bifrost.usage'), 'usage.get')
  assert.equal(wire('bifrost.serviceStatus'), 'serviceStatus.get')
  assert.equal(wire('bifrost.job'), 'llm.job')
  assert.equal(wire('bifrost.notify'), 'notify')
  assert.equal(wire('bifrost.discuss'), 'discuss.request')
  assert.equal(wire('bifrost.storage.get'), 'storage.get')
  assert.equal(wire('bifrost.slack.history'), 'slack.history')
})

test('eachPathSendsItsWireNameWithTheArgsTheCatalogueLists', async () => {
  const sdk = functions(bifrostCalls)
  for (const [path, entry] of calls) {
    const sent: [string, Record<string, unknown>][] = []
    host.__bifrostCall = (name, args) => {
      sent.push([name, { ...args }])
      return Promise.resolve(null)
    }
    const value = (name: string) => `value of ${name}`
    const positional = entry.args.filter(arg => !arg.options).map(arg => value(arg.name))
    const options = entry.args.filter(arg => arg.options)
    const group = Object.fromEntries(options.map(arg => [arg.name, value(arg.name)]))
    await sdk.get(path)?.(...positional, ...(options.length > 0 ? [group] : []))
    assert.deepEqual(
      sent,
      [[entry.wire, Object.fromEntries(entry.args.map(arg => [arg.name, value(arg.name)]))]],
      path,
    )
  }
})

test('eachCallsCapabilityListsIt', () => {
  for (const [path, entry] of calls) {
    const name = entry.capability as keyof typeof catalogue.capabilities
    const capability = catalogue.capabilities[name]
    assert.ok((capability.calls as readonly string[]).includes(path), path)
  }
  // links has permissions but no calls, and still lists what it lets a module ask for.
  assert.deepEqual(catalogue.capabilities.links.calls, [])
  assert.deepEqual(Object.keys(catalogue.capabilities.links.permissions), ['open-links'])
})

// The lock as the generator wrote it, read as data: each capability's revision, the calls and args
// its surface has, with each call's permission, and the revision that brought each item.
interface LockEntry {
  readonly revision: number
  readonly surface: {
    readonly calls: {
      readonly [wire: string]: {
        readonly permission: string | null
        readonly args: { readonly [arg: string]: { readonly required: boolean } }
      }
    }
  }
  readonly introduced: {
    readonly calls: { readonly [wire: string]: number }
    readonly args: { readonly [wire: string]: { readonly [arg: string]: number } }
    readonly permissions: { readonly [id: string]: number }
  }
}

const generated = join(import.meta.dirname, '..', 'src', 'client', 'generated')
const repo = join(import.meta.dirname, '..', '..', '..')
const lock = JSON.parse(readFileSync(join(repo, 'modules', 'protocol', 'wire.lock.json'), 'utf8'))
const locked = Object.entries(lock.capabilities as Record<string, LockEntry>)
const inventory: CatalogueInventory = catalogue.inventory
const inventoried = Object.entries(inventory.capabilities)
const capabilities: { readonly [name: string]: CatalogueCapability } = catalogue.capabilities

// catalogue.json, which tools that don't read TypeScript take, says what catalogue.ts says, and
// the harness's inventory is the catalogue's.
test('theCatalogueJSONAndTheHarnessHoldTheSameContract', () => {
  const json = JSON.parse(readFileSync(join(generated, 'catalogue.json'), 'utf8'))
  const { generatedBy, ...rest } = json
  assert.equal(generatedBy, 'node modules/protocol/generate.ts')
  assert.deepEqual(rest, catalogue)
  assert.equal(hostInventory, catalogue.inventory)
  assert.equal(hostInventory.schema, 1)
})

// Every capability the lock has, at the lock's revision, in the catalogue and the inventory alike,
// each permission with the revision that brought it, and the inventory's calls and arg keys the
// ones the lock's surface has.
test('theCatalogueHasEachCapabilityAtTheLocksRevision', () => {
  const names = locked.map(([name]) => name).sort()
  assert.ok(names.length >= 7)
  assert.deepEqual(Object.keys(catalogue.capabilities).sort(), names)
  assert.deepEqual(inventoried.map(([name]) => name).sort(), names)
  for (const [name, entry] of locked) {
    const capability = capabilities[name]
    assert.ok(capability !== undefined, name)
    assert.equal(capability.revision, entry.revision, name)
    const permissions = Object.entries(capability.permissions).map(([id, { since }]) => [id, since])
    assert.deepEqual(Object.fromEntries(permissions), entry.introduced.permissions, name)
    for (const [id, since] of permissions) {
      assert.ok(Number(since) >= 1 && Number(since) <= entry.revision, `${name}: ${id}`)
    }
    const listed = inventory.capabilities[name]
    assert.ok(listed !== undefined, name)
    assert.equal(listed.revision, entry.revision, name)
    const surface = Object.entries(entry.surface.calls)
    assert.deepEqual(Object.keys(listed.calls).sort(), surface.map(([wire]) => wire).sort(), name)
    for (const [wire, { args }] of surface) {
      assert.deepEqual(listed.calls[wire], Object.keys(args).sort(), wire)
    }
  }
})

// Each call came at the revision the lock says, no later than its capability's, with its
// permission, and each of its args at the lock's revision too, never before the call itself, and
// can be left out exactly when the lock's surface says it isn't required. An arg that came after
// its call can be left out, as a module written before it never sends it.
test('eachCallAndArgCameWhenTheLockSays', () => {
  const byCapability = new Map(locked)
  let checked = 0
  for (const [path, call] of calls) {
    const entry = byCapability.get(call.capability)
    assert.ok(entry !== undefined, path)
    assert.equal(call.since, entry.introduced.calls[call.wire], path)
    assert.ok(call.since >= 1 && call.since <= entry.revision, path)
    assert.equal(call.permission, entry.surface.calls[call.wire]?.permission, path)
    const args = entry.introduced.args[call.wire] ?? {}
    assert.deepEqual(call.args.map(arg => arg.name).sort(), Object.keys(args).sort(), path)
    for (const arg of call.args) {
      const what = `${path}: ${arg.name}`
      assert.equal(arg.since, args[arg.name], what)
      assert.ok(arg.since >= call.since && arg.since <= entry.revision, what)
      const lockedArg: { readonly required: boolean } | undefined =
        entry.surface.calls[call.wire]?.args[arg.name]
      assert.ok(lockedArg !== undefined, what)
      assert.equal(arg.optional, !lockedArg.required, what)
      if (arg.since > call.since) assert.ok(arg.optional, what)
    }
    checked += 1
  }
  const lockedCalls = locked.flatMap(([, entry]) => Object.keys(entry.introduced.calls))
  assert.equal(checked, lockedCalls.length)
})

// The catalogue has the release table as modules/protocol/releases.json records it, the framework
// 1 baseline and each release with the module host, oldest first, and neither holds a capability
// above the revision this build's catalogue gives it, as the lock is never behind a release.
test('theCatalogueHasTheReleaseTable', () => {
  const table = JSON.parse(readFileSync(join(repo, 'modules', 'protocol', 'releases.json'), 'utf8'))
  assert.deepEqual(catalogue.baselines, table.baselines)
  assert.deepEqual(catalogue.releases, table.releases)
  const releases: readonly CatalogueRelease[] = catalogue.releases
  const shipped = [catalogue.baselines['1'], ...releases.map(release => release.capabilities)]
  for (const revisions of shipped) {
    for (const [name, revision] of Object.entries(revisions)) {
      assert.ok(revision <= (capabilities[name]?.revision ?? 0), name)
    }
  }
})

// Every call the inventory lists is one the harness reads rather than calling unknown-call, with
// the permission the catalogue gives it, and the harness knows no call the inventory leaves out.
// Each catalogue call is in its capability's inventory with its own args as the keys.
test('everyInventoryCallIsOneTheHarnessKnows', () => {
  const wires = inventoried.flatMap(([, capability]) => Object.keys(capability.calls))
  for (const wire of wires) assert.notEqual(parseCall(wire, {}), 'unknown-call', wire)
  assert.deepEqual(Object.keys(callPermissions).sort(), [...wires].sort())
  const permissions = callPermissions as Readonly<Record<string, string | null>>
  for (const [path, call] of calls) {
    const keys = inventory.capabilities[call.capability]?.calls[call.wire]
    assert.deepEqual(keys, call.args.map(arg => arg.name).sort(), path)
    assert.equal(permissions[call.wire], call.permission, path)
  }
  assert.equal(calls.length, wires.length)
})
