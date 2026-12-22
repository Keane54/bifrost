// Checks a module's bifrost-module.json the way Bifrost's Load does (ModuleManifest.parse in
// ModuleManifest.swift), so a build or a release refuses a manifest Bifrost would refuse, in
// Bifrost's own words. The checks go in the Swift's order, so the first thing wrong is the one
// named, and test/manifest.test.ts holds every rule and text here to the Swift.
//
// Two things are left to Bifrost: how big the file is and how deep its JSON nests, which only
// matter for a file nobody wrote by hand. The blank, reserved-name and stacked-mark checks read
// Unicode's own tables, which Node and macOS can each have at a different version, so a character
// newer than one of them can come out differently here, and Bifrost's Load has the last word.
//
// The file itself is read here too, by readManifest and parseManifest, the one reader the build,
// the module compiler and anything else that reads a manifest go through, so they all take and
// refuse the same bytes, and none of them has to load the bundler to do it.

import type { IconName } from '../blocks/schema.ts'
import { icons } from '../blocks/schema.ts'
import { hasStackedMarks } from '../testing/call-args.ts'
import { callLimits, permissionIds as ids } from '../testing/generated/index.ts'
import { openLinksTarget } from '../testing/generated/links.ts'
import { isHidden } from '../text.ts'
import { buildDefaults, readModuleFile } from './files.ts'
import { parseVersion } from './version.ts'

/** Every permission a manifest can ask for, in the order Bifrost lists them. */
export const permissionIds = ids

/** The name of a permission, such as `slack-read`. */
export type PermissionId = (typeof permissionIds)[number]

/** One permission a manifest asks for. */
// It's only ever a request: the user decides whether the module gets it, and can take it away
// again. A module can't run without one that isn't optional, so only a Bifrost that knows it starts
// the module. An optional one is left out of that: a Bifrost that doesn't know it still starts the
// module, which has to check each call the permission is for. optional is only ever true, and left
// out otherwise. hosts goes only on open-links, as the sites whose links open without asking.
export interface RequestedPermission {
  /** Which permission it is. */
  readonly id: PermissionId
  /** What the user reads when they decide. */
  readonly reason: string
  /** Lets a Bifrost that doesn't know the permission run the module without it. */
  readonly optional?: true
  /** For `open-links`, the sites whose links open without asking. */
  readonly hosts?: readonly string[]
}

// The models a manifest can suggest for its jobs, which are the ones --model takes (ModelChoice
// without its empty default).
export const models = ['opus', 'sonnet', 'haiku'] as const

/** Each capability a module can't do without, with the lowest revision it works with. */
export type Requires = Record<string, number>

/** What `bifrost-module.json` holds. */
export interface Manifest {
  /** How Bifrost knows the module, so a new one is a new module. */
  id: string
  /** What the user sees it called. */
  name: string
  /** `MAJOR.MINOR.PATCH`, which every release needs a new one of. */
  version: string
  /** The version of the contract between a module and Bifrost, which is 1. */
  framework: number
  /** The module's panels, one to eight. */
  panels: { id: string; title: string; icon?: IconName }[]
  /** What it asks the user to allow. */
  permissions?: RequestedPermission[]
  /** The model and the daily cap its jobs start with, which the user can change. */
  suggests?: { model?: (typeof models)[number]; dailyCap?: number }
  /** The capabilities it can't do without. */
  requires?: Requires
  /** The SHA-256 of `module.js`, which the build writes and nobody else does. */
  codeSha256?: string
}

