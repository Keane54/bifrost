// The module kept from each release that has one (scripts/keep-release.ts), held to today's SDK
// and Bifrost. The first release that let people install modules has to have one, so a release
// table with a row and no kept module fails here, which is how the step in docs/release.md can't be
// forgotten. HeimdallTests runs the same builds in the real module host. The same module built with
// today's SDK is checked too, so the next one to keep is known to work. It reads the built
// framework, so pnpm build comes first. Vitest runs this file as it is: pnpm exec vitest run
// test/kept-releases.test.ts, from modules/.
import assert from 'node:assert/strict'
import {
  chmodSync,
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { onTestFinished, test } from 'vitest'

import { buildModule } from '../framework/src/build/index.ts'
import type { CapabilityName } from '../framework/src/client/generated/baseline.ts'
import type { CatalogueInventory } from '../framework/src/client/generated/catalogue.ts'
import { hostInventory } from '../framework/src/testing/generated/index.ts'
import * as harness from '../framework/src/testing/index.ts'
import type { Kept } from '../scripts/keep-release.ts'
import {
  digests,
  filesIn,
  oldClients,
  putInPlace,
  releasedClient,
  seenBy,
} from '../scripts/keep-release.ts'
import { moduleFrom } from '../scripts/recipes.ts'

const readJSON = (...path: string[]) => JSON.parse(readFileSync(join(...path), 'utf8'))
const releases: readonly { readonly bifrost: string }[] = readJSON(
  import.meta.dirname,
  '../protocol/releases.json',
).releases
const kept = readdirSync(oldClients).filter(name => existsSync(join(oldClients, name, 'kept.json')))

// What's still to do after the first release with a row, or null when it's done.
function toDo(rows: typeof releases, folders: readonly string[]): string | null {
  const [first] = rows
  if (first === undefined || folders.includes(`v${first.bifrost}`)) return null
  return `Run node modules/scripts/keep-release.ts v${first.bifrost} and commit what it makes.`
}

test('theFirstReleaseHasAModuleKept', () => {
  assert.equal(toDo(releases, kept), null)
})

test('aFirstReleaseWithNothingKeptSaysWhatToRun', () => {
  const rows = [{ bifrost: '2.0.0' }, { bifrost: '2.1.0' }]
  assert.match(toDo(rows, ['v2.1.0']) ?? '', /keep-release\.ts v2\.0\.0 /)
  assert.equal(toDo(rows, ['v2.0.0']), null)
  assert.equal(toDo([], []), null)
})

// Half a release in place would count as one that's kept, and the next run would leave it be.
test('aCopyThatIsCutOffKeepsNothing', t => {
  const temp = mkdtempSync(join(tmpdir(), 'bifrost-kept-'))
  t.onTestFinished(() => rmSync(temp, { recursive: true, force: true }))
  const [made, to, beside] = ['made', 'kept/v9.0.0', 'build/beside'].map(each => join(temp, each))
  for (const folder of [made, join(temp, 'kept')]) mkdirSync(folder)
  for (const name of ['a.json', 'b.json']) writeFileSync(join(made, name), name)
  chmodSync(join(made, 'b.json'), 0o000)
  assert.throws(() => putInPlace(made, to, beside), { code: 'EACCES' })
  assert.equal(existsSync(to), false)

  // The next run starts the copy again, with nothing of the last one in it.
  chmodSync(join(made, 'b.json'), 0o600)
  rmSync(join(made, 'a.json'))
  putInPlace(made, to, beside)
  assert.deepEqual(filesIn(to), ['b.json'])
  assert.equal(existsSync(beside), false)
})

// What today's SDK builds from the module's source, type check and all, in a folder that goes with
// the test.
async function builtToday(source: string): Promise<string> {
  const temp = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-kept-')))
  onTestFinished(() => rmSync(temp, { recursive: true, force: true }))
  // Without its own settings, which name that release's packages.
  const settings = /\/(?:package\.json|pnpm-lock\.yaml|pnpm-workspace\.yaml|tsconfig\.json)$/
  cpSync(source, join(temp, 'source'), { recursive: true, filter: path => !settings.test(path) })
  const root = await moduleFrom(join(temp, 'source'), join(temp, 'module'))
  await buildModule({ root })
  return join(root, 'dist')
}

// Today's build has nothing to be held to, so this only shows that every step gives an answer.
test('theModuleToKeepStillWorks', async () => {
  const { reports, texts, links } = await seenBy(harness, await builtToday(releasedClient))
  const refused = Object.entries(reports).flatMap(([step, fields]) => {
    const { ok = true, code = null } = fields as { ok?: boolean; code?: string | null }
    return ok ? [] : [`${step} ${code}`]
  })
  assert.deepEqual(refused, ['bad-key bad-input', 'slack-not-chosen channel-not-chosen'])
  assert.deepEqual(reports['hook-storage'], { read: 'from the sample', took: true })
  assert.deepEqual(reports['hook-job'], { answer: true })
  assert.deepEqual(reports['hook-slack'], {
    channels: ['team-chat'],
    text: 'The build is green.',
    name: 'user-a',
    codes: [null, null],
  })
  assert.deepEqual(texts, [
    'Job: Blue, most days.',
    'Sessions: 2',
    'Slack: user-a in #team-chat: The build is green.',
    'Storage: from the hook',
  ])
  assert.equal(links.length, 2)
})

// The module once it's gone quiet, with some of the sample's answers given another way.
async function opened(built: string, others: Record<string, harness.Answer> = {}) {
  const sample = harness.sampleAnswers(readJSON(built, 'sample-data.json'))
  const run = harness.runModule(readFileSync(join(built, 'module.js'), 'utf8'), {
    manifest: readJSON(built, 'bifrost-module.json'),
    answer: (name, args, context) => (others[name] ?? sample)(name, args, context),
  })
  await run.settle()
  return run
}

// What it reported by step, once it's had the time it gives a name to come.
async function reported(run: Awaited<ReturnType<typeof opened>>) {
  await run.advance(3_000)
  await run.settle()
  const lines = run.logs.filter(line => line.startsWith('old-client '))
  return new Map(
    lines.map(line => {
      const { step, ...fields } = JSON.parse(line.slice('old-client '.length))
      return [step as string, fields]
    }),
  )
}

const lost = (): never => {
  throw { code: 'unknown-call', message: harness.refusalTexts['unknown-call'] }
}

// It can't be put right once it's kept, so whatever a later Bifrost doesn't answer costs it that
// step and no more. A name nobody has and an empty channel are no refusal, so the hooks give no
// error for them, and nor does useSlackUser for a refusal.
test('theModuleToKeepGetsToItsEndWithNoNameOrMessage', async () => {
  const built = await builtToday(releasedClient)
  const heard = { channels: ['team-chat'], codes: [null, null] }
  const unnamed = { ...heard, text: 'The build is green.', name: null }
  const empty = () => ({ fetchedAt: null, messages: [], pending: false })
  const cases: [Record<string, harness.Answer>, object][] = [
    [{ 'slack.user': () => null }, unnamed],
    [{ 'slack.user': lost }, unnamed],
    [{ 'slack.history': empty }, { ...heard, text: null, name: null }],
  ]
  for (const [others, slack] of cases) {
    const reports = await reported(await opened(built, others))
    assert.deepEqual(reports.get('hook-slack'), slack)
    assert.ok(reports.has('done'))
  }
})

test('theModuleToKeepGetsToItsEndWithoutAnyOneCall', async () => {
  const built = await builtToday(releasedClient)
  const whole = await opened(built)
  const steps = [...(await reported(whole)).keys()].sort()
  const names = [...new Set(whole.calls.map(({ name }) => name))]
  assert.equal(names.length, 12)
  for (const name of names) {
    const reports = await reported(await opened(built, { [name]: lost }))
    assert.deepEqual([name, ...[...reports.keys()].sort()], [name, ...steps])
  }
})

// It reports what its Slack hooks hold each time they've finished reading, so a later Bifrost can
// be shown what a released module does with an update.
test('theModuleToKeepReadsSlackAgainOnAnUpdate', async () => {
  const run = await opened(await builtToday(releasedClient))
  const lines = () => run.logs.filter(line => line.includes('"step":"hook-slack"'))
  assert.equal(lines().length, 1)
  run.signal('update', { slack: ['C0123ABCD'], chosen: true })
  await run.settle()
  assert.equal(lines().length, 2)
  assert.equal(lines()[1], lines()[0])
})

// The rest is for each one that's kept.
for (const tag of kept) {
  const folder = join(oldClients, tag)
  const record: Kept = readJSON(folder, 'kept.json')
  const seen = readJSON(folder, 'seen.json')
  const host: CatalogueInventory = readJSON(folder, 'host.json')

  test(`${tag} is as it was kept`, () => {
    assert.equal(record.release, tag)
    assert.deepEqual(digests(folder), record.sha256)
    // The lockfile says which framework built it, by the same integrity.
    const lock = readFileSync(join(folder, 'source', 'pnpm-lock.yaml'), 'utf8')
    const integrity = record.packages['@bifrost-modules/module-framework']
    assert.ok(integrity !== undefined && lock.includes(integrity))
  })

  test(`${tag}'s compiled module sees what it did, on today's Bifrost`, async () => {
    assert.deepEqual(await seenBy(harness, join(folder, 'built'), hostInventory), seen)
  })

  test(`${tag}'s source builds with today's SDK, for that release and for today's`, async () => {
    const built = await builtToday(join(folder, 'source'))
    assert.deepEqual(await seenBy(harness, built), seen)
    assert.deepEqual(await seenBy(harness, built, host), seen)
  })

  // So a module's own test on that release plays the host it really was.
  test(`${tag}'s host is the one inventoryAt makes`, () => {
    const revisions = Object.fromEntries(
      Object.entries(host.capabilities).map(([name, { revision }]) => [name, revision]),
    ) as Record<CapabilityName, number>
    assert.deepEqual(harness.inventoryAt(revisions), host)
  })
}
