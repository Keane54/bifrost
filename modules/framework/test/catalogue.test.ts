// Tests the generated catalogue against the bifrost a module is handed, which client/calls.ts puts
// together by hand: every function on bifrost is in the catalogue under its path, every path the
// catalogue has is a function on bifrost, and calling one sends the catalogue's wire name with
// exactly the args it lists, by position or in the call's { } group as it says. Node runs this
// file as it is: node --test 'test/*.test.ts'
import assert from 'node:assert/strict'
import { test } from 'node:test'

import { bifrost } from '../src/client/calls.ts'
import { catalogue } from '../src/client/generated/catalogue.ts'
import type { CatalogueCall } from '../src/client/generated/catalogue.ts'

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

test('everyFunctionOnBifrostIsInTheCatalogueAndNothingElse', () => {
  assert.deepEqual([...functions(bifrost).keys()].sort(), calls.map(([path]) => path).sort())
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
  const sdk = functions(bifrost)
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
