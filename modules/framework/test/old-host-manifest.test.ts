// What Bifrost 1.7.0's own manifest check reads, recorded from its source rather than worked out
// from today's (fixtures/bifrost-1.7.0-manifest.json, with the commit and the blob of each file
// it came from), held against today's manifest rules and catalogue. A host refuses a key or a
// permission it doesn't know, and a value outside its sets and ranges, so the only ways a manifest
// written for today's SDK can be turned away by the one older host there is have to be ones only a
// module that needs more than that host had would use: requires, which is how a hard requirement
// keeps a module off a host that can't meet it, hosts, which goes only on open-links, and the
// permissions of the capabilities that came after it. The one exception is optional, which any
// permission can have. No released app ever ran modules on 1.7.0's check, only Bifrost Dev, and
// the first released host reads it. Every icon, model and range today's check
// takes is one 1.7.0 took, and everything 1.7.0 read is still read, so its modules still load. The
// capabilities it had are the SameBundle fixture's testBaseline, which the compiler and host tests
// call v1.7.0's surface, so a wrong claim there fails here too.
//
// What isn't recorded is what 1.7.0 checked with code rather than a list or a range: the
// characters a name or a reason can hold, the reserved and built-in names, and the version's
// format. Holding those would mean running 1.7.0's own code, and the shared manifest cases
// ManifestTests and manifest.test.ts read hold today's to Swift.
// Vitest runs this file as it is: pnpm exec vitest run framework/test/old-host-manifest.test.ts,
// from modules/.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import { test } from 'vitest'

import { icons } from '../src/blocks/schema.ts'
import { frameworkCatalogue } from '../src/build/compiler/index.ts'
import { manifestRules, models, permissionIds } from '../src/build/manifest.ts'
import { testBaseline } from './same-bundle.ts'

interface Range {
  readonly min: number
  readonly max: number
}

interface Recorded {
  readonly keys: Readonly<Record<'top' | 'panel' | 'permission' | 'suggests', readonly string[]>>
  readonly permissions: readonly string[]
  readonly icons: readonly string[]
  readonly models: readonly string[]
  readonly ranges: Readonly<Record<string, Range>>
}

const recorded = JSON.parse(
  readFileSync(join(import.meta.dirname, 'fixtures', 'bifrost-1.7.0-manifest.json'), 'utf8'),
) as Recorded

const levels = [
  { level: 'top', today: manifestRules.topKeys, unread: ['requires'], refused: 'requires' },
  { level: 'panel', today: manifestRules.panelKeys, unread: [], refused: 'none' },
  {
    level: 'permission',
    today: manifestRules.permissionKeys,
    unread: ['hosts', 'optional'],
    refused: 'hosts and optional',
  },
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

// An icon that came later needs a later ui, which 1.7.0 hasn't got, so it never reads the icon.
const later = frameworkCatalogue.later ?? {}
test.each([
  { what: 'icon', today: icons.filter(name => !Object.hasOwn(later, `icons.${name}`)) },
  { what: 'model', today: models },
])('every $what today takes is one 1.7.0 took', ({ what, today }) => {
  const then = what === 'icon' ? recorded.icons : recorded.models
  assert.deepEqual(
    today.filter(each => !then.includes(each)),
    [],
  )
})

// Each of today's ranges, by the name 1.7.0's record gives it.
const hash = { min: manifestRules.hashLength, max: manifestRules.hashLength }
const ranges = [
  { range: 'frameworks', today: manifestRules.frameworks },
  { range: 'idLength', today: manifestRules.idLength },
  { range: 'nameLength', today: manifestRules.nameLength },
  { range: 'panelCount', today: manifestRules.panelCount },
  { range: 'panelIDLength', today: manifestRules.panelIDLength },
  { range: 'reasonLength', today: manifestRules.reasonLength },
  { range: 'dailyCaps', today: manifestRules.dailyCaps },
  { range: 'hashLength', today: hash },
]

test('everyRangeTheRecordHasIsHeldHere', () => {
  assert.deepEqual(
    Object.keys(recorded.ranges).sort(),
    [...ranges.map(each => each.range), 'permissionCount'].sort(),
  )
})

test.each(ranges)('$range is no wider than 1.7.0 took', ({ range, today }) => {
  const then = recorded.ranges[range]
  assert.ok(then !== undefined, range)
  assert.ok(today.min >= then.min && today.max <= then.max, JSON.stringify({ today, then }))
})

// Today's check takes a list of every permission, each once, which is longer than 1.7.0 took, but
// only by the permissions it didn't know, so a list it would refuse for its length already has one
// it refuses by name.
test('aPermissionListTooLongForItHasOneItDidntKnow', () => {
  const then = recorded.ranges.permissionCount
  const unknown = permissionIds.filter(id => !recorded.permissions.includes(id))
  assert.ok(then !== undefined)
  assert.ok(permissionIds.length - unknown.length <= then.max)
})
