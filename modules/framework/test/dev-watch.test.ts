// Tests the dev command's watcher (src/dev/watch.ts) on a real file system, with no stand-in for
// any source: a safe save, a write in place, a new source file the poll finds, a deleted file, a
// config change, one change told of many times giving one report, a change or hints during a look
// giving exactly one more look, a change held back from kqueue and FSEvents that the poll finds, a
// source folder removed or replaced, files that join the set, a missing path whose file comes, and
// the out folder, which is never watched. Each test holds back the sources it isn't about, so the
// one it's about has to carry the change alone. Each module sits in a temporary folder of its own,
// as a shared parent would hide a missing watch, and a write in place is one write call, as two
// could have a look fall between them. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/dev-watch.test.ts, from modules/.
import assert from 'node:assert/strict'
import { EventEmitter } from 'node:events'
import fs, {
  closeSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  realpathSync,
  renameSync,
  rmSync,
  unlinkSync,
  writeFileSync,
  writeSync,
} from 'node:fs'
import { syncBuiltinESMExports } from 'node:module'
import { tmpdir } from 'node:os'
import { join, relative } from 'node:path'

import { onTestFinished, test, vi } from 'vitest'

import type { ModuleWatcher, WatchOptions, WatchSet } from '../src/dev/watch.ts'
import { changedSince, watchModule } from '../src/dev/watch.ts'

const t = { onTestFinished }

// A module in a folder of its own, with a source file, a second one, a tsconfig and an out folder
// that already holds a build.
function module(): string {
  const parent = mkdtempSync(join(tmpdir(), 'bifrost-watch-'))
  onTestFinished(() => rmSync(parent, { recursive: true, force: true }))
  const root = join(realpathSync(parent), 'module')
  const files: Record<string, string> = {
    'src/module.tsx': 'one\n',
    'src/other.ts': 'other\n',
    'tsconfig.json': '{}\n',
    'dist/module.js': 'built\n',
  }
  for (const [name, text] of Object.entries(files)) {
    mkdirSync(join(root, name, '..'), { recursive: true })
    writeFileSync(join(root, name), text)
  }
  return root
}

function setOf(root: string): WatchSet {
  return {
    files: [join(root, 'tsconfig.json'), join(root, 'src', 'module.tsx')],
    folders: [join(root, 'src')],
    never: [join(root, 'dist')],
  }
}

// Writes over the file's start in one write call. The text is never shorter than what's there.
function writeInPlace(path: string, text: string) {
  const fd = openSync(path, 'r+')
  try {
    writeSync(fd, Buffer.from(text), 0, Buffer.byteLength(text), 0)
  } finally {
    closeSync(fd)
  }
}

// An editor's safe save: a new file beside it, renamed over the name.
function safeSave(path: string, text: string) {
  const temporary = join(path, '..', `.save-${process.pid}`)
  writeFileSync(temporary, text)
  renameSync(temporary, path)
}

const noPoll = { poll: false } as const
const kqueueOnly = { kqueue: true, fsevents: false, poll: false } as const

interface Watching {
  readonly watcher: ModuleWatcher
  // Each report, by paths from the module's folder.
  readonly reports: string[][]
}

// The watcher, once the look its first one asks for, after its new file watches reach the kernel,
// has been, so a test starts from a watcher with nothing to do.
async function watching(root: string, options: WatchOptions, set = setOf(root)): Promise<Watching> {
  const reports: string[][] = []
  const watcher = watchModule(
    set,
    paths => reports.push(paths.map(path => relative(root, path))),
    options,
  )
  t.onTestFinished(() => watcher.close())
  await settled()
  return { watcher, reports }
}

// Two turns of the event loop's check phase, by when a look the last one asked for has run.
async function settled() {
  for (let turn = 0; turn < 2; turn += 1) await new Promise(resolve => setImmediate(resolve))
}

async function until(condition: () => boolean, within = 5000): Promise<boolean> {
  const end = Date.now() + within
  while (!condition()) {
    if (Date.now() > end) return condition()
    await new Promise(resolve => setTimeout(resolve, 5))
  }
  return true
}

const pause = (ms: number) => new Promise(resolve => setTimeout(resolve, ms))

