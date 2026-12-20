// Tests attachRelease against a fake gh that logs its arguments and keeps one release, so nothing
// reaches the network or a real repo. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/release.test.ts, from modules/.
import assert from 'node:assert/strict'
import { readdirSync } from 'node:fs'
import { join } from 'node:path'

import type { TestContext } from 'vitest'
import { test } from 'vitest'

import { attachRelease } from '../src/release/index.ts'
import type { FakeGhOptions } from './fake-gh.ts'
import { fakeGh } from './fake-gh.ts'
import { manifest, tempModule } from './temp-module.ts'

const json = (value: unknown) => `${JSON.stringify(value, null, 2)}\n`

const read = ['api', 'repos/{owner}/{repo}/releases/tags/v1.2.0']
const files = ['dist/bifrost-module.json', 'dist/module.js']
const flags = (...more: string[]) => ['--verify-tag', '--generate-notes', ...more]

// A module at version (1.2.0 by default) with any other files given, and a fake gh.
function setUp(
  t: TestContext,
  gh: FakeGhOptions = {},
  version = '1.2.0',
  more: Record<string, string> = {},
) {
  const root = tempModule(t, { 'bifrost-module.json': json(manifest({ version })), ...more })
  return { root, fake: fakeGh(t, gh) }
}

const refusal = (message: string) => ({ name: 'ReleaseError', message })

test('aTagThatIsntTheVersionStopsBeforeAnyBuild', async t => {
  const { root, fake } = setUp(t, {}, '1.2.0', { 'dist/old.js': 'the last build' })
  for (const tag of ['v1.2.1', 'V1.2.0', 'release-1.2.0', 'v1.2']) {
    const message =
      `The tag ${tag} doesn't match the manifest's version, 1.2.0, so nothing was released. ` +
      'Tag the commit v1.2.0, or change the version and tag again.'
    await assert.rejects(attachRelease(tag, { root, gh: fake.gh }), refusal(message))
  }
  assert.deepEqual(fake.calls(), [])
  assert.deepEqual(readdirSync(join(root, 'dist')), ['old.js'])
})

// The fake gives each file GitHub's checksum of what went up, so the release passing means each
// one matched the file that was built.
test('aNewReleaseGetsExactlyTheTwoFiles', async t => {
  const { root, fake } = setUp(t)
  await attachRelease('v1.2.0', { root, gh: fake.gh })
  const create = ['release', 'create', 'v1.2.0', ...files, '--verify-tag', '--generate-notes']
  assert.deepEqual(fake.calls(), [read, create, read])
})

test('aTagWithoutTheVIsTakenToo', async t => {
  const { root, fake } = setUp(t)
  await attachRelease('1.2.0', { root, gh: fake.gh })
  assert.deepEqual(fake.calls()[1], ['release', 'create', '1.2.0', ...files, ...flags()])
})

test('aStaleFileInDistNeverGoesUp', async t => {
  const { root, fake } = setUp(t, {}, '1.2.0', {
    'dist/stale.js': 'from an old build',
    'dist/sample-data.json': '{"version": 1}',
  })
  await attachRelease('v1.2.0', { root, gh: fake.gh })
  assert.deepEqual(readdirSync(join(root, 'dist')).sort(), [
    'bifrost-module.json',
    'bifrost-publication.json',
    'module.js',
  ])
  const named = fake.calls().flat()
  assert.ok(!named.some(arg => arg.includes('stale') || arg.includes('sample-data')), `${named}`)
  // Even a module with sample data releases only the two files Bifrost installs from.
  const sampled = setUp(t, {}, '1.2.0', { 'sample-data.json': '{"version": 1}' })
  await attachRelease('v1.2.0', { root: sampled.root, gh: sampled.fake.gh })
  assert.deepEqual(sampled.fake.calls()[1], ['release', 'create', 'v1.2.0', ...files, ...flags()])
})

test('aReleaseThatAlreadyHasAFileIsRefused', async t => {
  for (const name of ['module.js', 'bifrost-module.json']) {
    const assets = [
      { name: 'notes.txt', digest: null },
      { name, digest: null },
    ]
    const { root, fake } = setUp(t, { release: { assets } })
    const message =
      `The release v1.2.0 already has ${name}. Bifrost won't use files that change on a tag ` +
      "it's seen, so make a new version instead."
    await assert.rejects(attachRelease('v1.2.0', { root, gh: fake.gh }), refusal(message))
    assert.deepEqual(fake.calls(), [read])
  }
})

test('anEmptyExistingReleaseGetsTheFilesUploaded', async t => {
  // A release made by hand, or with other files on it, takes the two files.
  for (const assets of [[], [{ name: 'notes.txt', digest: null }]]) {
    const { root, fake } = setUp(t, { release: { assets } })
    await attachRelease('v1.2.0', { root, gh: fake.gh })
    assert.deepEqual(fake.calls(), [read, ['release', 'upload', 'v1.2.0', ...files], read])
    assert.ok(!fake.calls().flat().includes('--clobber'))
  }
})

