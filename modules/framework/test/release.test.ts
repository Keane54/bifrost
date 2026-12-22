// Tests attachRelease against a fake gh that logs its arguments and keeps one release, so nothing
// reaches the network or a real repo. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/release.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { basename, dirname, isAbsolute, join, relative } from 'node:path'

import type { TestContext } from 'vitest'
import { test } from 'vitest'

import { buildModule, sha256 } from '../src/build/index.ts'
import { attachRelease } from '../src/release/index.ts'
import type { FakeGh, FakeGhOptions } from './fake-gh.ts'
import { fakeGh } from './fake-gh.ts'
import { code, manifest, tempModule } from './temp-module.ts'

const json = (value: unknown) => `${JSON.stringify(value, null, 2)}\n`

const read = ['api', 'repos/{owner}/{repo}/releases/tags/v1.2.0']
const files = ['bifrost-module.json', 'module.js']
const flags = (...more: string[]) => ['--verify-tag', '--generate-notes', ...more]

// A module at version (1.2.0 by default) with any other files given, a fake gh, and a temp
// folder of the test's own for the release's private copies, as TMPDIR for as long as the test
// runs, so what's left there is only ever this release's. The shared temp folder holds other
// tests' folders that come and go while a test runs, release-workflow.test.ts's
// bifrost-release-workflow-* among them, which share the copies' prefix.
function setUp(
  t: TestContext,
  gh: FakeGhOptions = {},
  version = '1.2.0',
  more: Record<string, string> = {},
) {
  const root = tempModule(t, { 'bifrost-module.json': json(manifest({ version })), ...more })
  const fake = fakeGh(t, gh)
  const temp = mkdtempSync(join(tmpdir(), 'release-test-'))
  const shared = process.env.TMPDIR
  process.env.TMPDIR = temp
  t.onTestFinished(() => {
    if (shared === undefined) Reflect.deleteProperty(process.env, 'TMPDIR')
    else process.env.TMPDIR = shared
    rmSync(temp, { recursive: true, force: true })
  })
  return { root, fake, temp }
}

const refusal = (message: string) => ({ name: 'ReleaseError', message })

// The private copies' folders in a temp folder: the test's own from setUp, or a child's.
const leftovers = (folder: string) =>
  readdirSync(folder).filter(name => name.startsWith('bifrost-release-'))

// The fake's calls with each file gh was given by its name, as the folder of private copies the
// release gives gh is a new one every time (thePrivateCopiesGoWhenTheReleaseIsDone looks at it).
const shown = (fake: FakeGh) =>
  fake.calls().map(call => call.map(arg => (isAbsolute(arg) ? basename(arg) : arg)))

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

// The manifest can change after the early check of the tag and before the build reads it, and the
// tag is checked again against the manifest the build published, so nothing goes to gh and no
// private copies are made. attachRelease checks the tag before its first await, so the edit lands
// straight after the call.
test('aManifestEditedAfterTheEarlyTagCheckIsRefused', async t => {
  const { root, fake, temp } = setUp(t)
  const releasing = attachRelease('v1.2.0', { root, gh: fake.gh })
  writeFileSync(join(root, 'bifrost-module.json'), json(manifest({ version: '1.2.1' })))
  await assert.rejects(
    releasing,
    refusal(
      "The tag v1.2.0 doesn't match the manifest's version, 1.2.1, so nothing was released. " +
        'Tag the commit v1.2.1, or change the version and tag again.',
    ),
  )
  assert.deepEqual(fake.calls(), [])
  assert.deepEqual(leftovers(temp), [])
})

// The fake gives each file GitHub's checksum of what went up, so the release passing means each
// one matched the file that was built.
test('aNewReleaseGetsExactlyTheTwoFiles', async t => {
  const { root, fake } = setUp(t)
  await attachRelease('v1.2.0', { root, gh: fake.gh })
  const create = ['release', 'create', 'v1.2.0', ...files, '--verify-tag', '--generate-notes']
  assert.deepEqual(shown(fake), [read, create, read])
})

test('aTagWithoutTheVIsTakenToo', async t => {
  const { root, fake } = setUp(t)
  await attachRelease('1.2.0', { root, gh: fake.gh })
  assert.deepEqual(shown(fake)[1], ['release', 'create', '1.2.0', ...files, ...flags()])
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
  assert.deepEqual(shown(sampled.fake)[1], ['release', 'create', 'v1.2.0', ...files, ...flags()])
})

