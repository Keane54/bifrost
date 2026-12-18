// Writes the four tables docs/behaviour/modules.md shows from the specs and the release table,
// each between its markers: the Calls table, the codes Heimdall can refuse a call with, the caps
// calls have and the releases with the module host. Everything outside the markers is the doc's
// own and comes back exactly as it was, so its text can change by hand while the tables only
// change with the specs and releases.json. What only the docs need comes from the specs' table
// and caps keys, which the wire lock doesn't read, so rewording one of those never needs a new
// revision, and when something came is the lock's, which the generator keeps.
import type { Introduced, Lock } from './lock.ts'
import type { CallModel, CapabilityModel } from './model.ts'
import { capabilityModel, isOptional } from './model.ts'
import type { Releases } from './releases.ts'
import type { CapRow, DocText, Limit, Refusal, Spec, Specs } from './spec.ts'

export const docsPath = 'docs/behaviour/modules.md'

export type TableName = 'calls' | 'refusals' | 'call-caps' | 'releases'

const names: readonly TableName[] = ['calls', 'refusals', 'call-caps', 'releases']

// Each table's lines, from its header down, by the name its markers carry.
export type DocsTables = Record<TableName, string[]>

// The lines that open and close a table, each on a line of its own.
export const openMarker = (name: TableName) => `<!-- generated:${name} -->`
export const closeMarker = (name: TableName) => `<!-- /generated:${name} -->`

// lock is the one the generator writes for the specs, whose history says when each thing came,
// and releases the release table.
export function docsTables(specs: Specs, lock: Lock, releases: Releases): DocsTables {
  const models = specs.specs.map(spec => capabilityModel(spec, specs.core))
  const history = (spec: Spec) => lock.capabilities[spec.capability].introduced
  return {
    calls: [
      '| Call | Needs | Args (only these keys) | Answer |',
      '| --- | --- | --- | --- |',
      ...models.flatMap(model =>
        model.calls.map(call => callRow(model, call, history(model.spec))),
      ),
    ],
    refusals: ['| Code | Message |', '| --- | --- |', ...refusalRows(specs, lock)],
    'call-caps': [
      '| Cap | Value |',
      '| --- | --- |',
      ...capRows(specs.core.caps ?? [], new Map(Object.entries(specs.core.limits))),
      ...models.flatMap(model =>
        capRows(model.spec.caps ?? [], model.limits, model.spec, history(model.spec)),
      ),
    ],
    releases: releaseRows(releases, lock),
  }
}

// The release table: a column for the core and for each capability the lock has, in its order,
// then a row for each framework's baseline and one for each release, oldest first, with a dash
// where a row doesn't have that capability.
function releaseRows(releases: Releases, lock: Lock): string[] {
  const capabilities = Object.keys(lock.capabilities)
  const cell = (revisions: Record<string, number>, name: string) =>
    Object.hasOwn(revisions, name) ? String(revisions[name]) : '-'
  return [
    row('Bifrost', 'core', ...capabilities),
    row(...['---', '---', ...capabilities.map(() => '---')]),
    ...Object.entries(releases.baselines).map(([framework, revisions]) =>
      row(
        `Framework ${framework} baseline`,
        '-',
        ...capabilities.map(name => cell(revisions, name)),
      ),
    ),
    ...releases.releases.map(release =>
      row(
        release.bifrost,
        String(release.core),
        ...capabilities.map(name => cell(release.capabilities, name)),
      ),
    ),
  ]
}

