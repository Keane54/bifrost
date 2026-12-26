// Tests what a release promised: the snapshot of each contract a release shipped, which
// --record-release takes from the tag's own lock, what a change can't take away from any of them
// whatever the base says, and what it takes to prove nothing unrecorded shipped what a change takes
// away. Each case gets a git repo of its own from releases-repo.ts, and its tags are only ever
// there. Vitest runs this file as it is: pnpm exec vitest run protocol/test/released.test.ts, from
// modules/.
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'

import { describe, test } from 'vitest'

import { loadSpecs, SpecError } from '../src/check.ts'
import type { Lock } from '../src/lock.ts'
import { readLock } from '../src/lock.ts'
import { planLock, summaryLines } from '../src/plan.ts'
import { loadSnapshots, nothingReleased, releasedByTags } from '../src/released.ts'
import { ReleaseError, releaseCheck } from '../src/releases.ts'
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
  tableOf,
  withBase,
  writeTable,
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

// Tags the checkout as a release and records it on main.
function release(at: { root: string; protocol: string }, version: string) {
  git(at.root, 'tag', `v${version}`)
  const result = run(at.protocol, at.root, false, { ...withBase('HEAD'), record: `v${version}` })
  assert.deepEqual([result.breaches, result.releaseRefusals], [[], []])
  save(at.root, `record ${version}`)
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

test('aReleaseKeepsTheRevisionItShippedAndNoneBetween', () => {
  const { protocol } = hundredShipped()
  assert.equal(slackAt(protocol), 3)
  assert.deepEqual(readdirSync(snapshot(protocol, 'slack')).sort(), ['1.json', '3.json'])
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

// v1.8.0 has the lock and no row yet, which is the gap between a tag and its record. Nothing here
// knows what it shipped, so a change that takes something away waits for the record.
test('anUnrecordedReleaseStopsANarrowing', () => {
  const at = repo()
  git(at.root, 'tag', 'v1.8.0')
  const result = land(at, without('slack.user'))
  assert.deepEqual(result.breaches, [])
  assert.deepEqual(result.releaseRefusals, [
    'v1.8.0 has the module host and no row in modules/protocol/releases.json, so this change ' +
      'could go against something it shipped. Run node modules/protocol/generate.ts ' +
      '--record-release v1.8.0 and merge that first.',
  ])
  assert.deepEqual(result.written, [])
})

// Opening an enum and loosening ui where a build can't see it are refused once they've shipped, so
// an unrecorded release stops both as it stops a cut, whichever way the generator runs.
describe('whatOnlyAReleaseRefusesWaitsForItsRecordToo', () => {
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
    writeTable(at.protocol, tableOf({ ...shipped, notes: 3, ui: 1 }))
    const made = run(at.protocol, at.root, false, withBase('HEAD'))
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
  // Until a release has its row the baseline goes up with ui, as there's nothing for the icon to be
  // later than, and once it has, nothing in ui is later yet.
  test('aNewIconTakesTheBaselineWithItWhileNothingIsOut', () => {
    const at = uiRepo()
    for (const result of both(at, 'ui', plus)) {
      assert.deepEqual([result.breaches, result.written], [[], []])
      assert.deepEqual(result.releaseRefusals, [
        'releases.json: the framework 1 baseline has ui at 1, but icons.plus came after that, ' +
          'and no release is out for it to be later than, so set it to 2',
      ])
    }
    writeTable(at.protocol, tableOf({ ...shipped, notes: 3, ui: 2 }))
    for (const result of both(at, 'ui', () => {})) {
      assert.deepEqual([result.breaches, result.releaseRefusals], [[], []])
    }
    assert.deepEqual(catalogue(at), [undefined, 2])
  })

  test('aNewIconWaitsForTheRecordOfARelease', () => {
    const at = uiRepo()
    git(at.root, 'tag', 'v1.8.0')
    for (const { releaseRefusals, written } of both(at, 'ui', plus)) {
      assert.deepEqual([releaseRefusals.length, written], [1, []])
      assert.match(releaseRefusals[0], /^v1\.8\.0 has the module host and no row/)
    }
  })

  test('andIsLaterOnceItHasOne', () => {
    const at = uiRepo()
    release(at, '1.8.0')
    for (const result of both(at, 'ui', plus)) {
      assert.deepEqual([result.breaches, result.releaseRefusals], [[], []])
    }
    assert.deepEqual(catalogue(at), [{ 'icons.plus': 2 }, 2])
  })

  test('anOpenedEnumGoesThroughWhileNothingIsOut', () => {
    const [[, name, change]] = rows
    const [made, checked] = both(uiRepo(), name, change)
    assert.deepEqual([made.breaches, made.releaseRefusals], [[], []])
    assert.deepEqual([checked.breaches, checked.releaseRefusals, checked.stale], [[], [], []])
  })

  describe.each(rows)('%s', (_kind, name, change, line) => {
    test('withAnUnrecordedRelease', () => {
      const at = uiRepo()
      git(at.root, 'tag', 'v1.8.0')
      for (const result of both(at, name, change)) {
        assert.deepEqual([result.breaches, result.written], [[], []])
        assert.equal(result.releaseRefusals.length, 1)
        assert.match(result.releaseRefusals[0], /^v1\.8\.0 has the module host and no row/)
      }
    })

    test('withARecordedRelease', () => {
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

test('anUnrecordedReleaseLetsAnAdditionThrough', () => {
  const at = repo()
  git(at.root, 'tag', 'v1.8.0')
  const result = land(at, history(60))
  assert.deepEqual([result.breaches, result.releaseRefusals], [[], []])
  assert.equal(slackAt(at.protocol), 2)
})

test('anUnrecordedReleaseStopsABaselineThatMoves', () => {
  const at = repo()
  git(at.root, 'tag', 'v1.8.0')
  const base = git(at.root, 'rev-parse', 'HEAD')
  const path = join(at.protocol, 'releases.json')
  writeFileSync(path, readFileSync(path, 'utf8').replace('"notes": 2', '"notes": 1'))
  const { releaseRefusals } = run(at.protocol, at.root, true, withBase(base))
  assert.equal(releaseRefusals.length, 1)
  assert.match(releaseRefusals[0], /^v1\.8\.0 has the module host and no row/)
})

// A clone with one commit and no tags, as someone in a hurry makes one and as CI's checkout is.
function shallow(root: string): Repo {
  const at = join(ownFolder('shallow-'), 'repo')
  git(scratch, 'clone', '-q', '--depth', '1', '--no-tags', `file://${root}`, at)
  return { root: at, protocol: join(at, 'modules', 'protocol'), base: git(at, 'rev-parse', 'HEAD') }
}

test('aShallowCloneChecksOffline', () => {
  const at = shallow(shippedRepo().root)
  assert.equal(git(at.root, 'tag', '--list'), '')
  const same = run(at.protocol, at.root, true, withBase(at.base))
  assert.deepEqual([same.breaches, same.releaseRefusals, same.stale], [[], [], []])
  assert.deepEqual(land(at, history(60)).releaseRefusals, [])
  // What shipped is in the snapshots, so it's held without a tag in sight.
  assert.deepEqual(land(at, without('slack.user')).breaches, [
    'capabilities/slack.json: the call slack.user is gone (1.8.0 shipped slack 1)',
  ])
})

test('aShallowCloneCantNarrow', () => {
  const full = shippedRepo()
  land(full, history(100))
  const at = shallow(full.root)
  const wanted =
    "The tag v1.8.0 isn't here, so this can't tell whether a later release shipped what the " +
    'change goes against. Run git fetch --tags origin, then this again.'
  const result = land(at, history(75))
  assert.deepEqual([result.breaches, result.releaseRefusals], [[], [wanted]])
  git(at.root, 'fetch', '-q', '--tags', '--depth', '1', 'origin')
  assert.deepEqual(land(at, history(75)).releaseRefusals, [])

  // With no row either, any release tag shows the tags were fetched, and none shows nothing.
  const bare = shallow(repo().root)
  assert.deepEqual(land(bare, without('slack.user')).releaseRefusals, [
    "There's no release tag here, so this can't tell whether a release shipped what the change " +
      'goes against. Run git fetch --tags origin, then this again.',
  ])
})

const sha256 = (text: string) => createHash('sha256').update(text).digest('hex')

test('aChangedSnapshotIsRefused', () => {
  const at = shippedRepo()
  const file = snapshot(at.protocol, 'slack/1.json')
  const text = readFileSync(file, 'utf8')
  const base = git(at.root, 'rev-parse', 'HEAD')
  git(at.root, 'tag', '-d', 'v1.8.0')
  // A limit lowered by hand no longer matches the entry's own fingerprint, so it needs no base.
  const lowered = JSON.parse(text)
  lowered.entry.policy.limits.slackHistory.range = [1, 30]
  writeFileSync(file, `${JSON.stringify(lowered, null, 2)}\n`)
  assert.deepEqual(run(at.protocol, at.root, true, noDocs).releaseRefusals, [
    "released/slack/1.json: its sha256 isn't what its surface and policy give, so put it back as " +
      '--record-release wrote it',
  ])
  // The history isn't in the fingerprint, so there it's the base that shows it.
  const later = JSON.parse(text)
  later.entry.introduced.calls['slack.user'] = 1
  later.generatedBy = 'someone'
  writeFileSync(file, `${JSON.stringify(later, null, 2)}\n`)
  assert.deepEqual(run(at.protocol, at.root, true, withBase(base)).releaseRefusals, [
    'released/slack/1.json: changed, so put it back as the base has it',
  ])
})

test('aRemovedSnapshotIsRefused', () => {
  const at = shippedRepo()
  const base = git(at.root, 'rev-parse', 'HEAD')
  rmSync(snapshot(at.protocol, 'slack/1.json'))
  assert.deepEqual(run(at.protocol, at.root, true, noDocs).releaseRefusals, [
    "released/slack/1.json: isn't there, though 1.8.0 shipped slack 1, so put it back, or take " +
      "out 1.8.0's row and run --record-release v1.8.0",
  ])
  // Taking the row with it leaves nothing here to say so but the base.
  writeFileSync(
    join(at.protocol, 'releases.json'),
    git(at.root, 'show', 'v1.8.0:modules/protocol/releases.json'),
  )
  rmSync(join(at.protocol, 'released'), { recursive: true })
  const { releaseRefusals } = run(at.protocol, at.root, true, withBase(base))
  assert.ok(
    releaseRefusals.includes(
      'releases.json: the row for 1.8.0 is gone, so put it back as the base has it',
    ),
  )
  assert.ok(
    releaseRefusals.includes('released/slack/1.json: is gone, so put it back as the base has it'),
  )
})

test('aSnapshotNoRowNamesIsRefused', () => {
  const at = shippedRepo()
  const file = snapshot(at.protocol, 'slack/2.json')
  const extra = JSON.parse(readFileSync(snapshot(at.protocol, 'slack/1.json'), 'utf8'))
  extra.entry.revision = 2
  writeFileSync(file, `${JSON.stringify(extra, null, 2)}\n`)
  writeFileSync(snapshot(at.protocol, 'notes.txt'), 'by hand\n')
  assert.deepEqual(run(at.protocol, at.root, true, noDocs).releaseRefusals, [
    "released/notes.txt: isn't a snapshot, which is released/<name>/<revision>.json, so take " +
      'it out',
    'released/slack/2.json: no row has slack 2, so take it out',
  ])
  // One saved under another name or revision is refused by what's in it.
  rmSync(snapshot(at.protocol, 'notes.txt'))
  rmSync(file)
  extra.name = 'notes'
  writeFileSync(snapshot(at.protocol, 'slack/1.json'), `${JSON.stringify(extra, null, 2)}\n`)
  assert.deepEqual(run(at.protocol, at.root, true, noDocs).releaseRefusals, [
    'released/slack/1.json: holds notes 2, not slack 1, so put it back as --record-release ' +
      'wrote it',
    "released/slack/1.json: isn't what the lock at v1.8.0 has for slack 1, so take out the file " +
      "and 1.8.0's row and run --record-release v1.8.0",
  ])
})

// A snapshot that agrees with itself and that the base never had, so only the tag can say it's not
// what shipped.
test('aSnapshotThatDoesntMatchItsTagIsRefused', () => {
  const at = repo()
  const base = git(at.root, 'rev-parse', 'HEAD')
  git(at.root, 'tag', 'v1.8.0')
  run(at.protocol, at.root, false, { ...withBase(base), record: 'v1.8.0' })
  const file = snapshot(at.protocol, 'slack/1.json')
  const forged = JSON.parse(readFileSync(file, 'utf8'))
  edit(at.protocol, 'slack', without('slack.user'))
  const { slack } = planLock(readCheckout(at.protocol), loadSpecs(at.protocol), nothingReleased)
    .lock.capabilities
  forged.entry = { ...slack, revision: 1 }
  forged.entry.introduced.calls = Object.fromEntries(
    Object.keys(slack.introduced.calls).map(call => [call, 1]),
  )
  writeFileSync(file, `${JSON.stringify(forged, null, 2)}\n`)
  const wanted =
    "released/slack/1.json: isn't what the lock at v1.8.0 has for slack 1, so take out the file " +
    "and 1.8.0's row and run --record-release v1.8.0"
  const { releaseRefusals } = run(at.protocol, at.root, true, withBase(base))
  assert.ok(releaseRefusals.includes(wanted), releaseRefusals.join('\n'))
  // A new row or snapshot needs its tag, so leaving the tag out doesn't help.
  git(at.root, 'tag', '-d', 'v1.8.0')
  assert.ok(
    run(at.protocol, at.root, true, withBase(base)).releaseRefusals.includes(
      'releases.json: 1.8.0 has no tag v1.8.0 here, so fetch the tags or take out its row',
    ),
  )
})

// A tag that moved after its record leaves a snapshot of what the first one had. Neither can be
// trusted over the other here, so the release check stops for someone to look.
test('aStaleSnapshotIsRefused', () => {
  const at = shippedRepo()
  edit(at.protocol, 'slack', history(60))
  const lock = planLock(readCheckout(at.protocol), loadSpecs(at.protocol), nothingReleased).lock
  lock.capabilities.slack.revision = 1
  writeFileSync(join(at.protocol, 'wire.lock.json'), `${JSON.stringify(lock, null, 2)}\n`)
  commit(at.root, 'another slack 1')
  git(at.root, 'tag', '-f', 'v1.8.0')
  git(at.root, 'reset', '-q', '--hard', 'HEAD~1')
  const wanted =
    "released/slack/1.json: isn't what the lock at v1.8.0 has for slack 1, so take out the file " +
    "and 1.8.0's row and run --record-release v1.8.0"
  assert.ok(releaseCheck(at.protocol, at.root).refused.includes(wanted))
  assert.ok(run(at.protocol, at.root, true, withBase('HEAD')).releaseRefusals.includes(wanted))
})

test('recordingTwiceChangesNothing', () => {
  const at = shippedRepo()
  const files = () =>
    readdirSync(join(at.protocol, 'released'), { recursive: true, encoding: 'utf8' })
      .filter(name => name.endsWith('.json'))
      .sort()
      .map(name => [name, sha256(readFileSync(snapshot(at.protocol, name), 'utf8'))])
  const before = files()
  assert.deepEqual(
    before.map(([name]) => name),
    ['board/1.json', 'core/1.json', 'notes/2.json', 'slack/1.json', 'storage/1.json'],
  )
  assert.throws(
    () => run(at.protocol, at.root, false, { ...withBase('HEAD'), record: 'v1.8.0' }),
    (error: unknown) => error instanceof ReleaseError && /already has 1\.8\.0/.test(error.message),
  )
  // Another release that ships the same contracts adds its row and no file.
  release(at, '1.8.1')
  assert.deepEqual(files(), before)
  // And taking a record out and doing it again gives the same bytes.
  rmSync(join(at.protocol, 'released'), { recursive: true })
  const { baselines } = JSON.parse(readFileSync(join(at.protocol, 'releases.json'), 'utf8'))
  writeFileSync(
    join(at.protocol, 'releases.json'),
    `${JSON.stringify({ ...tableOf(baselines[1]) }, null, 2)}\n`,
  )
  run(at.protocol, at.root, false, { ...noDocs, record: 'v1.8.0' })
  assert.deepEqual(files(), before)
})

// Two releases that each call something else slack 2, as one cut from an old branch could.
test('oneRevisionCantMeanTwoThings', () => {
  const at = shippedRepo()
  git(at.root, 'checkout', '-q', '-b', 'patch')
  land(at, history(60))
  git(at.root, 'tag', 'v1.8.1')
  git(at.root, 'checkout', '-q', 'main')
  land(at, history(80))
  release(at, '1.9.0')
  const lines = [
    '--record-release: v1.8.1 has another slack 2 than released/slack/2.json, which 1.9.0 ' +
      'shipped, so one revision would mean two things. Look into it before recording either.',
  ]
  assert.throws(
    () => run(at.protocol, at.root, false, { ...withBase('HEAD'), record: 'v1.8.1' }),
    (error: unknown) => error instanceof ReleaseError && error.message === lines[0],
  )
  assert.ok(!existsSync(snapshot(at.protocol, 'slack/3.json')))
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
  const record = run(at.protocol, at.root, false, { ...withBase('HEAD'), record: 'v1.8.1' })
  assert.deepEqual([record.breaches, record.releaseRefusals], [[], []])
  const { revision, introduced } = readCheckout(at.protocol).capabilities.slack
  assert.deepEqual([revision, introduced.refusals['slack-busy']], [3, 3])
})

test('theFirstReleaseHasNothingBehindIt', () => {
  const at = repo()
  assert.equal(git(at.root, 'tag', '--list'), 'v1.7.0')
  const result = land(at, without('slack.user'))
  assert.deepEqual([result.breaches, result.releaseRefusals], [[], []])
  assert.deepEqual(reviewOf(result, 'slack'), ['unreleased: the call slack.user is gone'])
  assert.ok(!existsSync(join(at.protocol, 'released')))
})

test('aHostedTagWithNoRowsIsAMissingRecord', () => {
  const at = repo()
  git(at.root, 'tag', 'v1.8.0')
  // Everything that only adds goes on, and the release check says what's missing.
  assert.deepEqual(run(at.protocol, at.root, true, withBase('HEAD')).releaseRefusals, [])
  assert.match(releaseCheck(at.protocol, at.root).refused.join('\n'), /^v1\.8\.0 has no row/)
  assert.equal(land(at, without('slack.user')).releaseRefusals.length, 1)
})

// Whatever got past everything else, a release can't start from a checkout that takes away what a
// tag shipped, with or without that tag's snapshots.
test('theReleaseCheckHoldsTheCheckoutToEveryTag', () => {
  const at = repo()
  git(at.root, 'tag', 'v1.8.0')
  edit(at.protocol, 'slack', without('slack.user'))
  const { lock } = planLock(readCheckout(at.protocol), loadSpecs(at.protocol), nothingReleased)
  writeFileSync(join(at.protocol, 'wire.lock.json'), `${JSON.stringify(lock, null, 2)}\n`)
  const { refused } = releaseCheck(at.protocol, at.root)
  assert.ok(
    refused.includes(
      'capabilities/slack.json: the call slack.user is gone (1.8.0 shipped slack 1)',
    ),
    refused.join('\n'),
  )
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
  assert.deepEqual(releaseCheck(at.protocol, at.root).refused, [])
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
  const at = shippedRepo()
  writeFileSync(snapshot(at.protocol, 'core/1.json'), '{')
  assert.throws(
    () => run(at.protocol, at.root, true, noDocs),
    (error: unknown) =>
      error instanceof SpecError && error.message.startsWith("released/core/1.json: isn't JSON"),
  )
  assert.ok(dirname(snapshot(at.protocol, 'core/1.json')).endsWith('released/core'))
})
