// The one way a diagnostic reads, which the bifrost-module command, the build and later the dev
// command all use: the module compiler's diagnostics, and any other kind a command reports, such
// as a manifest the build refuses, as the text an author reads or as the versioned JSON an agent
// or CI reads. It only renders: severity.ts says what stops a build, and nothing here reads a file
// or prints a line.
//
// A diagnostic reads `<file>:<line>:<column> - <code>: <message>`, with any part it hasn't got left
// out, so `<file>:<line> - <code>: <message>`, `<file> - <code>: <message>` or `<code>: <message>`,
// with what the author can do about it indented underneath. A message never says where it is, as
// the place in front of it does, and the lines after the first of a multi-line message, as
// TypeScript's can be, go underneath it at their own indentation. Diagnostics come in the order of
// where they are, so the same findings always read the same, whatever order they were found in.
// The JSON is { schemaVersion: 1, diagnostics }, with each diagnostic in that order and every field
// it has kept as it is, so an agent can act on the fields without reading the text. Each one also
// has the text's message, its category, whether it blocks this build and the remedies the text
// shows, whichever kind it is. A change Eir would make, or has made, to a file reads as a unified
// diff.
import type { CatalogueCapability, ModuleDiagnostic } from './build/compiler/index.ts'
import { drawingRemedy, isDiagnosticCode, remedy, say } from './build/diagnostics.ts'
import { byCodePoint } from './build/manifest.ts'
import { networkApis } from './build/module-runtime.ts'
import type { Category } from './build/severity.ts'
import { blocks, categoryOf } from './build/severity.ts'
import { runtimeEntry } from './reference/runtime.ts'

// Any other kind of finding a command reports, as plain data: a manifest or sample data the build
// refuses, an error from the bundler or a refusal of the build's own. Every field it has goes into
// the JSON as it is, so it can carry whatever an agent would act on, such as a refusal's name.
export interface Finding {
  // A stable code, when it has one.
  readonly code?: string
  // From the module's folder, with / between folders, and line and column from 1, each left out
  // or null when the finding hasn't got it.
  readonly file?: string | null
  readonly line?: number | null
  readonly column?: number | null
  readonly message: string
  // What the author can do about it, a line each.
  readonly remedies?: readonly string[]
  readonly [field: string]: unknown
}

// What a command has to report: the compiler's diagnostics as a check gave them, and any findings
// of other kinds.
export interface Report {
  readonly diagnostics?: readonly ModuleDiagnostic[]
  readonly findings?: readonly Finding[]
}

export interface FormatOptions {
  // How each capability is named, from the catalogue the check used, such as Slack for slack. One
  // the list doesn't have goes by its name.
  readonly capabilities?: readonly Pick<CatalogueCapability, 'name' | 'title'>[]
}

export interface MachineOptions extends FormatOptions {
  // Whether the build was told to let BF-CAP-004 through, which decides if one blocks it. A fix
  // makes no build, so what it gives says what a plain one would do.
  readonly allowUnchecked?: boolean
}

// What every diagnostic in the JSON has, whichever kind it is.
export interface MachineFields {
  readonly message: string
  readonly category: Category
  // Whether it stops this build.
  readonly blocks: boolean
  // What to do about it, a line each as the text has them, left out when there's nothing to say.
  readonly remedies?: readonly string[]
  // What bifrost-module inspect takes to say more about it, on every diagnostic of the SDK's own.
  readonly reference?: string
}

// The JSON form, which goes up a version only when a reader of this one would misread it. A
// command can add fields of its own beside the diagnostics, such as what a build wrote.
export interface MachineReport {
  readonly schemaVersion: 1
  readonly diagnostics: readonly ((ModuleDiagnostic | Finding) & MachineFields)[]
  readonly [field: string]: unknown
}

// The line a build that a type error stopped starts with, naming the folder it left as it was.
export const typeCheckFailed = (folder: string): string => `Type check failed. ${folder} unchanged.`

