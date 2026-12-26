// Tests the dev command's session (src/dev/dev.ts) and its check worker (src/dev/check-worker.ts)
// in this process, on modules in temporary folders: each build is the build command's own, with
// the same bytes, the same refusals and the folder left as it was; a build a newer edit overtakes
// publishes nothing and exactly one more follows, even when only the session's own look finds the
// edit; a file a build reads for the first time and that changes while it runs stops it before it
// publishes; an edit outside src that the check read is built, after a refused build too; the
// session holds the out folder's lock for its life and never waits on it, while another writer
// waits or refuses; a failed write keeps the last build and the session goes on; nothing in the out
// folder starts a build; each build starts from the session's own environment; and the worker finds
// what the build's check finds, judged as a build judges it, while this thread stays free. The
// command's own output, and a worker that stops, are cli.test.ts's. Vitest runs this file as it
// is: pnpm exec vitest run framework/test/dev.test.ts, from modules/.
import assert from 'node:assert/strict'
import {
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  symlinkSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join, relative } from 'node:path'
import { pathToFileURL } from 'node:url'
import { BroadcastChannel } from 'node:worker_threads'

import { onTestFinished, test, vi } from 'vitest'

import { checkModule } from '../src/build/check.ts'
import { ModuleCompiler } from '../src/build/compiler/index.ts'
import { buildModule } from '../src/build/index.ts'
import { publicationNames, publish, publishCodes } from '../src/build/publish.ts'
import { CheckWorker } from '../src/dev/check-worker.ts'
import type { DevEvent, DevOptions, DevSession } from '../src/dev/dev.ts'
import { startDev } from '../src/dev/dev.ts'
import { answers, ask, channelName } from './fixtures/asking-hook.ts'
import { tempModule } from './temp-module.ts'

const t = { onTestFinished }

// The module's code with a label of its own, so each edit's build can be told apart.
const labelled = (label: string) =>
  `const panel: [string, number, string, object] = ['create', 1, 'Panel', { id: '${label}' }]\n` +
  "__bifrostSend([panel, ['append', 0, 1]])\n"

const typeError = "const count: number = 'one'\n__bifrostSend([count])\n"

interface Running {
  readonly session: DevSession
  readonly events: DevEvent[]
  // The next event after the ones already seen, once it comes.
  next(): Promise<DevEvent>
}

async function dev(root: string, options: Partial<DevOptions> = {}): Promise<Running> {
  const events: DevEvent[] = []
  let seen = 0
  const session = await startDev({ root, report: event => void events.push(event), ...options })
  t.onTestFinished(() => session.close())
  const next = async () => {
    const end = Date.now() + 20_000
    while (events.length <= seen) {
      if (Date.now() > end) assert.fail(`no event after ${seen}`)
      await new Promise(resolve => setTimeout(resolve, 5))
    }
    const event = events[seen] as DevEvent
    seen += 1
    return event
  }
  return { session, events, next }
}

const read = (root: string, name: string) => readFileSync(join(root, 'dist', name))

// Saves a file of the module, the code when it's left out, as an editor's safe save does, so the
// watcher sees one change, never a file cut short on its way to the new text.
function save(root: string, text: string, name = 'src/module.tsx') {
  const path = join(root, name)
  const temporary = join(path, '..', `.saving.${process.pid}`)
  writeFileSync(temporary, text)
  renameSync(temporary, path)
}
const pause = (ms: number) => new Promise(resolve => setTimeout(resolve, ms))

function built(event: DevEvent) {
  assert.equal(event.outcome, 'built', event.outcome === 'stopped' ? String(event.error) : '')
  return (event as Extract<DevEvent, { outcome: 'built' }>).built
}

function stopped(event: DevEvent): Error {
  assert.equal(event.outcome, 'stopped')
  return (event as Extract<DevEvent, { outcome: 'stopped' }>).error as Error
}