test('nothingIsReportedForWhatWasThereBeforeTheWatchStarted', async () => {
  const root = module()
  const { reports } = await watching(root, { sources: kqueueOnly })
  await pause(200)
  assert.deepEqual(reports, [])
})

test('aSafeSaveIsReportedAndTheWatchMovesToTheNewFile', async () => {
  const root = module()
  const { reports } = await watching(root, { sources: kqueueOnly })
  safeSave(join(root, 'src', 'module.tsx'), 'two\n')
  assert.ok(await until(() => reports.length === 1), 'the safe save was never reported')
  assert.deepEqual(reports, [['src/module.tsx']])
  // The watch is on the new file now, so a write in place to it is seen too.
  writeInPlace(join(root, 'src', 'module.tsx'), 'six\n')
  assert.ok(await until(() => reports.length === 2), 'the write to the new file was never reported')
  await pause(200)
  assert.deepEqual(reports, [['src/module.tsx'], ['src/module.tsx']])
})

// A change kqueue alone carries: a write in place, a file deleted and a config file changed, each
// reported once as the file it is.
test.each([
  {
    change: 'a write in place',
    file: 'src/other.ts',
    make: (root: string) => writeInPlace(join(root, 'src', 'other.ts'), 'again\n'),
  },
  {
    change: 'a deleted file',
    file: 'src/other.ts',
    make: (root: string) => unlinkSync(join(root, 'src', 'other.ts')),
  },
  {
    change: 'a config change',
    file: 'tsconfig.json',
    make: (root: string) => writeInPlace(join(root, 'tsconfig.json'), '{ }\n'),
  },
])('$change is reported', async ({ file, make }) => {
  const root = module()
  const { reports } = await watching(root, { sources: kqueueOnly })
  make(root)
  assert.ok(await until(() => reports.length === 1), `${file} was never reported`)
  await pause(200)
  assert.deepEqual(reports, [[file]])
})

test('aNewSourceFileIsFoundByThePoll', async () => {
  const root = module()
  const { reports } = await watching(root, {
    sources: { kqueue: false, fsevents: false, poll: true },
    pollInterval: 100,
  })
  mkdirSync(join(root, 'src', 'parts'))
  writeFileSync(join(root, 'src', 'parts', 'extra.ts'), 'extra\n')
  // Swap and backup files aren't sources.
  writeFileSync(join(root, 'src', '.module.tsx.swp'), 'swap\n')
  writeFileSync(join(root, 'src', 'module.tsx~'), 'backup\n')
  assert.ok(await until(() => reports.length === 1, 2000), 'the new file was never reported')
  await pause(300)
  assert.deepEqual(reports, [['src/parts/extra.ts']])
})

// A file the set always watches that isn't there yet, such as sample data, is reported when it
// comes, found by the poll, as no file watch can be on it.
test('aWatchedFileThatAppearsIsReported', async () => {
  const root = module()
  const set = setOf(root)
  const sample = join(root, 'sample-data.json')
  const { reports } = await watching(
    root,
    { sources: { ...kqueueOnly, poll: true }, pollInterval: 100 },
    {
      ...set,
      files: [...set.files, sample],
    },
  )
  writeFileSync(sample, '{}\n')
  assert.ok(await until(() => reports.length === 1, 2000), 'the new sample data was never reported')
  assert.deepEqual(reports, [['sample-data.json']])
})

test('oneChangeToldOfManyTimesIsReportedOnce', async () => {
  const root = module()
  const { watcher, reports } = await watching(root, { pollInterval: 50 })
  writeInPlace(join(root, 'src', 'module.tsx'), 'two\n')
  assert.ok(await until(() => reports.length === 1), 'the write was never reported')
  watcher.hint()
  watcher.hint()
  watcher.look()
  const looks = watcher.counts.looks
  // Several polls, and anything FSEvents says late, all find nothing new.
  assert.ok(await until(() => watcher.counts.looks >= looks + 4, 2000))
  assert.deepEqual(reports, [['src/module.tsx']])
})