test('aPrereleaseVersionIsMarkedPrerelease', async t => {
  const { root, fake } = setUp(t, {}, '1.0.0-beta.1')
  await attachRelease('v1.0.0-beta.1', { root, gh: fake.gh })
  const create = ['release', 'create', 'v1.0.0-beta.1', ...files, ...flags('--prerelease')]
  assert.deepEqual(fake.calls()[1], create)
})

test('aDigestThatDoesntMatchFailsTheRelease', async t => {
  const { root, fake } = setUp(t, { digests: 'wrong' })
  const message =
    "GitHub's checksum for bifrost-module.json doesn't match the file that was built, so " +
    'check the release before anyone installs it.'
  await assert.rejects(attachRelease('v1.2.0', { root, gh: fake.gh }), refusal(message))
  assert.equal(fake.calls().length, 3)
})

test('aMissingDigestFailsTheRelease', async t => {
  const { root, fake } = setUp(t, { digests: 'missing' })
  const message =
    "GitHub hasn't given bifrost-module.json a checksum, and Bifrost won't install a release " +
    'without one.'
  await assert.rejects(attachRelease('v1.2.0', { root, gh: fake.gh }), refusal(message))
})

test('aGhFailureSaysWhatItCouldntDo', async t => {
  const failing = [
    ['api', 'read the release v1.2.0'],
    ['release create', 'create the release v1.2.0'],
  ]
  for (const [fail, what] of failing) {
    const { root, fake } = setUp(t, { fail })
    const message = `gh couldn't ${what}: gh: Server Error (HTTP 500)`
    await assert.rejects(attachRelease('v1.2.0', { root, gh: fake.gh }), refusal(message))
  }
  const uploading = setUp(t, { release: { assets: [] }, fail: 'release upload' })
  const message = "gh couldn't upload to the release v1.2.0: gh: Server Error (HTTP 500)"
  const gh = uploading.fake.gh
  await assert.rejects(attachRelease('v1.2.0', { root: uploading.root, gh }), refusal(message))

  const { root } = setUp(t)
  const missing = join(root, 'no-gh-here')
  const absent = "gh isn't installed here, or isn't on the PATH, so nothing was released."
  await assert.rejects(attachRelease('v1.2.0', { root, gh: missing }), refusal(absent))

  const bare = setUp(t, { release: { assets: [] }, noList: true })
  const noList =
    "gh couldn't read the release v1.2.0: the release GitHub gave back had no list of files"
  await assert.rejects(
    attachRelease('v1.2.0', { root: bare.root, gh: bare.fake.gh }),
    refusal(noList),
  )
})

test('aTagThatLooksLikeAnOptionNeverReachesGh', async t => {
  const { root, fake } = setUp(t)
  for (const tag of ['--clobber', '-1.2.0', '--repo=other/repo', '-']) {
    await assert.rejects(attachRelease(tag, { root, gh: fake.gh }), { name: 'ReleaseError' })
  }
  assert.deepEqual(fake.calls(), [])
})

// Only the call that hangs gets the short limit. The fake gh is a Node script, and on a busy Mac
// just starting it can take longer than 400 ms, which used to stop the read before the create.
test('aGhThatHangsIsStoppedWithAPlainText', async t => {
  const reading = setUp(t, { hang: 'api' })
  const readText =
    "gh couldn't read the release v1.2.0: it took longer than 1 second, so it was stopped. " +
    'Check the release on GitHub before you try again.'
  await assert.rejects(
    attachRelease('v1.2.0', {
      root: reading.root,
      gh: reading.fake.gh,
      timeouts: { read: 400, write: 30_000 },
    }),
    refusal(readText),
  )
  const creating = setUp(t, { hang: 'release create' })
  const createText = readText.replace('read the release', 'create the release')
  await assert.rejects(
    attachRelease('v1.2.0', {
      root: creating.root,
      gh: creating.fake.gh,
      timeouts: { read: 30_000, write: 400 },
    }),
    refusal(createText),
  )
})

// SIGTERM alone would leave this gh waiting its full 30 seconds, well past the test's own limit.
test('aGhThatIgnoresSigtermIsStillStopped', { timeout: 10_000 }, async t => {
  const timeouts = { read: 400, write: 400 }
  const { root, fake } = setUp(t, { hang: 'api', ignoreTerm: true })
  const started = Date.now()
  await assert.rejects(
    attachRelease('v1.2.0', { root, gh: fake.gh, timeouts }),
    refusal(
      "gh couldn't read the release v1.2.0: it took longer than 1 second, so it was stopped. " +
        'Check the release on GitHub before you try again.',
    ),
  )
  assert.ok(Date.now() - started < 5_000, 'gh outlived its limit')
})
