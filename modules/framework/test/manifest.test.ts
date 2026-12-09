// Tests checkManifest, parseVersion and checkTag against Bifrost's own rules: every key set,
// length, permission id and refusal text is read from the Swift, and each rule is tried with a
// manifest Bifrost takes and ones it refuses. Node runs this file as it is:
// node --test 'test/*.test.ts'
import assert from 'node:assert/strict'
import { test } from 'node:test'

import { icons } from '../src/blocks/schema.ts'
import {
  checkManifest,
  ManifestError,
  manifestRefusals,
  manifestRules,
  models,
  permissionIds,
} from '../src/build/manifest.ts'
import type { ManifestRefusal } from '../src/build/manifest.ts'
import { checkTag, parseVersion, versionRules } from '../src/build/version.ts'
import {
  findLet,
  matchesBetween,
  readCases,
  readCaseTexts,
  readFields,
  readStrings,
  readSwift,
  SwiftFields,
  SwiftRange,
} from './swift-source.ts'
import type { Environment } from './swift-source.ts'
import { manifest } from './temp-module.ts'

const manifestSwift = readSwift('Heimdall/Model/ModuleManifest.swift')

// A range the Swift gives as a let, such as idLength.
function range(name: string, environment: Environment = {}) {
  const value = findLet(manifestSwift, name, environment)
  assert.ok(value instanceof SwiftRange, name)
  return { min: value.lowerBound, max: value.upperBound }
}

test('theManifestRulesMatchHeimdall', () => {
  const sorted = (list: readonly string[]) => [...list].sort()
  for (const name of ['topKeys', 'panelKeys', 'permissionKeys', 'suggestsKeys'] as const) {
    assert.deepEqual(sorted(manifestRules[name]), sorted(readStrings(manifestSwift, name)), name)
  }
  for (const name of ['reserved', 'quotes', 'blankLetters'] as const) {
    assert.deepEqual(sorted(manifestRules[name]), sorted(readStrings(manifestSwift, name)), name)
  }
  const permissions = readCases(readSwift('Heimdall/Model/Permissions.swift'), 'ModulePermission')
  assert.deepEqual(
    [...permissionIds],
    permissions.map(each => each.value),
  )
  const choices = readCases(readSwift('BifrostSessions/Model/ModelChoice.swift'), 'ModelChoice')
  // The empty choice is the default, which gives no --model, so a manifest can't suggest it.
  assert.deepEqual(
    [...models],
    choices.map(each => each.value).filter(value => value !== ''),
  )

  const callLimits = readFields(readSwift('Heimdall/Model/CallLimits.swift'), 'standard')
  const CallLimits = new SwiftFields(new Map([['standard', callLimits]]))
  assert.deepEqual(manifestRules.dailyCaps, range('dailyCaps', { CallLimits }))
  for (const name of [
    'frameworks',
    'idLength',
    'nameLength',
    'panelCount',
    'panelIDLength',
    'reasonLength',
  ] as const) {
    assert.deepEqual(manifestRules[name], range(name), name)
  }
  assert.equal(manifestRules.hashLength, findLet(manifestSwift, 'hashLength'))
  assert.equal(manifestRules.pathLength, findLet(manifestSwift, 'pathLength'))
  const [shown] = matchesBetween(
    manifestSwift,
    'static func printableID',
    '\n    }',
    /prefix\((\d+)\)/g,
    'how much of an id printableID shows',
  )
  assert.equal(manifestRules.idShown, Number(shown?.[1]))

  const version = readSwift('Heimdall/Model/ModuleVersion.swift')
  assert.equal(versionRules.maxLength, findLet(version, 'maxLength'))
  assert.equal(versionRules.maxPartDigits, findLet(version, 'maxPartDigits'))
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
  // A list longer than every permission is refused before any entry is read.
  const nine = [permission('read-files'), ...permissionIds.map(id => permission(id))]
  withField('permissions', nine, 'badPermissions')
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
test('theChecksGoInBifrostsOrder', () => {
  const bad = {
    id: 'X',
    name: '',
    panels: [],
    permissions: [permission('read-files')],
    suggests: { model: 'gpt' },
    version: '1',
    codeSha256: 'x',
  }
  const order: [keyof typeof bad, ManifestRefusal][] = [
    ['id', 'badID'],
    ['name', 'badName'],
    ['panels', 'badPanels'],
    ['permissions', 'unknownPermission'],
    ['suggests', 'badSuggests'],
    ['version', 'badVersion'],
    ['codeSha256', 'badCodeHash'],
  ]
  order.forEach(([key, refusal], index) => {
    const fields = Object.fromEntries(order.slice(index).map(([each]) => [each, bad[each]]))
    const shown = refusal === 'unknownPermission' ? 'read-files' : ''
    refused(manifest(fields), refusal, shown, key)
  })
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