test('aChangeDuringALookGivesExactlyOneMore', async () => {
  const root = module()
  let during = () => {}
  const { watcher, reports } = await watching(root, {
    sources: kqueueOnly,
    duringLook: () => during(),
  })
  // Written once the look has taken every snapshot, so only the file's watch can tell of it.
  during = () => {
    during = () => {}
    writeInPlace(join(root, 'src', 'other.ts'), 'later\n')
  }
  const before = watcher.counts.looks
  watcher.hint()
  assert.ok(await until(() => reports.length === 1), 'the write during the look was never found')
  await pause(300)
  assert.deepEqual(reports, [['src/other.ts']])
  assert.equal(watcher.counts.looks - before, 2)
})

test('hintsDuringALookGiveExactlyOneMore', async () => {
  const root = module()
  let during = () => {}
  const { watcher } = await watching(root, { sources: kqueueOnly, duringLook: () => during() })
  during = () => {
    during = () => {}
    for (let hint = 0; hint < 5; hint += 1) watcher.hint()
  }
  const before = watcher.counts.looks
  watcher.hint()
  await until(() => watcher.counts.looks - before >= 2)
  await pause(300)
  assert.equal(watcher.counts.looks - before, 2)
})

// With kqueue and FSEvents held back, every look comes from a tick of the poll, so the tick count
// when the report comes says which tick found it: the first after the write, or the one already on
// its way when the write landed. That holds however late a busy machine fires the timer, so the
// test counts ticks rather than timing them.
test('aChangeHeldBackFromKqueueAndFSEventsIsFoundByTheNextPoll', async () => {
  const root = module()
  const reports: string[][] = []
  const ticks: number[] = []
  const watcher: ModuleWatcher = watchModule(
    setOf(root),
    paths => {
      reports.push(paths.map(path => relative(root, path)))
      ticks.push(watcher.counts.hints)
    },
    { sources: { kqueue: false, fsevents: false, poll: true }, pollInterval: 200 },
  )
  t.onTestFinished(() => watcher.close())
  await settled()
  const before = watcher.counts.hints
  writeInPlace(join(root, 'src', 'module.tsx'), 'two\n')
  assert.ok(await until(() => reports.length === 1), 'the poll never found it')
  assert.deepEqual(reports, [['src/module.tsx']])
  const [found = Number.NaN] = ticks
  assert.ok(found - before <= 1, `found on tick ${found - before} after the write`)
})

// A source folder removed and made again, or replaced by another renamed over it, as a branch
// switch or a tool that writes a folder afresh can do: its new file is reported, and the file
// watch moves to it, so a write in place there is seen with the poll off. Renaming the folder
// tells no file watch, so a hint stands in for the poll that would find it.
test.each([
  {
    how: 'removed and made again',
    change: (src: string) => {
      rmSync(src, { recursive: true })
      mkdirSync(src)
      writeFileSync(join(src, 'module.tsx'), 'new\n')
    },
  },
  {
    how: 'replaced by a rename',
    change: (src: string) => {
      const fresh = `${src}.new`
      mkdirSync(fresh)
      writeFileSync(join(fresh, 'module.tsx'), 'new\n')
      renameSync(src, `${src}.old`)
      renameSync(fresh, src)
    },
  },
])('a source folder $how is followed', async ({ change }) => {
  const root = module()
  const src = join(root, 'src')
  const { watcher, reports } = await watching(root, { sources: kqueueOnly })
  change(src)
  watcher.hint()
  assert.ok(await until(() => reports.length >= 1), 'the new folder was never reported')
  assert.ok(reports.flat().includes('src/module.tsx'), JSON.stringify(reports))
  await settled()
  const before = reports.length
  writeInPlace(join(src, 'module.tsx'), 'newer\n')
  assert.ok(
    await until(() => reports.length > before),
    'the write to the new folder was never reported',
  )
  assert.deepEqual(reports.at(-1), ['src/module.tsx'])
})

// The out folder stays out even when the set names it or a file in it, so a publication there is
// never an edit, and nothing in it ever has a watch.
// The kept file counts only when it goes, once each time, and nothing holds it open.
test('theKeptFileIsReportedWhenItGoes', async () => {
  const root = module()
  const kept = join(root, 'dist', 'module.js')
  const { watcher, reports } = await watching(root, { pollInterval: 50 }, { ...setOf(root), kept })
  writeInPlace(kept, 'rebuilt\n')
  const looks = watcher.counts.looks
  assert.ok(await until(() => watcher.counts.looks >= looks + 4, 2000))
  assert.deepEqual(reports, [])
  assert.ok(!watcher.kqueueWatched().includes(kept))
  rmSync(join(root, 'dist'), { recursive: true })
  assert.ok(await until(() => reports.length === 1), 'the kept file going was never reported')
  const gone = watcher.counts.looks
  assert.ok(await until(() => watcher.counts.looks >= gone + 4, 2000))
  assert.deepEqual(reports, [['dist/module.js']])
})

