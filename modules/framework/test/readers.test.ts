// The build and the module compiler read a module's manifest through the one reader in
// manifest.ts, which loads without the bundler, so a check or a fix preview takes exactly the
// manifests a build takes and refuses the rest with the build's own refusal. These hold the two to
// each other on the same bytes. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/readers.test.ts, from modules/.
import assert from 'node:assert/strict'
import { Buffer } from 'node:buffer'
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

import type { TestContext } from 'vitest'
import { test } from 'vitest'

import { ModuleCompiler } from '../src/build/compiler/index.ts'
import { readManifest } from '../src/build/index.ts'
import { catalogue, project, sdk } from './module-compiler-fixture.ts'

function compiler(t: TestContext): ModuleCompiler {
  const made = new ModuleCompiler({ catalogue, sdk })
  t.onTestFinished(() => made.close())
  return made
}

// What a read gave: the value, or the error's name, refusal and message.
async function outcome(read: () => unknown): Promise<unknown> {
  try {
    return { value: await read() }
  } catch (error) {
    if (!(error instanceof Error)) throw error
    const refusal = 'refusal' in error ? error.refusal : undefined
    return { name: error.name, refusal, message: error.message }
  }
}

const fixture = join(import.meta.dirname, 'module-compiler', 'project', 'bifrost-module.json')
const written = readFileSync(fixture, 'utf8')
const fields = JSON.parse(written) as Record<string, unknown>
const utf8 = (text: string) => Buffer.from(text, 'utf8')
// The fixture's manifest with its name changed, as JSON text, so an escape stays an escape.
const named = (name: string) => written.replace('"Fixture module"', `"${name}"`)

// The same manifest saved the ways an editor or a script might save it, each taken as it's
// written, with the manifest it gives, and the ones Bifrost reads as not JSON: a lone surrogate
// escape in a value or a key, which JSON.parse takes but Swift's decoder doesn't, bytes that
// aren't UTF-8, and UTF-16.
const taken: [string, Uint8Array, unknown][] = [
  [
    'with a byte order mark',
    Buffer.concat([Buffer.from([0xef, 0xbb, 0xbf]), utf8(written)]),
    fields,
  ],
  [
    'with its keys in another order',
    utf8(JSON.stringify(Object.fromEntries(Object.entries(fields).reverse()))),
    fields,
  ],
  [
    'with a surrogate pair in its name',
    utf8(named('Fixture \\ud83d\\ude00')),
    { ...fields, name: 'Fixture \u{1F600}' },
  ],
]
const notJSON: [string, Uint8Array][] = [
  ['with a lone surrogate in its name', utf8(named('Fixture \\ud800'))],
  ['with a lone surrogate as a key', utf8(written.replace('{', '{ "\\udc00": 1,'))],
  [
    "with a byte that isn't UTF-8",
    Buffer.concat([utf8(written.slice(0, 20)), Buffer.from([0xff]), utf8(written.slice(20))]),
  ],
  ['saved as UTF-16', Buffer.concat([Buffer.from([0xff, 0xfe]), Buffer.from(written, 'utf16le')])],
]

test('theCompilerReadsAManifestsBytesAsTheBuildDoes', async t => {
  const asWritten = await compiler(t).check({ root: project(t) })
  for (const [name, bytes, manifest] of taken) {
    const root = project(t)
    writeFileSync(join(root, 'bifrost-module.json'), bytes)
    assert.deepEqual(await outcome(() => readManifest(root)), { value: manifest }, name)
    const checked = await outcome(() => compiler(t).check({ root }))
    assert.deepEqual(checked, { value: asWritten }, name)
  }
  const refused = {
    name: 'ManifestError',
    refusal: 'notJSON',
    message: "bifrost-module.json isn't valid JSON.",
  }
  for (const [name, bytes] of notJSON) {
    const root = project(t)
    writeFileSync(join(root, 'bifrost-module.json'), bytes)
    assert.deepEqual(await outcome(() => readManifest(root)), refused, name)
    assert.deepEqual(await outcome(() => compiler(t).check({ root })), refused, name)
  }
})
