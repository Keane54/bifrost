// Tests checkManifest, parseVersion and checkTag against Bifrost's own rules: every key set, length
// and refusal text is read from the Swift, the permission ids and the daily caps a manifest can
// suggest come from the capability specs, and each rule is tried with a manifest Bifrost takes and
// ones it refuses. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/manifest.test.ts, from modules/.
import assert from 'node:assert/strict'

import { describe, test } from 'vitest'

import { icons } from '../src/blocks/schema.ts'
import type { ManifestRefusal } from '../src/build/manifest.ts'
import {
  checkManifest,
  checkRequires,
  hostRules,
  isHostName,
  ManifestError,
  manifestRefusals,
  manifestRules,
  models,
  parseHost,
  permissionIds,
} from '../src/build/manifest.ts'
import { checkTag, parseVersion, versionRules } from '../src/build/version.ts'
import { manifestCases, permissionCases, readingBase, readingCases } from './manifest-cases.ts'
import type { Environment } from './swift-source.ts'
import {
  findLet,
  matchesBetween,
  readCases,
  readCaseTexts,
  readStrings,
  readSwift,
  SwiftRange,
} from './swift-source.ts'
import { manifest } from './temp-module.ts'

const manifestSwift = readSwift('Heimdall/Model/ModuleManifest.swift')
const linkHostSwift = readSwift('Heimdall/Model/LinkHost.swift')
const builtInNamesSwift = readSwift('BifrostLayout/Model/BuiltInNames.swift')

// A range the Swift gives as a let, such as idLength.
function range(name: string, environment: Environment = {}) {
  const value = findLet(manifestSwift, name, environment)
  assert.ok(value instanceof SwiftRange, name)
  return { min: value.lowerBound, max: value.upperBound }
}

test('theManifestRulesMatchHeimdall', () => {
  const sorted = (list: readonly string[]) => [...list].sort()
  // The host's side of optional permissions is a change of its own. Until this tree has it, all
  // that can differ is the one key and the one count, and from then on nothing can.
  const pending = !/\bpermissionsMost\b/.test(manifestSwift.text)
  const swiftKeys = (name: string) => [
    ...readStrings(manifestSwift, name),
    ...(pending && name === 'permissionKeys' ? ['optional'] : []),
  ]
  for (const name of ['topKeys', 'panelKeys', 'permissionKeys', 'suggestsKeys'] as const) {
    assert.deepEqual(sorted(manifestRules[name]), sorted(swiftKeys(name)), name)
  }
  assert.equal(
    manifestRules.permissionsMost,
    pending ? 32 : findLet(manifestSwift, 'permissionsMost'),
  )
  for (const name of ['quotes', 'blankLetters', 'dashes'] as const) {
    assert.deepEqual(sorted(manifestRules[name]), sorted(readStrings(manifestSwift, name)), name)
  }
  const choices = readCases(readSwift('BifrostSessions/Model/ModelChoice.swift'), 'ModelChoice')
  // The empty choice is the default, which gives no --model, so a manifest can't suggest it.
  assert.deepEqual(
    [...models],
    choices.map(each => each.value).filter(value => value !== ''),
  )

  for (const name of [
    'frameworks',
    'idLength',
    'nameLength',
    'panelCount',
    'panelIDLength',
    'reasonLength',
    'requiresRevisions',
  ] as const) {
    assert.deepEqual(manifestRules[name], range(name), name)
  }
  assert.equal(manifestRules.hashLength, findLet(manifestSwift, 'hashLength'))
  assert.equal(manifestRules.requiresMost, findLet(manifestSwift, 'requiresMost'))
  assert.equal(manifestRules.pathLength, findLet(manifestSwift, 'pathLength'))
  const [shown] = matchesBetween(
    manifestSwift,
    'static func printableID',
    '\n    }',
    /prefix\((\d+)\)/g,
    'how much of an id printableID shows',
  )
  assert.equal(manifestRules.idShown, Number(shown?.[1]))
  const [hosts] = matchesBetween(
    manifestSwift,
    'private static func hosts',
    '\n    }',
    /\((\d+)\.\.\.LinkHost\.most\)/g,
    'how many hosts open-links can name',
  )
  const most = findLet(linkHostSwift, 'most')
  assert.deepEqual(manifestRules.hostCount, { min: Number(hosts?.[1]), max: most })

  const version = readSwift('Heimdall/Model/ModuleVersion.swift')
  assert.equal(versionRules.maxLength, findLet(version, 'maxLength'))
  assert.equal(versionRules.maxPartDigits, findLet(version, 'maxPartDigits'))
})