// A session's build publishes exactly what the build command publishes for the same module, and
// the edit after it is published the same way.
test('eachBuildPublishesWhatTheBuildCommandWould', async () => {
  const files = { 'src/module.tsx': labelled('main') }
  const root = tempModule(t, files)
  const running = await dev(root)
  const first = built(await running.next())
  const other = tempModule(t, files)
  const reference = await buildModule({ root: other })
  assert.equal(first.codeSha256, reference.codeSha256)
  for (const name of [publicationNames.code, publicationNames.manifest, publicationNames.record]) {
    assert.deepEqual(read(root, name), read(other, name), name)
  }
  assert.deepEqual(first.changed, ['module.js', 'bifrost-module.json'])

  save(root, labelled('edited'))
  const second = built(await running.next())
  writeFileSync(join(other, 'src', 'module.tsx'), labelled('edited'))
  assert.equal(second.codeSha256, (await buildModule({ root: other })).codeSha256)
  assert.match(read(root, publicationNames.code).toString(), /edited/)
})

// A type error stops the build with the build's own refusal and leaves the folder exactly as it
// was, and the edit that fixes it is published.
test('aTypeErrorLeavesTheFolderAsItWas', async () => {
  const root = tempModule(t, { 'src/module.tsx': labelled('main') })
  const running = await dev(root)
  built(await running.next())
  const before = readdirSync(join(root, 'dist')).map(name => [name, read(root, name)])
  save(root, typeError)
  const error = stopped(await running.next())
  assert.equal(error.name, 'CheckError')
  assert.equal(error.message, 'Type check failed. dist unchanged.')
  assert.deepEqual(
    readdirSync(join(root, 'dist')).map(name => [name, read(root, name)]),
    before,
  )
  save(root, labelled('fixed'))
  built(await running.next())
  assert.match(read(root, publicationNames.code).toString(), /fixed/)
})

// The check runs beside the bundle in a session, and its refusal still comes first, as a build's
// does, when the bundle step would refuse the same edit too.
test('aTypeErrorComesAheadOfABundleRefusalAsInABuild', async () => {
  const both =
    "import { x } from 'not-installed'\nconst count: number = 'one'\n__bifrostSend([x])\n"
  const root = tempModule(t, { 'src/module.tsx': labelled('main') })
  const running = await dev(root)
  built(await running.next())
  save(root, both)
  const error = stopped(await running.next())
  assert.equal(error.name, 'CheckError')
  const other = tempModule(t, { 'src/module.tsx': both })
  await assert.rejects(buildModule({ root: other }), { name: 'CheckError', message: error.message })
})