test('theOutFolderIsNeverWatched', async () => {
  const root = module()
  const dist = join(root, 'dist')
  const set = setOf(root)
  const { watcher, reports } = await watching(
    root,
    { pollInterval: 50 },
    { ...set, files: [...set.files, join(dist, 'module.js')], folders: [...set.folders, dist] },
  )
  writeInPlace(join(dist, 'module.js'), 'rebuilt\n')
  writeFileSync(join(dist, 'bifrost-publication.json'), '{}\n')
  const looks = watcher.counts.looks
  assert.ok(await until(() => watcher.counts.looks >= looks + 4, 2000))
  assert.deepEqual(reports, [])
  assert.deepEqual(
    watcher.kqueueWatched().filter(path => !relative(dist, path).startsWith('..')),
    [],
  )
})

// A file the set takes in after a build is only reported when it changed after that build began,
// as the build read it before then.
test('aFileThatJoinsIsReportedOnlyWhenItChangedSinceTheBuildBegan', async () => {
  const root = module()
  const { watcher, reports } = await watching(root, { sources: kqueueOnly })
  const set = setOf(root)
  const shared = join(root, 'shared.ts')
  writeFileSync(shared, 'shared\n')
  watcher.watch({ ...set, files: [...set.files, shared] }, Date.now() + 60_000)
  assert.deepEqual(reports, [])
  watcher.watch(set)
  const began = Date.now() - 60_000
  watcher.watch({ ...set, files: [...set.files, shared] }, began)
  assert.deepEqual(reports, [['shared.ts']])
  // And once it's in, a change to it is reported as any other.
  writeInPlace(shared, 'changed\n')
  assert.ok(await until(() => reports.length === 2))
  assert.deepEqual(reports[1], ['shared.ts'])
})

// A volume with whole-second times (HFS+) gives an edit in the same second as the build's start a
// change time before the start, and one with two-second times (FAT) can give one from the second
// before, so a time with no part of a second counts when it isn't before the start rounded down to
// an even second. A file that may have changed after the start always counts, which at worst is one
// more build, while one from before that stays out. A time to the nanosecond, as APFS keeps, counts
// from the millisecond the build began, as it always has.
test('aWholeSecondChangeTimeInTheBuildsSecondCounts', () => {
  const ns = (milliseconds: number) => BigInt(milliseconds) * 1_000_000n
  // 295 ms into an even second.
  const start = 1_797_855_078_295
  assert.equal(changedSince(ns(1_797_855_078_000), start), true)
  assert.equal(changedSince(ns(1_797_855_078_000), start + 1_000), true)
  assert.equal(changedSince(ns(1_797_855_076_000), start), false)
  assert.equal(changedSince(ns(1_797_855_078_294) + 999_999n, start), false)
  assert.equal(changedSince(ns(1_797_855_078_295) + 123_456n, start), true)
})

test('aFileTheSetNoLongerHasIsDroppedWithoutAReport', async () => {
  const root = module()
  const { watcher, reports } = await watching(root, { sources: kqueueOnly })
  const set = setOf(root)
  watcher.watch({ ...set, files: [join(root, 'src', 'module.tsx')] })
  writeInPlace(join(root, 'tsconfig.json'), '{ }\n')
  await pause(200)
  watcher.look()
  assert.deepEqual(reports, [])
  assert.ok(!watcher.kqueueWatched().includes(join(root, 'tsconfig.json')))
})