// The cases of eachBadHostIsRefused and aURLsHostTakesNoWildcard in LinkHostTests.swift, copied
// in, as the Swift builds some of them, so parseHost and isHostName agree with LinkHost on each.
test('theHostRulesMatchHeimdall', () => {
  for (const name of ['longest', 'longestLabel', 'wildcard'] as const) {
    assert.equal(hostRules[name], findLet(linkHostSwift, name), name)
  }
  assert.deepEqual([...hostRules.local].sort(), readStrings(linkHostSwift, 'local').sort())

  const long = 'a'.repeat(64)
  const labels = Array.from({ length: 25 }, () => 'abcdefghi').join('.')
  const tooLong = `${labels}.abcd`
  assert.equal(tooLong.length, 254)
  const refused = [
    '*',
    '*.com',
    'com',
    'localhost',
    'printer.local',
    'a.internal',
    'a.localhost',
    '*.localhost',
    '127.0.0.1',
    '[::1]',
    'Example.com',
    'exa mple.com',
    '-a.com',
    'a-.com',
    'a..com',
    'example.c0m',
    tooLong,
    `${long}.com`,
    '',
    '.example.com',
    'example.com.',
    '*.*.example.com',
    'a.*.example.com',
    'https://example.com',
    'example.com/a',
    'example.com:443',
    'user@example.com',
    'ex\u{0301}ample.com',
    'ex\u{E4}mple.com',
    '*example.com',
    ' example.com',
    'home.arpa',
    'router.home.arpa',
    '*.home.arpa',
    '1.0.0.127.in-addr.arpa',
  ]
  for (const text of refused) assert.equal(parseHost(text), null, text)
  const longest = `${labels}.abc`
  assert.equal(longest.length, 253)
  const taken = [
    'example.com',
    '*.example.org',
    'xn--bcher-kva.example',
    'a-b.example.com',
    '123.example.com',
    `${long.slice(1)}.com`,
    longest,
    '*.co.uk',
    '*.github.io',
    'arpa.example.com',
  ]
  for (const text of taken) assert.equal(parseHost(text), text, text)

  // A link's host has no wildcard, but otherwise follows the same rule.
  assert.ok(isHostName('example.com'))
  assert.ok(isHostName('a.b.slack.com'))
  for (const host of [
    '*.example.com',
    'EXAMPLE.com',
    'localhost',
    'router.home.arpa',
    '10.0.0.1',
    'example.com.',
  ]) {
    assert.equal(isHostName(host), false, host)
  }
})

test('theRefusalTextsAreBifrosts', () => {
  const texts = readCaseTexts(manifestSwift, 'package enum ManifestRefusal', '\n}\n')
  assert.deepEqual(new Map(Object.entries(manifestRefusals)), texts)
})

// The manifest checkManifest refuses, with the refusal and Bifrost's text for it.
function refused(value: unknown, refusal: ManifestRefusal, shown = '', what = '') {
  const message = manifestRefusals[refusal].replace(/\{\w+\}/, shown)
  const label = what || JSON.stringify(value)
  assert.throws(() => checkManifest(value), { name: 'ManifestError', refusal, message }, label)
}

// A manifest with this field changed refuses, or comes back as it was when refusal is null.
function withField(key: string, value: unknown, refusal: ManifestRefusal | null, shown = '') {
  const changed = manifest({ [key]: value })
  if (value === undefined) delete changed[key]
  const what = `${key}: ${JSON.stringify(value)}`
  if (refusal === null) assert.equal(checkManifest(changed), changed, what)
  else refused(changed, refusal, shown, what)
}

const panel = (fields: Record<string, unknown> = {}) => ({ id: 'main', title: 'Main', ...fields })
const permission = (id: string, reason = 'Shows what it does.') => ({ id, reason })