// The lengths and sets ModuleManifest keeps. Lengths are whole ranges, both ends included, with
// ids counted in bytes, which is characters as an id is all ASCII, and texts in UTF-16 units.
export const manifestRules = Object.freeze({
  frameworks: { min: 1, max: 1 },
  idLength: { min: 2, max: 40 },
  nameLength: { min: 1, max: 40 },
  // From core.json, as the two counts below are (CallLimits.manifestPanels).
  panelCount: callLimits.manifestPanels,
  panelIDLength: { min: 1, max: 30 },
  reasonLength: { min: 1, max: 200 },
  permissionsMost: callLimits.manifestPermissions,
  // The daily caps a manifest can suggest, from jobs.json (CallLimits.dailyCapRange).
  dailyCaps: callLimits.dailyCapRange,
  // The most hosts open-links can name, from links.json (LinkHost.most).
  hostCount: { min: 1, max: openLinksTarget.most },
  hashLength: 64,
  // The revisions a requires entry can name, and the most entries it can have.
  requiresRevisions: { min: 1, max: 9999 },
  requiresMost: callLimits.manifestRequires,
  // The longest an unknown key's path gets in a refusal, and an unknown permission id.
  pathLength: 60,
  idShown: 40,
  topKeys: [
    'id',
    'name',
    'version',
    'framework',
    'codeSha256',
    'panels',
    'permissions',
    'suggests',
    'requires',
  ],
  panelKeys: ['id', 'title', 'icon'],
  permissionKeys: ['id', 'reason', 'hosts', 'optional'],
  suggestsKeys: ['model', 'dailyCap'],
  // The names Bifrost's own parts go by, which no module can take as its id or name.
  reserved: ['bifrost', 'heimdall'],
  // The side bar's own names (BuiltInNames.sideBar), which no module can take as its name, so
  // its panel button can't have a built-in button's tooltip. The last two are New session and
  // Resume all with the Space labels on.
  builtInNames: [
    'Overview',
    'New Overview',
    'Selected Item',
    'Watchlist',
    'Event log',
    'Usage HUD',
    'Service status',
    'Reviews',
    'Daily update',
    'Performance',
    'New session',
    'Resume all',
    'Layouts',
    'Settings',
    'Launch',
    'Reactivate all',
  ],
  // The quote marks a reason can't hold, as Bifrost shows it in quotes.
  quotes: ['\u{22}', '\u{AB}', '\u{BB}', '\u{201C}', '\u{201D}'],
  // Letters that draw as an empty space: the blank braille pattern and the Hangul fillers.
  blankLetters: ['\u{115F}', '\u{1160}', '\u{2800}', '\u{3164}', '\u{FFA0}'],
  // The hyphen the side bar puts between a button's name and what its dot says, as in "Daily
  // update - Not sent yet", and the dashes and minus signs that look like it.
  dashes: [
    '\u{2D}',
    '\u{2010}',
    '\u{2011}',
    '\u{2012}',
    '\u{2013}',
    '\u{2014}',
    '\u{2015}',
    '\u{2212}',
    '\u{FE58}',
    '\u{FE63}',
    '\u{FF0D}',
  ],
})

// Bifrost's refusal texts (ManifestRefusal.text), with {id} or {path} where it puts the author's
// id or key, and {name} where it puts the side bar name a module's name reads as.
export const manifestRefusals = Object.freeze({
  notJSON: "bifrost-module.json isn't valid JSON.",
  badID:
    'bifrost-module.json needs an id of 2 to 40 lower-case letters, digits and hyphens, ' +
    'starting with a letter.',
  badName: 'bifrost-module.json needs a name of 1 to 40 characters, with no hidden characters.',
  reservedName: "bifrost-module.json can't use the name of one of Bifrost's own panels: {name}",
  badPanels:
    'bifrost-module.json needs one to eight panels, each with its own id of 1 to 30 ' +
    'lower-case letters, digits and hyphens, and a title of 1 to 40 characters.',
  newerFramework: 'This module needs a newer version of Bifrost.',
  olderFramework: 'This module was built for an older version of Bifrost.',
  badPermissions:
    'bifrost-module.json needs up to 32 permissions, each declared once, with a known id, ' +
    'a reason of 1-200 characters, and optional only ever true. llm-jobs-auto needs llm-jobs ' +
    "too, and can't need it when llm-jobs is optional.",
  unknownPermission:
    "This module asks for a permission this version of Bifrost doesn't support: {id}",
  badSuggests:
    'bifrost-module.json suggests only supports opus, sonnet or haiku models, with a ' +
    'daily cap from 1-500.',
  badVersion: 'bifrost-module.json needs a version like 1.2.0.',
  badIcon: "bifrost-module.json gives a panel an icon Bifrost doesn't have.",
  badCodeHash: 'bifrost-module.json needs codeSha256 to be 64 lower-case hex characters.',
  badHosts:
    'bifrost-module.json can only list hosts on open-links, with 1 to 10 domain names ' +
    'such as example.com or *.example.com.',
  unknownKey: "bifrost-module.json has a key Bifrost doesn't know: {path}",
  badRequires:
    'Invalid requires in bifrost-module.json. Expected a non-empty object, e.g. {"slack": 1}.',
  tooManyRequires: 'requires supports up to 32 capabilities.',
  badRequiresName:
    '{path}: Invalid capability name. Use 2\u201340 lowercase letters, digits or hyphens, ' +
    'starting with a letter.',
  badRequiresRevision: '{path} must be an integer from 1 to 9999.',
})

