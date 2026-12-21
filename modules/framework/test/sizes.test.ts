// Tests sizes.ts, which credits each of module.js's UTF-8 bytes to the source the hidden source
// map names for it, or to none, for bifrost-module analyze's estimates. The maps here are written
// by hand, so each case says exactly which bytes go where, and every case adds up to the code's
// real size, which is the decoder's check rather than evidence the estimates are right.
// Vitest runs this file as it is: pnpm exec vitest run framework/test/sizes.test.ts, from modules/.
import assert from 'node:assert/strict'
import { Buffer } from 'node:buffer'

import { test } from 'vitest'

import { bytesBySource } from '../src/build/sizes.ts'
import type { SourceMap } from '../src/build/syntax.ts'

const base64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'

// One Base64 VLQ value, as a source map writes it.
function vlq(value: number): string {
  let rest = value < 0 ? (-value << 1) | 1 : value << 1
  let written = ''
  do {
    const digit = rest & 31
    rest >>>= 5
    written += base64[rest > 0 ? digit | 32 : digit]
  } while (rest > 0)
  return written
}

// A segment from its fields: the column's step, then the source's, the line's and the column's in
// the source, each a step from the last, or the column's step alone for code from no source.
const segment = (...steps: number[]) => steps.map(vlq).join('')

const map = (sources: string[], lines: string[][]): SourceMap => ({
  sources,
  mappings: lines.map(line => line.join(',')).join(';'),
})

// Every byte credited once, so the sources and the unmapped bytes add up to the code's size.
function addsUp(code: string, found: { sources: readonly number[]; unmapped: number }) {
  const total = found.sources.reduce((sum, each) => sum + each, 0) + found.unmapped
  assert.equal(total, Buffer.byteLength(code, 'utf8'))
}

// Each mapping is credited with the code up to the next one or the end of its line. What comes
// before a line's first mapping and the line breaks are unmapped, and the source carries on from
// one line to the next, so the second line's mapping names the first source again.
test('eachMappingIsCreditedWithTheCodeUpToTheNext', () => {
  const code = 'abcdef\nxyz'
  const sourceMap = map(
    ['one.ts', 'two.ts'],
    [[segment(0, 0, 0, 0), segment(3, 1, 0, 0)], [segment(1, -1, 1, 0)]],
  )
  const found = bytesBySource(code, sourceMap)
  assert.deepEqual(found, { sources: [5, 3], unmapped: 2 })
  addsUp(code, found)
})

// A mapping with no source ends the stretch before it, and what follows it is unmapped until the
// next one that names a source.
test('aMappingWithNoSourceEndsTheStretchBeforeIt', () => {
  const code = 'abcdef'
  const sourceMap = map(
    ['one.ts', 'two.ts'],
    [[segment(0, 0, 0, 0), segment(2), segment(2, 1, 0, 0)]],
  )
  assert.deepEqual(bytesBySource(code, sourceMap), { sources: [2, 2], unmapped: 2 })
})

// The bytes are UTF-8's, as module.js is written: two for an e with an acute, three for the euro
// sign and for a lone surrogate, which is written as U+FFFD, and four for an emoji, which is two
// UTF-16 units, so a mapping between them gives the whole pair to the stretch before it.
test('eachCharacterCountsAsItsUTF8Bytes', () => {
  // By code point, so the file holds only ASCII.
  const code = `a${String.fromCodePoint(0xe9, 0x20ac, 0x1f600)}\ud800b`
  const sourceMap = map(['one.ts', 'two.ts'], [[segment(0, 0, 0, 0), segment(4, 1, 0, 0)]])
  const found = bytesBySource(code, sourceMap)
  assert.deepEqual(found, { sources: [1 + 2 + 3 + 4, 3 + 1], unmapped: 0 })
  addsUp(code, found)
})

// A column that goes back, or past the end of the line, credits nothing rather than counting a
// byte twice or one that isn't there.
test('aColumnThatGoesBackOrPastTheEndCountsNothingTwice', () => {
  const code = 'abcdefgh'
  const sourceMap = map(
    ['one.ts', 'two.ts', 'three.ts'],
    [[segment(5, 0, 0, 0), segment(-3, 1, 0, 0), segment(98, 1, 0, 0)]],
  )
  const found = bytesBySource(code, sourceMap)
  assert.deepEqual(found, { sources: [0, 3, 0], unmapped: 5 })
  addsUp(code, found)
})

// With no map, or a mapping that names a source the map doesn't list, the bytes are unmapped.
test('withNoMapOrNoSuchSourceTheBytesAreUnmapped', () => {
  assert.deepEqual(bytesBySource('ab\ncd', null), { sources: [], unmapped: 5 })
  const stray = map(['one.ts'], [[segment(0, 4, 0, 0)]])
  assert.deepEqual(bytesBySource('abc', stray), { sources: [0], unmapped: 3 })
})

// A character that isn't Base64 stops the decoding rather than reading as 0.
test('aCharacterThatIsntBase64StopsTheDecoding', () => {
  const broken = { sources: ['one.ts'], mappings: 'AA!A' }
  assert.throws(() => bytesBySource('abc', broken), {
    message: 'The source map has "!" in a mapping.',
  })
})