// The doc with each table put between its markers, with a blank line either side so every
// Markdown reader ends the table before the closing marker. A marker that's missing or there
// twice is a problem, and so is another table's marker between a pair, nested or crossing it, as
// filling that table would take the marker out and leave the next table nowhere to go, which
// would write a damaged doc over any hand edits. Anything outside ASCII in a table is a problem
// too, which can only come from a refusal's message, as the checker holds the docs keys to ASCII,
// and its line is the table's opening marker in the doc as it is on disk, as the row itself isn't
// there yet.
export function filledDocs(
  text: string,
  specs: Specs,
  lock: Lock,
  releases: Releases,
): { text: string } | { problem: string; line?: number } {
  const tables = docsTables(specs, lock, releases)
  const onDisk = text.split('\n')
  const markerLines = new Set(names.flatMap(name => [openMarker(name), closeMarker(name)]))
  for (const name of names) {
    const open = onDisk.flatMap((line, place) => (line === openMarker(name) ? [place] : []))
    const close = onDisk.flatMap((line, place) => (line === closeMarker(name) ? [place] : []))
    if (open.length !== 1 || close.length !== 1 || close[0] < open[0]) {
      return {
        problem:
          `needs one line "${openMarker(name)}" and one ` +
          `"${closeMarker(name)}" after it, for the table the generator writes there`,
      }
    }
    const stray = onDisk.findIndex(
      (line, place) => place > open[0] && place < close[0] && markerLines.has(line),
    )
    if (stray !== -1) {
      return {
        problem:
          `"${onDisk[stray]}" is between the ${name} table's markers, so ` +
          'filling that table would take it out: give each table its own pair, outside the others',
        line: stray + 1,
      }
    }
    const outside = tables[name].find(line => /[\x80-\uffff]/.test(line))
    if (outside !== undefined) {
      return {
        problem:
          `the ${name} table after this marker would get a row holding a ` +
          `character outside ASCII, which the spec's text needs to say in plain ASCII: ` +
          escaped(outside),
        line: open[0] + 1,
      }
    }
  }
  // The tables hold no marker line, as each of their lines starts with a |, so every table goes
  // between the markers the doc on disk has.
  let lines = onDisk
  for (const name of names) {
    const open = lines.indexOf(openMarker(name))
    const close = lines.indexOf(closeMarker(name))
    lines = [...lines.slice(0, open + 1), '', ...tables[name], '', ...lines.slice(close)]
  }
  return { text: lines.join('\n') }
}

const row = (...cells: string[]) => `| ${cells.join(' | ')} |`

// A row as an error shows it, with anything outside ASCII as a \u escape, so a hidden character
// shows too.
const escaped = (line: string) =>
  line.replace(/[\x80-\uffff]/g, char => `\\u${char.charCodeAt(0).toString(16).padStart(4, '0')}`)

const joined = (text: DocText) => (typeof text === 'string' ? text : text.join(' '))

// What a cell ends with for something that came after its capability's first revision.
const since = (spec: Spec | undefined, revision: number | undefined) =>
  spec === undefined || revision === undefined || revision < 2
    ? ''
    : ` (since ${spec.capability} ${revision})`

// A call's row: its name, the permission it needs, its args unless the spec gives the cell, and
// the spec's Answer cell, which says when the call came if it came after revision 1.
function callRow(model: CapabilityModel, call: CallModel, history: Introduced): string {
  const raw = model.spec.calls[call.wire]
  const came = history.calls[call.wire]
  const args =
    raw.table.args === undefined
      ? argsCell(model.spec, call, came, history)
      : joined(raw.table.args)
  return row(
    `\`${call.wire}\``,
    needsCell(model, call),
    args,
    `${joined(raw.table.answer)}${since(model.spec, came)}`,
  )
}

// The permission in backticks, or nothing, and for a call that reads one of the user's chosen
// targets, that it has to be one of them.
function needsCell(model: CapabilityModel, call: CallModel): string {
  if (call.permission === null) return 'nothing'
  const target = call.args.find(arg => arg.target !== undefined)?.target
  const kind = target === undefined ? undefined : model.spec.permissions[target]?.target?.kind
  if (kind === undefined) return `\`${call.permission}\``
  return `\`${call.permission}\`, the ${kind === 'channels' ? 'channel' : 'host'} chosen`
}