/** Which rule a manifest broke, for a script to branch on. */
export type ManifestRefusal = keyof typeof manifestRefusals

/** A manifest Bifrost would refuse, with Bifrost's own words as its message. */
export class ManifestError extends Error {
  /** Which rule it broke. */
  readonly refusal: ManifestRefusal

  constructor(refusal: ManifestRefusal, shown = '') {
    super(manifestRefusals[refusal].replace(/\{\w+\}/, () => shown))
    this.name = 'ManifestError'
    this.refusal = refusal
  }
}

type Fields = Record<string, unknown>

const isObject = (value: unknown): value is Fields =>
  typeof value === 'object' && value !== null && !Array.isArray(value)

// A field the JSON itself has, never one from Object's prototype.
const field = (fields: Fields, key: string): unknown =>
  Object.hasOwn(fields, key) ? fields[key] : undefined

const within = (length: number, range: { min: number; max: number }) =>
  length >= range.min && length <= range.max

/**
 * Reads a module's `bifrost-module.json` from its folder and checks it as Bifrost would. It throws
 * a `ManifestError` for one Bifrost would refuse.
 */
// Bifrost reads any file name as bifrost-module.json, so its texts name that one.
export function readManifest(root: string, name: string = buildDefaults.manifest): Manifest {
  return parseManifest(readModuleFile(root, name))
}

// A manifest's bytes, taken as Bifrost would take them: strict UTF-8 that's JSON with no lone
// surrogate in it, and then checkManifest.
export function parseManifest(bytes: Uint8Array): Manifest {
  const parsed = parseModuleJSON(bytes)
  if (parsed === null) throw new ManifestError('notJSON')
  return checkManifest(parsed.value)
}

// A module file's JSON, or null when Bifrost would call it not JSON: not UTF-8, not JSON, a lone
// surrogate in it, or, when depth is given, nested deeper than that. A byte order mark at the
// start is skipped, as the decoder skips one.
export function parseModuleJSON(bytes: Uint8Array, depth?: number): { value: unknown } | null {
  const text = decode(bytes)
  if (text === null) return null
  if (depth !== undefined && !isWithinNesting(text, depth)) return null
  try {
    const value: unknown = JSON.parse(text)
    // A lone surrogate escape such as \ud800 parses here, but Bifrost's decoder refuses it.
    return isWellFormedJSON(value) ? { value } : null
  } catch {
    return null
  }
}

// The file's text, which has to be UTF-8, or null when it isn't.
function decode(bytes: Uint8Array): string | null {
  try {
    return new TextDecoder('utf-8', { fatal: true }).decode(bytes)
  } catch {
    return null
  }
}

// True when the brackets and braces outside strings never go deeper than depth, counted on the
// text as Bifrost counts the raw bytes (JSONNesting.isWithin), before anything parses it.
function isWithinNesting(text: string, depth: number): boolean {
  let level = 0
  let inString = false
  let afterBackslash = false
  for (const character of text) {
    if (inString) {
      if (afterBackslash) afterBackslash = false
      else if (character === '\\') afterBackslash = true
      else if (character === '"') inString = false
    } else if (character === '"') {
      inString = true
    } else if (character === '[' || character === '{') {
      level += 1
      if (level > depth) return false
    } else if (character === ']' || character === '}') {
      if (level === 0) return false
      level -= 1
    }
  }
  return true
}

// False when a key or a string anywhere in the value holds a lone surrogate. With the u flag a
// surrogate pair is one character, so only a lone one matches.
function isWellFormedJSON(value: unknown): boolean {
  const lone = /[\uD800-\uDFFF]/u
  if (typeof value === 'string') return !lone.test(value)
  if (typeof value !== 'object' || value === null) return true
  return Object.entries(value).every(([key, each]) => !lone.test(key) && isWellFormedJSON(each))
}