test('aReleaseThatAlreadyHasADifferentFileIsRefused', async t => {
  for (const name of ['module.js', 'bifrost-module.json']) {
    const assets = [
      { name: 'notes.txt', digest: null },
      { name, digest: `sha256:${'0'.repeat(64)}` },
    ]
    const { root, fake } = setUp(t, { release: { assets } })
    const message =
      `The release v1.2.0 already has a different ${name}. Bifrost won't use files that change ` +
      "on a tag it's seen, so make a new version instead."
    await assert.rejects(attachRelease('v1.2.0', { root, gh: fake.gh }), refusal(message))
    assert.deepEqual(fake.calls(), [read])
  }
})

// A file with no checksum could be anything, so nothing goes up beside it.
test('aReleaseWithAFileThatHasNoChecksumIsRefused', async t => {
  for (const name of ['module.js', 'bifrost-module.json']) {
    const { root, fake } = setUp(t, { release: { assets: [{ name, digest: null }] } })
    const message =
      `GitHub hasn't given ${name} a checksum, and Bifrost won't install a release ` +
      'without one.'
    await assert.rejects(attachRelease('v1.2.0', { root, gh: fake.gh }), refusal(message))
    assert.deepEqual(fake.calls(), [read])
  }
})

// The same tag can run twice, as when its workflow is run again or the first run stopped between
// GitHub and the end, and the version is still good as long as every file there is this build's.
test('aReleaseThatRunsAgainOverItsOwnFilesFinishes', async t => {
  const { root, fake } = setUp(t)
  const first = await attachRelease('v1.2.0', { root, gh: fake.gh })
  const before = fake.release()
  const again = await attachRelease('v1.2.0', { root, gh: fake.gh })
  assert.equal(again.codeSha256, first.codeSha256)
  assert.deepEqual(shown(fake).slice(3), [read])
  assert.deepEqual(fake.release(), before)
})

test('aReleaseWithOneOfItsFilesGetsOnlyTheOther', async t => {
  const made = setUp(t)
  await attachRelease('v1.2.0', { root: made.root, gh: made.fake.gh })
  const assets = made.fake.release()?.assets ?? []
  for (const name of files) {
    const there = assets.filter(asset => asset.name === name)
    const { root, fake } = setUp(t, { release: { assets: there } })
    await attachRelease('v1.2.0', { root, gh: fake.gh })
    const [missing = ''] = files.filter(file => file !== name)
    assert.deepEqual(shown(fake), [read, ['release', 'upload', 'v1.2.0', missing], read])
    const names = fake.release()?.assets.map(asset => asset.name)
    assert.deepEqual(names, [name, missing])
  }
})

test('aReleaseWithOneOfItsFilesAndADifferentOtherIsRefused', async t => {
  const made = setUp(t)
  await attachRelease('v1.2.0', { root: made.root, gh: made.fake.gh })
  const [manifestFile, codeFile] = made.fake.release()?.assets ?? []
  assert.ok(manifestFile !== undefined && codeFile !== undefined)
  const assets = [manifestFile, { ...codeFile, digest: `sha256:${'0'.repeat(64)}` }]
  const { root, fake } = setUp(t, { release: { assets } })
  await assert.rejects(attachRelease('v1.2.0', { root, gh: fake.gh }), /a different module\.js/)
  assert.deepEqual(fake.calls(), [read])
})

test('anEmptyExistingReleaseGetsTheFilesUploaded', async t => {
  // A release made by hand, or with other files on it, takes the two files.
  for (const assets of [[], [{ name: 'notes.txt', digest: null }]]) {
    const { root, fake } = setUp(t, { release: { assets } })
    await attachRelease('v1.2.0', { root, gh: fake.gh })
    assert.deepEqual(shown(fake), [read, ['release', 'upload', 'v1.2.0', ...files], read])
    assert.ok(!fake.calls().flat().includes('--clobber'))
  }
})