// BF-INP-001's words in the type check, as the bundle's name what it can't take and these don't
// need to, as the place in front is the file. The first takes the place of one file's
// diagnostics, the second of everything a check found once it read a file outside the module's
// view, at that file.
export const cantShowTypeErrors = say('BF-INP-001', 'types', {})
export const typeDiagnosticsHidden = say('BF-INP-001', 'hidden', {})

// The line a build whose bundle was refused starts with, naming the folder it left as it was.
export const buildFailed = (folder: string): string => `Build failed. ${folder} unchanged.`

// The line a fix that wrote its change, but whose check after the write couldn't be shown, starts
// with, naming each file it wrote, as the diff does.
export const updatedUnverified = (files: readonly string[]): string =>
  `Updated ${listed(files)}, but couldn't verify the change. Review the diagnostics below.`

// Names in a sentence: one, two with "and", or more with commas and "and" before the last.
function listed(names: readonly string[]): string {
  if (names.length <= 2) return names.join(' and ')
  return `${names.slice(0, -1).join(', ')} and ${names[names.length - 1]}`
}

// The size of a built module.js.
export const moduleSize = (bytes: number): string => `module.js is ${bytes} bytes.`

// The size of module.js against the most Bifrost takes, which the build refuses with when it's over
// and analyze starts with whatever the size.
export const sizeAgainstLimit = (bytes: number): string => say('BF-LIM-001', 'codeBytes', { bytes })

// The heading over analyze's estimates.
export const estimatedBytesHeading = 'Estimated bytes by package'

// What analyze found, as an author reads it: the real size against the limit, then each package's
// estimate in the order it came, as name@version, right-aligned under the heading, with the bytes
// the source map gives no package last. That line is named with a dash until its words are
// approved.
export function formatAnalysis(analysis: {
  readonly bytes: number
  readonly packages: readonly {
    readonly package: string
    readonly version: string | null
    readonly estimatedBytes: number
  }[]
  readonly unattributed: { readonly estimatedBytes: number }
}): string {
  const rows = [
    ...analysis.packages.map(each => ({
      bytes: each.estimatedBytes,
      name: each.version === null ? each.package : `${each.package}@${each.version}`,
    })),
    { bytes: analysis.unattributed.estimatedBytes, name: '-' },
  ]
  const width = Math.max(...rows.map(row => String(row.bytes).length))
  return [
    sizeAgainstLimit(analysis.bytes),
    estimatedBytesHeading,
    ...rows.map(row => `  ${String(row.bytes).padStart(width)}  ${row.name}`),
  ].join('\n')
}

// The report as an author reads it, a diagnostic at a time, or an empty string when it's empty.
export function formatText(report: Report, options: FormatOptions = {}): string {
  // A place to read more is given once, under the first that has it.
  const given = new Set<string>()
  return ordered(report)
    .flatMap(entry => {
      const reference = referenceOf(entry.record)
      if (reference === undefined || given.has(reference)) return lines(entry, options)
      given.add(reference)
      return [...lines(entry, options), `${indent}See bifrost-module inspect ${reference}`]
    })
    .join('\n')
}

// The report as JSON, which is all a command in machine mode puts on stdout, with any fields the
// command adds between the version and the diagnostics.
export function formatJSON(
  report: Report,
  fields: Readonly<Record<string, unknown>> = {},
  options: MachineOptions = {},
): string {
  return JSON.stringify(machineReport(report, fields, options), null, 2)
}

export function machineReport(
  report: Report,
  fields: Readonly<Record<string, unknown>> = {},
  options: MachineOptions = {},
): MachineReport {
  const { schemaVersion: _, diagnostics: __, ...added } = fields
  const diagnostics = ordered(report).map(each => {
    const { message, remedies } = wordsOf(each, options)
    return {
      ...each.record,
      message,
      category: categoryOf(each.record),
      blocks: blocks(each.record, options.allowUnchecked === true),
      ...(remedies.length === 0 ? {} : { remedies }),
      ...referring(each.record),
    }
  })
  return { schemaVersion: 1, ...added, diagnostics }
}

const referring = (record: ModuleDiagnostic | Finding) => {
  const reference = referenceOf(record)
  return reference === undefined ? {} : { reference }
}

