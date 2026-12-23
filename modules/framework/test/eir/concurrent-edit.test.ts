// An author saving the manifest while Eir applies a plan: the edit lands after Eir read the file
// and just before its write, which compare-and-swap sees, so the write is refused and the author's
// edit is what's left. The edit is made from inside Eir's write, which this file swaps for one that
// saves the manifest first. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/eir/concurrent-edit.test.ts, from modules/.
import assert from 'node:assert/strict'
import { readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

import { onTestFinished, test, vi } from 'vitest'

import { apply } from '../../src/eir/index.ts'
import { catalogue, project, sdk } from '../module-compiler-fixture.ts'

const edited = (text: string) => text.replace('"version": "0.1.0"', '"version": "0.3.0"')

vi.mock('../../src/eir/files.ts', async importOriginal => {
  const original = await importOriginal<typeof import('../../src/eir/files.ts')>()
  return {
    ...original,
    compareAndSwap(path: string, expected: string, bytes: Uint8Array) {
      writeFileSync(path, edited(readFileSync(path, 'utf8')))
      return original.compareAndSwap(path, expected, bytes)
    },
  }
})

test('anEditMadeWhileAPlanIsAppliedIsKeptAndTheWriteRefused', async () => {
  const root = project({ onTestFinished })
  const before = readFileSync(join(root, 'bifrost-module.json'), 'utf8')
  const raise = { remedy: 'raise-minimum', capability: 'slack', revision: 3 } as const
  const result = await apply({ root }, raise, { catalogue, sdk })
  assert.equal(result.outcome, 'refused')
  assert.equal(result.refusal, 'changed')
  assert.equal(result.file, 'bifrost-module.json')
  assert.equal(readFileSync(join(root, 'bifrost-module.json'), 'utf8'), edited(before))
  assert.deepEqual(readdirSync(root).sort(), [
    'bifrost-module.json',
    'node_modules',
    'package.json',
    'src',
    'tsconfig.json',
  ])
})
