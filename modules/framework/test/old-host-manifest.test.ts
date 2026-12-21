// What Bifrost 1.7.0's own manifest check reads, recorded from its source rather than worked out
// from today's (fixtures/bifrost-1.7.0-manifest.json, with the commit and the blob of each file
// it came from), held against today's manifest rules and catalogue. A host refuses a key or a
// permission it doesn't know, so these are the only ways a manifest written for today's SDK can
// be turned away by the one older host there is, and each has to be one only a module that needs
// more than that host had would use: requires, which is how a hard requirement keeps a module off
// a host that can't meet it, hosts, which goes only on open-links, and the permissions of the
// capabilities that came after it. Everything 1.7.0 read is still read, so its modules still
// load. The capabilities it had are the SameBundle fixture's testBaseline, which the compiler and
// host tests call v1.7.0's surface, so a wrong claim there fails here too.
// Vitest runs this file as it is: pnpm exec vitest run framework/test/old-host-manifest.test.ts,
// from modules/.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import { test } from 'vitest'

import { frameworkCatalogue } from '../src/build/compiler/index.ts'
import { manifestRules, permissionIds } from '../src/build/manifest.ts'
import { testBaseline } from './same-bundle.ts'

interface Recorded {
  readonly keys: Readonly<Record<'top' | 'panel' | 'permission' | 'suggests', readonly string[]>>
  readonly permissions: readonly string[]
}

const recorded = JSON.parse(
  readFileSync(join(import.meta.dirname, 'fixtures', 'bifrost-1.7.0-manifest.json'), 'utf8'),
) as Recorded

const levels = [
  { level: 'top', today: manifestRules.topKeys, unread: ['requires'], refused: 'requires' },
  { level: 'panel', today: manifestRules.panelKeys, unread: [], refused: 'none' },
  { level: 'permission', today: manifestRules.permissionKeys, unread: ['hosts'], refused: 'hosts' },
  { level: 'suggests', today: manifestRules.suggestsKeys, unread: [], refused: 'none' },
] as const

test.each(levels)(
  '$level keys 1.7.0 refused: $refused, and it still reads every one it read',
  ({ level, today, unread }) => {
    const then = recorded.keys[level]
    assert.deepEqual(
      then.filter(key => !today.includes(key)),
      [],
    )
    assert.deepEqual(
      today.filter(key => !then.includes(key)),
      unread,
    )
  },
)

// hosts can only go on open-links, whose capability 1.7.0 didn't have.
test('hostsIsForOpenLinksWhoseCapabilityCameAfterIt', () => {
  const links = frameworkCatalogue.permissions.find(each => each.id === 'open-links')
  assert.equal(links?.capability, 'links')
  assert.equal(testBaseline.links, undefined)
})

const permissions = frameworkCatalogue.permissions.map(each => {
  const had = testBaseline[each.capability as keyof typeof testBaseline] ?? 0
  const known = had >= each.introduced
  const why = known
    ? `as it had ${each.capability} ${had}`
    : `as it had no ${each.capability} ${each.introduced}`
  return { ...each, known, says: `${known ? 'knew' : "didn't know"} ${each.id}, ${why}` }
})

test('theCataloguesPermissionsAreTheManifestsOwn', () => {
  assert.deepEqual(permissions.map(each => each.id).sort(), [...permissionIds].sort())
  assert.ok(permissions.some(each => !each.known) && permissions.some(each => each.known))
})

test.each(permissions)('1.7.0 $says', ({ id, known }) => {
  assert.equal(recorded.permissions.includes(id), known)
})

test('everyPermissionItKnewIsStillKnown', () => {
  assert.deepEqual(
    recorded.permissions.filter(id => !permissionIds.some(each => each === id)),
    [],
  )
})