// What bifrost-module inspect takes to say more about a diagnostic: the call, the hook, the block,
// the icons or the runtime's API it's about, or its own code. An error of TypeScript's has one only
// when it's about the SDK's client, which the compiler gives.
export function referenceOf(record: ModuleDiagnostic | Finding): string | undefined {
  const { code } = record
  const about = record as Readonly<Record<string, unknown>>
  if (code === undefined || !isDiagnosticCode(code)) {
    return typeof about.reference === 'string' ? about.reference : undefined
  }
  // useCall makes whichever call it's handed, so the call's card is the one with something to say.
  const hook = about.hook === 'useCall' ? undefined : about.hook
  const named =
    code === 'BF-CAP-001'
      ? (about.call ?? about.block ?? (about.icon === undefined ? undefined : 'IconName'))
      : code === 'BF-CAP-006'
        ? runtimeEntry(String(about.api))
        : code === 'BF-CAP-007'
          ? (hook ?? about.block ?? about.call)
          : undefined
  return typeof named === 'string' ? named : code
}

// How many of a report stop a build and how many are warnings.
export function stopping(report: Report): { readonly problems: number; readonly warnings: number } {
  const records = ordered(report).map(({ record }) => record)
  return {
    problems: records.filter(each => blocks(each, false)).length,
    warnings: records.filter(each => categoryOf(each) === 'warning').length,
  }
}

// The one to fix first of what stops a build, as a report of its own, with its message. One about
// the whole module or a whole file, such as a setting, goes before one at a line, as it can be why
// the others are there.
export function firstToFix(
  report: Report,
  options: FormatOptions = {},
):
  | {
      readonly record: ModuleDiagnostic | Finding
      readonly message: string
      readonly report: Report
    }
  | undefined {
  const stops = ordered(report).filter(({ record }) => blocks(record, false))
  const first = stops.find(({ line }) => line === null) ?? stops[0]
  if (first === undefined) return undefined
  return { record: first.record, message: wordsOf(first, options).message, report: alone(first) }
}

// The first warning, as a report of its own.
export function firstWarning(report: Report): Report | undefined {
  const first = ordered(report).find(({ record }) => categoryOf(record) === 'warning')
  return first === undefined ? undefined : alone(first)
}

const alone = ({ source }: Entry): Report =>
  'diagnostic' in source ? { diagnostics: [source.diagnostic] } : { findings: [source.finding] }

// A diagnostic or a finding, as the report said which it is, with its place and code.
interface Entry {
  readonly source: { readonly diagnostic: ModuleDiagnostic } | { readonly finding: Finding }
  readonly record: ModuleDiagnostic | Finding
  readonly file: string | null
  readonly line: number | null
  readonly column: number | null
  readonly code: string | null
}

function entry(source: Entry['source']): Entry {
  const record = 'diagnostic' in source ? source.diagnostic : source.finding
  return {
    source,
    record,
    file: record.file ?? null,
    line: record.line ?? null,
    column: record.column ?? null,
    code: record.code ?? null,
  }
}

function ordered(report: Report): Entry[] {
  return [
    ...(report.diagnostics ?? []).map(diagnostic => entry({ diagnostic })),
    ...(report.findings ?? []).map(finding => entry({ finding })),
  ].sort(byPlace)
}

// By file, line, column and code, with what a diagnostic hasn't got ahead of what it has, so one
// about the whole module or a whole file comes before one at a line in it, and then by everything
// else it holds, so two at the same place still always come in the same order.
function byPlace(one: Entry, other: Entry): number {
  return (
    compare(one.file, other.file, byCodePoint) ||
    compare(one.line, other.line, (a, b) => a - b) ||
    compare(one.column, other.column, (a, b) => a - b) ||
    compare(one.code, other.code, byCodePoint) ||
    byCodePoint(canonical(one.record), canonical(other.record))
  )
}

function compare<T>(one: T | null, other: T | null, by: (a: T, b: T) => number): number {
  if (one === null || other === null) return (one === null ? 0 : 1) - (other === null ? 0 : 1)
  return by(one, other)
}