// A path a build looked for and didn't find, here an import without its extension in a folder
// that isn't there either, is reported once when its file comes, by the poll alone and by FSEvents
// alone, while nothing else in the folder above it, or further in, is: the watcher never walks
// below that one folder.
test.for([
  { how: 'the poll alone', sources: { kqueue: false, fsevents: false, poll: true } },
  { how: 'FSEvents alone', sources: { kqueue: false, fsevents: true, poll: false } },
])('aMissingPathIsReportedWhenItsFileComes ($how)', async ({ sources }) => {
  const root = module()
  const labels = join(root, 'shared', 'labels')
  const { reports } = await watching(
    root,
    { sources, pollInterval: 50 },
    { ...setOf(root), missing: [labels] },
  )
  mkdirSync(join(root, 'other'))
  writeFileSync(join(root, 'other', 'labels.ts'), 'elsewhere\n')
  writeFileSync(join(root, 'notes.txt'), 'notes\n')
  await pause(400)
  assert.deepEqual(reports, [])
  mkdirSync(join(root, 'shared'))
  writeFileSync(join(root, 'shared', 'labels.ts'), 'labels\n')
  assert.ok(await until(() => reports.length >= 1, 10_000), 'the new file was never reported')
  await pause(400)
  assert.ok(
    reports.flat().every(path => path === 'shared/labels'),
    JSON.stringify(reports),
  )
  const last = reports.length
  writeFileSync(join(root, 'shared', 'other.ts'), 'other\n')
  await pause(400)
  assert.equal(reports.length, last)
})

// Once the next build reads the file a missing path stood for, it's watched as a file, and the
// change of how it's watched is no change to the file.
test('aMissingPathThatBecomesAFileIsNotReportedAgain', async () => {
  const root = module()
  const labels = join(root, 'shared', 'labels.ts')
  const set = { ...setOf(root), missing: [labels] }
  const { watcher, reports } = await watching(root, { sources: kqueueOnly }, set)
  mkdirSync(join(root, 'shared'))
  writeFileSync(labels, 'labels\n')
  watcher.look()
  assert.deepEqual(reports, [['shared/labels.ts']])
  const began = Date.now() + 1000
  watcher.watch({ ...setOf(root), files: [...set.files, labels] }, began)
  await settled()
  assert.deepEqual(reports, [['shared/labels.ts']])
  writeInPlace(labels, 'changed\n')
  assert.ok(await until(() => reports.length === 2), 'the change to the file was never reported')
})

test('closingStopsEveryReport', async () => {
  const root = module()
  const { watcher, reports } = await watching(root, { sources: noPoll, pollInterval: 50 })
  watcher.close()
  writeInPlace(join(root, 'src', 'module.tsx'), 'two\n')
  await pause(300)
  assert.deepEqual(reports, [])
  assert.deepEqual(watcher.kqueueWatched(), [])
})

// MARK: A watch the system refuses

// A file watch, an FSEvents stream or the watch on the folder above a missing path that the system
// refuses, as it does with EMFILE once descriptors run out, either by an error after the watch is
// made or by throwing at once. Each stands in for fs.watch through Node's own export, so the
// watcher's code is the real one, and time is Vitest's, so each retry's moment is exact. Nothing
// here uses up any real descriptor or loads the machine.
interface FakeWatch {
  attempts: number
  failing: boolean
  readonly made: (EventEmitter & { path: string; closed: boolean; close(): void })[]
}

function refusedWatch(how: 'an error' | 'a throw'): FakeWatch {
  const real = fs.watch
  const fake: FakeWatch = { attempts: 0, failing: true, made: [] }
  const refusal = () =>
    Object.assign(new Error('EMFILE: too many open files, watch'), { code: 'EMFILE' })
  const watch = (path: string, _options: unknown, listener: () => void) => {
    fake.attempts += 1
    if (fake.failing && how === 'a throw') throw refusal()
    const watcher = Object.assign(new EventEmitter(), {
      path,
      closed: false,
      close() {
        watcher.closed = true
      },
    })
    watcher.on('change', listener)
    fake.made.push(watcher)
    if (fake.failing) {
      queueMicrotask(() => {
        if (!watcher.closed) watcher.emit('error', refusal())
      })
    }
    return watcher
  }
  fs.watch = watch as unknown as typeof fs.watch
  syncBuiltinESMExports()
  onTestFinished(() => {
    fs.watch = real
    syncBuiltinESMExports()
  })
  vi.useFakeTimers({
    toFake: ['setTimeout', 'clearTimeout', 'setInterval', 'clearInterval', 'setImmediate', 'Date'],
  })
  return fake
}