/**
 * Checks a manifest you've already parsed, and gives it back as it was. It throws a `ManifestError`
 * for one Bifrost would refuse.
 */
// The framework goes first, so a module built for another
// version hears that rather than something about a key whose shape has moved on.
export function checkManifest(value: unknown): Manifest {
  if (!isObject(value)) throw new ManifestError('notJSON')
  checkFramework(field(value, 'framework'))
  checkKeys(value)
  const id = field(value, 'id')
  if (typeof id !== 'string' || !isValidID(id) || isReserved(id)) throw new ManifestError('badID')
  const name = field(value, 'name')
  if (!isLabel(name) || isReserved(name)) throw new ManifestError('badName')
  const builtIn = builtInName(name)
  if (builtIn !== undefined) throw new ManifestError('reservedName', builtIn)
  checkPanels(field(value, 'panels'))
  if (Object.hasOwn(value, 'permissions')) checkPermissions(value.permissions)
  checkSuggests(value)
  if (Object.hasOwn(value, 'requires')) checkRequires(value.requires)
  const version = field(value, 'version')
  if (typeof version !== 'string' || parseVersion(version) === null) {
    throw new ManifestError('badVersion')
  }
  if (Object.hasOwn(value, 'codeSha256')) {
    const hash = value.codeSha256
    const length = manifestRules.hashLength
    if (typeof hash !== 'string' || hash.length !== length || !/^[0-9a-f]*$/.test(hash)) {
      throw new ManifestError('badCodeHash')
    }
  }
  return value as unknown as Manifest
}

// A missing framework, or one that isn't a whole number, comes from before frameworks were
// numbered, so it counts as older.
function checkFramework(value: unknown) {
  if (typeof value !== 'number' || !Number.isInteger(value)) {
    throw new ManifestError('olderFramework')
  }
  if (value > manifestRules.frameworks.max) throw new ManifestError('newerFramework')
  if (value < manifestRules.frameworks.min) throw new ManifestError('olderFramework')
}

// The top level, each panel, each permission and suggests hold only their own keys. A level whose
// value has the wrong shape is left for its own check to refuse, and so is a permission this SDK
// doesn't know, as its id says more about what's wrong than a key of its own would.
function checkKeys(fields: Fields) {
  refuseUnknownKey(fields, manifestRules.topKeys, '')
  const panels = field(fields, 'panels')
  if (Array.isArray(panels)) {
    panels.forEach((panel: unknown, index) => {
      if (isObject(panel)) refuseUnknownKey(panel, manifestRules.panelKeys, `panels[${index}].`)
    })
  }
  checkPermissionKeys(field(fields, 'permissions'))
  const suggests = field(fields, 'suggests')
  if (isObject(suggests)) refuseUnknownKey(suggests, manifestRules.suggestsKeys, 'suggests.')
}

function checkPermissionKeys(permissions: unknown) {
  if (!Array.isArray(permissions)) return
  permissions.forEach((entry: unknown, index) => {
    if (!isObject(entry) || isLaterPermission(entry)) return
    refuseUnknownKey(entry, manifestRules.permissionKeys, `permissions[${index}].`)
  })
}

// When a level has more than one unknown key, the first in code point order is named, as Swift
// sorts strings, so the refusal doesn't change from one read to the next. Only the author's key
// is made printable, and the whole path is cut at pathLength.
function refuseUnknownKey(fields: Fields, known: readonly string[], path: string) {
  const unknown = Object.keys(fields).filter(key => !known.includes(key))
  const first = unknown.sort(byCodePoint)[0]
  if (first === undefined) return
  const limit = manifestRules.pathLength
  throw new ManifestError('unknownKey', (path + printableKey(first, limit)).slice(0, limit))
}

export function byCodePoint(one: string, other: string): number {
  const left = Array.from(one, character => character.codePointAt(0) ?? 0)
  const right = Array.from(other, character => character.codePointAt(0) ?? 0)
  for (let index = 0; index < Math.min(left.length, right.length); index++) {
    const difference = (left[index] ?? 0) - (right[index] ?? 0)
    if (difference !== 0) return difference
  }
  return left.length - right.length
}

// An id Load would take: 2 to 40 lower-case ASCII letters, digits and hyphens, starting with a
// letter.
function isValidID(id: string): boolean {
  return within(id.length, manifestRules.idLength) && /^[a-z][a-z0-9-]*$/.test(id)
}