// JSON with every object's keys sorted, so a record's fields compare the same in any order.
function canonical(value: unknown): string {
  if (Array.isArray(value)) return `[${value.map(canonical).join(',')}]`
  if (value !== null && typeof value === 'object') {
    const fields = Object.entries(value).filter(([, each]) => each !== undefined)
    const sorted = fields.sort(([a], [b]) => byCodePoint(a, b))
    return `{${sorted.map(([key, each]) => `${JSON.stringify(key)}:${canonical(each)}`).join(',')}}`
  }
  return JSON.stringify(value) ?? 'null'
}

// The place, the code and the message's first line on one line, then the rest of the message and
// what goes under it, each indented.
function lines(each: Entry, options: FormatOptions): string[] {
  const { message, details = [], remedies } = wordsOf(each, options)
  // A message can end in blank lines or carry spaces at the ends of its lines, as Rolldown's code
  // frames do, which would only read as stray indented lines, so they're left off, and a blank line
  // inside one stays blank.
  const [first = '', ...rest] = message
    .trimEnd()
    .split('\n')
    .map(line => line.trimEnd())
  const what = each.code === null ? first : `${each.code}: ${first}`
  const place = placeOf(each)
  return [
    place === '' ? what : `${place} - ${what}`,
    ...rest.map(line => (line === '' || line.startsWith(indent) ? line : `${indent}${line}`)),
    ...[...details, ...remedies].map(line => `${indent}${line}`),
  ]
}

const indent = '  '

// The file, then its line and then its column, as far as the diagnostic has them.
function placeOf({ file, line, column }: Entry): string {
  if (file === null) return ''
  if (line === null) return file
  return column === null ? `${file}:${line}` : `${file}:${line}:${column}`
}

// What a diagnostic says, in the text and the JSON alike: its message, what more there is to know
// about it, which the JSON has as fields, and what to do about it.
interface Words {
  readonly message: string
  readonly details?: readonly string[]
  readonly remedies: readonly string[]
}

// The words for a diagnostic or a finding, never without a message, as the bundler or a tool's
// error could come with an empty one.
function wordsOf({ source }: Entry, options: FormatOptions): Words {
  const words =
    'diagnostic' in source
      ? render(source.diagnostic, options)
      : { message: source.finding.message, remedies: source.finding.remedies ?? [] }
  return words.message.trim() === '' ? { ...words, message: 'No details were given.' } : words
}

// The words for one of the compiler's diagnostics.
function render(record: ModuleDiagnostic, options: FormatOptions): Words {
  switch (record.code) {
    case 'BF-CAP-001': {
      const { introduced, minimum } = record
      const operation = record.operation === undefined ? drawnName(record) : record.operation
      const revisions = { title: titleOf(record.capability, options), introduced, minimum }
      const message =
        operation === undefined
          ? say(record.code, 'unnamed', revisions)
          : say(record.code, 'unguarded', { operation, ...revisions })
      return { message, remedies: guardRemedy(record) }
    }
    case 'BF-CAP-002':
      return { message: record.message, remedies: [] }
    case 'BF-CAP-003':
      return {
        message: say(record.code, 'setting', { setting: record.setting }),
        remedies: [remedy(record.code, 'set', { setting: record.setting, file: record.file })],
      }
    case 'BF-CAP-004':
      return {
        message: say(record.code, 'skipped', {}),
        remedies: uncheckedRemedy(record),
      }
    case 'BF-CAP-005':
      return { message: record.message, ...extraWords(record) }
    case 'BF-CAP-006':
      return {
        message: record.message,
        details: unavailableDetails(record),
        remedies: networkApis.includes(record.api) ? [remedy('BF-CAP-006', 'network', {})] : [],
      }
    // The message says who asks for what, and whether to ask for it is the author's to decide.
    case 'BF-CAP-007':
    // And whether a package sets a global is the author's to know.
    case 'BF-CAP-009':
      return { message: record.message, remedies: [] }
    case 'BF-CAP-008':
      return { message: record.message, remedies: [remedy(record.code, 'blocks', {})] }
    default:
      return typescriptWords(record)
  }
}