// A write that fails gives the publication's own refusal and leaves the folder reading as
// unfinished, so Bifrost carries on with the last build it verified, and the session goes on to
// publish the next edit once the write can work.
test('aFailedWriteKeepsTheLastBuildAndTheSessionGoesOn', async () => {
  const root = tempModule(t, { 'src/module.tsx': labelled('main') })
  const running = await dev(root)
  built(await running.next())
  const record = read(root, publicationNames.record)
  // A folder where module.js goes can't be renamed over.
  rmSync(join(root, 'dist', publicationNames.code))
  mkdirSync(join(root, 'dist', publicationNames.code, 'inside'), { recursive: true })
  save(root, labelled('blocked'))
  const error = stopped(await running.next())
  assert.equal(error.name, 'PublishError')
  assert.match(error.message, /^Couldn't update dist: \S/)
  assert.equal((error as Error & { code: string }).code, publishCodes.writeFailed)
  assert.deepEqual(read(root, publicationNames.record), record)
  assert.ok(readdirSync(join(root, 'dist')).includes(publicationNames.marker))

  rmSync(join(root, 'dist', publicationNames.code), { recursive: true })
  save(root, labelled('unblocked'))
  built(await running.next())
  assert.match(read(root, publicationNames.code).toString(), /unblocked/)
  assert.ok(!readdirSync(join(root, 'dist')).includes(publicationNames.marker))
})

// A save the watcher hears of many times, as a write in place is (cut short, then written) and
// every poll after it, gives one build.
test('oneSaveToldOfManyTimesGivesOneBuild', async () => {
  const root = tempModule(t, { 'src/module.tsx': labelled('main') })
  const running = await dev(root, { watch: { pollInterval: 50 } })
  built(await running.next())
  writeFileSync(join(root, 'src', 'module.tsx'), labelled('in place'))
  built(await running.next())
  await pause(600)
  assert.deepEqual(
    running.events.map(event => event.outcome),
    ['built', 'built'],
  )
  assert.match(read(root, publicationNames.code).toString(), /in place/)
})

// The session looks at the files once more before it bundles and before it publishes, so an edit
// made while a build runs stops it even when no source tells of the edit: every one is held back
// here, and the session's own look is all that finds it.
test('anEditOnlyTheSessionsOwnLookFindsStillStopsTheBuild', async () => {
  const root = tempModule(t, { 'src/module.tsx': labelled('main') })
  const running = await dev(root, {
    watch: { sources: { kqueue: false, fsevents: false, poll: false } },
    hold: async generation => {
      if (generation === 1) save(root, labelled('edited'))
    },
  })
  const overtaken = await running.next()
  assert.equal(overtaken.outcome, 'outdated')
  built(await running.next())
  assert.match(read(root, publicationNames.code).toString(), /edited/)
  assert.deepEqual(
    running.events.map(event => event.outcome),
    ['outdated', 'built'],
  )
})

// What the type check reads is watched as well as what the bundle reads, so an edit outside src is
// built: here a fix to a file in lib after the check refused the first build for it, which never
// went ahead to say what it read, and a change to a file only a type import reaches, which the
// bundle never reads, and which now makes the module one a build refuses.
const usesHelper = "import { label } from '../lib/helper.ts'\n__bifrostSend([label])\n"

test('aFixOutsideSrcAfterARefusedBuildIsBuilt', async () => {
  const root = tempModule(t, {
    'src/module.tsx': usesHelper,
    'lib/helper.ts': "export const label: number = 'one'\n",
    'extra/more.ts': "export const more: number = 'two'\n",
  })
  const running = await dev(root)
  const error = stopped(await running.next())
  assert.equal(error.name, 'CheckError')
  save(root, 'export const label: number = 1\n', 'lib/helper.ts')
  built(await running.next())
  // And a refused edit that first brings in another file outside src watches that one too.
  save(root, "import { more } from '../extra/more.ts'\n__bifrostSend([more])\n")
  assert.equal(stopped(await running.next()).name, 'CheckError')
  save(root, 'export const more: number = 2\n', 'extra/more.ts')
  built(await running.next())
  assert.deepEqual(
    running.events.map(event => event.outcome),
    ['stopped', 'built', 'stopped', 'built'],
  )
})

// A module in a pnpm workspace, beside a package it's linked to, whose code is JavaScript, so only
// the bundle reads it.
function linkedModule(code: string): { readonly root: string; readonly workspace: string } {
  const workspace = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-workspace-')))
  t.onTestFinished(() => rmSync(workspace, { recursive: true, force: true }))
  const root = join(workspace, 'demo')
  const files = {
    'package.json': JSON.stringify({ name: 'demo', dependencies: { rows: 'workspace:*' } }),
    'src/module.tsx': "import { rows } from 'rows'\n__bifrostSend([rows])\n",
  }
  renameSync(tempModule(t, files), root)
  const shared = {
    'pnpm-workspace.yaml': "packages: ['*']\n",
    'pnpm-lock.yaml': "lockfileVersion: '9.0'\n",
    'rows/package.json': JSON.stringify({ name: 'rows', type: 'module', main: 'index.js' }),
    'rows/index.js': code,
    'rows/index.d.ts': 'export declare const rows: number\n',
    'rows/node_modules/left/package.json': JSON.stringify({ name: 'left', main: 'index.js' }),
    'rows/node_modules/left/index.js': 'exports.left = 1\n',
  }
  for (const [name, text] of Object.entries(shared)) {
    mkdirSync(join(workspace, name, '..'), { recursive: true })
    writeFileSync(join(workspace, name), text)
  }
  mkdirSync(join(root, 'node_modules'))
  symlinkSync(join(workspace, 'rows'), join(root, 'node_modules', 'rows'))
  return { root, workspace }
}

// What only a refused bundle read is watched all the same, so the fix is built without a save in
// the module: here a linked package's code, which the type check never reads.
test('aFixInALinkedPackageAfterARefusedBundleIsBuilt', async () => {
  const { root, workspace } = linkedModule("import './nothere.js'\nexport const rows = 1\n")
  const running = await dev(root)
  assert.equal(stopped(await running.next()).name, 'BuildError')
  save(workspace, 'export const rows = 2\n', 'rows/index.js')
  built(await running.next())
  save(workspace, "import 'nothere'\nexport const rows = 3\n", 'rows/index.js')
  assert.equal(stopped(await running.next()).name, 'BuildError')
  save(workspace, 'export const rows = 4\n', 'rows/index.js')
  built(await running.next())
})

// What the linked package declares decides whether the bundle takes what it imports, so its
// package.json is watched as well as its code.
test('aDependencyALinkedPackageGainsIsBuilt', async () => {
  const code = "import { left } from 'left'\nexport const rows = left\n"
  const { root, workspace } = linkedModule(code)
  const running = await dev(root)
  assert.match(String(stopped(await running.next()).name), /^BuildError$/)
  const declared = { name: 'rows', type: 'module', main: 'index.js', dependencies: { left: '1' } }
  save(workspace, JSON.stringify(declared), 'rows/package.json')
  built(await running.next())
})

// In a workspace an install writes its lockfile and its record at the root, not in the module.
test.each(['pnpm-lock.yaml', 'node_modules/.modules.yaml', 'pnpm-workspace.yaml'])(
  'anInstallAtTheWorkspacesRootIsBuilt (%s)',
  async name => {
    const { root, workspace } = linkedModule('export const rows = 1\n')
    const running = await dev(root)
    built(await running.next())
    mkdirSync(join(workspace, 'node_modules'), { recursive: true })
    save(workspace, 'installed: true\n', name)
    built(await running.next())
  },
)

// A refused build never stops a file being watched, even one it didn't read itself, as a build
// that's refused can stop short of what the next one will read.
test('aRefusedBuildNeverStopsAFileBeingWatched', async () => {
  const root = tempModule(t, {
    'src/module.tsx': usesHelper,
    'lib/helper.ts': 'export const label: number = 1\n',
  })
  const running = await dev(root)
  built(await running.next())
  save(root, typeError)
  assert.equal(stopped(await running.next()).name, 'CheckError')
  save(root, 'export const label: number = 2\n', 'lib/helper.ts')
  assert.equal(stopped(await running.next()).name, 'CheckError')
})

test('aChangeToAFileOnlyTheCheckReadsIsBuilt', async () => {
  const root = tempModule(t, {
    'src/module.tsx':
      "import type { Label } from '../types/label.ts'\nconst label: Label = 1\n" +
      '__bifrostSend([label])\n',
    'types/label.ts': 'export type Label = number\n',
  })
  const running = await dev(root)
  const first = built(await running.next())
  assert.deepEqual(Object.keys(first.inputs), ['src/module.tsx'])
  save(root, 'export type Label = string\n', 'types/label.ts')
  const error = stopped(await running.next())
  assert.equal(error.name, 'CheckError')
  await assert.rejects(buildModule({ root }), { name: 'CheckError' })
})

// A file the build reads for the first time, and that's edited while the build runs, makes it
// outdated before it publishes, as the watch set the session had when the build began didn't have
// the file: at start-up nothing goes into dist, and for an import a later edit brings in, the last
// build stays as it was. The build after it is refused for the edit, and the fix is built once.
const usesLabels = "import { label } from '../shared/labels.ts'\n__bifrostSend([label])\n"
const labels = (value: string) => `export const label: string = ${value}\n`

test('aHelperEditedWhileTheFirstBuildRunsPublishesNothing', async () => {
  const root = tempModule(t, {
    'src/module.tsx': usesLabels,
    'shared/labels.ts': labels("'one'"),
  })
  const running = await dev(root, {
    hold: async generation => {
      if (generation === 1) save(root, labels('23'), 'shared/labels.ts')
    },
  })
  assert.equal((await running.next()).outcome, 'outdated')
  assert.equal(stopped(await running.next()).name, 'CheckError')
  assert.ok(!readdirSync(join(root, 'dist')).includes(publicationNames.code))
  save(root, labels("'two'"), 'shared/labels.ts')
  built(await running.next())
  assert.match(read(root, publicationNames.code).toString(), /two/)
  await pause(500)
  assert.deepEqual(
    running.events.map(event => event.outcome),
    ['outdated', 'stopped', 'built'],
  )
})

test('aHelperALaterImportBringsInIsCheckedBeforeTheBuildPublishes', async () => {
  const root = tempModule(t, {
    'src/module.tsx': labelled('main'),
    'shared/labels.ts': labels("'one'"),
  })
  let edited = false
  const running = await dev(root, {
    hold: async generation => {
      if (generation === 1 || edited) return
      edited = true
      save(root, labels('23'), 'shared/labels.ts')
    },
  })
  built(await running.next())
  const before = readdirSync(join(root, 'dist')).map(name => [name, read(root, name)])
  save(root, usesLabels)
  assert.equal((await running.next()).outcome, 'outdated')
  assert.equal(stopped(await running.next()).name, 'CheckError')
  assert.deepEqual(
    readdirSync(join(root, 'dist')).map(name => [name, read(root, name)]),
    before,
  )
  save(root, labels("'two'"), 'shared/labels.ts')
  built(await running.next())
  assert.match(read(root, publicationNames.code).toString(), /two/)
  await pause(500)
  assert.deepEqual(
    running.events.map(event => event.outcome),
    ['built', 'outdated', 'stopped', 'built'],
  )
})

// A local import that isn't there yet stops the build with TypeScript's TS2307, and making the
// file, in a folder that wasn't there either, is enough to build again, once: the poll finds it on
// its own, and so do the file system's events with the poll held back. While nothing changes, the
// session finds nothing to build.
test.for([
  { how: 'the poll alone', sources: { kqueue: false, fsevents: false, poll: true } },
  { how: 'the events alone', sources: { kqueue: true, fsevents: true, poll: false } },
])('aMissingImportThatAppearsIsBuiltOnce ($how)', async ({ sources }) => {
  const root = tempModule(t, { 'src/module.tsx': usesLabels })
  const running = await dev(root, { watch: { sources, pollInterval: 50 } })
  const error = stopped(await running.next()) as Error & { diagnostics: { code: string }[] }
  assert.deepEqual(
    error.diagnostics.map(each => each.code),
    ['TS2307'],
  )
  await pause(500)
  assert.equal(running.events.length, 1)
  mkdirSync(join(root, 'shared'))
  writeFileSync(join(root, 'shared', 'labels.ts'), labels("'one'"))
  built(await running.next())
  assert.match(read(root, publicationNames.code).toString(), /one/)
  await pause(500)
  assert.deepEqual(
    running.events.map(event => event.outcome),
    ['stopped', 'built'],
  )
})

// A helper a build reads for the first time and that's gone by the time it would publish makes the
// build outdated, as a gone file is a change too, never a path that was always missing: at
// start-up nothing goes into dist, and for an import a later edit brings in, the last build stays
// as it was. The build after it is refused for the missing import, and nothing more happens until
// the helper comes back, which is built once. A type-only import is read by the check alone and
// is gone straight after it; a value import is read by the bundle as well, so it goes only once
// the bundle has read it, which the hold waits for rather than for any time.
const helpers = [
  {
    kind: 'a type-only import',
    uses:
      "import type { Label } from '../shared/labels.ts'\nconst label: Label = 'one'\n" +
      '__bifrostSend([label])\n',
    helper: 'export type Label = string\n',
    afterTheBundle: false,
  },
  {
    kind: 'a value import',
    uses: usesLabels,
    helper: labels("'one'"),
    afterTheBundle: true,
  },
]

// The hold for the build that first reads the helper: it takes the helper away once the check has
// read it, and for a value import once the bundle has read it too.
const takeAway =
  (path: string, afterTheBundle: boolean, first: (generation: number) => boolean) =>
  async (generation: number, bundled?: Promise<void>) => {
    if (!first(generation)) return
    if (afterTheBundle) await bundled
    unlinkSync(path)
  }

test.for(helpers)(
  'aHelperGoneBeforeTheFirstBuildPublishesPublishesNothing ($kind)',
  async ({ uses, helper, afterTheBundle }) => {
    const root = tempModule(t, { 'src/module.tsx': uses, 'shared/labels.ts': helper })
    const path = join(root, 'shared', 'labels.ts')
    const running = await dev(root, {
      hold: takeAway(path, afterTheBundle, generation => generation === 1),
    })
    assert.equal((await running.next()).outcome, 'outdated')
    const error = stopped(await running.next()) as Error & { diagnostics: { code: string }[] }
    assert.deepEqual(
      error.diagnostics.map(each => each.code),
      ['TS2307'],
    )
    assert.ok(!readdirSync(join(root, 'dist')).includes(publicationNames.code))
    await pause(500)
    assert.equal(running.events.length, 2)
    writeFileSync(path, helper)
    built(await running.next())
    await pause(500)
    assert.deepEqual(
      running.events.map(event => event.outcome),
      ['outdated', 'stopped', 'built'],
    )
  },
)

test.for(helpers)(
  'aHelperALaterImportBringsInThatsGoneBeforeItPublishesPublishesNothing ($kind)',
  async ({ uses, helper, afterTheBundle }) => {
    const root = tempModule(t, { 'src/module.tsx': labelled('main'), 'shared/labels.ts': helper })
    const path = join(root, 'shared', 'labels.ts')
    let taken = false
    const running = await dev(root, {
      hold: takeAway(path, afterTheBundle, generation => {
        if (generation === 1 || taken) return false
        taken = true
        return true
      }),
    })
    built(await running.next())
    const before = readdirSync(join(root, 'dist')).map(name => [name, read(root, name)])
    save(root, uses)
    assert.equal((await running.next()).outcome, 'outdated')
    assert.equal(stopped(await running.next()).name, 'CheckError')
    assert.deepEqual(
      readdirSync(join(root, 'dist')).map(name => [name, read(root, name)]),
      before,
    )
    await pause(500)
    assert.equal(running.events.length, 3)
    writeFileSync(path, helper)
    built(await running.next())
    await pause(500)
    assert.deepEqual(
      running.events.map(event => event.outcome),
      ['built', 'outdated', 'stopped', 'built'],
    )
  },
)

// Edits made while a build runs make it outdated: it publishes nothing, and exactly one more build
// follows, of the last edit, however many came.
test('aBuildANewerEditOvertakesPublishesNothingAndExactlyOneMoreFollows', async () => {
  const root = tempModule(t, { 'src/module.tsx': labelled('main') })
  let release = () => {}
  const held = new Promise<void>(resolve => {
    release = resolve
  })
  let reached = (_generation: number) => {}
  const holding = new Promise<number>(resolve => {
    reached = resolve
  })
  // The build after the first, held once its check is done.
  let holds = 1
  const running = await dev(root, {
    hold: async generation => {
      if (generation === 1 || holds === 0) return
      holds -= 1
      reached(generation)
      await held
    },
  })
  built(await running.next())
  const record = read(root, publicationNames.record)
  save(root, labelled('first'))
  const generation = await holding
  for (const label of ['second', 'third', 'fourth']) {
    save(root, labelled(label))
    await pause(30)
  }
  release()
  const overtaken = await running.next()
  assert.equal(overtaken.outcome, 'outdated')
  assert.equal(overtaken.generation, generation)
  assert.deepEqual(read(root, publicationNames.record), record, 'the outdated build published')
  const last = built(await running.next())
  assert.match(read(root, publicationNames.code).toString(), /fourth/)
  assert.ok(last.changed.includes('module.js'))
  await pause(500)
  assert.deepEqual(
    running.events.map(event => event.outcome),
    ['built', 'outdated', 'built'],
  )
})

// The session takes the out folder's lock once and holds it until it stops: build after build goes
// in without waiting on it, and any other writer waits and refuses while it's held.
test('theSessionHoldsTheLockForItsLifeAndNeverWaitsOnIt', async () => {
  const root = tempModule(t, { 'src/module.tsx': labelled('main') })
  const running = await dev(root, { lockWait: 5000 })
  const lockFile = join(root, 'dist', publicationNames.lock)
  const holder = { pid: process.pid, startedAt: new Date(performance.timeOrigin).toISOString() }
  built(await running.next())
  for (const label of ['one', 'two', 'three']) {
    save(root, labelled(label))
    const each = built(await running.next())
    assert.ok(each.timings.publish < 2500, `publishing took ${each.timings.publish} ms`)
    assert.deepEqual(JSON.parse(readFileSync(lockFile, 'utf8')), holder)
  }
  const code = read(root, publicationNames.code)
  const other = { code: Buffer.from('other'), manifest: Buffer.from('{}\n'), sample: null }
  await assert.rejects(publish(join(root, 'dist'), other, { lockWait: 300 }), {
    code: publishCodes.locked,
  })
  assert.deepEqual(read(root, publicationNames.code), code)
  await running.session.close()
  assert.ok(!readdirSync(join(root, 'dist')).includes(publicationNames.lock))
})

// A publication into the out folder, by the session or anything else, is never an edit.
test('aChangeInTheOutFolderStartsNoBuild', async () => {
  const root = tempModule(t, { 'src/module.tsx': labelled('main') })
  const running = await dev(root, { watch: { pollInterval: 50 } })
  built(await running.next())
  writeFileSync(join(root, 'dist', 'module.js'), 'rewritten by hand')
  writeFileSync(join(root, 'dist', 'extra.txt'), 'more')
  await pause(500)
  assert.equal(running.events.length, 1)
})

// Bifrost can't find a module whose dist somebody has deleted, so it's built again rather than wait
// for the next save, and the session has its lock there again.
test('deletingTheOutFolderBuildsAgain', async () => {
  const root = tempModule(t, { 'src/module.tsx': labelled('main') })
  const running = await dev(root, { watch: { pollInterval: 50 } })
  built(await running.next())
  const code = read(root, publicationNames.code)
  rmSync(join(root, 'dist'), { recursive: true })
  built(await running.next())
  assert.deepEqual(read(root, publicationNames.code), code)
  assert.ok(readdirSync(join(root, 'dist')).includes(publicationNames.lock))
  await pause(500)
  assert.equal(running.events.length, 2)
})

// Vite sets NODE_ENV in the process it builds in, and the session puts it back after each build,
// so the next build, and anything else in the process, sees the environment the session started
// with.
test('eachBuildStartsFromTheSessionsOwnEnvironment', async () => {
  vi.stubEnv('NODE_ENV', undefined)
  const root = tempModule(t, { 'src/module.tsx': labelled('main') })
  const running = await dev(root)
  built(await running.next())
  assert.equal(process.env.NODE_ENV, undefined)
  save(root, labelled('edited'))
  built(await running.next())
  assert.equal(process.env.NODE_ENV, undefined)
})

// MARK: The check worker

// The worker runs the build's own check, so it finds exactly what a fresh compiler finds, and an
// error the check throws there comes back with its name and message.
test('theWorkerFindsExactlyWhatTheBuildsCheckFinds', async () => {
  const worker = new CheckWorker(process.env)
  t.onTestFinished(() => worker.close())
  const root = tempModule(t, {
    'src/module.tsx': typeError,
    'src/extra.ts': 'export const x: number = 1\n',
  })
  const module = { root }
  const compiler = new ModuleCompiler(await frameworkCompilerOptions())
  t.onTestFinished(() => compiler.close())
  const fresh = (await compiler.check(module)).diagnostics
  assert.ok(fresh.length > 0)
  assert.deepEqual((await worker.diagnose(module)).diagnostics, fresh)
  // A second check in the same worker finds the same, from a fresh project.
  assert.deepEqual((await worker.diagnose(module)).diagnostics, fresh)
  await assert.rejects(
    checkModule(module, { folder: 'dist', allowUnchecked: false }, worker.diagnose),
    {
      name: 'CheckError',
      message: 'Type check failed. dist unchanged.',
    },
  )

  const noConfig = tempModule(t)
  rmSync(join(noConfig, 'tsconfig.json'))
  const there = await worker.diagnose({ root: noConfig }).then(
    () => assert.fail('the check went ahead'),
    (thrown: unknown) => thrown as Error,
  )
  const here = await compiler.check({ root: noConfig }).then(
    () => assert.fail('the check went ahead'),
    (thrown: unknown) => thrown as Error,
  )
  assert.deepEqual([there.name, there.message], [here.name, here.message])
})

// The worker hands dev the compiler's sources and configs apart, as a build's own check has them,
// so a session judges only the sources as a build does. A module whose tsconfig extends a base
// config outside its folder, as a workspace's can, gets its own type error in TypeScript's words,
// where judging every file the check read as a source would hide it behind BF-INP-001 for the base.
test('aDevFindingBesideABaseConfigOutsideTheFolderShowsInTypeScriptsWords', async () => {
  const elsewhere = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-base-')))
  t.onTestFinished(() => rmSync(elsewhere, { recursive: true, force: true }))
  const framework = join(import.meta.dirname, '..')
  const base = {
    extends: join(framework, 'tsconfig.module.json'),
    compilerOptions: { noEmit: true, allowImportingTsExtensions: true },
  }
  writeFileSync(join(elsewhere, 'tsconfig.base.json'), JSON.stringify(base))
  const root = realpathSync(tempModule(t, { 'src/module.tsx': typeError }))
  const extended = `${relative(root, elsewhere)}/tsconfig.base.json`
  writeFileSync(
    join(root, 'tsconfig.json'),
    JSON.stringify({ extends: extended, include: ['src'] }),
  )
  const running = await dev(root)
  const error = stopped(await running.next()) as Error & {
    readonly diagnostics: readonly { readonly code: string; readonly message: string }[]
    readonly findings: readonly unknown[]
  }
  assert.equal(error.name, 'CheckError')
  const reference = await buildModule({ root }).then(
    () => assert.fail('the build went ahead'),
    (thrown: unknown) => thrown as typeof error,
  )
  assert.deepEqual(error.findings, [])
  assert.deepEqual(
    error.diagnostics.map(each => [each.code, each.message]),
    [['TS2322', "Type 'string' is not assignable to type 'number'."]],
  )
  assert.deepEqual(error.diagnostics, reference.diagnostics)
})

async function frameworkCompilerOptions() {
  const { frameworkCatalogue, frameworkSdk } = await import('../src/build/compiler/index.ts')
  return { catalogue: frameworkCatalogue, sdk: frameworkSdk }
}

// Runs a check that asks this thread a question as it starts (fixtures/asking-hook.ts), and gives
// back how each question went. This used to compare how busy the event loop was, but the loop
// counts time spent waiting for a core as busy, so on a loaded Mac a few milliseconds of clearing
// up after the last check read as the thread being held.
async function questions(check: () => Promise<unknown>): Promise<number[]> {
  const asked: Int32Array[] = []
  const channel = new BroadcastChannel(channelName)
  const heard = Promise.withResolvers<void>()
  channel.onmessage = message => {
    const answer = (message as { readonly data: Int32Array }).data
    Atomics.compareExchange(answer, 0, answers.none, answers.answered)
    Atomics.notify(answer, 0)
    asked.push(answer)
    heard.resolve()
  }
  try {
    await check()
    // A question asked on this thread is only heard once the check has let go of it.
    await heard.promise
    return asked.map(([answer]) => answer as number)
  } finally {
    channel.close()
  }
}

// A check in the worker leaves this thread free to run the bundle and the watcher, so it answers
// the worker's question while the check waits. The same check here holds the thread, so nobody
// answers, which shows the question can tell.
test('thisThreadStaysFreeWhileTheWorkerChecks', async () => {
  const hook = pathToFileURL(join(import.meta.dirname, 'fixtures', 'asking-hook.ts')).href
  const worker = new CheckWorker({ ...process.env, NODE_OPTIONS: `--import=${hook}` })
  t.onTestFinished(() => worker.close())
  const root = tempModule(t, { 'src/module.tsx': typeError })
  const there = await questions(() => worker.diagnose({ root }))
  assert.deepEqual(there, [answers.answered])

  const { check } = ModuleCompiler.prototype
  vi.spyOn(ModuleCompiler.prototype, 'check').mockImplementation(function (
    this: ModuleCompiler,
    ...asked
  ) {
    ask(100)
    return check.apply(this, asked)
  })
  const here = await questions(() =>
    checkModule({ root }, { folder: 'dist', allowUnchecked: false }).catch(() => {}),
  )
  assert.deepEqual(here, [answers.gaveUp])
})