// A name or a panel title fits on one line with no hidden characters, isn't blank and has no
// character piled with combining marks.
function isLabel(value: unknown): value is string {
  return (
    typeof value === 'string' &&
    within(value.length, manifestRules.nameLength) &&
    isPlainText(value)
  )
}

// No hidden character (isUnsafeInText), not blank and no character piled with marks, which a
// name, a title and a reason all need.
function isPlainText(text: string): boolean {
  for (const character of text) {
    if (isHidden(character.codePointAt(0) ?? 0)) return false
  }
  return !isBlank(text) && !hasStackedMarks(text)
}

// White space and line breaks of any kind, a format character (Cf) such as a joiner or a bidi
// mark, anything Unicode says a font can skip, and the letters that look blank.
const drawsNothingPattern = /^[\p{White_Space}\p{Cf}\p{Default_Ignorable_Code_Point}]$/u

function drawsNothing(character: string): boolean {
  return drawsNothingPattern.test(character) || manifestRules.blankLetters.includes(character)
}

// A text that would show as empty, as every character in it draws as nothing.
function isBlank(text: string): boolean {
  return Array.from(text).every(drawsNothing)
}

// The text as it reads, with everything that draws as nothing taken out and in lower case.
function shown(text: string): string {
  return Array.from(text)
    .filter(character => !drawsNothing(character))
    .join('')
    .toLowerCase()
}

// True for Bifrost or Heimdall in any case once everything that draws as nothing is taken out,
// wherever it sits, so a space or a joiner can't make a name that reads as one of them pass.
function isReserved(text: string): boolean {
  return manifestRules.reserved.includes(shown(text))
}

// The side bar name the text reads as, matched as isReserved matches, as Bifrost writes it. A
// text that goes on from a side bar name with a space and then a dash reads as that button's dot
// tooltip, such as "Daily update - Not sent yet", so it counts as the name too, while
// "Settings-sync" has no space before its dash and is fine.
function builtInName(text: string): string | undefined {
  const name = shown(text)
  const characters = Array.from(text)
  const tooltipDashes = characters.flatMap((character, index) =>
    manifestRules.dashes.includes(character) && hasSpaceBefore(index, characters) ? [index] : [],
  )
  const before = (index: number) => shown(characters.slice(0, index).join(''))
  return manifestRules.builtInNames.find(each => {
    const start = shown(each)
    return name === start || tooltipDashes.some(index => before(index) === start)
  })
}

const whiteSpace = /^\p{White_Space}$/u

// True when what draws as nothing just before index holds something that draws as a space, a
// white space or a blank letter, so "Settings \u{200C}- sync" has one and "Settings\u{200C}-sync"
// doesn't.
function hasSpaceBefore(index: number, characters: readonly string[]): boolean {
  for (const character of characters.slice(0, index).reverse()) {
    if (!drawsNothing(character)) return false
    if (whiteSpace.test(character) || manifestRules.blankLetters.includes(character)) return true
  }
  return false
}

function checkPanels(value: unknown) {
  if (!Array.isArray(value) || !within(value.length, manifestRules.panelCount)) {
    throw new ManifestError('badPanels')
  }
  const found: string[] = []
  for (const panel of value as unknown[]) {
    const id = isObject(panel) ? field(panel, 'id') : undefined
    if (
      !isObject(panel) ||
      typeof id !== 'string' ||
      !within(id.length, manifestRules.panelIDLength) ||
      !/^[a-z0-9-]*$/.test(id) ||
      found.includes(id)
    ) {
      throw new ManifestError('badPanels')
    }
    if (!isLabel(field(panel, 'title'))) throw new ManifestError('badPanels')
    if (Object.hasOwn(panel, 'icon') && !icons.some(icon => icon === panel.icon)) {
      throw new ManifestError('badIcon')
    }
    found.push(id)
  }
}

