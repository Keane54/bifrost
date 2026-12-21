// The build and the module compiler read a module's manifest through the one reader in
// manifest.ts, which loads without the bundler, so a check or a fix preview takes exactly the
// manifests a build takes and refuses the rest with the build's own refusal. These hold the two to
// each other on the same bytes, and hold the build entry's readers, the compiler and the
// command's paths that don't build to never loading a bundler, which only bundle and buildModule
// need, and then only Vite. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/readers.test.ts, from modules/.
import assert from 'node:assert/strict'
import { Buffer } from 'node:buffer'
import { spawnSync } from 'node:child_process'
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

import { onTestFinished, test } from 'vitest'

import { ModuleCompiler } from '../src/build/compiler/index.ts'
import { readManifest } from '../src/build/index.ts'
import { catalogue, project, sdk } from './module-compiler-fixture.ts'
import { tempModule } from './temp-module.ts'

// A compiler that's closed when the test ends.
function compiler(): ModuleCompiler {
  const made = new ModuleCompiler({ catalogue, sdk })
  onTestFinished(() => made.close())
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
const taken: { how: string; bytes: Uint8Array; manifest: unknown }[] = [
  {
    how: 'with a byte order mark',
    bytes: Buffer.concat([Buffer.from([0xef, 0xbb, 0xbf]), utf8(written)]),
    manifest: fields,
  },
  {
    how: 'with its keys in another order',
    bytes: utf8(JSON.stringify(Object.fromEntries(Object.entries(fields).reverse()))),
    manifest: fields,
  },
  {
    how: 'with a surrogate pair in its name',
    bytes: utf8(named('Fixture \\ud83d\\ude00')),
    manifest: { ...fields, name: 'Fixture \u{1F600}' },
  },
]
const notJSON: { how: string; bytes: Uint8Array }[] = [
  { how: 'with a lone surrogate in its name', bytes: utf8(named('Fixture \\ud800')) },
  { how: 'with a lone surrogate as a key', bytes: utf8(written.replace('{', '{ "\\udc00": 1,')) },
  {
    how: "with a byte that isn't UTF-8",
    bytes: Buffer.concat([
      utf8(written.slice(0, 20)),
      Buffer.from([0xff]),
      utf8(written.slice(20)),
    ]),
  },
  {
    how: 'as UTF-16',
    bytes: Buffer.concat([Buffer.from([0xff, 0xfe]), Buffer.from(written, 'utf16le')]),
  },
]

const refused = {
  name: 'ManifestError',
  refusal: 'notJSON',
  message: "bifrost-module.json isn't valid JSON.",
}

// A copy of the compiler's fixture project with its manifest saved as bytes, which goes when the
// test ends.
function saved(bytes: Uint8Array): string {
  const root = project({ onTestFinished })
  writeFileSync(join(root, 'bifrost-module.json'), bytes)
  return root
}

test.each(taken)(
  'a manifest saved $how reads the same to the build and the compiler',
  async ({ bytes, manifest }) => {
    const root = saved(bytes)
    assert.deepEqual(await outcome(() => readManifest(root)), { value: manifest })
    const asWritten = await compiler().check({ root: project({ onTestFinished }) })
    assert.deepEqual(await outcome(() => compiler().check({ root })), { value: asWritten })
  },
)

test.each(notJSON)(
  'a manifest saved $how is notJSON to the build and the compiler',
  async ({ bytes }) => {
    const root = saved(bytes)
    assert.deepEqual(await outcome(() => readManifest(root)), refused)
    assert.deepEqual(await outcome(() => compiler().check({ root })), refused)
  },
)

// A module Node loads first, through --import, that refuses the packages given wherever they're
// imported from, so a run that loads one fails saying which.
const refusing = (names: readonly string[]) =>
  `data:text/javascript,${encodeURIComponent(`
import { registerHooks } from 'node:module'
const names = ${JSON.stringify(names)}
registerHooks({
  resolve(specifier, context, nextResolve) {
    const resolved = nextResolve(specifier, context)
    const name = names.find(each => resolved.url.includes('/node_modules/' + each + '/'))
    if (name !== undefined) throw new Error(name + ' was loaded')
    return resolved
  },
})
`)}`

// Runs Node itself, as Vitest's loader isn't what an author's tools run on, with the packages
// given refused.
function without(names: readonly string[], cwd: string, args: readonly string[]) {
  const done = spawnSync(process.execPath, ['--import', refusing(names), ...args], {
    cwd,
    encoding: 'utf8',
  })
  return { status: done.status, stdout: done.stdout, stderr: done.stderr }
}

const src = join(import.meta.dirname, '..', 'src')
const url = (path: string) => JSON.stringify(pathToFileURL(join(src, path)).href)
const bundlers = ['vite', 'rolldown', 'esbuild']

// The build entry's readers and the module compiler read a module with every bundler refused, and
// only bundle reaches one, Vite, which shows the refusal works. The command's usage and a release
// with a tag that isn't the version never get as far as a build, so they don't load one either,
// and nor does fix, which goes through Eir and the compiler, while build does. A build never loads
// esbuild at all: with only esbuild refused, it builds.
test('onlyBundlingLoadsTheBundler', t => {
  const root = tempModule(t, { 'sample-data.json': '{"version": 1}' })
  const read = `
    const build = await import(${url('build/index.ts')})
    await import(${url('build/compiler/index.ts')})
    console.log(build.readManifest('.').id, build.readSampleData('.').length)
    await build.bundle({ root: '.' })
  `
  const reading = without(bundlers, root, ['--input-type=module', '--eval', read])
  assert.equal(reading.stdout, 'demo-module 14\n', reading.stderr)
  assert.notEqual(reading.status, 0)
  assert.match(reading.stderr, /vite was loaded/)

  const cli = join(src, 'cli.ts')
  const usage = 'Usage: bifrost-module build, or bifrost-module release <tag>\n'
  assert.deepEqual(without(bundlers, root, [cli]), { status: 2, stdout: '', stderr: usage })
  const release = without(bundlers, root, [cli, 'release', 'v9.9.9'])
  assert.equal(release.status, 1)
  assert.match(release.stderr, /^The tag v9\.9\.9 doesn't match the manifest's version, 1\.2\.0, /)
  for (const how of ['--dry-run', '--apply']) {
    const fixed = without(bundlers, root, [cli, 'fix', '--require', 'slack@1', how, '--json'])
    assert.equal(fixed.status, 0, fixed.stderr)
    assert.equal(JSON.parse(fixed.stdout).outcome, 'unchanged')
  }
  // A failure of the tools' own, as the bundler failing to load is here, exits 3.
  assert.deepEqual(without(bundlers, root, [cli, 'build']), {
    status: 3,
    stdout: '',
    stderr: 'vite was loaded\n',
  })
  const built = without(['esbuild'], root, [cli, 'build'])
  assert.equal(built.status, 0, built.stderr)
  assert.match(
    built.stdout,
    /^Built dist: module\.js is \d+ bytes, with codeSha256 [0-9a-f]{64}\.\n$/,
  )
})