test('aManifestBifrostTakesComesBackAsItIs', () => {
  const full = manifest({
    panels: icons.map((icon, index) => panel({ id: `panel-${index}`, icon })).slice(0, 8),
    permissions: permissionIds.map(id => permission(id)),
    suggests: { model: 'haiku', dailyCap: 20 },
    codeSha256: 'a'.repeat(64),
  })
  assert.equal(checkManifest(full), full)
  assert.equal(checkManifest(manifest()).id, 'demo-module')
  refused(null, 'notJSON')
  refused([manifest()], 'notJSON')
  refused('bifrost-module.json', 'notJSON')
})

test('aNewerFrameworkSaysSo', () => {
  withField('framework', 2, 'newerFramework')
  withField('framework', 0, 'olderFramework')
  withField('framework', 1.5, 'olderFramework')
  withField('framework', '1', 'olderFramework')
  withField('framework', undefined, 'olderFramework')
  // The framework goes before everything else, so a manifest for a later Bifrost hears that
  // rather than something about a key that's new to this one.
  refused(manifest({ framework: 2, newKey: true, id: 'x' }), 'newerFramework')
})

test('anUnknownKeyIsNamedWithItsPath', () => {
  const twoPanels = [panel(), panel({ id: 'side', width: 300 })]
  withField('panels', twoPanels, 'unknownKey', 'panels[1].width')
  const why = [{ ...permission('notify'), why: 'x' }]
  withField('permissions', why, 'unknownKey', 'permissions[0].why')
  withField('suggests', { model: 'haiku', cap: 20 }, 'unknownKey', 'suggests.cap')
  // The first unknown key in sorted order is named, made printable, and the path is cut at 60.
  refused(manifest({ zeta: 1, Alpha: 2 }), 'unknownKey', 'Alpha')
  refused(manifest({ 'caf\u{E9} \u{200B}': 1 }), 'unknownKey', 'caf???')
  refused(manifest({ '': 1 }), 'unknownKey', '""')
  refused(manifest({ ['k'.repeat(80)]: 1 }), 'unknownKey', 'k'.repeat(60))
  const long = [{ ...panel(), ['w'.repeat(80)]: 1 }]
  withField('panels', long, 'unknownKey', `panels[0].${'w'.repeat(50)}`)
  // A level of the wrong shape is left for its own check.
  withField('panels', ['main'], 'badPanels')
  // The keys are checked before any value, so an unknown key comes before a bad id.
  refused(manifest({ id: 'X', extra: 1 }), 'unknownKey', 'extra')
})

test('anIdBifrostWouldRefuseIsRefused', () => {
  for (const id of ['ab', 'my-module-2', 'a'.repeat(40)]) withField('id', id, null)
  const ids = ['a', 'a'.repeat(41), 'My-module', '2-module', '-module', 'my_module', 'my module']
  for (const id of [...ids, 'm\u{0131}', '', 12, null, undefined]) withField('id', id, 'badID')
  // Bifrost's own names, which no module can take.
  withField('id', 'bifrost', 'badID')
  withField('id', 'heimdall', 'badID')
})

test('aNameBifrostWouldRefuseIsRefused', () => {
  const taken = ['Notes', 'a'.repeat(40), '\u{1F600}'.repeat(20), 'Heimdall demo', 'Caf\u{E9}']
  for (const name of taken) withField('name', name, null)
  const refusedNames = [
    '',
    'a'.repeat(41),
    '\u{1F600}'.repeat(21),
    'Notes\u{200B}',
    'Two\nlines',
    'Tab\there',
    // Blank, as every character draws as nothing.
    ' ',
    '\u{3000}',
    '\u{2800}\u{3164}',
    '\u{200C}\u{FE0F}',
    // A character piled with more than four combining marks.
    `Z${'\u{301}'.repeat(5)}oo`,
    // Bifrost's own names in any case, once everything that draws as nothing is taken out.
    'Heimdall',
    'BIFROST',
    ' heimdall ',
    'Heim dall',
    'Heim\u{200C}dall',
    'Bif\u{2800}rost',
    'Bifrost\u{FE0F}',
    12,
    null,
    undefined,
  ]
  for (const name of refusedNames) withField('name', name, 'badName')
  // Four marks on one character is still a name.
  withField('name', `Z${'\u{301}'.repeat(4)}oo`, null)
})