// Gives back the permissions a manifest asks for as they were when Bifrost would take them, and
// throws a ManifestError with Bifrost's text when it wouldn't. The list holds each permission once
// at most and 32 in all, which goes before any entry, and optional is only ever true. An unknown
// id is named, made printable. Bifrost lets a module keep an optional one it doesn't know, for a
// later version that does, but this SDK knows every one it can ship, so here it's a mistake too.
// llm-jobs-auto can't come without llm-jobs, and a module that can't run without llm-jobs-auto
// can't run without llm-jobs either. Only open-links can name hosts.
export function checkPermissions(value: unknown): RequestedPermission[] {
  // checkManifest has been over the keys by now, but the harness comes straight here, and a
  // misspelt optional would otherwise quietly ask for a permission the module needs.
  checkPermissionKeys(value)
  if (!Array.isArray(value) || value.length > manifestRules.permissionsMost) {
    throw new ManifestError('badPermissions')
  }
  // Whether each one found so far is optional, by its id.
  const found = new Map<string, boolean>()
  for (const entry of value as unknown[]) {
    const id = isObject(entry) ? field(entry, 'id') : undefined
    if (!isObject(entry) || typeof id !== 'string') throw new ManifestError('badPermissions')
    const known = permissionIds.some(each => each === id)
    if (!known && !isPermissionID(id)) {
      throw new ManifestError('unknownPermission', printableID(id))
    }
    if (found.has(id) || !isReason(field(entry, 'reason')) || !isOptionalOrLeftOut(entry)) {
      throw new ManifestError('badPermissions')
    }
    if (!known) throw new ManifestError('unknownPermission', id)
    if (Object.hasOwn(entry, 'hosts')) checkHosts(entry.hosts, id)
    found.set(id, Object.hasOwn(entry, 'optional'))
  }
  const auto = found.get('llm-jobs-auto')
  const jobs = found.get('llm-jobs')
  if (auto !== undefined && (jobs === undefined || (jobs && !auto))) {
    throw new ManifestError('badPermissions')
  }
  return value as RequestedPermission[]
}

// The shape every permission's id has, whichever version of Bifrost brought it.
function isPermissionID(id: string): boolean {
  return /^[a-z0-9-]{1,40}$/.test(id)
}

// A well-formed request for a permission this SDK doesn't know, whose other keys it can't judge.
function isLaterPermission(entry: Fields): boolean {
  const id = field(entry, 'id')
  if (typeof id !== 'string' || !isPermissionID(id) || !isOptionalOrLeftOut(entry)) return false
  return !permissionIds.some(known => known === id)
}

function isOptionalOrLeftOut(entry: Fields): boolean {
  return !Object.hasOwn(entry, 'optional') || entry.optional === true
}

// The author's reason, 1 to 200 characters on one line, with nothing in it that could hide or pass
// for Bifrost's own words.
function isReason(value: unknown): boolean {
  return (
    typeof value === 'string' &&
    within(value.length, manifestRules.reasonLength) &&
    isPlainText(value) &&
    !Array.from(value).some(character => manifestRules.quotes.includes(character))
  )
}

// Given, hosts is 1 to 10 patterns that parseHost takes as written, each once, so the approval
// shows exactly what the module named.
function checkHosts(value: unknown, permission: string) {
  if (
    permission !== openLinksTarget.permission ||
    !Array.isArray(value) ||
    !within(value.length, manifestRules.hostCount)
  ) {
    throw new ManifestError('badHosts')
  }
  const found: string[] = []
  for (const host of value as unknown[]) {
    if (typeof host !== 'string' || parseHost(host) === null || found.includes(host)) {
      throw new ManifestError('badHosts')
    }
    found.push(host)
  }
}

// The hosts a module's links can go to (LinkHost.swift). A name is lower-case ASCII, as IDNA
// writes any other letter as an xn-- label, of 253 characters at most, with two labels or more of
// 1 to 63 letters, digits and hyphens that don't start or end with a hyphen. Its last label is
// letters only, so an IP address can't pass for one, and localhost and anything under .local,
// .localhost, .internal or .arpa are refused, as those reach the Mac or its network rather than
// the web. A shared suffix such as *.co.uk still passes, as the approval shows the pattern exactly
// as the module wrote it.
export const hostRules = Object.freeze({
  longest: 253,
  longestLabel: 63,
  wildcard: '*.',
  local: ['local', 'localhost', 'internal', 'arpa'],
})

// The pattern as open-links names it, a name or *. and a name, exactly as it's written, or null.
// A wildcard needs two labels or more after it, so *.com can't cover a whole top-level domain.
export function parseHost(text: string): string | null {
  if (text.length < 1 || text.length > hostRules.longest) return null
  const name = text.startsWith(hostRules.wildcard) ? text.slice(hostRules.wildcard.length) : text
  return isHostName(name) ? text : null
}

