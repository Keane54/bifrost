// Tests what a release promised: what no change can take away from a contract some release tag has,
// whatever the base says, and the snapshot of that contract, which goes in with the change that
// moves the lock past it. A release itself leaves nothing behind but its tag. Each case gets a git
// repo of its own from releases-repo.ts, and its tags are only ever there. Vitest runs this file as
// it is: pnpm exec vitest run protocol/test/released.test.ts, from modules/.
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import {
  cpSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { dirname, join } from 'node:path'

import { describe, test } from 'vitest'

import { loadSpecs, SpecError } from '../src/check.ts'
import type { Lock } from '../src/lock.ts'
import { readLock } from '../src/lock.ts'
import { planLock, summaryLines } from '../src/plan.ts'
import { loadSnapshots, nothingReleased, releasedByTags } from '../src/released.ts'
import { noTags, releasesUpTo } from '../src/releases.ts'
import type { RunResult } from '../src/run.ts'
import { run } from '../src/run.ts'
import type { Spec, Specs } from '../src/spec.ts'
import type { Repo } from './releases-repo.ts'
import {
  commit,
  copies,
  edit,
  git,
  good,
  noDocs,
  ownFolder,
  repo,
  save,
  scratch,
  shipped,
  shippedRepo,
  withBase,
  writeBaseline,
} from './releases-repo.ts'

// biome-ignore lint/suspicious/noExplicitAny: a case changes it into shapes its type rules out
type Loose = any

const readCheckout = (protocol: string): Lock =>
  readLock(readFileSync(join(protocol, 'wire.lock.json'), 'utf8'))
const slackAt = (protocol: string) => readCheckout(protocol).capabilities.slack.revision

// slack.history's limit, which the fixture ships at 50 and a module can read.
const history = (most: number) => (spec: Loose) => {
  spec.limits.slackHistory.range[1] = most
}
const without = (call: string) => (spec: Loose) => {
  delete spec.calls[call]
  spec.examples = spec.examples.filter((each: { call: string }) => each.call !== call)
  for (const sample of Object.values<Loose>(spec.samples)) delete sample[call]
}

// Finder leaves one in a folder somebody has opened, and it isn't a snapshot nobody recorded.
test('aFileOfFindersIsNoSnapshot', () => {
  const protocol = ownFolder('snapshots-')
  const folder = join(protocol, 'released', 'core')
  mkdirSync(folder, { recursive: true })
  for (const at of [folder, dirname(folder)]) writeFileSync(join(at, '.DS_Store'), '')
  writeFileSync(join(folder, '1.json'), '{}')
  assert.deepEqual([...loadSnapshots(protocol)], [['core/1.json', '{}']])
})

const reviewOf = (result: RunResult, name: string) =>
  result.plan.find(entry => entry.name === name)?.review

// One branch's change: the spec edited and generated against main, and committed when it's allowed
// to land.
function land(
  at: { root: string; protocol: string },
  change: (spec: Loose) => void,
  name = 'slack',
) {
  edit(at.protocol, name, change)
  const result = run(at.protocol, at.root, false, withBase('HEAD'))
  const allowed = result.breaches.length === 0 && result.releaseRefusals.length === 0
  if (allowed && result.written.length > 0) save(at.root, 'a change')
  else if (!allowed) git(at.root, 'checkout', '-q', '--', '.')
  return result
}

// A release: its tag and nothing else. Every check there is still passes, here, in CI and in the
// Release workflow's next run, with nothing written.
function release(at: { root: string; protocol: string }, version: string) {
  git(at.root, 'tag', `v${version}`)
  for (const everyTag of [false, true]) {
    const { breaches, releaseRefusals, stale } = run(at.protocol, at.root, true, {
      ...withBase('HEAD'),
      everyTag,
    })
    assert.deepEqual([breaches, releaseRefusals, stale], [[], [], []])
  }
}

const snapshot = (protocol: string, name: string) => join(protocol, 'released', name)

test('releasedFiftyUnreleasedHundredThenSeventyFive', () => {
  const at = shippedRepo()
  assert.deepEqual(land(at, history(100)).breaches, [])
  assert.equal(slackAt(at.protocol), 2)
  const proposed = land(at, history(75))
  assert.deepEqual([proposed.breaches, proposed.releaseRefusals], [[], []])
  assert.equal(slackAt(at.protocol), 3)
  assert.deepEqual(reviewOf(proposed, 'slack'), [
    "unreleased: slack.history's arg limit takes less than it did",
    'unreleased: the limit slackHistory went down from 1\u2013100 to 1\u201375',
  ])
  const lines = summaryLines(proposed.plan)
  assert.ok(lines.indexOf('Needs review:') > 0, lines.join('\n'))
})

test('thirtyIsRefusedByTheReleaseThatShippedFifty', () => {
  const at = shippedRepo()
  land(at, history(100))
  const refused = [
    "capabilities/slack.json: slack.history's arg limit takes less than it did (1.8.0 shipped " +
      'slack 1)',
    'capabilities/slack.json: the limit slackHistory went down from 1\u201350 to 1\u201330 ' +
      '(1.8.0 shipped slack 1)',
  ]
  const result = land(at, history(30))
  assert.deepEqual([result.breaches, result.written], [refused, []])
  land(at, history(75))
  assert.deepEqual(land(at, history(30)).breaches, refused)
})

// The table in the design to its end, in four tests as each landing takes a while. A revision never
// goes back.
test('severalRevisionsBetweenReleases', () => {
  const at = shippedRepo()
  for (const [most, revision] of [
    [100, 2],
    [75, 3],
    [50, 4],
    [100, 5],
  ]) {
    assert.deepEqual(land(at, history(most)).breaches, [])
    assert.equal(slackAt(at.protocol), revision)
  }
})

// 1.9.0 with a limit of 100 at slack 3, and a slack 2 nobody shipped, so a revision that's only
// counted from the releases would come out wrong.
const hundredShipped = copies(() => {
  const at = shippedRepo()
  for (const most of [60, 100]) assert.deepEqual(land(at, history(most)).breaches, [])
  release(at, '1.9.0')
  return at
})

// Slack 1 went in with the change that moved past it. Slack 3 is still the lock's own, so it only
// goes in with the change after it, and slack 2 never does.
test('aContractIsFiledByTheChangeThatMovesPastIt', () => {
  const at = hundredShipped()
  assert.equal(slackAt(at.protocol), 3)
  assert.deepEqual(readdirSync(snapshot(at.protocol, 'slack')), ['1.json'])
  const result = land(at, history(120))
  assert.deepEqual(readdirSync(snapshot(at.protocol, 'slack')).sort(), ['1.json', '3.json'])
  assert.ok(result.written.includes('modules/protocol/released/slack/3.json'))
  // Nothing else moved, so nothing else is filed.
  assert.deepEqual(readdirSync(join(at.protocol, 'released')), ['slack'])
})

// A file made in one checkout is the one every other makes: without the tags, and with them.
test('theFilesNeverDependOnTheTags', () => {
  const at = hundredShipped()
  land(at, history(120))
  release(at, '2.0.0')
  const stale = () => run(at.protocol, at.root, true, withBase('HEAD')).stale
  assert.deepEqual(stale(), [])
  for (const tag of git(at.root, 'tag', '--list').split('\n')) git(at.root, 'tag', '-d', tag)
  assert.deepEqual(stale(), [])
})

// Once 100 ships it's 100 that counts, named by the release that shipped it.
test('lessThanTheNewestReleaseShippedIsRefusedByIt', () => {
  const at = hundredShipped()
  assert.deepEqual(land(at, history(75)).breaches, [
    "capabilities/slack.json: slack.history's arg limit takes less than it did (1.9.0 shipped " +
      'slack 3)',
    'capabilities/slack.json: the limit slackHistory went down from 1\u2013100 to 1\u201375 ' +
      '(1.9.0 shipped slack 3)',
  ])
  // Below what both shipped, it's still said once, by the newer of them.
  assert.equal(land(at, history(30)).breaches.length, 2)
})

test('moreThanTheNewestReleaseShippedIsTheNextRevision', () => {
  const at = hundredShipped()
  assert.deepEqual(land(at, history(120)).breaches, [])
  assert.equal(slackAt(at.protocol), 4)
})

// The lock doesn't have where a call sits on bifrost or the order of its args, as nothing on the
// wire does, but a module's source calls it that way.
describe('aReleasedCallThatLooksDifferentNeedsReview', () => {
  const rows: [string, (spec: Loose) => void, string[]][] = [
    [
      'anotherOrder',
      s => {
        s.calls['slack.thread'].client = 'thread(ts, channel)'
      },
      ['slack.thread was bifrost.slack.thread(channel, ts), now bifrost.slack.thread(ts, channel)'],
    ],
    [
      'anArgInTheOptions',
      s => {
        s.calls['slack.thread'].client = 'thread(channel, { ts })'
      },
      [
        'slack.thread was bifrost.slack.thread(channel, ts), now ' +
          'bifrost.slack.thread(channel, { ts })',
      ],
    ],
    [
      'anotherName',
      s => {
        s.calls['slack.user'].client = 'person(id)'
      },
      ['slack.user was bifrost.slack.user(id), now bifrost.slack.person(id)'],
    ],
    [
      'anotherPlace',
      s => {
        s.sdk = 'bifrost.chat'
      },
      [
        'slack.channels was bifrost.slack.channels(), now bifrost.chat.channels()',
        'slack.history was bifrost.slack.history(channel, { limit }), now ' +
          'bifrost.chat.history(channel, { limit })',
        'slack.thread was bifrost.slack.thread(channel, ts), now bifrost.chat.thread(channel, ts)',
        'slack.user was bifrost.slack.user(id), now bifrost.chat.user(id)',
      ],
    ],
    [
      'aNewOption',
      s => {
        s.calls['slack.user'].args.full = { type: 'bool', default: false }
        s.calls['slack.user'].client = 'user( id, { full })'
      },
      [],
    ],
  ]
  test.each(rows)('%s', (_kind, change, wanted) => {
    const at = shippedRepo()
    const base = git(at.root, 'rev-parse', 'HEAD')
    edit(at.protocol, 'slack', change)
    for (const check of [false, true]) {
      const result = run(at.protocol, at.root, check, withBase(base))
      assert.deepEqual([result.breaches, result.releaseRefusals], [[], []])
      assert.deepEqual(reviewOf(result, 'slack'), wanted)
    }
  })

  // One no release has can look any way until one does.
  test('oneNoReleaseHas', () => {
    const at = repo()
    const result = land(at, rows[0][1])
    assert.deepEqual([result.breaches, reviewOf(result, 'slack')], [[], []])
  })
})

test('anUnreleasedCallCanGoAndComesBackNew', () => {
  const at = shippedRepo()
  const add = (spec: Loose) => {
    spec.calls['slack.peek'] = {
      ...structuredClone(spec.calls['slack.user']),
      client: 'peek(id)',
      sample: { shape: { map: { key: 'user', value: 'string' } } },
    }
    spec.examples.push(
      { call: 'slack.peek', args: { id: 'U12345678' }, sample: 'demo', answer: null },
      { call: 'slack.peek', args: { id: 'x' }, refused: 'bad-input' },
    )
  }
  assert.deepEqual(land(at, add).breaches, [])
  assert.equal(readCheckout(at.protocol).capabilities.slack.introduced.calls['slack.peek'], 2)
  const gone = land(at, without('slack.peek'))
  assert.deepEqual([gone.breaches, gone.releaseRefusals], [[], []])
  assert.deepEqual(reviewOf(gone, 'slack'), ['unreleased: the call slack.peek is gone'])
  assert.equal(slackAt(at.protocol), 3)
  land(at, add)
  const { revision, introduced } = readCheckout(at.protocol).capabilities.slack
  assert.deepEqual([revision, introduced.calls['slack.peek']], [4, 4])
  assert.equal(introduced.calls['slack.user'], 1)
})

// A base that lost a released call, with a lock that agrees, as a run that skipped the check could
// leave main. What shipped still counts, and putting the call back gives it the revision it had.
test('aReleasedCallCantGoWhateverTheBaseSays', () => {
  const at = shippedRepo()
  edit(at.protocol, 'slack', without('slack.user'))
  const lost = planLock(readCheckout(at.protocol), loadSpecs(at.protocol), nothingReleased)
  assert.deepEqual(lost.breaches, [])
  writeFileSync(join(at.protocol, 'wire.lock.json'), `${JSON.stringify(lost.lock, null, 2)}\n`)
  const base = commit(at.root, 'a base without slack.user')
  const gone = ['capabilities/slack.json: the call slack.user is gone (1.8.0 shipped slack 1)']
  assert.deepEqual(run(at.protocol, at.root, true, withBase(base)).breaches, gone)
  git(at.root, 'checkout', '-q', 'v1.8.0', '--', 'modules/protocol/capabilities/slack.json')
  assert.deepEqual(run(at.protocol, at.root, false, withBase(base)).breaches, [])
  const { revision, introduced } = readCheckout(at.protocol).capabilities.slack
  assert.deepEqual([revision, introduced.calls['slack.user']], [3, 1])
})

// Each kind of thing a contract holds, taken away from a base that has it and from one that lost
// it already. The base never matters: it's what shipped that a module was built on.
describe('eachKindIsHeldToItsRelease', () => {
  const specs = (): Specs => {
    const made = structuredClone(loadSpecs(good))
    const notes = made.specs.find(each => each.capability === 'notes') as Loose
    notes.blocks = {
      Badge: {
        doc: ['A label.'],
        props: { tone: { form: { choice: ['plain', 'loud'] } } },
        required: [],
        children: 'text',
      },
      Rule: { doc: ['A line.'], props: {}, required: [], children: 'none' },
    }
    notes.icons = ['check', 'x']
    notes.signals = { refresh: 'null', update: { note: 'string', other: 'string' } }
    notes.limits.noteSpare = { value: 5 }
    return made
  }
  const base = planLock(
    readLock(readFileSync(join(good, 'wire.lock.json'), 'utf8')),
    specs(),
    nothingReleased,
  ).lock
  const released = releasedByTags([['2.0.0', base]])
  const noRelease = (name: string, change: (spec: Loose) => void) => {
    const now = specs()
    change(now.specs.find(each => each.capability === name) as Spec)
    return now
  }
  const rows: [string, string, (spec: Loose) => void, string][] = [
    ['call', 'slack', s => delete s.calls['slack.user'], 'the call slack.user is gone'],
    [
      'arg',
      'slack',
      s => delete s.calls['slack.history'].args.limit,
      "slack.history's arg limit is gone",
    ],
    ['field', 'notes', s => delete s.types.Note.fields.tags, "Note's field tags is gone"],
    ['enumValue', 'notes', s => s.enums.NoteState.pop(), 'the enum NoteState lost the value done'],
    [
      'newEnumValue',
      'notes',
      s => s.enums.NoteState.push('late'),
      'the enum NoteState gained the value late, which an answer can give, so an installed ' +
        "module could meet a value it doesn't know",
    ],
    [
      'closedEnum',
      'notes',
      s => s.openEnums.push('NoteState'),
      "the enum NoteState is open now, so an answer can give a value a module doesn't know",
    ],
    [
      'permission',
      'notes',
      s => delete s.permissions['notes-tidy'],
      'the permission notes-tidy is gone',
    ],
    [
      'target',
      'slack',
      s => (s.permissions['slack-read'].target.most = 10),
      "the permission slack-read's target went down from 20 to 10 channels; saved grants need a " +
        'migration',
    ],
    [
      'limit',
      'notes',
      s => (s.limits.noteSpare.value = 4),
      'the limit noteSpare went down from 5 to 4',
    ],
    [
      'clientLimit',
      'notes',
      s => delete s.limits.noteTitle.client,
      "a module can't read the limit noteTitle any more",
    ],
    [
      'bucket',
      'notes',
      s => (s.limits.noteBurst.value = 9),
      'noteWrites.burst decreased from 10 to 9',
    ],
    ['refusal', 'notes', s => delete s.refusals['note-locked'], 'the refusal note-locked is gone'],
    ['block', 'notes', s => delete s.blocks.Rule, 'the block Rule is gone'],
    [
      'choice',
      'notes',
      s => s.blocks.Badge.props.tone.form.choice.pop(),
      "Badge's prop tone lost the choice loud",
    ],
    ['icon', 'notes', s => s.icons.pop(), 'the icon x is gone'],
    ['signal', 'notes', s => delete s.signals.refresh, 'the signal refresh is gone'],
    [
      'signalKey',
      'notes',
      s => delete s.signals.update.other,
      "the signal update's key other is gone",
    ],
  ]
  test.each(rows)('%s', (_kind, name, change, line) => {
    const now = noRelease(name, change)
    const wanted = `capabilities/${name}.json: ${line} (2.0.0 shipped ${name} ${
      base.capabilities[name].revision
    })`
    assert.ok(planLock(base, now, released).breaches.includes(wanted), `no ${wanted}`)
    // With nothing released it's allowed, and never silent.
    const open = planLock(base, now, nothingReleased)
    assert.deepEqual(open.breaches, [])
    assert.match(open.entries.find(each => each.name === name)?.review.join('\n') ?? '', /./)
    // And a base that lost it already doesn't make it all right.
    assert.ok(planLock(open.lock, now, released).breaches.includes(wanted), `no ${wanted}`)
  })

  test('capability', () => {
    const now = specs()
    now.specs = now.specs.filter(each => each.capability !== 'board')
    now.core.capabilities = now.core.capabilities.filter(name => name !== 'board')
    assert.deepEqual(planLock(base, now, released).breaches, [
      'core.json: the capability board is gone (2.0.0 shipped board 1)',
    ])
    const open = planLock(base, now, nothingReleased)
    assert.deepEqual(open.breaches, [])
    assert.deepEqual(open.entries[0].review, ['unreleased: the capability board is gone'])
  })

  test('core', () => {
    const now = specs()
    Object.assign(now.core.limits, { callsPerSecond: { value: 1 } })
    const { breaches } = planLock(base, now, released)
    assert.ok(breaches.every(line => line.startsWith('core.json: ')) && breaches.length > 0)
    assert.match(breaches[0], / \(2\.0\.0 shipped core 1\)$/)
    assert.deepEqual(planLock(base, now, nothingReleased).breaches, [])
  })
})

// Opening an enum and loosening ui where a build can't see it are refused once they've shipped,
// whichever way the generator runs.
describe('whatOnlyAReleaseRefuses', () => {
  // The fixture's repo with a ui to grow and an enum only an answer gives, committed.
  const uiRepo = copies(() => {
    const at = repo()
    const core = join(at.protocol, 'core.json')
    writeFileSync(core, readFileSync(core, 'utf8').replace('"board"]', '"board", "ui"]'))
    const spec = {
      capability: 'ui',
      title: 'Blocks',
      doc: ['The blocks a module draws with.'],
      icons: ['check'],
      blocks: {
        Badge: { doc: ['A label.'], props: { icon: 'icon' }, required: ['icon'], children: 'text' },
      },
    }
    writeFileSync(join(at.protocol, 'capabilities', 'ui.json'), JSON.stringify(spec, null, 2))
    edit(at.protocol, 'notes', notes => {
      notes.enums.NoteMood = ['calm', 'cross']
      notes.types.Note.fields.mood = 'NoteMood'
      notes.types.Note.sample.mood = 'calm'
      notes.samples.demo['notes.list'][0].mood = 'calm'
      notes.examples[0].answer[0].mood = 'calm'
    })
    writeBaseline(at.protocol, { ...shipped, notes: 3, ui: 1 })
    const made = run(at.protocol, at.root, false, noDocs)
    assert.deepEqual([made.breaches, made.releaseRefusals], [[], []])
    save(at.root, 'a ui')
    return at
  })
  const rows: [string, string, (spec: Loose) => void, string][] = [
    [
      'anOpenedEnum',
      'notes',
      s => {
        s.enums.NoteMood = { values: ['calm', 'cross'], open: true }
      },
      'the enum NoteMood is open now',
    ],
    [
      'aPropThatCanBeLeftOut',
      'ui',
      s => {
        s.blocks.Badge.required = []
      },
      "Badge's prop icon can be left out now",
    ],
  ]
  // What generating says, and what --check says of the same change once it's written.
  const both = (at: ReturnType<typeof uiRepo>, name: string, change: (spec: Loose) => void) => {
    edit(at.protocol, name, change)
    return [false, true].map(check => run(at.protocol, at.root, check, withBase('HEAD')))
  }
  const plus = (s: Loose) => s.icons.push('plus')
  const catalogue = (at: ReturnType<typeof uiRepo>) => {
    const file = 'modules/framework/src/client/generated/catalogue.json'
    const { later, capabilities } = JSON.parse(readFileSync(join(at.root, file), 'utf8'))
    return [later, capabilities.ui.revision]
  }
  test('aNewIconIsLaterThanTheRelease', () => {
    const at = uiRepo()
    release(at, '1.8.0')
    for (const result of both(at, 'ui', plus)) {
      assert.deepEqual([result.breaches, result.releaseRefusals], [[], []])
    }
    assert.deepEqual(catalogue(at), [{ 'icons.plus': 2 }, 2])
  })

  describe.each(rows)('%s', (_kind, name, change, line) => {
    test('isRefused', () => {
      const at = uiRepo()
      release(at, '1.8.0')
      for (const result of both(at, name, change)) {
        assert.equal(result.breaches.length, 1)
        assert.ok(result.breaches[0].startsWith(`capabilities/${name}.json: ${line}`))
        assert.match(result.breaches[0], / \(1\.8\.0 shipped [a-z]+ \d\)$/)
        assert.deepEqual(result.written, [])
      }
    })
  })
})

test('theBaselineNeverChanges', () => {
  const at = shippedRepo()
  writeBaseline(at.protocol, { ...shipped, notes: 1 })
  assert.deepEqual(run(at.protocol, at.root, true, withBase('HEAD')).releaseRefusals, [
    'baselines.json: the baseline never changes, so put it back as the base has it',
  ])
  // A base that has it wrong as well is no excuse in CI, which has the first release's tag.
  save(at.root, 'another baseline')
  const ci = { ...withBase('HEAD'), everyTag: true }
  assert.deepEqual(run(at.protocol, at.root, true, ci).releaseRefusals, [
    "baselines.json: isn't what v1.8.0, the first release with the module host, shipped, so put " +
      'it back',
  ])
})

// A clone with one commit and no tags, as someone in a hurry makes one and as CI's checkout is.
function shallow(root: string): Repo {
  const at = join(ownFolder('shallow-'), 'repo')
  git(scratch, 'clone', '-q', '--depth', '1', '--no-tags', `file://${root}`, at)
  return { root: at, protocol: join(at, 'modules', 'protocol'), base: git(at, 'rev-parse', 'HEAD') }
}

test('aShallowCloneChecksOffline', () => {
  const full = shippedRepo()
  land(full, history(100))
  const at = shallow(full.root)
  assert.equal(git(at.root, 'tag', '--list'), '')
  const same = run(at.protocol, at.root, true, withBase(at.base))
  assert.deepEqual([same.breaches, same.releaseRefusals, same.stale], [[], [], []])
  // What the lock has moved past is in the snapshots, so it's held without a tag in sight.
  assert.deepEqual(land(at, without('slack.user')).breaches, [
    'capabilities/slack.json: the call slack.user is gone (a release shipped slack 1)',
  ])
})

test('aShallowCloneNeedsTheTagsToChangeAContract', () => {
  const full = shippedRepo()
  land(full, history(100))
  const at = shallow(full.root)
  for (const most of [75, 120]) {
    const result = land(at, history(most))
    assert.deepEqual([result.breaches, result.releaseRefusals], [[], [noTags]])
  }
  // Taking a whole capability out moves no revision, and needs them all the same.
  const core = readFileSync(join(at.protocol, 'core.json'), 'utf8')
  writeFileSync(join(at.protocol, 'core.json'), core.replace(', "board"', ''))
  rmSync(join(at.protocol, 'capabilities', 'board.json'))
  assert.deepEqual(run(at.protocol, at.root, true, withBase('HEAD')).releaseRefusals, [noTags])
  git(at.root, 'checkout', '-q', '--', '.')
  git(at.root, 'fetch', '-q', '--tags', '--depth', '1', 'origin')
  assert.deepEqual(land(at, history(75)).releaseRefusals, [])
})

// CI's checkout has no tags until it fetches them, so a run there with none never passes for one
// where nothing shipped.
test('ciNeedsTheTagsForAnything', () => {
  const at = shallow(shippedRepo().root)
  const ci = { ...withBase('HEAD'), everyTag: true }
  assert.deepEqual(run(at.protocol, at.root, true, ci).releaseRefusals, [noTags])
})

// No .git at all, as in GitHub's source archive.
test('aSourceArchiveChecks', () => {
  const full = shippedRepo()
  land(full, history(100))
  const at = ownFolder('archive-')
  for (const folder of ['modules', 'Packages']) {
    cpSync(join(full.root, folder), join(at, folder), { recursive: true })
  }
  const made = run(join(at, 'modules', 'protocol'), at, true, noDocs)
  assert.deepEqual([made.breaches, made.releaseRefusals, made.stale], [[], [], []])
})

// A branch that's behind main isn't held to a release it hasn't got, and CI, which checks the
// merge, holds it to every one.
test('aBranchBehindMainIsHeldToItsOwnReleases', () => {
  const at = shippedRepo()
  git(at.root, 'branch', 'behind')
  land(at, spec => {
    spec.refusals['slack-busy'] = { approved: '2026-12-22', message: 'Slack is busy.' }
  })
  release(at, '1.9.0')
  git(at.root, 'checkout', '-q', 'behind')
  const local = run(at.protocol, at.root, true, withBase('HEAD'))
  assert.deepEqual([local.breaches, local.releaseRefusals, local.stale], [[], [], []])
  const every = run(at.protocol, at.root, true, { ...withBase('HEAD'), everyTag: true })
  assert.match(every.breaches.join('\n'), /slack-busy.*\(1\.9\.0 shipped slack 2\)/)
})

const sha256 = (text: string) => createHash('sha256').update(text).digest('hex')

// The shipped repo with slack 2 on main, so slack 1 is a snapshot.
const movedOn = copies(() => {
  const at = shippedRepo()
  land(at, history(100))
  return { ...at, base: git(at.root, 'rev-parse', 'HEAD') }
})

test('aChangedSnapshotIsRefused', () => {
  const at = movedOn()
  const file = snapshot(at.protocol, 'slack/1.json')
  const text = readFileSync(file, 'utf8')
  git(at.root, 'tag', '-d', 'v1.8.0')
  // A limit lowered by hand no longer matches the entry's own fingerprint, so it needs no base.
  const lowered = JSON.parse(text)
  lowered.entry.policy.limits.slackHistory.range = [1, 30]
  writeFileSync(file, `${JSON.stringify(lowered, null, 2)}\n`)
  assert.deepEqual(run(at.protocol, at.root, true, noDocs).releaseRefusals, [
    "released/slack/1.json: its sha256 isn't what its surface and policy give, so put it back as " +
      'it was',
  ])
  // The history isn't in the fingerprint, so there it's the base that shows it.
  const later = JSON.parse(text)
  later.entry.introduced.calls['slack.user'] = 1
  later.generatedBy = 'someone'
  writeFileSync(file, `${JSON.stringify(later, null, 2)}\n`)
  assert.deepEqual(run(at.protocol, at.root, true, withBase(at.base)).releaseRefusals, [
    'released/slack/1.json: changed, so put it back as the base has it',
  ])
})

// With the tag here the generator would only write it again, and CI says it's gone either way.
test('aRemovedSnapshotIsRefused', () => {
  const at = movedOn()
  rmSync(snapshot(at.protocol, 'slack/1.json'))
  const wanted = ['released/slack/1.json: is gone, so put it back as the base has it']
  assert.deepEqual(run(at.protocol, at.root, true, withBase(at.base)).releaseRefusals, wanted)
  git(at.root, 'tag', '-d', 'v1.8.0')
  assert.deepEqual(run(at.protocol, at.root, true, withBase(at.base)).releaseRefusals, wanted)
})

test('aSnapshotNoTagHasIsRefused', () => {
  const at = movedOn()
  const extra = JSON.parse(readFileSync(snapshot(at.protocol, 'slack/1.json'), 'utf8'))
  extra.entry.revision = 7
  writeFileSync(snapshot(at.protocol, 'slack/7.json'), `${JSON.stringify(extra, null, 2)}\n`)
  writeFileSync(snapshot(at.protocol, 'notes.txt'), 'by hand\n')
  assert.deepEqual(run(at.protocol, at.root, true, withBase(at.base)).releaseRefusals, [
    "released/notes.txt: isn't a snapshot, which is released/<name>/<revision>.json, so take " +
      'it out',
    'released/notes.txt: no release tag here has it like this, so take it out',
    'released/slack/7.json: no release tag here has it like this, so take it out',
  ])
  // One saved under another name is refused by what's in it.
  rmSync(snapshot(at.protocol, 'notes.txt'))
  rmSync(snapshot(at.protocol, 'slack/7.json'))
  extra.name = 'notes'
  writeFileSync(snapshot(at.protocol, 'slack/1.json'), `${JSON.stringify(extra, null, 2)}\n`)
  assert.deepEqual(run(at.protocol, at.root, true, noDocs).releaseRefusals, [
    'released/slack/1.json: holds notes 7, so put it back as it was',
  ])
})

// A new one has to be what its tag gives to the letter, and not only the same contract.
test('aNewSnapshotIsItsTagsToTheLetter', () => {
  const at = shippedRepo()
  edit(at.protocol, 'slack', history(100))
  run(at.protocol, at.root, false, withBase('HEAD'))
  const file = snapshot(at.protocol, 'slack/1.json')
  writeFileSync(file, readFileSync(file, 'utf8').replace('generate.ts', 'generate.ts by hand'))
  assert.deepEqual(run(at.protocol, at.root, true, withBase('HEAD')).releaseRefusals, [
    'released/slack/1.json: no release tag here has it like this, so take it out',
  ])
})

// A snapshot that agrees with itself and that the base never had, so only the tag can say it's not
// what shipped.
test('aSnapshotThatDoesntMatchItsTagIsRefused', () => {
  const at = shippedRepo()
  const base = git(at.root, 'rev-parse', 'HEAD')
  edit(at.protocol, 'slack', history(100))
  run(at.protocol, at.root, false, withBase(base))
  const file = snapshot(at.protocol, 'slack/1.json')
  const forged = JSON.parse(readFileSync(file, 'utf8'))
  const { slack } = readCheckout(at.protocol).capabilities
  forged.entry = { ...slack, revision: 1 }
  writeFileSync(file, `${JSON.stringify(forged, null, 2)}\n`)
  assert.deepEqual(run(at.protocol, at.root, true, withBase(base)).releaseRefusals, [
    "released/slack/1.json: isn't what v1.8.0 has under that revision, so look into which one " +
      'shipped',
    'released/slack/1.json: no release tag here has it like this, so take it out',
  ])
  // Leaving the tag out doesn't help.
  git(at.root, 'tag', '-d', 'v1.8.0')
  assert.ok(
    run(at.protocol, at.root, true, withBase(base)).releaseRefusals.includes(
      'released/slack/1.json: no release tag here has it like this, so take it out',
    ),
  )
})

// GitHub lets nobody move a release tag. If that's ever switched off, a tag that moves is caught
// once its contract is a snapshot, and one that moves before that is what the next change is held
// to.
test('aTagThatMovedIsRefusedOnceItsContractIsFiled', () => {
  const at = movedOn()
  git(at.root, 'checkout', '-q', '-b', 'elsewhere', 'v1.8.0')
  edit(at.protocol, 'slack', history(60))
  const lock = planLock(readCheckout(at.protocol), loadSpecs(at.protocol), nothingReleased).lock
  lock.capabilities.slack.revision = 1
  writeFileSync(join(at.protocol, 'wire.lock.json'), `${JSON.stringify(lock, null, 2)}\n`)
  commit(at.root, 'another slack 1')
  git(at.root, 'tag', '-f', 'v1.8.0')
  git(at.root, 'checkout', '-q', 'main')
  const { releaseRefusals } = run(at.protocol, at.root, true, {
    ...withBase('HEAD'),
    everyTag: true,
  })
  assert.deepEqual(releaseRefusals, [
    "released/slack/1.json: isn't what v1.8.0 has under that revision, so look into which one " +
      'shipped',
  ])
})

// After the first release with a lock, a later tag that can't say what it shipped is refused rather
// than taken for one from before the module host.
describe('aLaterTagThatCantSayWhatItShippedIsRefused', () => {
  // The commit of a branch that changes the shipped repo, which main never gets.
  const elsewhere = (root: string, change: () => void) => {
    git(root, 'checkout', '-q', '-b', 'elsewhere')
    change()
    const made = commit(root, 'elsewhere')
    git(root, 'checkout', '-q', 'main')
    return made
  }
  const needsOne = (has: string) =>
    `v1.9.0 needs one protocol folder with a wire.lock.json and has ${has}. Look into what it ` +
    'shipped first.'
  const rows: [string, (root: string) => string, string][] = [
    ['fromBeforeTheHost', () => 'v1.7.0', needsOne('none')],
    [
      'aLockOutsideAnyProtocolFolder',
      root =>
        elsewhere(root, () => {
          mkdirSync(join(root, 'stray'))
          git(root, 'mv', 'modules/protocol/wire.lock.json', 'stray')
        }),
      needsOne('none'),
    ],
    [
      'twoProtocolFolders',
      root =>
        elsewhere(root, () => {
          mkdirSync(join(root, 'one'))
          git(root, 'mv', 'modules/protocol', 'one')
          cpSync(join(root, 'one'), join(root, 'two'), { recursive: true })
        }),
      needsOne('more than one: one/protocol, two/protocol'),
    ],
    [
      'noCommit',
      root => git(root, 'rev-parse', 'HEAD^{tree}'),
      "v1.9.0 isn't a commit git can read here, so fetch the tags again.",
    ],
  ]
  test.each(rows)('%s', (_kind, tagged, line) => {
    const at = shippedRepo()
    git(at.root, 'tag', 'v1.9.0', tagged(at.root))
    const every = { ...withBase('HEAD'), everyTag: true }
    assert.deepEqual(run(at.protocol, at.root, true, every).releaseRefusals, [line])
  })
})

// After the protocol folder moves, a tag from before that has its lock where the folder was then.
// The folder carries a fixture with a lock of its own, as the real one does, and that isn't taken
// for a second protocol.
test('aMovedProtocolFolderIsStillHeldToEveryTag', () => {
  const at = repo()
  cpSync(good, join(at.protocol, 'test', 'fixtures', 'good'), { recursive: true })
  save(at.root, 'the fixture')
  git(at.root, 'tag', 'v1.8.0')
  mkdirSync(join(at.root, 'tools'))
  git(at.root, 'mv', 'modules/protocol', 'tools')
  save(at.root, 'move the protocol')
  const protocol = join(at.root, 'tools', 'protocol')
  assert.deepEqual(land({ root: at.root, protocol }, history(100)).releaseRefusals, [])
  assert.deepEqual(readdirSync(snapshot(protocol, 'slack')), ['1.json'])
  assert.deepEqual(land({ root: at.root, protocol }, history(40)).breaches.length, 2)
})

// What a packed SDK names: every release and the one it's packed for, which has no tag yet.
test('aPackedSDKKnowsItsOwnRelease', () => {
  const at = shippedRepo()
  land(at, history(100))
  const { core, capabilities } = readCheckout(at.protocol)
  const now = {
    core: core.revision,
    capabilities: Object.fromEntries(
      Object.entries(capabilities).map(([name, { revision }]) => [name, revision]),
    ),
  }
  const first = { bifrost: '1.8.0', core: 1, capabilities: { ...now.capabilities, slack: 1 } }
  const wanted = [first, { bifrost: '1.9.0', ...now }]
  assert.deepEqual(releasesUpTo(at.protocol, at.root, '1.9.0'), wanted)
  // A run that's tried again after its tag went up, or after the next release, says the same.
  for (const tag of ['v1.9.0', 'v1.10.0']) git(at.root, 'tag', tag)
  assert.deepEqual(releasesUpTo(at.protocol, at.root, '1.9.0'), wanted)
  // With no tags it says so, rather than packing an SDK that names one release.
  assert.throws(
    () => releasesUpTo(at.protocol, ownFolder('no-repo-'), '1.9.0'),
    (error: unknown) => (error as Error).message === noTags,
  )
})

// Two releases that each call something else slack 2, as one cut from an old branch could.
test('oneRevisionCantMeanTwoThings', () => {
  const at = shippedRepo()
  git(at.root, 'checkout', '-q', '-b', 'patch')
  land(at, history(60))
  git(at.root, 'tag', 'v1.8.1')
  git(at.root, 'checkout', '-q', 'main')
  land(at, history(80))
  git(at.root, 'tag', 'v1.9.0')
  const every = { ...withBase('HEAD'), everyTag: true }
  assert.ok(
    run(at.protocol, at.root, true, every).releaseRefusals.includes(
      'v1.9.0 has another slack 2 than v1.8.1, so one revision would mean two things. Look into ' +
        'it first.',
    ),
  )
})

// Main's own slack 2 was never released, and a release from a branch shipped another one. Main's
// takes a revision neither has, and so does what it had added, as a host with the slack 2 that
// shipped hasn't got it.
test('aRevisionAReleaseTookIsNeverUsedForAnythingElse', () => {
  const at = shippedRepo()
  git(at.root, 'checkout', '-q', '-b', 'patch')
  land(at, history(60))
  git(at.root, 'tag', 'v1.8.1')
  git(at.root, 'checkout', '-q', 'main')
  land(at, spec => {
    history(80)(spec)
    spec.refusals['slack-busy'] = { approved: '2026-12-22', message: 'Slack is busy.' }
  })
  assert.equal(slackAt(at.protocol), 2)
  const every = { ...withBase('HEAD'), everyTag: true }
  const next = run(at.protocol, at.root, false, every)
  assert.deepEqual([next.breaches, next.releaseRefusals], [[], []])
  const { revision, introduced } = readCheckout(at.protocol).capabilities.slack
  assert.deepEqual([revision, introduced.refusals['slack-busy']], [3, 3])
})

// Main is still at slack 1 when a release from a branch ships a slack 2, so its next change is 3.
test('aChangeSkipsARevisionAReleaseTook', () => {
  const at = shippedRepo()
  git(at.root, 'checkout', '-q', '-b', 'patch')
  land(at, history(60))
  git(at.root, 'tag', 'v1.8.1')
  git(at.root, 'checkout', '-q', 'main')
  edit(at.protocol, 'slack', history(80))
  const next = run(at.protocol, at.root, false, { ...withBase('HEAD'), everyTag: true })
  assert.deepEqual([next.breaches, next.releaseRefusals], [[], []])
  assert.equal(slackAt(at.protocol), 3)
  assert.deepEqual(readdirSync(snapshot(at.protocol, 'slack')).sort(), ['1.json', '2.json'])
})

// Whatever got past everything else, a release can't start from a checkout that takes away what a
// tag shipped, even one that wrote its lock by hand and compares with itself.
test('theReleaseHoldsTheCheckoutToEveryTag', () => {
  const at = shippedRepo()
  edit(at.protocol, 'slack', without('slack.user'))
  const { lock } = planLock(readCheckout(at.protocol), loadSpecs(at.protocol), nothingReleased)
  writeFileSync(join(at.protocol, 'wire.lock.json'), `${JSON.stringify(lock, null, 2)}\n`)
  save(at.root, 'took it away')
  const every = { ...withBase('HEAD'), everyTag: true }
  assert.deepEqual(run(at.protocol, at.root, true, every).breaches, [
    'capabilities/slack.json: the call slack.user is gone (1.8.0 shipped slack 1)',
  ])
})

// The tag's tree has a generator that would leave a file behind, and nothing in it ever runs.
test('aHistoricalLockIsOnlyEverParsed', () => {
  const at = repo()
  const trap = join(scratch, 'the-tag-ran')
  const write =
    "import { writeFileSync } from 'node:fs'\n" + `writeFileSync(${JSON.stringify(trap)}, '')\n`
  writeFileSync(join(at.protocol, 'generate.ts'), write)
  mkdirSync(join(at.protocol, 'src'), { recursive: true })
  for (const name of ['lock.ts', 'run.ts', 'check.ts']) {
    writeFileSync(join(at.protocol, 'src', name), write)
  }
  commit(at.root, 'a generator that leaves a file')
  release(at, '1.8.0')
  assert.ok(!existsSync(trap))
})

test('noRevisionComesFromTheAppVersion', () => {
  const locks = ['2.0.0', '9.9.9'].map(version => {
    const at = repo()
    release(at, version)
    land(at, history(60))
    return readFileSync(join(at.protocol, 'wire.lock.json'), 'utf8')
  })
  assert.equal(locks[0], locks[1])
  assert.equal(readLock(locks[0]).capabilities.slack.revision, 2)
})

// The limits an SDK assumes and the values a harness plays an older host with come from what
// shipped, not from what the spec says today.
test('theSDKsLimitsComeFromWhatShipped', () => {
  const at = shippedRepo()
  for (const most of [100, 75, 80]) land(at, history(most))
  const client = join(at.root, 'modules', 'framework', 'src', 'client', 'generated')
  const { slack } = JSON.parse(readFileSync(join(client, 'catalogue.json'), 'utf8')).capabilities
  assert.deepEqual(slack.limits.slackHistory, [
    { since: 1, value: 50 },
    { since: 4, value: 80 },
  ])
  assert.match(readFileSync(join(client, 'baseline.ts'), 'utf8'), /\n {2}slackHistory: 50,\n/)
})

test('aSnapshotThatDoesntReadIsRefusedByName', () => {
  const at = movedOn()
  writeFileSync(snapshot(at.protocol, 'slack/1.json'), '{')
  assert.throws(
    () => run(at.protocol, at.root, true, noDocs),
    (error: unknown) =>
      error instanceof SpecError && error.message.startsWith("released/slack/1.json: isn't JSON"),
  )
})