// TypeScript's own words. Only its diagnostics are taken, so a code of ours the switch above
// doesn't name won't compile, rather than leave out the remedy diagnostics.ts has for it.
const typescriptWords = ({ message }: Typed): Words => ({ message, remedies: [] })

function titleOf(capability: string, options: FormatOptions): string {
  return options.capabilities?.find(({ name }) => name === capability)?.title ?? capability
}

type Unguarded = Extract<ModuleDiagnostic, { code: 'BF-CAP-001' }>
type Unchecked = Extract<ModuleDiagnostic, { code: 'BF-CAP-004' }>
type Extra = Extract<ModuleDiagnostic, { code: 'BF-CAP-005' }>
type Unavailable = Extract<ModuleDiagnostic, { code: 'BF-CAP-006' }>
type Typed = Extract<ModuleDiagnostic, { code: `TS${number}` }>

// How to guard a call so the check can see it. TypeScript only narrows a call through a constant of
// its own, so a test of anything else, such as the host's revision or a boolean, leaves the call
// as it was, however safe it is. It names the call on bifrost, whatever the module reached it by.
// A ! or a cast has to go too, as one on the constant would hide the same thing, and so does a
// directive, which would have nothing left to hide.
function guardRemedy(record: Unguarded): string[] {
  const { code, asserted, suppressedBy } = record
  return [
    record.call === undefined ? drawnRemedy(record) : remedy(code, 'guard', { call: record.call }),
    ...(asserted === 'non-null' ? [remedy(code, 'nonNull', {})] : []),
    ...(asserted === 'cast' ? [remedy(code, 'cast', {})] : []),
    ...(suppressedBy === undefined ? [] : [remedy(code, 'directive', { directive: suppressedBy })]),
  ]
}

type Drawn = Exclude<Unguarded, { readonly call: string }>

// What something a module draws with is called in a sentence, when the types could say what it is.
function drawnName({ block, prop, choice, icon, panel }: Drawn): string | undefined {
  if (panel !== undefined) return `The ${panel} panel's ${icon} icon`
  if (icon !== undefined) return `The ${icon} icon`
  if (block === undefined || prop === undefined) return block
  return choice === undefined ? `${block}'s ${prop}` : `${block}'s ${choice} ${prop}`
}

function drawnRemedy({ block, prop, choice, icon, panel, held }: Drawn): string {
  if (panel !== undefined) return drawingRemedy('panel')
  if (block === undefined) return drawingRemedy(icon === undefined ? 'something' : 'icon')
  if (prop === undefined) return drawingRemedy('block', { block })
  if (choice === undefined && icon === undefined) return drawingRemedy('prop', { block, prop })
  return drawingRemedy(held === true ? 'held' : 'value', { block, prop })
}

// How to have the file checked, for the reason the check skipped it.
function uncheckedRemedy({ code, reason, project, tsconfig }: Unchecked): string[] {
  if (reason === 'ts-nocheck') return [remedy(code, 'noCheck', {})]
  if (reason === 'checkJs') return [remedy(code, 'checkJs', {})]
  return project === undefined ? [] : [remedy(code, 'project', { project, tsconfig })]
}

// The most APIs a BF-CAP-005 lists by name before it says how many more there are.
const namesShown = 10

// What BF-CAP-005 gives beyond its message: the APIs the declarations add, or for a tsconfig that
// doesn't extend the module config, the extends to set and its own settings to take out.
function extraWords(record: Extra): Omit<Words, 'message'> {
  const { code, names = [], extends: config, remove = [] } = record
  const details: string[] = []
  const remedies: string[] = []
  if (names.length > 0) {
    const more = names.length > namesShown ? ` and ${names.length - namesShown} more` : ''
    details.push(`APIs: ${names.slice(0, namesShown).join(', ')}${more}.`)
  }
  if (config !== undefined) remedies.push(remedy(code, 'extends', { config }))
  if (remove.length > 0) remedies.push(remedy(code, 'remove', { settings: remove.join(', ') }))
  return { details, remedies }
}