// BuiltInNames.sideBar, which is made of the lets above it in the same file, so each of those is
// read first for the list to use.
function sideBarNames(): string[] {
  const lets = [...builtInNamesSwift.text.matchAll(/static let (\w+) = "/g)]
  const environment = Object.fromEntries(
    lets.map(([, name = '']) => [name, findLet(builtInNamesSwift, name)]),
  )
  return readStrings(builtInNamesSwift, 'sideBar', environment)
}

// M8: Bifrost and Heimdall are Bifrost's, and so is every name on its side bar, matched in any
// case with what draws as nothing taken out. Bifrost and Heimdall keep the bad name text, a side
// bar name gets its own naming the side bar's spelling, and a hidden character is a bad name
// first. A panel title can still be a side bar name, as the side bar shows the module's name
// before it.
test('theReservedNamesMatchHeimdall', () => {
  const sorted = (list: readonly string[]) => [...list].sort()
  assert.deepEqual(sorted(manifestRules.reserved), sorted(readStrings(manifestSwift, 'reserved')))
  assert.deepEqual(manifestRules.builtInNames, sideBarNames())
  assert.equal(manifestRules.builtInNames.length, 16)

  for (const name of manifestRules.builtInNames) withField('name', name, 'reservedName', name)
  withField('name', 'Settings', 'reservedName', 'Settings')
  withField('name', 'event LOG', 'reservedName', 'Event log')
  withField('name', 'Re\u{200B}views', 'badName')
  withField('name', 'Re\u{200C}views', 'reservedName', 'Reviews')
  withField('name', ' usage\u{2800}hud ', 'reservedName', 'Usage HUD')
  withField('name', 'NewSession', 'reservedName', 'New session')
  withField('name', 'reactivate ALL', 'reservedName', 'Reactivate all')
  // A side bar name with a space and then a dash after it reads as that button's dot tooltip, and
  // a blank letter counts as the space, but a dash straight after the name doesn't.
  withField('name', 'Daily update - Not sent yet', 'reservedName', 'Daily update')
  withField('name', 'reviews \u{2013} a pull request waits', 'reservedName', 'Reviews')
  withField('name', 'PERFORMANCE \u{2014}Warning', 'reservedName', 'Performance')
  withField('name', 'Settings\u{200C} \u{2212} sync', 'reservedName', 'Settings')
  withField('name', 'Reviews \u{200C}- mine', 'reservedName', 'Reviews')
  withField('name', 'Settings\u{2800}- sync', 'reservedName', 'Settings')
  withField('name', 'Launch - pad', 'reservedName', 'Launch')
  withField('name', 'Event log \u{FF0D} x', 'reservedName', 'Event log')
  const fine = [
    'Overviews - mine',
    'Reviews 2 - mine',
    'Settings: sync',
    'Settings-sync',
    'Launch-pad',
    'PERFORMANCE\u{2014}Warning',
    'Settings\u{200C}-sync',
    'Daily update\u{2013} notes',
  ]
  for (const name of fine) withField('name', name, null)
  withField('name', 'Heimdall', 'badName')
  withField('name', 'Settings sync', null)
  const notes = manifest({ name: 'Notes', panels: [panel({ title: 'Settings' })] })
  assert.equal(checkManifest(notes), notes)
})

test('aNinePanelManifestIsRefused', () => {
  const panels = (count: number) =>
    Array.from({ length: count }, (_, index) => panel({ id: `panel-${index}` }))
  withField('panels', panels(8), null)
  withField('panels', panels(1), null)
  withField('panels', panels(9), 'badPanels')
  withField('panels', [], 'badPanels')
  withField('panels', panel(), 'badPanels')
  withField('panels', undefined, 'badPanels')
  withField('panels', [panel(), panel()], 'badPanels')
  for (const id of ['', 'p'.repeat(31), 'Main', 'main panel', 'm\u{0131}', 7]) {
    withField('panels', [panel({ id })], 'badPanels')
  }
  // A panel id can start with a digit, and its title is a name without the reserved check.
  withField('panels', [panel({ id: '1', title: 'Heimdall' }), panel({ id: 'p'.repeat(30) })], null)
  for (const title of ['', 't'.repeat(41), 'Main\u{200B}', ' ', undefined]) {
    withField('panels', [panel({ title })], 'badPanels')
  }
})

test('anIconBifrostDoesntHaveIsRefused', () => {
  for (const icon of icons) withField('panels', [panel({ icon })], null)
  for (const icon of ['rocket', 'List', '', null, 1]) {
    withField('panels', [panel({ icon })], 'badIcon')
  }
  // Each panel is checked in turn, so the first panel's icon comes before a later panel's id.
  withField('panels', [panel({ icon: 'rocket' }), panel({ id: 'Bad' })], 'badIcon')
})

test('anUnknownPermissionIsRefused', () => {
  withField('permissions', [permission('read-files')], 'unknownPermission', 'read-files')
  const odd = [permission('Read Files\u{200B}')]
  withField('permissions', odd, 'unknownPermission', '?ead??iles?')
  const long = [permission('x'.repeat(50))]
  withField('permissions', long, 'unknownPermission', 'x'.repeat(40))
  // A list of more than 32 is refused before any entry is read.
  const files = Array.from({ length: 33 }, (_, index) => permission(`read-files-${index}`))
  withField('permissions', files, 'badPermissions')
  withField('permissions', files.slice(1), 'unknownPermission', 'read-files-1')
  for (const entry of [{ reason: 'Shows it.' }, { id: 7, reason: 'Shows it.' }, 'notify', null]) {
    withField('permissions', [entry], 'badPermissions')
  }
  withField('permissions', undefined, null)
  withField('permissions', [], null)
  withField('permissions', null, 'badPermissions')
})

test('aReasonBifrostWouldRefuseIsRefused', () => {
  const taken = ['r'.repeat(200), "Shows the module's note.", 'Caf\u{E9}', 'Bifrost']
  for (const reason of taken) withField('permissions', [permission('notify', reason)], null)
  const reasons = [
    '',
    'r'.repeat(201),
    'Says "hello".',
    'Says \u{AB}hello\u{BB}.',
    'Says \u{201C}hello\u{201D}.',
    'Two\nlines',
    'Hidden\u{200B}',
    '\u{3000}',
    `Z${'\u{301}'.repeat(5)}`,
  ]
  for (const reason of reasons) {
    withField('permissions', [permission('notify', reason)], 'badPermissions')
  }
  const { reason: _, ...noReason } = permission('notify')
  withField('permissions', [noReason], 'badPermissions')
  withField('permissions', [permission('notify'), permission('notify')], 'badPermissions')
})

test('jobsAutoNeedsJobs', () => {
  withField('permissions', [permission('llm-jobs-auto')], 'badPermissions')
  withField('permissions', [permission('llm-jobs-auto'), permission('llm-jobs')], null)
  withField('permissions', [permission('llm-jobs')], null)
})

// open-links can name 1 to 10 hosts, each once and as LinkHost takes it, and no other permission
// can name any. Left out, every link asks.
test('onlyOpenLinksNamesHosts', () => {
  const links = (hosts: unknown) => [{ ...permission('open-links'), hosts }]
  const ten = Array.from({ length: 10 }, (_, index) => `site-${index}.example.com`)
  for (const hosts of [['example.com', '*.example.org'], ten]) {
    withField('permissions', links(hosts), null)
  }
  withField('permissions', [permission('open-links'), permission('slack-read')], null)
  for (const hosts of [
    [],
    [...ten, 'one-more.example.com'],
    ['example.com', 'example.com'],
    ['Example.com'],
    ['*.com'],
    ['localhost'],
    ['https://example.com'],
    [7],
    'example.com',
    null,
  ]) {
    withField('permissions', links(hosts), 'badHosts')
  }
  const onSlack = [{ ...permission('slack-read'), hosts: ['example.com'] }]
  withField('permissions', onSlack, 'badHosts')
  // The permission's own checks come first, so a bad reason is named before its hosts.
  const badReason = [{ ...permission('open-links', ''), hosts: [] }]
  withField('permissions', badReason, 'badPermissions')
})

test('suggestsTakesOnlyWhatSettingsWould', () => {
  for (const model of models) withField('suggests', { model }, null)
  for (const dailyCap of [1, 20, 500]) withField('suggests', { dailyCap }, null)
  withField('suggests', {}, null)
  withField('suggests', undefined, null)
  for (const suggests of [
    { model: '' },
    { model: 'Haiku' },
    { model: 'gpt' },
    { model: null },
    { dailyCap: 0 },
    { dailyCap: 501 },
    { dailyCap: 1.5 },
    { dailyCap: '20' },
    null,
    'haiku',
  ]) {
    withField('suggests', suggests, 'badSuggests')
  }
})

test('aVersionAndCodeHashBifrostWouldRefuseAreRefused', () => {
  for (const version of ['1.2', '1.2.0+build', 1, '', undefined]) {
    withField('version', version, 'badVersion')
  }
  withField('version', '1.0.0-beta.1', null)
  withField('codeSha256', '0123456789abcdef'.repeat(4), null)
  for (const hash of ['A'.repeat(64), 'a'.repeat(63), 'a'.repeat(65), 'g'.repeat(64), null, 64]) {
    withField('codeSha256', hash, 'badCodeHash')
  }
})

// Each value is checked in the order Bifrost checks it, so a manifest with two things wrong hears
// about the same one from both.
describe('theChecksGoInBifrostsOrder', () => {
  const bad = {
    id: 'X',
    name: '',
    panels: [],
    permissions: [permission('read-files')],
    suggests: { model: 'gpt' },
    requires: {},
    version: '1',
    codeSha256: 'x',
  }
  const order: { key: keyof typeof bad; refusal: ManifestRefusal }[] = [
    { key: 'id', refusal: 'badID' },
    { key: 'name', refusal: 'badName' },
    { key: 'panels', refusal: 'badPanels' },
    { key: 'permissions', refusal: 'unknownPermission' },
    { key: 'suggests', refusal: 'badSuggests' },
    { key: 'requires', refusal: 'badRequires' },
    { key: 'version', refusal: 'badVersion' },
    { key: 'codeSha256', refusal: 'badCodeHash' },
  ]
  // Each key wrong along with every key after it, so it's the one refused.
  test.each(order.map((each, index) => ({ ...each, index })))(
    '$key comes before everything after it, as $refusal',
    ({ refusal, index }) => {
      const fields = Object.fromEntries(order.slice(index).map(({ key }) => [key, bad[key]]))
      const shown = refusal === 'unknownPermission' ? 'read-files' : ''
      refused(manifest(fields), refusal, shown)
    },
  )
})

const requiresFile = manifestCases
const requiresCases = requiresFile.cases

// Permissions a module needs and ones it can do without, known and unknown. An unknown optional
// one is the only place the two sides differ: a host takes it, as a later Bifrost may have it,
// and this SDK refuses it by name, as it knows every one it can ship.
describe('permissionsTakesWhatBifrostTakes', () => {
  test('theOnlyDifferenceIsAnUnknownOptionalOne', () => {
    for (const each of permissionCases) {
      const later = each.permissions.some(entry => {
        const { id, optional } = entry as { id: string; optional?: unknown }
        return /^(calendar|later)-/.test(id) && optional === true
      })
      if (each.sdk !== undefined) assert.ok(later, each.name)
      if ((each.unknown ?? []).length > 0) assert.ok(each.sdk !== undefined, each.name)
    }
  })

  test.each(permissionCases)('$name', each => {
    const { refusal, shown = '' } = each.sdk ?? each
    withField('permissions', each.permissions, refusal, shown)
  })
})

// What a manifest from a later SDK reads as. A host says incompatible where something it needs is
// missing, and this SDK only ever refuses it for the first thing it doesn't know, or takes it and
// leaves what it requires to the compiler.
describe('aLaterSDKsManifestReadsAsBifrostReadsIt', () => {
  test('incompatibleAlwaysSaysWhatIsMissing', () => {
    for (const { name, reads, refusal, logLine } of readingCases) {
      assert.equal(logLine !== undefined, reads === 'incompatible', name)
      if (reads !== 'incompatible') assert.equal(refusal !== null, reads === 'refused', name)
    }
  })

  test.each(readingCases)('$name', ({ fields, refusal, shown = '', name }) => {
    const value = { ...readingBase, ...fields }
    if (refusal === null) assert.equal(checkManifest(value), value)
    else refused(value, refusal, shown, name)
  })
})

describe('requiresTakesWhatBifrostTakes', () => {
  test('theTextsAreTheOnesBothValidatorsGive', () => {
    assert.ok(requiresCases.length >= 20)
    // The texts both validators give, word for word, each in pieces so no line of the file gets
    // too long, with the path in place of {path}.
    const codes = ['badRequires', 'tooManyRequires', 'badRequiresName', 'badRequiresRevision']
    assert.deepEqual(Object.keys(requiresFile.texts).sort(), [...codes].sort())
    for (const code of codes as ManifestRefusal[]) {
      assert.equal(manifestRefusals[code], requiresFile.texts[code]?.join(''), code)
    }
  })

  test.each(requiresCases)('$name', each => {
    const given = Object.hasOwn(each, 'requires')
    const value = given ? manifest({ requires: each.requires }) : manifest()
    if (each.refusal === null) {
      assert.equal(checkManifest(value).requires, each.requires)
      if (given) assert.equal(checkRequires(each.requires), each.requires)
    } else {
      refused(value, each.refusal, each.shown ?? '', each.name)
      const message = manifestRefusals[each.refusal].replace(/\{\w+\}/, each.shown ?? '')
      assert.throws(() => checkRequires(each.requires), { refusal: each.refusal, message })
    }
  })
})

// requires comes after suggests and before the version, so a manifest refused for anything checked
// before it keeps the answer it had, and one with requires wrong as well as a later key hears about
// requires.
test('requiresIsCheckedAfterSuggests', () => {
  refused(manifest({ id: 'X', requires: {} }), 'badID')
  refused(manifest({ suggests: { model: 'gpt' }, requires: { Slack: 1 } }), 'badSuggests')
  const unknown = manifest({ permissions: [permission('read-files')], requires: [] })
  refused(unknown, 'unknownPermission', 'read-files')
  const revision = manifest({ requires: { slack: 0 }, version: '1' })
  refused(revision, 'badRequiresRevision', 'requires.slack')
  refused(manifest({ requires: {}, codeSha256: 'x' }), 'badRequires')
  // A key inside requires is a capability's name, never one Bifrost has to know.
  const known = manifest({ requires: { 'some-later-capability': 2 } })
  assert.equal(checkManifest(known), known)
})

test('parseVersionTakesWhatBifrostTakes', () => {
  // The cases of Heimdall's version tests.
  const taken = [
    '1.2.0',
    '0.0.0',
    '1.0.0-beta.1',
    '1.20.3-beta.2',
    '999999.999999.999999',
    `1.0.0-${'a'.repeat(34)}`,
    '0.0.0-0.x-y-z.--',
    '1.0.0-Z',
  ]
  for (const text of taken) assert.ok(parseVersion(text) !== null, text)
  const refusedTexts = [
    '01.2.0',
    '1.2',
    '1.2.0+build',
    '1.2.0-',
    '1.2.0-01',
    '1000000.0.0',
    `1.0.0-${'a'.repeat(35)}`,
    'v1.2.0',
    '1.2.0.4',
    '1..0',
    '1.2.0-beta..1',
    '',
    '1.2.\u{0661}',
  ]
  for (const text of refusedTexts) assert.equal(parseVersion(text), null, text)
  assert.deepEqual(parseVersion('1.20.3-beta.2'), {
    major: 1,
    minor: 20,
    patch: 3,
    prerelease: ['beta', '2'],
  })
  assert.deepEqual(parseVersion('0.0.0')?.prerelease, [])
})

test('checkTagTakesOnlyTheVersionWithOrWithoutV', () => {
  assert.ok(checkTag('v1.2.0', '1.2.0'))
  assert.ok(checkTag('1.2.0', '1.2.0'))
  assert.ok(checkTag('v1.0.0-beta.1', '1.0.0-beta.1'))
  for (const tag of ['V1.2.0', 'v1.2', 'release-1.2.0', 'v1.2.1', 'vv1.2.0', ' v1.2.0', 'v', '']) {
    assert.equal(checkTag(tag, '1.2.0'), false, tag)
  }
  // A version Bifrost wouldn't take matches no tag, even itself.
  assert.equal(checkTag('1.2', '1.2'), false)
  assert.equal(checkTag('v1.2', '1.2'), false)
})

test('aManifestErrorSaysWhichRefusalItIs', () => {
  const error = new ManifestError('unknownKey', 'panels[0].x')
  assert.ok(error instanceof Error)
  assert.equal(error.refusal, 'unknownKey')
  assert.equal(error.message, "bifrost-module.json has a key Bifrost doesn't know: panels[0].x")
})