test('aPrereleaseVersionIsMarkedPrerelease', async t => {
  const { root, fake } = setUp(t, {}, '1.0.0-beta.1')
  await attachRelease('v1.0.0-beta.1', { root, gh: fake.gh })
  const create = ['release', 'create', 'v1.0.0-beta.1', ...files, ...flags('--prerelease')]
  assert.deepEqual(shown(fake)[1], create)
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

// MARK: What goes up is what the release built

// The files a call gave gh, by their full paths.
const given = (call: readonly string[]) => call.slice(3).filter(arg => !arg.startsWith('--'))

// A build into the same folder while the release waits on GitHub, as a second build or a dev
// session beside it can make, never changes what goes up: the release still gets both files of the
// build it made, under their own names, whether it's creating the release or adding to an empty
// one, and GitHub's checksums match them.
test.for([
  { path: 'creating the release', release: null },
  { path: 'adding to an empty release', release: { assets: [] } },
])('aBuildWhileTheReleaseWaitsNeverChangesWhatGoesUp ($path)', async ({ release }, t) => {
  const { root, fake } = setUp(t, { release, pause: 'api' })
  const releasing = attachRelease('v1.2.0', { root, gh: fake.gh })
  await fake.paused()
  const built = ['bifrost-module.json', 'module.js'].map(name =>
    readFileSync(join(root, 'dist', name)),
  )
  writeFileSync(join(root, 'bifrost-module.json'), json(manifest({ version: '1.2.1' })))
  writeFileSync(join(root, 'src', 'module.tsx'), `${code}console.log('1.2.1')\n`)
  const next = await buildModule({ root })
  assert.notEqual(next.codeSha256, sha256(built[1] as Buffer))
  fake.resume()
  await releasing
  const assets = fake.release()?.assets.map(({ name, digest }) => [name, digest])
  assert.deepEqual(assets, [
    ['bifrost-module.json', `sha256:${sha256(built[0] as Buffer)}`],
    ['module.js', `sha256:${sha256(built[1] as Buffer)}`],
  ])
})

// The release puts up copies of its own, kept apart from the out folder and gone once it's done,
// whether gh went up, failed or was stopped for taking too long. Only the call that hangs gets the
// short limit, as just starting the fake can take a while on a busy Mac.
test.for([
  { how: 'it went up', gh: {}, rejects: false, write: 120_000 },
  { how: 'creating failed', gh: { fail: 'release create' }, rejects: true, write: 120_000 },
  {
    how: 'uploading failed',
    gh: { release: { assets: [] }, fail: 'release upload' },
    rejects: true,
    write: 120_000,
  },
  { how: 'creating took too long', gh: { hang: 'release create' }, rejects: true, write: 1000 },
])('thePrivateCopiesGoWhenTheReleaseIsDone ($how)', async ({ gh, rejects, write }, t) => {
  const { root, fake } = setUp(t, gh)
  const releasing = attachRelease('v1.2.0', { root, gh: fake.gh, timeouts: { write } })
  if (rejects) await assert.rejects(releasing, { name: 'ReleaseError' })
  else await releasing
  const [, call = []] = fake.calls()
  const paths = given(call)
  assert.deepEqual(
    paths.map(path => basename(path)),
    ['bifrost-module.json', 'module.js'],
  )
  for (const path of paths) {
    assert.ok(isAbsolute(path) && relative(join(root, 'dist'), path).startsWith('..'), path)
    assert.ok(!existsSync(dirname(path)), `${dirname(path)} is still there`)
  }
})

// A release that a signal ends while gh runs, a Ctrl-C or a cancelled CI job, takes its private
// copies away too, and still ends as the signal would have. It runs in a Node of its own, with a
// temp folder of its own, so the test can signal it and see what's left there.
test.for(['SIGINT', 'SIGTERM'] as const)(
  'thePrivateCopiesGoWhenASignalEndsTheRelease (%s)',
  async (signal, t) => {
    const { root, fake } = setUp(t, { pause: 'release create' })
    const temp = mkdtempSync(join(tmpdir(), 'release-signal-'))
    t.onTestFinished(() => rmSync(temp, { recursive: true, force: true }))
    const release = join(import.meta.dirname, '..', 'src', 'release', 'index.ts')
    const driver = join(temp, 'release.ts')
    writeFileSync(
      driver,
      `import { attachRelease } from ${JSON.stringify(release)}\n` +
        "await attachRelease('v1.2.0', { root: process.argv[2], gh: process.argv[3] })\n",
    )
    const copies = join(temp, 'tmp')
    mkdirSync(copies)
    const child = spawn(process.execPath, [driver, root, fake.gh], {
      env: { ...process.env, TMPDIR: copies },
      stdio: 'ignore',
    })
    const ended = new Promise<NodeJS.Signals | null>(done =>
      child.once('exit', (_, by) => done(by)),
    )
    await fake.paused()
    assert.equal(leftovers(copies).length, 1)
    child.kill(signal)
    assert.equal(await ended, signal)
    assert.deepEqual(leftovers(copies), [])
    // The paused gh goes on once it's let go, and fails as its copies have gone, so the test waits
    // for it to end, not for a release that never comes, and it's gone before its folder is.
    fake.resume()
    await fake.finished()
    assert.equal(fake.release(), null, 'gh found the copies the signal took away')
  },
)