// What BF-CAP-006 gives beyond its message: where the declaration the use reached is and what
// brought it in, and the directive that hides TypeScript's error, when there's one.
function unavailableDetails({ declaration, suppressedBy }: Unavailable): string[] {
  const details: string[] = []
  if (declaration !== undefined) {
    details.push(`Declared at ${declaration.file}:${declaration.line}.`)
    if (declaration.dependency !== undefined) {
      details.push(`Types added by ${declaration.dependency}.`)
    } else if (declaration.setting === 'extends') {
      details.push("tsconfig.json doesn't extend the SDK's module configuration.")
    } else if (declaration.setting !== undefined) {
      details.push(`Types added by "${declaration.setting}" in tsconfig.json.`)
    }
  }
  if (suppressedBy !== undefined) {
    details.push(`// @${suppressedBy} suppresses TypeScript errors. Runtime checks still apply.`)
  }
  return details
}

// What bifrost-module fix did, as Eir gives it, for the format to read.
export interface FixReport {
  readonly outcome: string
  readonly refusal?: unknown
  // What Eir says of a refusal.
  readonly message?: string
  readonly changes?: readonly {
    readonly file: string
    readonly before: string
    readonly after: string
  }[]
  readonly diagnostics: readonly ModuleDiagnostic[]
  // The files outside the module's view the check read, in place of what it found there.
  readonly findings?: readonly Finding[]
  // false for an apply that wrote its change but whose check after the write couldn't be shown.
  readonly verified?: boolean
  readonly [detail: string]: unknown
}

// What a fix that's already in place says, by what gives the module that revision already: its own
// requires, a permission it needs, or the baseline. It's undefined for any other fix.
export function alreadyInPlace(
  report: { readonly outcome: string; readonly [detail: string]: unknown },
  options: FormatOptions = {},
): string | undefined {
  const { outcome, reason, capability, minimum, source, permission } = report
  if (outcome !== 'unchanged' || reason !== 'guaranteed') return undefined
  const has = `${titleOf(String(capability), options)} ${minimum}`
  if (source === 'requires') return `This module already requires ${has}.`
  if (source === 'permission') return `${permission} already guarantees ${has}.`
  return `Every Bifrost that runs modules has ${has}.`
}

// The line a fix that wrote its change starts with when the check afterwards found something other
// than the preview did, as a file saved in between can make it.
export const updatedDifferently = (files: readonly string[]): string =>
  `Updated ${listed(files)}, but the check afterwards didn't match the preview. ` +
  'Run pnpm exec bifrost-module build to check the module again.'

// What fix says for itself, in the text and in the JSON's message alike: why it refused, that it
// wrote its change but fell short of checking it, or that the fix is already in place. It's
// undefined when the diff and the diagnostics say it all.
export function fixMessage(report: FixReport, options: FormatOptions = {}): string | undefined {
  if (report.outcome === 'refused') return report.message
  const written = (report.changes ?? []).map(change => change.file)
  if (report.outcome === 'applied' && written.length > 0) {
    if (report.verified === false) return updatedUnverified(written)
    if (report.previewed === false) return updatedDifferently(written)
  }
  return alreadyInPlace(report, options)
}

// The refusals the diagnostics that come with them explain: the preview's BF-CAP-002 for a
// revision this SDK can't meet, and the diagnostic a change didn't clear.
const explained = new Set(['unsupported', 'unresolved'])

// What a fix reads as for an author: each change as a diff, for stdout, and for stderr the
// diagnostics that go with it, the preview's for a plan and the fresh check's after an apply. What
// fix says for itself comes first on stderr, or on stdout, where the diff would have been, when the
// fix is already in place. A refusal has its diagnostics only when they're why it was refused, as a
// stale plan or a file that changed while fix ran has nothing to do with what the check finds. A
// file outside the module's view that the check read always shows, as nothing else of it can.
export function formatFix(
  report: FixReport,
  options: FormatOptions = {},
): { readonly out: string; readonly err: string } {
  const diffs = (report.changes ?? []).map(formatDiff).filter(diff => diff !== '')
  const explains = report.outcome !== 'refused' || explained.has(String(report.refusal))
  const diagnostics = explains ? report.diagnostics : []
  const shown = formatText({ diagnostics, findings: report.findings ?? [] }, options)
  const message = fixMessage(report, options)
  const settled = report.outcome === 'unchanged'
  const lines = (parts: readonly (string | undefined)[]) => parts.filter(Boolean).join('\n')
  return {
    out: lines([settled ? message : undefined, ...diffs]),
    err: lines([settled ? undefined : message, shown]),
  }
}

