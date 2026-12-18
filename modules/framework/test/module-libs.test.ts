// The guard on TypeScript upgrades (see module-libs.ts): the installed TypeScript's lib names, and
// the lib files the module config reaches, have to be the ones the list was last reviewed against,
// and the list has to be es2026's own sub-libs less what the module runtime lacks.
import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'

import { LibFolder } from '../src/build/compiler/widening.ts'
import { libFolder, lock, moduleLibs, snapshot } from './module-libs.ts'

const review =
  "TypeScript's lib files have changed. Check tsconfig.module.json's lib list against what " +
  "macOS 26.0's JavaScriptCore has, then run node test/module-libs.ts to update the lock."

test('theInstalledTypeScriptsLibsAreTheOnesTheListWasReviewedAgainst', () => {
  assert.ok(existsSync(lock), review)
  assert.deepEqual(snapshot(), JSON.parse(readFileSync(lock, 'utf8')), review)
})

// es2026's sub-libs that declare anything, without the six the module runtime lacks: shared memory
// in every JSContext, and the three ES2026 APIs that come after macOS 26.0. decorators and
// decorators.legacy come with es5 whatever the list says, so they aren't in it.
test('theModuleConfigIsEs2026LessWhatTheRuntimeLacks', () => {
  const lacking = [
    'es2017.sharedmemory',
    'es2020.sharedmemory',
    'es2024.sharedmemory',
    'es2026.collection',
    'es2026.iterator',
    'es2026.math',
  ]
  const folder = new LibFolder(libFolder())
  const expected = [...folder.closure(['es2026'])]
    .filter(name => folder.declares(name) && !name.startsWith('decorators'))
    .filter(name => !lacking.includes(name))
    .sort()
  assert.deepEqual([...moduleLibs()].sort(), expected)
  for (const name of moduleLibs()) {
    assert.ok(existsSync(join(libFolder(), `lib.${name}.d.ts`)), name)
  }
})
