// Eir's reads and writes: a file's text without its byte order mark and back with it, edits made
// wherever they are, and a compare-and-swap write that keeps an edit made since the read. Vitest
// runs this file as it is: pnpm exec vitest run framework/test/eir/files.test.ts, from modules/.
import assert from 'node:assert/strict'
import { Buffer } from 'node:buffer'
import {
  chmodSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { onTestFinished, test } from 'vitest'

import { applyEdits, compareAndSwap, encode, readFile, sha256 } from '../../src/eir/files.ts'

function folder(): string {
  const made = mkdtempSync(join(tmpdir(), 'bifrost-eir-files-'))
  onTestFinished(() => rmSync(made, { recursive: true, force: true }))
  return made
}

test.each([
  { how: 'without a byte order mark', bytes: Buffer.from('{ "a": 1 }\n'), bom: false },
  { how: 'with a byte order mark', bytes: Buffer.from('\uFEFF{ "a": 1 }\n'), bom: true },
])('a file read $how keeps it when written back', ({ bytes, bom }) => {
  const path = join(folder(), 'file.json')
  writeFileSync(path, bytes)
  const read = readFile(path)
  assert.equal(read.text, '{ "a": 1 }\n')
  assert.equal(read.bom, bom)
  assert.equal(read.sha256, sha256(bytes))
  assert.deepEqual(Buffer.from(encode(read.text, read)), bytes)
})

test('editsAreMadeWhateverOrderTheyComeIn', () => {
  const text = '{ "a": 1, "b": 2 }'
  const edits = [
    { start: 15, end: 16, text: '3' },
    { start: 7, end: 8, text: '10' },
    { start: 16, end: 16, text: ', "c": 4' },
  ]
  assert.equal(applyEdits(text, edits), '{ "a": 10, "b": 3, "c": 4 }')
  assert.throws(() => applyEdits(text, [edits[0], { start: 14, end: 16, text: '' }]))
})

test('aWriteReplacesTheFileWhenItsStillWhatWasRead', () => {
  const at = folder()
  const path = join(at, 'file.json')
  writeFileSync(path, 'old')
  chmodSync(path, 0o640)
  assert.equal(compareAndSwap(path, sha256('old'), Buffer.from('new')), true)
  assert.equal(readFileSync(path, 'utf8'), 'new')
  assert.equal(statSync(path).mode & 0o777, 0o640)
  assert.deepEqual(readdirSync(at), ['file.json'])
})

test.each([
  { how: 'edited since', change: (path: string) => writeFileSync(path, 'edited') },
  { how: 'removed since', change: (path: string) => rmSync(path) },
])('a write to a file $how changes nothing', ({ change }) => {
  const at = folder()
  const path = join(at, 'file.json')
  writeFileSync(path, 'old')
  const read = readFile(path)
  change(path)
  const before = readdirSync(at).map(name => [name, readFileSync(join(at, name), 'utf8')])
  assert.equal(compareAndSwap(path, read.sha256, Buffer.from('new')), false)
  assert.deepEqual(
    readdirSync(at).map(name => [name, readFileSync(join(at, name), 'utf8')]),
    before,
  )
})

test('aWriteThroughALinkReplacesTheFileItPointsAt', () => {
  const at = folder()
  writeFileSync(join(at, 'real.json'), 'old')
  symlinkSync(join(at, 'real.json'), join(at, 'link.json'))
  assert.equal(compareAndSwap(join(at, 'link.json'), sha256('old'), Buffer.from('new')), true)
  assert.equal(readFileSync(join(at, 'real.json'), 'utf8'), 'new')
  assert.ok(statSync(join(at, 'link.json')).isFile())
  assert.deepEqual(readdirSync(at).sort(), ['link.json', 'real.json'])
})