// A change to a file as a unified diff, with three lines of context around each run of changed
// lines and the file's name from the module's folder on the --- and +++ lines, or an empty string
// when nothing changed. Lines are matched by their longest common run, so a line that moved reads
// as one taken out and one put in, as diff has it.
export function formatDiff(change: {
  readonly file: string
  readonly before: string
  readonly after: string
}): string {
  if (change.before === change.after) return ''
  const before = linesOf(change.before)
  const after = linesOf(change.after)
  const steps = diffSteps(before, after)
  const hunks: string[] = []
  let index = 0
  while (index < steps.length) {
    const first = steps.findIndex((step, at) => at >= index && step.kind !== ' ')
    if (first === -1) break
    let last = first
    for (let at = first; at < steps.length && at - last <= context * 2; at += 1) {
      if (steps[at]?.kind !== ' ') last = at
    }
    const start = Math.max(0, first - context)
    const end = Math.min(steps.length, last + context + 1)
    const run = steps.slice(start, end)
    const from = steps.slice(0, start).filter(step => step.kind !== '+').length
    const to = steps.slice(0, start).filter(step => step.kind !== '-').length
    const old = run.filter(step => step.kind !== '+').length
    const new_ = run.filter(step => step.kind !== '-').length
    hunks.push(
      `@@ -${old === 0 ? from : from + 1},${old} +${new_ === 0 ? to : to + 1},${new_} @@`,
      ...run.map(step => `${step.kind}${step.line}`),
    )
    index = end
  }
  return [`--- ${change.file}`, `+++ ${change.file}`, ...hunks].join('\n')
}

const context = 3

// A text's lines, less the empty one after a final line break.
function linesOf(text: string): string[] {
  const lines = text.split('\n')
  if (lines[lines.length - 1] === '') lines.pop()
  return lines
}

interface Step {
  readonly kind: ' ' | '-' | '+'
  readonly line: string
}

// The lines of both texts in order, each kept, taken out or put in, from the table of their
// longest common runs.
function diffSteps(before: readonly string[], after: readonly string[]): Step[] {
  // Past a few million cells the table costs more than it's worth, so a file that size reads as
  // taken out and put in whole.
  if ((before.length + 1) * (after.length + 1) > 4_000_000) {
    return [
      ...before.map(line => ({ kind: '-', line }) as const),
      ...after.map(line => ({ kind: '+', line }) as const),
    ]
  }
  const width = after.length + 1
  const common = new Uint32Array((before.length + 1) * width)
  for (let one = before.length - 1; one >= 0; one -= 1) {
    for (let other = after.length - 1; other >= 0; other -= 1) {
      common[one * width + other] =
        before[one] === after[other]
          ? (common[(one + 1) * width + other + 1] ?? 0) + 1
          : Math.max(common[(one + 1) * width + other] ?? 0, common[one * width + other + 1] ?? 0)
    }
  }
  const steps: Step[] = []
  let one = 0
  let other = 0
  while (one < before.length || other < after.length) {
    const line = before[one]
    if (one < before.length && other < after.length && line === after[other]) {
      steps.push({ kind: ' ', line: line ?? '' })
      one += 1
      other += 1
    } else if (
      other >= after.length ||
      (one < before.length &&
        (common[(one + 1) * width + other] ?? 0) >= (common[one * width + other + 1] ?? 0))
    ) {
      steps.push({ kind: '-', line: line ?? '' })
      one += 1
    } else {
      steps.push({ kind: '+', line: after[other] ?? '' })
      other += 1
    }
  }
  return steps
}