// The same rule with no wildcard, for the host of a link a module draws. Anything but ASCII fails
// the label check, so the length in UTF-16 units is its length in bytes.
export function isHostName(host: string): boolean {
  if (host.length < 1 || host.length > hostRules.longest) return false
  const labels = host.split('.')
  const last = labels.at(-1) ?? ''
  if (labels.length < 2 || !labels.every(isHostLabel) || !/^[a-z]+$/.test(last)) return false
  return !hostRules.local.includes(last)
}

function isHostLabel(label: string): boolean {
  return (
    label.length >= 1 &&
    label.length <= hostRules.longestLabel &&
    /^[a-z0-9-]+$/.test(label) &&
    !label.startsWith('-') &&
    !label.endsWith('-')
  )
}

// Either key can be left out. The model has to be one --model takes, and the cap a whole number
// Settings would take.
function checkSuggests(fields: Fields) {
  if (!Object.hasOwn(fields, 'suggests')) return
  const value = fields.suggests
  if (!isObject(value)) throw new ManifestError('badSuggests')
  if (Object.hasOwn(value, 'model') && !models.some(model => model === value.model)) {
    throw new ManifestError('badSuggests')
  }
  if (Object.hasOwn(value, 'dailyCap')) {
    const cap = value.dailyCap
    if (typeof cap !== 'number' || !Number.isInteger(cap)) throw new ManifestError('badSuggests')
    if (!within(cap, manifestRules.dailyCaps)) throw new ManifestError('badSuggests')
  }
}

/**
 * Checks only a manifest's `requires`, and gives it back as it was. It throws a `ManifestError` for
 * one Bifrost would refuse, and takes a capability this SDK doesn't know.
 */
// What it takes is an object with 1 to 32 entries, each a capability named in the
// id shape with a whole number from 1 to 9999. A name Bifrost doesn't know isn't wrong here, as a
// newer module can need a capability an older Bifrost has never heard of: whether this SDK knows
// it is a question for the compiler, and whether a host has it is the host's. The count goes
// first, as the Event log line names every unmet entry, so a huge requires can't make it huge.
// The first bad entry in code point order is named, with the author's key made printable, as
// Bifrost names it.
export function checkRequires(value: unknown): Requires {
  if (!isObject(value) || Object.keys(value).length === 0) throw new ManifestError('badRequires')
  if (Object.keys(value).length > manifestRules.requiresMost) {
    throw new ManifestError('tooManyRequires')
  }
  for (const name of Object.keys(value).sort(byCodePoint)) {
    if (!isValidID(name)) throw new ManifestError('badRequiresName', requiresPath(name))
    const revision = value[name]
    if (
      typeof revision !== 'number' ||
      !Number.isInteger(revision) ||
      !within(revision, manifestRules.requiresRevisions)
    ) {
      throw new ManifestError('badRequiresRevision', requiresPath(name))
    }
  }
  return value as Requires
}

// A requires entry's path as its refusal names it, cut at pathLength as an unknown key's is.
function requiresPath(name: string): string {
  const limit = manifestRules.pathLength
  return ('requires.' + printableKey(name, limit)).slice(0, limit)
}

// An id that didn't pass, or a capability a requires names, made safe to show: only a-z, 0-9, "-",
// "." and "_" are kept, anything else becomes "?", and it stops at idShown characters
// (printableID).
export function printableID(id: string): string {
  const shown = Array.from(id).slice(0, manifestRules.idShown)
  return shown.map(character => (/^[a-z0-9._-]$/.test(character) ? character : '?')).join('')
}

// An author's text made safe to show in a refusal: ASCII letters of either case, digits, "-", "."
// and "_" stay and anything else becomes "?", up to limit characters (printable).
export function printable(text: string, limit: number): string {
  const shown = Array.from(text).slice(0, limit)
  return shown.map(character => (/^[A-Za-z0-9._-]$/.test(character) ? character : '?')).join('')
}

// An author's JSON key as a refusal names it, with "" for an empty one (printableKey).
export function printableKey(key: string, limit: number): string {
  return key === '' ? '""' : printable(key, limit)
}
