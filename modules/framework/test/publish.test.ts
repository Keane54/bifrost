// Tests the publication a build ends with (src/build/publish.ts): the record that goes in last, the
// order the files go in, the marker that keeps a part-written folder from reading as a whole build
// or a legacy one, recovery, and the writer lock, in process and with the real writer stopped or
// paused in a process of its own (publish-stop.ts). Bifrost's own reader is held to the same
// folders in its PublicationStopTests and PublicationWriterTests; readsAs here is the contract as
// the writer sees it. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/publish.test.ts, from modules/.
import assert from 'node:assert/strict'
import { Buffer } from 'node:buffer'
import type { ChildProcessWithoutNullStreams } from 'node:child_process'
import { spawn, spawnSync } from 'node:child_process'
import {
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'

import type { TestContext } from 'vitest'
import { describe, onTestFinished, test } from 'vitest'

import { sha256 } from '../src/build/files.ts'
import type { PublicationFiles, PublishStep } from '../src/build/publish.ts'
import {
  holdLock,
  PublishError,
  publicationNames,
  publicationRecord,
  publish,
  publishCodes,
} from '../src/build/publish.ts'

const helper = join(import.meta.dirname, 'publish-stop.ts')
const names = publicationNames

// One build: its code, manifest and sample data, as bytes.
function build(code: string, version: string, sample: string | null): PublicationFiles {
  const codeBytes = Buffer.from(code)
  const manifest = { id: 'demo', version, codeSha256: sha256(codeBytes) }
  return {
    code: codeBytes,
    manifest: Buffer.from(`${JSON.stringify(manifest)}\n`),
    sample: sample === null ? null : Buffer.from(sample),
  }
}

const buildA = build('draw(1)', '1.0.0', '{"version":1}\n')
const buildB = build('draw(2)', '1.0.1', '{"version":1,"storage":{"n":2}}\n')

function folder(t: Pick<TestContext, 'onTestFinished'>): string {
  const root = mkdtempSync(join(tmpdir(), 'bifrost-publish-'))
  t.onTestFinished(() => rmSync(root, { recursive: true, force: true }))
  return join(root, 'dist')
}

const listing = (out: string) => readdirSync(out).sort()

// What a folder holds once a build with sample data is in, and one without, as listing sorts them.
const withSample = [names.manifest, names.record, names.code, names.sample]
const withoutSample = [names.manifest, names.record, names.code]

// What the folder reads as under the publication contract: complete when its record parses and
// every file matches it, incomplete when the marker's there or the record doesn't match, legacy
// with neither, and malformed or unsupported for a record it can't use.
type State = 'complete' | 'incomplete' | 'legacy' | 'malformed' | 'unsupported'

function readsAs(out: string): State {
  const recordPath = join(out, names.record)
  const marker = existsSync(join(out, names.marker))
  if (!existsSync(recordPath)) return marker ? 'incomplete' : 'legacy'
  let record: { format?: unknown; files?: Record<string, string | null> }
  try {
    record = JSON.parse(readFileSync(recordPath, 'utf8'))
  } catch {
    return marker ? 'incomplete' : 'malformed'
  }
  if (record.format !== 1) return marker ? 'incomplete' : 'unsupported'
  const matches = [names.code, names.manifest, names.sample].every(name => {
    const path = join(out, name)
    const hash = existsSync(path) && lstatSync(path).isFile() ? sha256(readFileSync(path)) : null
    return record.files?.[name] === hash
  })
  return matches ? 'complete' : 'incomplete'
}

// The build the folder holds, when it holds one of these whole.
function holding(out: string, ...builds: PublicationFiles[]): PublicationFiles | undefined {
  const bytes = (name: string) => {
    const path = join(out, name)
    return existsSync(path) ? readFileSync(path) : null
  }
  return builds.find(
    each =>
      bytes(names.code)?.equals(each.code) &&
      bytes(names.manifest)?.equals(each.manifest) &&
      (each.sample === null
        ? bytes(names.sample) === null
        : bytes(names.sample)?.equals(each.sample)),
  )
}

// Writes the build into the folder as an older SDK did, with no record.
function legacy(out: string, files: PublicationFiles) {
  mkdirSync(out, { recursive: true })
  writeFileSync(join(out, names.code), files.code)
  writeFileSync(join(out, names.manifest), files.manifest)
  if (files.sample !== null) writeFileSync(join(out, names.sample), files.sample)
}

// Each step a publication passes, with what the folder read as just after it.
async function steps(out: string, files: PublicationFiles) {
  const seen: [PublishStep, State][] = []
  await publish(out, files, { afterStep: step => void seen.push([step, readsAs(out)]) })
  return seen
}

// An interruption a test throws from a step, which the publication passes on as it is.
class Stopped extends Error {}

async function stoppedAt(out: string, files: PublicationFiles, at: PublishStep) {
  const stop = (step: PublishStep) => {
    if (step === at) throw new Stopped(step)
  }
  await assert.rejects(publish(out, files, { afterStep: stop }), Stopped)
}

const everyStep: PublishStep[] = [
  'locked',
  'recovered',
  'marked',
  'staged',
  'module.js',
  'sample-data.json',
  'bifrost-module.json',
  'committed',
  'cleaned',
]

test('aFirstPublicationReadsAsUnfinishedFromTheMarkerUntilTheRecord', async t => {
  const out = folder(t)
  assert.deepEqual(await steps(out, buildA), [
    ['locked', 'legacy'],
    ['recovered', 'legacy'],
    ['marked', 'incomplete'],
    ['staged', 'incomplete'],
    ['module.js', 'incomplete'],
    ['sample-data.json', 'incomplete'],
    ['bifrost-module.json', 'incomplete'],
    ['committed', 'complete'],
    ['cleaned', 'complete'],
  ])
  // Before the marker the folder holds nothing of the build, so it can't read as a module.
  assert.deepEqual(listing(out), withSample)
  assert.equal(readFileSync(join(out, names.record), 'utf8'), publicationRecord(buildA))
  assert.deepEqual(JSON.parse(readFileSync(join(out, names.record), 'utf8')), {
    format: 1,
    files: {
      'module.js': sha256(buildA.code),
      'bifrost-module.json': sha256(buildA.manifest),
      'sample-data.json': sha256(buildA.sample ?? Buffer.alloc(0)),
    },
  })
})

test('aFirstPublicationIntoALegacyFolderNeverReadsAsALegacyModuleHalfWay', async t => {
  const out = folder(t)
  legacy(out, buildA)
  assert.equal(readsAs(out), 'legacy')
  const seen = await steps(out, buildB)
  assert.deepEqual(seen, [
    ['locked', 'legacy'],
    ['recovered', 'legacy'],
    ['marked', 'incomplete'],
    ['staged', 'incomplete'],
    ['module.js', 'incomplete'],
    ['sample-data.json', 'incomplete'],
    ['bifrost-module.json', 'incomplete'],
    ['committed', 'complete'],
    ['cleaned', 'complete'],
  ])
  assert.equal(holding(out, buildB), buildB)
})

// At every stop the folder either reads as unfinished or holds one whole build, the build that was
// there until module.js goes and the new one from the record on, and the next publication recovers
// it: .staging and the marker go, and the build goes in whole.
test.each([
  { at: 'locked', reads: 'buildA' },
  { at: 'recovered', reads: 'buildA' },
  { at: 'marked', reads: 'buildA' },
  { at: 'staged', reads: 'buildA' },
  { at: 'module.js', reads: 'incomplete' },
  { at: 'sample-data.json', reads: 'incomplete' },
  { at: 'bifrost-module.json', reads: 'incomplete' },
  { at: 'committed', reads: 'buildB' },
  { at: 'cleaned', reads: 'buildB' },
] as const)(
  'a publication stopped after $at reads as $reads and recovers',
  async ({ at, reads }) => {
    const t = { onTestFinished }
    const out = folder(t)
    await publish(out, buildA)
    await stoppedAt(out, buildB, at)
    if (reads === 'incomplete') {
      assert.equal(readsAs(out), 'incomplete')
    } else {
      assert.equal(readsAs(out), 'complete')
      assert.equal(holding(out, buildA, buildB), reads === 'buildA' ? buildA : buildB)
    }
    // A stop lets the lock go, as the interruption passes through the publication.
    assert.ok(!existsSync(join(out, names.lock)))
    await publish(out, buildB)
    assert.equal(readsAs(out), 'complete')
    assert.equal(holding(out, buildB), buildB)
    assert.deepEqual(listing(out), withSample)
  },
)

test('theFilesGoInTheOrderModuleJsSampleDataManifestAndTheRecordLast', async t => {
  const out = folder(t)
  await publish(out, buildA)
  const order: PublishStep[] = []
  await publish(out, buildB, { afterStep: step => void order.push(step) })
  assert.deepEqual(order, everyStep)
})

test('theSameBuildWritesNothing', async t => {
  const out = folder(t)
  await publish(out, buildA)
  const before = [names.code, names.manifest, names.sample, names.record].map(name =>
    lstatSync(join(out, name)),
  )
  const order: PublishStep[] = []
  const published = await publish(out, buildA, { afterStep: step => void order.push(step) })
  assert.deepEqual(published.changed, [])
  assert.deepEqual(order, ['locked', 'recovered', 'cleaned'])
  const after = [names.code, names.manifest, names.sample, names.record].map(name =>
    lstatSync(join(out, name)),
  )
  for (const [index, stat] of after.entries()) {
    assert.equal(stat.ino, before[index]?.ino)
    assert.equal(stat.mtimeMs, before[index]?.mtimeMs)
  }
})

// module.js stays the same while the manifest and the sample data change, so it's left alone, and
// a sample file the new build hasn't got is unlinked in its turn.
test('unchangedFilesAreLeftAloneAndAGoneSampleIsUnlinked', async t => {
  const out = folder(t)
  await publish(out, buildA)
  const code = lstatSync(join(out, names.code))
  const sameCode = build('draw(1)', '1.0.1', null)
  const order: PublishStep[] = []
  const published = await publish(out, sameCode, { afterStep: step => void order.push(step) })
  assert.deepEqual(published.changed, [names.sample, names.manifest])
  assert.deepEqual(order, [
    'locked',
    'recovered',
    'marked',
    'staged',
    'sample-data.json',
    'bifrost-module.json',
    'committed',
    'cleaned',
  ])
  assert.equal(lstatSync(join(out, names.code)).ino, code.ino)
  assert.deepEqual(listing(out), withoutSample)
  assert.equal(readsAs(out), 'complete')
})

// A folder of an older SDK's build with the same bytes only gains its record.
test('aLegacyFolderWithTheSameBuildOnlyGainsItsRecord', async t => {
  const out = folder(t)
  legacy(out, buildA)
  const code = lstatSync(join(out, names.code))
  const published = await publish(out, buildA)
  assert.deepEqual(published.changed, [])
  assert.equal(lstatSync(join(out, names.code)).ino, code.ino)
  assert.equal(readsAs(out), 'complete')
})

test('theFolderIsNeverRemovedAndAnythingElseGoesAfterTheRecord', async t => {
  const out = folder(t)
  await publish(out, buildA)
  const dist = lstatSync(out).ino
  writeFileSync(join(out, 'old.js'), 'stale')
  mkdirSync(join(out, 'nested'))
  const seen: [PublishStep, boolean][] = []
  await publish(out, buildB, {
    afterStep: step => void seen.push([step, existsSync(join(out, 'old.js'))]),
  })
  assert.deepEqual(
    seen.filter(([, there]) => !there).map(([step]) => step),
    ['cleaned'],
  )
  assert.equal(lstatSync(out).ino, dist)
  assert.deepEqual(listing(out), withSample)
})

test('aStaleMarkerWithAMatchingRecordGoesWithoutAWrite', async t => {
  const out = folder(t)
  await publish(out, buildA)
  writeFileSync(join(out, names.marker), '')
  mkdirSync(join(out, names.staging))
  assert.equal(readsAs(out), 'complete')
  assert.deepEqual((await publish(out, buildA)).changed, [])
  assert.deepEqual(listing(out), withSample)
})

// A module's repo can carry a link in dist, as git keeps links, and building someone else's module
// runs none of their code, so the marker never writes through one: a link with the marker's name,
// to a file or to a folder, is replaced by the marker itself, and what it pointed at is left as it
// was. The marker reads as unfinished while it's there, as ever.
test.each(['a file', 'a folder'])('aMarkerLinkedTo %s is never written through', async kind => {
  const out = folder({ onTestFinished })
  mkdirSync(out)
  const victim = join(out, '..', kind === 'a file' ? 'victim.txt' : 'victim')
  if (kind === 'a file') writeFileSync(victim, 'keep me\n')
  else mkdirSync(victim)
  if (kind === 'a folder') writeFileSync(join(victim, 'kept.txt'), 'keep me\n')
  symlinkSync(victim, join(out, names.marker))
  let marker: string | null = null
  await publish(out, buildA, {
    afterStep: step => {
      if (step === 'marked') marker = lstatSync(join(out, names.marker)).isFile() ? 'file' : 'not'
    },
  })
  assert.equal(marker, 'file')
  if (kind === 'a file') assert.equal(readFileSync(victim, 'utf8'), 'keep me\n')
  else assert.deepEqual(readdirSync(victim), ['kept.txt'])
  assert.deepEqual(listing(out), withSample)
})

// A first publication that stops part way leaves its marker beside part of the new build, and the
// next one keeps that very file until its record's in, so the folder never has neither the marker
// nor a record while it holds a mix, which Bifrost would read as a legacy module. The test writes
// into the marker, so a new one can be told apart on any file system, even one that gives it the
// old one's inode.
test.each(['module.js', 'sample-data.json', 'bifrost-module.json'] as const)(
  'theMarkerAFirstPublicationLeftAfter %s staysUntilTheRecord',
  async at => {
    const out = folder({ onTestFinished })
    legacy(out, buildA)
    await stoppedAt(out, buildB, at)
    const marker = join(out, names.marker)
    writeFileSync(marker, 'left')
    const { ino } = lstatSync(marker)
    const kept: [PublishStep, boolean][] = []
    await publish(out, buildB, {
      afterStep: step => {
        const same = existsSync(marker) && lstatSync(marker).ino === ino
        kept.push([step, same && readFileSync(marker, 'utf8') === 'left'])
      },
    })
    assert.deepEqual(kept.at(-1), ['cleaned', false])
    const before = kept.slice(0, -1)
    assert.deepEqual(
      before.slice(0, 3).map(([step]) => step),
      ['locked', 'recovered', 'marked'],
    )
    assert.equal(before.at(-1)?.[0], 'committed')
    assert.deepEqual(
      before.filter(([, same]) => !same),
      [],
    )
    assert.equal(holding(out, buildB), buildB)
    assert.deepEqual(listing(out), withSample)
  },
)

// A folder with the marker's name, which a module's repo could carry, already marks the folder,
// and nothing is ever written into it, so it stays the marker until the record's in and then goes
// with whatever it holds.
test('aFolderWithTheMarkersNameIsTheMarkerUntilTheRecord', async t => {
  const out = folder(t)
  const marker = join(out, names.marker)
  mkdirSync(marker, { recursive: true })
  writeFileSync(join(marker, 'inside.txt'), 'kept until the record\n')
  const { ino } = lstatSync(marker)
  const seen: [PublishStep, boolean][] = []
  await publish(out, buildA, {
    afterStep: step => void seen.push([step, existsSync(marker) && lstatSync(marker).ino === ino]),
  })
  assert.deepEqual(
    seen.filter(([, same]) => !same).map(([step]) => step),
    ['cleaned'],
  )
  assert.deepEqual(listing(out), withSample)
})

test('aWriteThatFailsSaysCouldntUpdateAndLeavesTheFolderUnfinished', async t => {
  const out = folder(t)
  await publish(out, buildA)
  // A folder where module.js goes can't be renamed over.
  rmSync(join(out, names.code))
  mkdirSync(join(out, names.code, 'inside'), { recursive: true })
  const error = await publish(out, buildB, { folder: 'dist' }).then(
    () => assert.fail('the publication went ahead'),
    (thrown: unknown) => thrown,
  )
  assert.ok(error instanceof PublishError)
  assert.equal(error.code, publishCodes.writeFailed)
  assert.match(error.message, /^Couldn't update dist: /)
  assert.equal(error.details.folder, 'dist')
  assert.equal(typeof error.details.reason, 'string')
  assert.equal(readsAs(out), 'incomplete')
  assert.ok(!existsSync(join(out, names.lock)))
})

// MARK: The writer lock

test('aSecondWriterWaitsForTheFirst', async t => {
  const out = folder(t)
  let resume = () => {}
  const paused = new Promise<void>(resolve => {
    resume = resolve
  })
  let reached = () => {}
  const staged = new Promise<void>(resolve => {
    reached = resolve
  })
  const first = publish(out, buildA, {
    afterStep: async step => {
      if (step !== 'staged') return
      reached()
      await paused
    },
  })
  await staged
  const order: PublishStep[] = []
  const second = publish(out, buildB, { afterStep: step => void order.push(step) })
  await new Promise(resolve => setTimeout(resolve, 300))
  // The second hasn't touched the folder while the first holds it.
  assert.deepEqual(order, [])
  assert.equal(readsAs(out), 'incomplete')
  resume()
  await first
  await second
  assert.equal(order[0], 'locked')
  assert.equal(holding(out, buildA, buildB), buildB)
  assert.equal(readsAs(out), 'complete')
  assert.ok(!existsSync(join(out, names.lock)))
})

test('aSecondWriterRefusesOnceItsWaitRunsOut', async t => {
  const out = folder(t)
  let resume = () => {}
  const paused = new Promise<void>(resolve => {
    resume = resolve
  })
  const first = publish(out, buildA, {
    afterStep: async step => {
      if (step === 'locked') await paused
    },
  })
  await new Promise(resolve => setTimeout(resolve, 50))
  const error = await publish(out, buildB, { lockWait: 200, folder: 'dist' }).then(
    () => assert.fail('the second writer went ahead'),
    (thrown: unknown) => thrown,
  )
  assert.ok(error instanceof PublishError)
  assert.equal(error.code, publishCodes.locked)
  // It says who holds the folder, in words and in its details.
  const by = `another build or bifrost-module dev is using it (process ${process.pid})`
  assert.equal(error.message, `Couldn't update dist: ${by}.`)
  assert.deepEqual(error.details, {
    folder: 'dist',
    lock: names.lock,
    pid: process.pid,
    startedAt: new Date(performance.timeOrigin).toISOString(),
  })
  resume()
  await first
  assert.equal(holding(out, buildA), buildA)
})

// The pid of a process that has ended.
function deadPid(): number {
  const done = spawnSync(process.execPath, ['-e', ''])
  assert.equal(done.status, 0)
  return done.pid
}

test('aDeadWritersLockIsTakenOver', async t => {
  const out = folder(t)
  mkdirSync(out)
  const pid = deadPid()
  const lock = { pid, startedAt: new Date(Date.now() - 60_000).toISOString() }
  writeFileSync(join(out, names.lock), `${JSON.stringify(lock)}\n`)
  const started = Date.now()
  await publish(out, buildA, { lockWait: 5000 })
  assert.ok(Date.now() - started < 4000, 'it took the lock over rather than waiting it out')
  assert.equal(readsAs(out), 'complete')
  assert.ok(!existsSync(join(out, names.lock)))
})

// A live process that isn't the writer, as its start time isn't the lock's, has only been given
// the dead writer's pid.
// A read through the link says there's no file, while a new lock can't take its name.
test('aLinkToNothingWithTheLocksNameIsTakenOver', async t => {
  const out = folder(t)
  mkdirSync(out)
  symlinkSync(join(out, 'nowhere'), join(out, names.lock))
  // The loop this is about never lets a timer run, so it goes in a process that can be stopped.
  const { child, ended } = writer(out, buildA)
  t.onTestFinished(() => void child.kill('SIGKILL'))
  const stop = setTimeout(() => child.kill('SIGKILL'), 10_000)
  t.onTestFinished(() => clearTimeout(stop))
  assert.deepEqual(await ended, { code: 0, signal: null })
  assert.equal(holding(out, buildA), buildA)
  assert.deepEqual(listing(out), withSample)
})

// A read through the link says there's no file, while a new lock can't take its name.
test('aLinkToNothingWithTheLocksNameIsTakenOver', async t => {
  const out = folder(t)
  mkdirSync(out)
  symlinkSync(join(out, 'nowhere'), join(out, names.lock))
  // The loop this is about never lets a timer run, so it goes in a process that can be stopped.
  const { child, ended } = writer(out, buildA)
  t.onTestFinished(() => void child.kill('SIGKILL'))
  const stop = setTimeout(() => child.kill('SIGKILL'), 10_000)
  t.onTestFinished(() => clearTimeout(stop))
  assert.deepEqual(await ended, { code: 0, signal: null })
  assert.equal(holding(out, buildA), buildA)
  assert.deepEqual(listing(out), withSample)
})

test('aLockWhosePidWasGivenToAnotherProcessIsTakenOver', async t => {
  const out = folder(t)
  mkdirSync(out)
  const lock = { pid: process.pid, startedAt: '2001-01-01T00:00:00.000Z' }
  writeFileSync(join(out, names.lock), `${JSON.stringify(lock)}\n`)
  await publish(out, buildA, { lockWait: 1000 })
  assert.equal(readsAs(out), 'complete')
})

// ps gives another process's start to the second, from when its pid was exec'd, which for a
// version manager's shim is before Node starts, so a holder's ps start is never later than the
// start its lock gives, and a process that was given a dead writer's pid always started after it.
// This process's parent stands in for another live process; ps is refused in Bifrost's test
// sandbox, where the writer counts every live pid as alive, so these only run where ps works.
const psWorks =
  spawnSync('ps', ['-o', 'lstart=', '-p', String(process.ppid)], { encoding: 'utf8' }).status === 0

test.skipIf(!psWorks).each([
  {
    holder: 'a process that started after the lock it names',
    startedAt: '2001-01-01T00:00:00.000Z',
    held: false,
  },
  { holder: 'the holder, started before its lock says', startedAt: 'an hour from now', held: true },
])('a lock naming $holder is held: $held', async ({ startedAt, held }) => {
  const t = { onTestFinished }
  const out = folder(t)
  mkdirSync(out)
  const time =
    startedAt === 'an hour from now' ? new Date(Date.now() + 3_600_000).toISOString() : startedAt
  const lock = { pid: process.ppid, startedAt: time }
  writeFileSync(join(out, names.lock), `${JSON.stringify(lock)}\n`)
  const published = publish(out, buildA, { lockWait: 300 })
  if (!held) {
    await published
    assert.equal(readsAs(out), 'complete')
    return
  }
  const error = await published.then(
    () => assert.fail('the lock of a live holder was taken over'),
    (thrown: unknown) => thrown,
  )
  assert.ok(error instanceof PublishError)
  assert.equal(error.code, publishCodes.locked)
  assert.equal(error.details.pid, process.ppid)
  assert.ok(existsSync(join(out, names.lock)))
})

test.each([
  { lock: 'cut short', text: '{"pid":' },
  { lock: 'with a time that is no time', text: `{"pid":${process.ppid},"startedAt":"soon"}\n` },
])('a lock this writer cannot read, $lock, is taken over', async ({ text }) => {
  const t = { onTestFinished }
  const out = folder(t)
  mkdirSync(out)
  writeFileSync(join(out, names.lock), text)
  await publish(out, buildA, { lockWait: 1000 })
  assert.equal(readsAs(out), 'complete')
})

// The real writer in a process of its own, paused or stopped by publish-stop.ts.
function writer(out: string, files: PublicationFiles, ...flags: string[]) {
  const inputs = mkdtempSync(join(tmpdir(), 'bifrost-publish-inputs-'))
  writeFileSync(join(inputs, 'code'), files.code)
  writeFileSync(join(inputs, 'manifest'), files.manifest)
  if (files.sample !== null) writeFileSync(join(inputs, 'sample'), files.sample)
  const sample = files.sample === null ? '-' : join(inputs, 'sample')
  const args = [helper, out, join(inputs, 'code'), join(inputs, 'manifest'), sample, ...flags]
  const child = spawn(process.execPath, args, { stdio: 'pipe' })
  const lines = createInterface({ input: child.stdout })[Symbol.asyncIterator]()
  const ended = new Promise<{ code: number | null; signal: string | null }>(resolve => {
    child.on('exit', (code, signal) => resolve({ code, signal }))
  })
  ended.finally(() => rmSync(inputs, { recursive: true, force: true }))
  return { child, next: async () => (await lines.next()).value as string | undefined, ended }
}

function go(child: ChildProcessWithoutNullStreams) {
  child.stdin.write('go\n')
}

test('aLiveWriterInAnotherProcessHoldsTheFolderUntilItsDone', async t => {
  const out = folder(t)
  const other = writer(out, buildA, '--pause')
  t.onTestFinished(() => void other.child.kill('SIGKILL'))
  assert.equal(await other.next(), 'locked')
  go(other.child)
  assert.equal(await other.next(), 'recovered')
  go(other.child)
  assert.equal(await other.next(), 'marked')
  const error = await publish(out, buildB, { lockWait: 300 }).then(
    () => assert.fail('the second writer went ahead'),
    (thrown: unknown) => thrown,
  )
  assert.ok(error instanceof PublishError)
  assert.equal(error.code, publishCodes.locked)
  assert.equal(error.details.pid, other.child.pid)
  for (let line = 'marked'; !line.startsWith('published'); ) {
    go(other.child)
    line = (await other.next()) ?? 'published'
  }
  assert.deepEqual(await other.ended, { code: 0, signal: null })
  assert.equal(holding(out, buildA), buildA)
  await publish(out, buildB)
  assert.equal(holding(out, buildB), buildB)
})

test.each(['module.js', 'sample-data.json', 'bifrost-module.json'] as const)(
  'a writer killed after %s is recovered by the next one',
  async at => {
    const t = { onTestFinished }
    const out = folder(t)
    await publish(out, buildA)
    const killed = writer(out, buildB, '--stop', at)
    assert.equal(await killed.next(), `stopped ${at}`)
    assert.deepEqual(await killed.ended, { code: null, signal: 'SIGKILL' })
    assert.equal(readsAs(out), 'incomplete')
    assert.ok(existsSync(join(out, names.lock)), "the dead writer's lock stays")
    const started = Date.now()
    await publish(out, buildB, { lockWait: 5000 })
    assert.ok(Date.now() - started < 4000, 'the lock was taken over')
    assert.equal(readsAs(out), 'complete')
    assert.equal(holding(out, buildB), buildB)
    assert.deepEqual(listing(out), withSample)
  },
)

// MARK: A lock held across publications

// The lock as this process writes it, which a lock it holds names.
const thisProcess = { pid: process.pid, startedAt: new Date(performance.timeOrigin).toISOString() }
const lockIn = (out: string) => JSON.parse(readFileSync(join(out, names.lock), 'utf8'))

// The dev command holds the lock for its whole session, so publication after publication goes in
// without one waiting on the lock the session itself holds, and the lock stays between them.
test('aHeldLockServesEveryPublicationWithoutWaitingOnItself', async t => {
  const out = folder(t)
  const lock = await holdLock(out, { folder: 'dist' })
  t.onTestFinished(() => lock.release())
  const started = Date.now()
  for (const each of [buildA, buildB, buildA, buildB]) {
    await publish(out, each, { lock, lockWait: 5000, folder: 'dist' })
    assert.deepEqual(lockIn(out), thisProcess)
  }
  assert.ok(Date.now() - started < 4000, 'a publication waited on the lock its own session holds')
  assert.equal(holding(out, buildA, buildB), buildB)
  assert.equal(readsAs(out), 'complete')
  lock.release()
  assert.ok(!existsSync(join(out, names.lock)))
  assert.deepEqual(listing(out), withSample)
})

// Any other writer, even one in the same process, waits for a held lock and refuses once its wait
// runs out, naming the holder, and the folder keeps the session's build.
test('aWriterBesideAHeldLockWaitsAndThenRefuses', async t => {
  const out = folder(t)
  const lock = await holdLock(out)
  t.onTestFinished(() => lock.release())
  await publish(out, buildA, { lock })
  const started = Date.now()
  const error = await publish(out, buildB, { lockWait: 300, folder: 'dist' }).then(
    () => assert.fail('the second writer went ahead'),
    (thrown: unknown) => thrown,
  )
  assert.ok(Date.now() - started >= 300, 'it refused without waiting')
  assert.ok(error instanceof PublishError)
  assert.equal(error.code, publishCodes.locked)
  assert.deepEqual(error.details, { folder: 'dist', lock: names.lock, ...thisProcess })
  assert.equal(holding(out, buildA, buildB), buildA)
})

// A build in a process of its own, as `pnpm build` beside `pnpm dev` is, waits while the lock is
// held and goes ahead once it's let go, or refuses when its wait runs out first.
test('aWriterInAnotherProcessWaitsForAHeldLockOrRefuses', async t => {
  const out = folder(t)
  const lock = await holdLock(out)
  t.onTestFinished(() => lock.release())
  await publish(out, buildA, { lock })

  const refused = writer(out, buildB, '--lock-wait', '300')
  t.onTestFinished(() => void refused.child.kill('SIGKILL'))
  assert.equal((await refused.ended).code, 1)
  assert.equal(holding(out, buildA, buildB), buildA)

  const waiting = writer(out, buildB, '--lock-wait', '20000')
  t.onTestFinished(() => void waiting.child.kill('SIGKILL'))
  await new Promise(resolve => setTimeout(resolve, 500))
  assert.equal(holding(out, buildA, buildB), buildA, 'the other writer went ahead of the lock')
  lock.release()
  assert.equal(await waiting.next(), 'published module.js sample-data.json bifrost-module.json')
  assert.deepEqual(await waiting.ended, { code: 0, signal: null })
  assert.equal(holding(out, buildA, buildB), buildB)
})

// The folder can go while a session holds its lock, as when an author removes dist, and the next
// publication takes the lock again rather than run without one.
test('aHeldLockIsTakenAgainWhenTheFolderGoes', async t => {
  const out = folder(t)
  const lock = await holdLock(out)
  t.onTestFinished(() => lock.release())
  await publish(out, buildA, { lock })
  rmSync(out, { recursive: true })
  await publish(out, buildB, { lock, lockWait: 300 })
  assert.deepEqual(lockIn(out), thisProcess)
  assert.equal(holding(out, buildA, buildB), buildB)
  lock.release()
  assert.ok(!existsSync(join(out, names.lock)))
})

// Taking the lock for a session waits for a writer that has it, as a publication would.
test('holdingALockWaitsForTheWriterThatHasIt', async t => {
  const out = folder(t)
  let resume = () => {}
  const paused = new Promise<void>(resolve => {
    resume = resolve
  })
  const first = publish(out, buildA, {
    afterStep: async step => {
      if (step === 'locked') await paused
    },
  })
  await new Promise(resolve => setTimeout(resolve, 50))
  const error = await holdLock(out, { lockWait: 200, folder: 'dist' }).then(
    () => assert.fail('the lock was taken from a live writer'),
    (thrown: unknown) => thrown,
  )
  assert.ok(error instanceof PublishError)
  assert.equal(error.code, publishCodes.locked)
  const taking = holdLock(out, { lockWait: 5000 })
  resume()
  await first
  const lock = await taking
  t.onTestFinished(() => lock.release())
  assert.deepEqual(lockIn(out), thisProcess)
})

// dev holds the lock for as long as it's open and builds the same source to the same bytes, so a
// build beside it, such as the one in pnpm test, usually finds its own build in the folder already.
describe('aWriterThatFindsItsOwnBuildBesideAHeldLock', () => {
  // The folder's files with their times, and the folder's own, which a file made in it and taken
  // away again would change.
  const touched = (out: string) =>
    [out, ...listing(out).map(name => join(out, name))].map(path => {
      const { ino, mtimeMs, ctimeMs } = lstatSync(path)
      return [path, ino, mtimeMs, ctimeMs]
    })

  test.each([
    ['with sample data', buildB],
    ['without sample data', build('draw(3)', '1.0.2', null)],
  ])('finishesWithoutWaitingOrWriting %s', async (_, files) => {
    const t = { onTestFinished }
    const out = folder(t)
    const lock = await holdLock(out)
    t.onTestFinished(() => lock.release())
    await publish(out, files, { lock })
    const before = touched(out)
    const seen: PublishStep[] = []
    const beside = await publish(out, files, {
      lockWait: 300,
      afterStep: step => void seen.push(step),
    })
    assert.deepEqual(beside, { changed: [] })
    assert.deepEqual(seen, [], 'it went on to a step that writes')
    assert.deepEqual(touched(out), before)
    assert.deepEqual(lockIn(out), thisProcess)
  })

  test('finishesOnceTheHolderHasPublishedIt', async t => {
    const out = folder(t)
    const lock = await holdLock(out)
    t.onTestFinished(() => lock.release())
    await publish(out, buildA, { lock })
    const beside = publish(out, buildB, { lockWait: 20_000 })
    await new Promise(resolve => setTimeout(resolve, 150))
    await publish(out, buildB, { lock })
    assert.deepEqual(await beside, { changed: [] })
    assert.equal(holding(out, buildA, buildB), buildB)
  })

  // Whatever makes the folder anything but this build, finished, is the holder's to put right, so
  // the writer waits, refuses and leaves the folder as it found it.
  test.each<[string, (out: string) => void]>([
    ['another build', out => legacy(out, buildB)],
    ['a file of another build', out => writeFileSync(join(out, names.code), 'draw(9)')],
    ['no record', out => rmSync(join(out, names.record))],
    ['a record of another build', out => writeFileSync(join(out, names.record), '{}\n')],
    ['the marker', out => writeFileSync(join(out, names.marker), '')],
    ['a missing file', out => rmSync(join(out, names.manifest))],
    [
      'a link to the right bytes',
      out => {
        const elsewhere = join(out, '..', 'module.js')
        writeFileSync(elsewhere, buildA.code)
        rmSync(join(out, names.code))
        symlinkSync(elsewhere, join(out, names.code))
      },
    ],
  ])('refuses beside %s', async (_, change) => {
    const t = { onTestFinished }
    const out = folder(t)
    const lock = await holdLock(out)
    t.onTestFinished(() => lock.release())
    await publish(out, buildA, { lock })
    change(out)
    const before = touched(out)
    await assert.rejects(publish(out, buildA, { lockWait: 200 }), { code: publishCodes.locked })
    assert.deepEqual(touched(out), before)
  })
})
