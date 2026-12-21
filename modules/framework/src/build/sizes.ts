// How many of module.js's bytes each source accounts for, through the bundle's hidden source map,
// for bifrost-module analyze. It's an estimate, not a measurement: the map credits each stretch of
// minified code to the source its mapping names, code the minifier merged goes to whichever source
// the mapping before it names, and only module.js's real byte count is exact. Every UTF-8 byte of
// the code is credited exactly once, to a source or to none, so the totals add up to the real size
// by construction, and a test that they do checks the decoding, not that the estimates are right.
import type { SourceMap } from './syntax.ts'
import { decodeSegment } from './syntax.ts'

export interface SourceBytes {
  // The bytes credited to each of the map's sources, by its index in map.sources.
  readonly sources: readonly number[]
  // The bytes no mapping credits to a source: the bundler's wrapper, the line breaks, and anything
  // a mapping credits to a source the map doesn't list.
  readonly unmapped: number
}

// The code's bytes, credited line by line. On each line, what comes before the first mapping is
// unmapped, and each mapping is credited with the code from its column to the next one's, or to the
// end of the line. A mapping's column is in UTF-16 units, as JavaScript counts a string, and it's
// held between the last one and the end of the line, so a column that goes back or past the end
// credits nothing rather than counting a byte twice.
export function bytesBySource(code: string, map: SourceMap | null): SourceBytes {
  const sources = new Array<number>(map?.sources.length ?? 0).fill(0)
  let unmapped = 0
  const credit = (owner: number | null, bytes: number) => {
    if (owner !== null && owner >= 0 && owner < sources.length) {
      sources[owner] = (sources[owner] ?? 0) + bytes
    } else {
      unmapped += bytes
    }
  }
  const mappings = map === null ? [] : map.mappings.split(';')
  // The source index carries on from line to line, as the map's fields after the column do.
  let source = 0
  const lines = code.split('\n')
  for (const [index, line] of lines.entries()) {
    const offsets = utf8Offsets(line)
    const at = (column: number) => offsets[column] ?? 0
    let from = 0
    let owner: number | null = null
    let generated = 0
    for (const segment of (mappings[index] ?? '').split(',')) {
      if (segment === '') continue
      const [delta = 0, sourceDelta] = decodeSegment(segment)
      generated += delta
      const column = Math.min(Math.max(generated, from), line.length)
      credit(owner, at(column) - at(from))
      from = column
      if (sourceDelta === undefined) {
        owner = null
      } else {
        source += sourceDelta
        owner = source
      }
    }
    credit(owner, at(line.length) - at(from))
    if (index < lines.length - 1) unmapped += 1
  }
  return { sources, unmapped }
}

// The UTF-8 bytes before each UTF-16 unit of the line, and the line's whole length last, as
// Buffer.from(line, 'utf8') writes it: a surrogate pair as four bytes, credited to its first unit
// so a column between the two halves splits nothing, and a lone surrogate as the three bytes of
// U+FFFD.
function utf8Offsets(line: string): number[] {
  const offsets = new Array<number>(line.length + 1)
  let bytes = 0
  for (let index = 0; index < line.length; index += 1) {
    offsets[index] = bytes
    const unit = line.charCodeAt(index)
    const next = line.charCodeAt(index + 1)
    if (unit < 0x80) {
      bytes += 1
    } else if (unit < 0x800) {
      bytes += 2
    } else if (unit >= 0xd800 && unit <= 0xdbff && next >= 0xdc00 && next <= 0xdfff) {
      bytes += 4
      index += 1
      offsets[index] = bytes
    } else {
      bytes += 3
    }
  }
  offsets[line.length] = bytes
  return offsets
}
