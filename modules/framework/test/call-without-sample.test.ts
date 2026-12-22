// A call can leave sample out of its spec, which says sample-data.json never has an answer for it.
// Every call in the real specs and the protocol's fixtures has one, so this takes board.size's
// away: the generator still takes the spec, the harness and Swift leave the call out of the keys
// sample-data.json can hold, and a sample value for it is refused. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/call-without-sample.test.ts, from modules/.
import assert from 'node:assert/strict'
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { onTestFinished, test } from 'vitest'

import { loadSpecs } from '../../protocol/src/check.ts'
import { readLock } from '../../protocol/src/lock.ts'
import { outputs } from '../../protocol/src/outputs.ts'
import { loadReleased } from '../../protocol/src/released.ts'
import { loadReleases } from '../../protocol/src/releases.ts'

const good = join(import.meta.dirname, '..', '..', 'protocol', 'test', 'fixtures', 'good')

interface BoardSpec {
  calls: Record<string, { sample?: unknown }>
  samples: { demo: Record<string, unknown> }
  examples: { call: string; sample?: string }[]
}

// The protocol's fixture specs, with board.json changed.
function boardWith(change: (board: BoardSpec) => void): string {
  const root = mkdtempSync(join(tmpdir(), 'bifrost-no-sample-'))
  onTestFinished(() => rmSync(root, { recursive: true, force: true }))
  cpSync(good, root, { recursive: true })
  const file = join(root, 'capabilities', 'board.json')
  const board = JSON.parse(readFileSync(file, 'utf8')) as BoardSpec
  change(board)
  writeFileSync(file, JSON.stringify(board))
  return root
}

function withoutSample(board: BoardSpec): void {
  delete board.calls['board.size']?.sample
  delete board.samples.demo['board.size']
  // A call still needs an example that answers, which now runs on no sample.
  for (const each of board.examples) if (each.call === 'board.size') delete each.sample
}

// The calls sample-data.json can answer, as the harness and Swift each list them.
function sampleKeys(root: string): Record<string, string[]> {
  const lock = readLock(readFileSync(join(root, 'wire.lock.json'), 'utf8'))
  const releases = loadReleases(root)
  const made = [...outputs(loadSpecs(root), lock, releases, loadReleased(root, releases))]
  const listed = (file: string, list: RegExp) => {
    const text = made.find(([path]) => path.endsWith(`/${file}`))?.[1] ?? ''
    const names = list.exec(text)?.[1]
    assert.ok(names !== undefined, `${file} has no list of sample keys`)
    return [...names.matchAll(/["']([\w.]+)["']/g)].map(each => each[1] ?? '')
  }
  return {
    harness: listed('testing/generated/index.ts', /sampleCallKeys = \[([^\]]*)\]/),
    swift: listed('Capabilities.generated.swift', /callKeys: [^=]*= \[([^\]]*)\]/),
  }
}

test('aCallWithNoSampleIsntAKeyOfSampleData', () => {
  const before = sampleKeys(boardWith(() => {}))
  const after = sampleKeys(boardWith(withoutSample))
  for (const side of ['harness', 'swift']) {
    assert.ok(before[side]?.includes('board.size'), side)
    assert.deepEqual(
      after[side],
      before[side]?.filter(name => name !== 'board.size'),
      side,
    )
  }
})

test('aSampleValueForACallWithNoSampleIsRefused', () => {
  const root = boardWith(board => {
    withoutSample(board)
    board.samples.demo['board.size'] = 1
  })
  assert.throws(
    () => loadSpecs(root),
    /samples\.demo\["board\.size"\].*isn't a call of this spec with a sample/s,
  )
})