// Each arg in the order the wire has them, saying which can be left out, and when an arg came if
// that was after its call did.
function argsCell(spec: Spec, call: CallModel, added: number, history: Introduced): string {
  if (call.args.length === 0) return 'none'
  return call.args
    .map(arg => {
      const came = history.args[call.wire]?.[arg.name] ?? added
      const later = came > added ? since(spec, came) : ''
      return `${isOptional(arg) ? 'optional ' : ''}\`${arg.name}\`${later}`
    })
    .join(', ')
}

// A row for each code in refusalOrder, then any it leaves out in the order core.json and the specs
// define them. A refusal's table text stands in for its message where it has one.
function refusalRows(specs: Specs, lock: Lock): string[] {
  const defined = new Map<string, { refusal: Refusal; spec?: Spec }>(
    Object.entries(specs.core.refusals).map(([code, refusal]) => [code, { refusal }]),
  )
  for (const spec of specs.specs) {
    for (const [code, refusal] of Object.entries(spec.refusals)) {
      defined.set(code, { refusal, spec })
    }
  }
  const order = specs.core.refusalOrder.filter(code => defined.has(code))
  const rest = [...defined.keys()].filter(code => !order.includes(code))
  return [...order, ...rest].map(code => {
    const { refusal, spec } = defined.get(code) as { refusal: Refusal; spec?: Spec }
    const text = refusal.table === undefined ? refusal.message : joined(refusal.table)
    const came =
      spec === undefined ? undefined : lock.capabilities[spec.capability].introduced.refusals[code]
    return row(`\`${code}\``, `${text}${since(spec, came)}`)
  })
}

// The caps rows with each {limitName} filled in. A row whose every limit is the spec's own and
// came after revision 1 says when the first of them did, as the cap wasn't there before, inside
// the brackets a value already ends with, so a row never ends in two. A limit of core.json's has
// no revision of the capability's, so a row naming one was there from the start.
function capRows(
  rows: CapRow[],
  limits: Map<string, Limit>,
  spec?: Spec,
  history?: Introduced,
): string[] {
  return rows.map(([cap, value]) => {
    const text = joined(value)
    const named = [...text.matchAll(/\{([^{}]*)\}/g)].map(([, name]) => name)
    const filled = text.replace(/\{([^{}]*)\}/g, (_, name: string) =>
      limitText(limits.get(name) as Limit),
    )
    const added = named.map(name =>
      spec !== undefined && Object.hasOwn(spec.limits, name) ? history?.limits[name] : undefined,
    )
    const later = added.every(revision => revision !== undefined && revision > 1)
    const first = added.length > 0 && later ? Math.min(...(added as number[])) : undefined
    const note = since(spec, first)
    if (note !== '' && filled.endsWith(')')) {
      return row(cap, `${filled.slice(0, -1)}, ${note.slice(' ('.length, -1)})`)
    }
    return row(cap, `${filled}${note}`)
  })
}

// A limit's value as the docs write it: seconds as "6 s" under a minute and "10 min" at whole
// minutes, a size in bytes as KiB or MiB when it's whole, a number with commas from 1,000, and a
// range as "1 to 500".
export function limitText(limit: Limit): string {
  if ('seconds' in limit) {
    const { seconds } = limit
    if (seconds < 60 || seconds % 60 !== 0) return `${commas(seconds)} s`
    return `${commas(seconds / 60)} min`
  }
  const each = (number: number) => (limit.unit === 'bytes' ? size(number) : commas(number))
  if ('range' in limit) return `${each(limit.range[0])} to ${each(limit.range[1])}`
  return each(limit.value)
}

const commas = (number: number) => String(number).replace(/\B(?=(\d{3})+(?!\d))/g, ',')

export function size(bytes: number): string {
  const kib = 1024
  const mib = kib * kib
  if (bytes >= mib && bytes % mib === 0) return `${commas(bytes / mib)} MiB`
  if (bytes >= kib && bytes % kib === 0) return `${commas(bytes / kib)} KiB`
  return `${commas(bytes)} bytes`
}