// The three kinds of watch, each with only its own source on and the poll held back.
const watchModes = [
  {
    mode: 'a source folder',
    set: (root: string): WatchSet => ({ files: [], folders: [join(root, 'src')], never: [] }),
    sources: { kqueue: false, fsevents: true, poll: false },
    edit: (root: string) => writeFileSync(join(root, 'src', 'extra.ts'), 'extra\n'),
    reported: 'src/extra.ts',
  },
  {
    mode: 'the folder above a missing path',
    set: (root: string): WatchSet => ({
      files: [],
      folders: [],
      never: [],
      missing: [join(root, 'shared', 'labels.ts')],
    }),
    sources: { kqueue: false, fsevents: true, poll: false },
    edit: (root: string) => {
      mkdirSync(join(root, 'shared'))
      writeFileSync(join(root, 'shared', 'labels.ts'), 'labels\n')
    },
    reported: 'shared/labels.ts',
  },
  {
    mode: 'a file',
    set: (root: string): WatchSet => ({
      files: [join(root, 'src', 'module.tsx')],
      folders: [],
      never: [],
    }),
    sources: { kqueue: true, fsevents: false, poll: false },
    edit: (root: string) => writeInPlace(join(root, 'src', 'module.tsx'), 'edited\n'),
    reported: 'src/module.tsx',
  },
] as const

const refusals = ['an error', 'a throw'] as const
const eachRefusal = watchModes.flatMap(each => refusals.map(how => ({ ...each, how })))

// Runs what's due in the next ms of Vitest's time, and one millisecond more, as Vitest puts an
// immediate a timer asks for, as a hint's look is, a millisecond after that timer.
const advance = (ms: number) => vi.advanceTimersByTimeAsync(ms + 1)

// A watch the system keeps refusing is tried once, then again only on its own schedule, 1 s after
// the first refusal, 2 s after the second and 4 s after the third, never more often, however many
// hints come between, and the watcher looks only when something asks it to.
test.for(eachRefusal)(
  'aRefusedWatchOfAFolderOrFileIsTriedAgainOnlyOnItsSchedule ($mode, $how)',
  async ({ set, sources, how }) => {
    const root = module()
    const fake = refusedWatch(how)
    const watcher = watchModule(set(root), () => {}, { sources })
    t.onTestFinished(() => watcher.close())
    await advance(0)
    assert.equal(fake.attempts, 1)
    for (let hint = 0; hint < 10; hint += 1) watcher.hint()
    await advance(0)
    assert.equal(fake.attempts, 1, 'a hint tried the refused watch again at once')
    const looks = watcher.counts.looks
    assert.ok(looks <= 3, `${looks} looks`)
    const schedule: number[] = []
    for (let second = 1; second <= 8; second += 1) {
      await advance(1000)
      schedule.push(fake.attempts)
    }
    // After 1 s, 3 s and 7 s.
    assert.deepEqual(schedule, [2, 2, 3, 3, 3, 3, 4, 4])
    assert.ok(watcher.counts.looks - looks <= 8, `${watcher.counts.looks - looks} looks`)
  },
)

// While a watch is refused the poll still finds an edit, at its own interval, and once the system
// takes the watch again it tells of the next edit at once, and the refusals before count for
// nothing: a refusal after that waits 1 s again.
test.for(eachRefusal)(
  'editsAreFoundWhileAWatchIsRefusedAndOnceItsBack ($mode, $how)',
  async ({ set, sources, how, edit, reported }) => {
    const root = module()
    const fake = refusedWatch(how)
    const reports: string[][] = []
    const watcher = watchModule(
      set(root),
      paths => reports.push(paths.map(path => relative(root, path))),
      { sources: { ...sources, poll: true } },
    )
    t.onTestFinished(() => watcher.close())
    await advance(0)
    edit(root)
    await advance(1000)
    assert.deepEqual(reports, [[reported]])
    fake.failing = false
    const before = fake.attempts
    await advance(3000)
    assert.equal(fake.attempts, before + 1)
    const live = fake.made.filter(each => !each.closed)
    assert.equal(live.length, 1)
    // A change the system tells of is looked for at once, before the next poll.
    if (reported === 'src/module.tsx') writeInPlace(join(root, 'src', 'module.tsx'), 'again!!\n')
    else writeFileSync(join(root, ...reported.split('/')), 'again\n')
    live[0]?.emit('change', 'change', 'file')
    await advance(0)
    assert.equal(reports.length, 2)
    // It's been up for longer than its last wait, so a refusal now is a first one again.
    await advance(5000)
    const after = fake.attempts
    fake.failing = true
    live[0]?.emit('error', Object.assign(new Error('watch failed'), { code: 'EMFILE' }))
    await advance(990)
    assert.equal(fake.attempts, after)
    await advance(20)
    assert.equal(fake.attempts, after + 1)
  },
)

// A source folder whose stream the system refused is followed once it's replaced: the stream on
// the new folder comes at the next try, and tells of a file in it.
test('aRefusedFolderWatchComesBackOnAReplacedFolder', async () => {
  const root = module()
  const fake = refusedWatch('an error')
  const reports: string[][] = []
  const src = join(root, 'src')
  const watcher = watchModule(
    { files: [], folders: [src], never: [] },
    paths => reports.push(paths.map(path => relative(root, path))),
    { sources: { kqueue: false, fsevents: true, poll: false } },
  )
  t.onTestFinished(() => watcher.close())
  await advance(0)
  rmSync(src, { recursive: true })
  mkdirSync(src)
  writeFileSync(join(src, 'module.tsx'), 'new\n')
  fake.failing = false
  await advance(1000)
  assert.equal(fake.attempts, 2)
  assert.deepEqual(reports.flat().sort(), ['src/module.tsx', 'src/other.ts'])
  const [stream] = fake.made.filter(each => !each.closed)
  assert.equal(stream?.path, src)
  writeFileSync(join(src, 'more.ts'), 'more\n')
  stream?.emit('change', 'rename', 'more.ts')
  await advance(0)
  assert.deepEqual(reports.at(-1), ['src/more.ts'])
})

// An error from a watch that's already been replaced, as a file's is after a safe save moves its
// watch to the new file, or a folder's after the folder was replaced, says nothing about the watch
// there now: it's no refusal and asks for no look.
test.for([
  {
    mode: 'a file',
    set: (root: string): WatchSet => ({
      files: [join(root, 'src', 'module.tsx')],
      folders: [],
      never: [],
    }),
    sources: { kqueue: true, fsevents: false, poll: false },
    replace: (root: string) => safeSave(join(root, 'src', 'module.tsx'), 'two\n'),
  },
  {
    mode: 'a source folder',
    set: (root: string): WatchSet => ({ files: [], folders: [join(root, 'src')], never: [] }),
    sources: { kqueue: false, fsevents: true, poll: false },
    replace: (root: string) => {
      rmSync(join(root, 'src'), { recursive: true })
      mkdirSync(join(root, 'src'))
    },
  },
])('aLateErrorFromAReplacedWatchChangesNothing ($mode)', async ({ set, sources, replace }) => {
  const root = module()
  const fake = refusedWatch('an error')
  fake.failing = false
  const watcher = watchModule(set(root), () => {}, { sources })
  t.onTestFinished(() => watcher.close())
  await advance(0)
  const [first] = fake.made
  replace(root)
  watcher.hint()
  await advance(0)
  assert.equal(fake.attempts, 2)
  assert.equal(first?.closed, true)
  const hints = watcher.counts.hints
  first?.emit('error', Object.assign(new Error('late'), { code: 'EMFILE' }))
  await advance(60_000)
  assert.equal(fake.attempts, 2)
  assert.equal(watcher.counts.hints, hints)
  assert.equal(fake.made.filter(each => !each.closed).length, 1)
})

// Closing the watcher with a retry waiting drops the retry and every watch it made.
test.for(eachRefusal)('closingDropsAWaitingRetry ($mode, $how)', async ({ set, sources, how }) => {
  const root = module()
  const fake = refusedWatch(how)
  fake.failing = true
  const watcher = watchModule(set(root), () => {}, { sources })
  await advance(0)
  assert.equal(fake.attempts, 1)
  watcher.close()
  assert.equal(vi.getTimerCount(), 0)
  await advance(60_000)
  assert.equal(fake.attempts, 1)
  assert.ok(fake.made.every(each => each.closed))
})
