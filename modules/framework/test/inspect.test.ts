// What `bifrost-module inspect` answers: each outcome in text and in JSON, the four facts it keeps
// apart about a call, and what it says with no module, a good one and a broken one around it.
// inspect-cli.test.ts runs the command itself. It reads the reference the build wrote, so pnpm
// build has to have run. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/inspect.test.ts, from modules/.
import assert from 'node:assert/strict'
import { cpSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { describe, onTestFinished, test } from 'vitest'

import { blocks } from '../src/blocks/schema.ts'
import { behindEngineFlags, floorLimited, withheldByHost } from '../src/build/module-runtime.ts'
import { catalogue } from '../src/client/generated/catalogue.ts'
import * as client from '../src/client/index.ts'
import { parse } from '../src/commands.ts'
import type { Entry } from '../src/reference/format.ts'
import { answer } from '../src/reference/inspect.ts'
import type { Knowledge } from '../src/reference/knowledge.ts'
import { shippedKnowledge } from '../src/reference/knowledge.ts'
import { hostLimits } from '../src/testing/host.ts'
import { manifest } from './temp-module.ts'

const recipes = join(import.meta.dirname, 'fixtures', 'recipes')
const knowledge = shippedKnowledge({ recipes })
const { limits } = client
// The hooks the SDK hands an author, so a new one is counted without being added here.
const hooks = Object.keys(client).filter(name => /^use[A-Z]/.test(name))

// A folder with the manifest given in it, as JSON or as it's written, or with none.
function folder(contents?: Record<string, unknown> | string): string {
  const root = mkdtempSync(join(tmpdir(), 'inspect-'))
  onTestFinished(() => rmSync(root, { recursive: true, force: true }))
  if (contents !== undefined) {
    const text = typeof contents === 'string' ? contents : JSON.stringify(contents)
    writeFileSync(join(root, 'bifrost-module.json'), text)
  }
  return root
}

function ask(args: string, root = folder(), from: Knowledge = knowledge) {
  const command = parse(['inspect', ...args.split(' ').filter(Boolean)])
  assert.ok(command?.name === 'inspect' && command.asked.form !== 'project', args)
  const given = answer(command.asked, from, root)
  // biome-ignore lint/suspicious/noExplicitAny: a test reads whatever the document holds
  const json = JSON.parse(JSON.stringify(given.fields)) as any
  assert.ok(!/[^\n -~]/.test(given.text), 'the text is ASCII')
  for (const line of given.text.split('\n')) assert.ok(line.length <= 100, line)
  return { ...given, json }
}

const wants = (id: string, optional?: true) => ({
  id,
  reason: 'To show the channels you pick.',
  ...(optional ? { optional } : {}),
})
const slack = manifest({ permissions: [wants('slack-read')] })
const slackNow = knowledge.catalogue.capabilities.find(each => each.name === 'slack')?.baseline ?? 0
const slackNext = slackNow + 1

describe('aCallAnswersFourQuestionsApart', () => {
  test('withNoModuleItSaysOnlyWhatTheSDKKnows', () => {
    const { outcome, code, json, text } = ask('slack.history')
    assert.deepEqual([outcome, code], ['found', 0])
    assert.equal(json.operation, 'bifrost.slack.history')
    assert.deepEqual(json.support, { inSdk: true, since: 1 })
    assert.deepEqual(json.permission, { id: 'slack-read', grant: 'unknown' })
    assert.equal(json.availability, undefined)
    assert.deepEqual(json.context, {
      available: false,
      reason: "There's no bifrost-module.json in this folder.",
    })
    assert.match(text, /^bifrost\.slack\.history {2}call {2}since Slack 1\n/)
    assert.match(text, /Needs +slack-read/)
    assert.match(text, /There's no bifrost-module\.json in this folder\./)
  })

  test('aPermissionTheManifestLeavesOut', () => {
    const { outcome, code, json, text } = ask('bifrost.slack.history', folder(manifest()))
    assert.deepEqual([outcome, code], ['permission-missing', 0])
    assert.deepEqual(json.context, { available: true })
    assert.deepEqual(json.availability, {
      guaranteedByMinimum: true,
      minimumRevision: slackNow,
      minimumSource: 'baseline',
    })
    assert.deepEqual(json.permission, { id: 'slack-read', declared: false, grant: 'unknown' })
    assert.match(text, /Add slack-read to bifrost-module\.json/)
    assert.match(text, /only known when the\s+module runs/)
  })

  test('aPermissionItAsksFor', () => {
    const { outcome, json, text } = ask('bifrost.slack.history', folder(slack))
    assert.equal(outcome, 'found')
    assert.deepEqual(json.permission, { id: 'slack-read', declared: true, grant: 'unknown' })
    assert.doesNotMatch(text, /Add slack-read/)
  })

  // Optional is its own fact, and never one that raises a minimum.
  test('aPermissionItCanDoWithout', () => {
    const root = folder(manifest({ permissions: [wants('slack-read', true)] }))
    const { outcome, json, text } = ask('bifrost.slack.history', root)
    assert.equal(outcome, 'found')
    assert.deepEqual(json.permission, {
      id: 'slack-read',
      declared: true,
      optional: true,
      grant: 'unknown',
    })
    assert.equal(json.availability.minimumSource, 'baseline')
    assert.match(text, /slack-read is optional/)
  })

  test('aHookAnswersForTheCallsItMakes', () => {
    const { outcome, json } = ask('useSlack', folder(manifest()))
    assert.equal(outcome, 'permission-missing')
    assert.deepEqual(
      json.calls.map((each: { operation: string }) => each.operation),
      ['bifrost.slack.history'],
    )
    assert.equal(json.calls[0].permission.declared, false)
    const twice = ask('useStorage', folder(manifest())).text.match(/Every Bifrost/g)
    assert.equal(twice?.length, 1)
  })

  test('aBlockSaysWhichPropNeedsWhat', () => {
    const { outcome, json } = ask('SourceLink', folder(slack))
    assert.equal(outcome, 'found')
    assert.deepEqual(json.permissions, [
      { id: 'open-links', prop: 'href', declared: false, grant: 'unknown' },
      { id: 'slack-read', prop: 'slack', declared: true, grant: 'unknown' },
    ])
    // Only the prop needs it, so the card never tells an author who uses the other to add it.
    const { text } = ask('SourceLink', folder(manifest()))
    assert.match(text, /To use slack, add slack-read to bifrost-module\.json\./)
    assert.doesNotMatch(text, /^(?:Module)? +Add /m)
    assert.equal(ask('DiscussButton', folder(manifest())).outcome, 'permission-missing')
  })
})

// The knowledge with history brought by the next Slack, and a permission that came with it, as no
// call in the SDK is above the baseline today.
function later(): Knowledge {
  const history = knowledge.entries['bifrost.slack.history']
  assert.ok(history !== undefined)
  const { catalogue } = knowledge
  return {
    ...knowledge,
    entries: { ...knowledge.entries, 'bifrost.slack.history': { ...history, since: slackNext } },
    catalogue: {
      ...catalogue,
      capabilities: catalogue.capabilities.map(each =>
        each.name === 'slack' ? { ...each, latest: slackNext } : each,
      ),
      permissions: catalogue.permissions.map(each =>
        each.id === 'slack-read' ? { ...each, introduced: slackNext } : each,
      ),
    },
  }
}

describe('aCallAboveTheMinimum', () => {
  test('namesTheGuardAndTheFixAndSaysToAsk', () => {
    const root = folder(manifest({ permissions: [wants('slack-read', true)] }))
    const { outcome, code, json, text } = ask('slack.history', root, later())
    assert.deepEqual([outcome, code], ['found', 0])
    assert.deepEqual(json.support, { inSdk: true, since: slackNext })
    assert.deepEqual(json.availability, {
      guaranteedByMinimum: false,
      minimumRevision: slackNow,
      minimumSource: 'baseline',
    })
    assert.match(text, /const history = bifrost\.slack\.history/)
    assert.match(text, new RegExp(`fix --require slack@${slackNext} --dry-run`))
    assert.match(text, /ask the user first/)
  })

  test('isGuaranteedByAPermissionTheModuleNeeds', () => {
    const { json, text } = ask('slack.history', folder(slack), later())
    assert.deepEqual(json.availability, {
      guaranteedByMinimum: true,
      minimumRevision: slackNext,
      minimumSource: 'permission',
    })
    assert.match(text, new RegExp(`minimum Slack ${slackNext}, from slack-read`))
  })
})

describe('aModuleItCannotReadNeverStopsAnAnswer', () => {
  test.each([
    { name: 'notJSON', contents: '{', reason: /JSON/ },
    { name: 'notAManifest', contents: '[]', reason: /\S/ },
    {
      name: 'aPermissionBifrostHasNot',
      contents: manifest({ permissions: [wants('x')] }),
      reason: /\S/,
    },
  ])('$name', ({ contents, reason }) => {
    const { outcome, code, json, text } = ask('slack.history', folder(contents))
    assert.match(text, /^Module +\S/m)
    assert.doesNotMatch(text, /In a\s+module's/)
    assert.deepEqual([outcome, code], ['found', 0])
    assert.equal(json.context.available, false)
    assert.match(json.context.reason, reason)
    assert.equal(json.permission.declared, undefined)
  })
})

test('aGrantIsAlwaysUnknown', () => {
  for (const [id, entry] of Object.entries(knowledge.entries)) {
    if (!['call', 'hook', 'block', 'permission'].includes(entry.kind)) continue
    for (const root of [undefined, slack]) {
      const found = JSON.stringify(ask(id, folder(root)).json)
      assert.ok(!/"grant":(?!"unknown")/.test(found), id)
    }
  }
})

test('everyEntryHasACardInTextAndJSON', () => {
  for (const [id, entry] of Object.entries(knowledge.entries)) {
    if (['boundary', 'runtime', 'recipe', 'guide'].includes(entry.kind)) continue
    for (const full of ['', ' --full']) {
      const { code, json, text } = ask(`${id}${full}`)
      assert.equal(code, 0, id)
      assert.equal(json.entry.id, id)
      assert.ok(text.startsWith(`${id}  ${entry.kind}`), text)
      assert.doesNotMatch(text.split('\n')[0] ?? '', /undefined|null/)
      // It holds the whole doc of anything but a call, so this is what keeps a doc short.
      if (full === '') assert.ok(text.split('\n').length <= 34, `${id}\n${text}`)
    }
  }
})

// Bifrost only reads a thread for a message it's already read from the channel, with replies, so
// the short card says so and the example is one it would take.
test('aThreadsCardShowsOneBifrostWouldRead', () => {
  const { json, text } = ask('bifrost.slack.thread')
  assert.match(text.split('\n\n')[0] ?? '', /already\s+read\s.*\sreplies/s)
  const [[key, [parent, reply]]] = Object.entries(json.entry.sample.example) as [
    [string, Record<string, unknown>[]],
  ]
  const [channel = '', ts] = key.split('/')
  assert.deepEqual([parent?.ts, parent?.replies, reply?.threadTs], [ts, 1, ts])
  const { json: history } = ask('bifrost.slack.history')
  assert.deepEqual(history.entry.sample.example[channel][0], parent)
})

// The module host turns some calls down itself, and says so in words for a log, so the card is
// where an author finds out what to do about one.
test('aRefusalOfTheHostsSaysWhatToDo', () => {
  const says = {
    'too-many-calls': /32 calls waiting, .*, so wait/,
    'call-too-large': /`limits\.callArgsBytes`.* answer .*, so send or ask for less/,
    'bad-call': /plain JSON.*, so /,
    'bad-answer': /, so /,
  }
  assert.equal(hostLimits.callsInFlight, 32)
  for (const [code, what] of Object.entries(says)) {
    const { json } = ask(code)
    assert.match(json.entry.summary, what, code)
    assert.equal(json.entry.detail, undefined, 'it says it in one sentence')
  }
  const { json, text } = ask('limits.callArgsBytes')
  assert.deepEqual([json.entry.id, json.entry.value], ['limit.callArgsBytes', limits.callArgsBytes])
  assert.match(text, /32 KiB/)
  assert.match(ask('list limit').text, /limit\.callArgsBytes/)
})

// Dates and numbers are JavaScript's own, so what's worth saying is that they work and whose locale
// they go by.
test('aDateOrANumberIsFormattedByTheRuntime', () => {
  const works = ['Date', 'Date.now', 'Intl', 'Intl.DurationFormat', 'toLocaleString', 'locale']
  for (const name of [...works, 'toLocaleTimeString()', 'localeCompare', 'timezone', 'timeZone']) {
    const { outcome, code, text } = ask(name)
    assert.deepEqual([outcome, code], ['found', 0], name)
    assert.match(text, /leave\s+the\s+locale\s+out/, name)
    assert.match(text, /inspect\s+guide\s+panels/, name)
  }
  for (const name of ['Intl.Zebra', 'toLocaleZebra']) assert.equal(ask(name).code, 1, name)
})

test('aFieldSaysItsUnitAndItsRange', () => {
  const { text } = ask('type.UsageWindow')
  assert.match(text, /usedPercent: number, 0 to 100$/m)
  assert.match(text, /resetsAt: number \| null, milliseconds since 1970$/m)
  assert.match(ask('type.Usage').text, /updatedAt: number, milliseconds since 1970$/m)
  // What useSlack's messages have for one that's only a picture.
  assert.match(
    ask('type.SlackMessage').text,
    /empty\s+for\s+a\s+message\s+that's\s+only\s+a\s+file/,
  )
})

test('namesAreFoundHoweverTheyAreWritten', () => {
  const same = ['bifrost.slack.history', 'slack.history', 'history', 'HISTORY', 'slack.history()']
  for (const name of same) assert.equal(ask(name).json.entry.id, 'bifrost.slack.history', name)
  assert.equal(ask('slack-read').json.entry.id, 'permission.slack-read')
  assert.equal(ask('sourcelink').json.entry.id, 'SourceLink')
  assert.equal(ask('SlackPage').json.entry.id, 'type.SlackPage')
})

// The card for something nobody has described yet says what it does know, and that the rest is to
// come, and never leaves a blank or says there's no such thing.
test('aHookWithNoDocsSaysWhatItCallsAndNeeds', () => {
  const bare = (id: string) => ({ ...(knowledge.entries[id] as Entry), summary: null, detail: '' })
  const undescribed = {
    ...knowledge,
    entries: {
      ...knowledge.entries,
      useSlack: bare('useSlack'),
      useRefresh: bare('useRefresh'),
      Row: bare('Row'),
    },
  }
  const { json, text } = ask('useSlack', folder(), undescribed)
  assert.equal(json.entry.summary, null)
  assert.equal(json.entry.documented, false)
  assert.match(
    text,
    /Its docs are still to come\. It calls bifrost\.slack\.history, which needs\s+slack-read\./,
  )
  const refresh = ask('useRefresh', folder(), undescribed).text
  assert.match(refresh, /still to come\. It makes no calls and needs no permission\./)
  const found = ask('find useSlack', folder(), undescribed).text
  assert.match(found, /useSlack +hook +Docs still to come\. Calls bifrost\.slack\.history/)
  assert.match(ask('Row', folder(), undescribed).text, /to come\. It takes gap and align\./)
})

// Someone who only reads the short card should get it right first time, so a hook's and a block's
// has the whole doc in its paragraphs, and what a prop's name doesn't say.
test('theShortCardHasTheWholeDoc', () => {
  const { text } = ask('useSlack')
  assert.match(text, /Reads a Slack channel's newest messages/)
  assert.match(text, /\n\n {2}`slack-not-connected` means/)
  assert.match(
    ask('Button').text,
    /label: string, up to 200, one line\. What's read out, and what shows/,
  )
  assert.match(ask('runModule').text, /Related +.*type\.ModuleRun/)
  // A list has one line of it, without the example.
  const found = ask('list hook').text
  assert.match(found, /\nuseSlack +hook +Reads a Slack channel's newest messages, newest first\.\n/)
  assert.equal(ask('useStorage').text.match(/Saves something/g)?.length, 1)
  assert.match(ask('ModuleRun').text, /\n +settle: \(\) => Promise<void>\n/)
  // A run's fields say what each is for in --full.
  assert.match(ask('ModuleRun --full').text, /settle: .*\. Waits until the module has/)
})

// What a run has isn't an entry of its own, and it's what a test's author has in front of them.
test('aMemberOfATypeByItsName', () => {
  for (const name of ['run.advance', 'ModuleRun.advance', 'advance']) {
    const { outcome, code, json, text } = ask(name)
    assert.deepEqual([outcome, code], ['listed', 0], name)
    assert.deepEqual(json.members[0].id, 'type.ModuleRun', name)
    assert.match(
      text,
      /ModuleRun +advance: \(ms: number\) => Promise<void>\. Moves the module's clock/,
    )
  }
  assert.equal(ask('run.wait').outcome, 'no-match')
})

describe('theAnswersThatSayNo', () => {
  test('unsupportedCitesWhereItIsSettled', () => {
    const { outcome, code, json, text } = ask('slack.search')
    assert.deepEqual([outcome, code], ['unsupported', 1])
    assert.equal(json.requested, 'slack.search')
    assert.equal(json.entry.id, 'boundary.slack-search')
    assert.equal(json.entry.settled.path, 'modules/framework/guides/slack.md')
    assert.match(text, /^A module can't search Slack\./)
    assert.match(text, /Instead +\S/)
    // Where it's settled is a file of the repo, so the short card leaves it out.
    assert.doesNotMatch(text, /Settled|\.md/)
    const full = ask('slack.search --full').text
    assert.match(full, /Settled +modules\/framework\/guides\/slack\.md, Reading Slack/)
  })

  test('everythingTheRuntimeLacksSaysWhich', () => {
    for (const name of withheldByHost) {
      const { outcome, code, json } = ask(name)
      assert.deepEqual(
        [outcome, code, json.entry.why],
        ['unavailable', 1, 'withheld-by-host'],
        name,
      )
    }
    for (const name of behindEngineFlags) {
      const { outcome, json, text } = ask(name)
      assert.deepEqual([outcome, json.entry.why], ['unavailable', 'behind-engine-flag'], name)
      assert.doesNotMatch(text, /never|impossible/i)
    }
    for (const { name, macOS } of floorLimited) {
      const { outcome, code, json, text } = ask(name)
      assert.deepEqual([outcome, code], ['needs-newer-macos', 1], name)
      assert.equal(json.entry.macOS, macOS)
      assert.match(text, new RegExp(`macOS ${macOS}`))
      assert.match(text, /macOS 26\.0/)
    }
    assert.equal(ask('globalThis.fetch').outcome, 'unavailable')
    assert.equal(ask('crypto.randomUUID').json.entry.id, 'runtime.crypto')
    assert.match(ask('fetch').text, /can't access\s+the\s+network\s+directly/)
  })

  test('notInTheSDKNamesTheVersionAndTheClosest', () => {
    const { outcome, code, json, text } = ask('slack.react')
    assert.deepEqual([outcome, code], ['not-in-sdk', 1])
    assert.ok(json.closest.length > 0)
    for (const id of json.closest) assert.ok(knowledge.entries[id] !== undefined, id)
    assert.match(text, /^slack\.react isn't in SDK \S+/)
    assert.equal(ask('useSlak').json.closest[0], 'useSlack')
  })

  // bifrost.slack is there, as what its calls sit on, so it's never said to be missing.
  test('aGroupOfCallsSaysWhatIsOnIt', () => {
    for (const [name, on] of [
      ['bifrost.slack', 'bifrost.slack.history'],
      ['bifrost.storage', 'bifrost.storage.get'],
      ['bifrost.host', 'bifrost.host.revision'],
    ] as const) {
      const { outcome, code, json, text } = ask(name)
      assert.deepEqual([outcome, code, json.group], ['listed', 0, name])
      assert.ok(json.entries.some((each: { id: string }) => each.id === on))
      assert.match(text, new RegExp(`^${name} has:`))
    }
  })

  test('ambiguousGivesTheCandidates', () => {
    const { outcome, code, json, text } = ask('notify')
    assert.deepEqual([outcome, code], ['ambiguous', 1])
    const ids = json.candidates.map((each: { id: string }) => each.id)
    assert.deepEqual(ids, ['bifrost.notify', 'capability.notify', 'permission.notify'])
    assert.match(text, /bifrost\.notify +call/)
  })

  test('noMatchNeverInventsAName', () => {
    const { outcome, code, json } = ask('find zebra xylophone')
    assert.deepEqual([outcome, code], ['no-match', 1])
    assert.deepEqual(json.matches, [])
    const word = ask('zebra')
    assert.deepEqual([word.outcome, word.code], ['no-match', 1])
    assert.match(word.text, /inspect find zebra/)
  })
})

// What the reference missed is never the same answer as what the SDK hasn't got.
describe('notCoveredYetIsNeverNotSupported', () => {
  test('anExportTheReferenceMissed', () => {
    const { useSlack: _, ...entries } = knowledge.entries
    const aliases = Object.fromEntries(
      Object.entries(knowledge.aliases).filter(([, ids]) => !ids.includes('useSlack')),
    )
    const { outcome, text } = ask('useSlack', folder(), { ...knowledge, entries, aliases })
    assert.equal(outcome, 'not-covered')
    assert.match(text, /isn't covered by this reference yet/)
  })
})

test('everyExportTheReferenceHasIsFoundInTheDeclarations', () => {
  const exports = Object.entries(knowledge.entries)
    .filter(([id, { from }]) => from !== undefined && !id.startsWith('bifrost.'))
    .map(([id]) => id.replace(/^(?:type|testing|build|release)\./, ''))
  assert.ok(exports.length > 80, String(exports.length))
  for (const name of exports) assert.ok(knowledge.exports(name), name)
  assert.ok(!knowledge.exports('useSlak'))
  // Declared in a file the package only uses inside itself.
  assert.ok(!knowledge.exports('hookCalls'))
})

describe('namesFromOutsideTheSDK', () => {
  test('partsOfReactThatWorkInAModule', () => {
    for (const name of ['useState', 'React.useState', 'Suspense', 'useEffect()']) {
      const { outcome, code, json, text } = ask(name)
      assert.deepEqual([outcome, code], ['found', 0], name)
      assert.deepEqual([json.entry.kind, json.entry.from], ['react', 'react'])
      assert.match(text, /part of React, and a module can use it/)
    }
    const { outcome, text } = ask('ViewTransition')
    assert.equal(outcome, 'not-covered')
    assert.match(text, /part of React, but nobody has tried it in a module/)
  })

  // The four the host does add, one of which has the name of a module of Node's.
  test('theGlobalsTheHostGives', () => {
    for (const name of ['setTimeout', 'clearTimeout', 'queueMicrotask', 'console', 'console.log']) {
      const { outcome, code, text } = ask(name)
      assert.deepEqual([outcome, code], ['found', 0], name)
      assert.match(text, /a module can use it/)
    }
    assert.equal(ask('console.table').outcome, 'unavailable')
  })

  test('modulesOfNodes', () => {
    for (const name of ['node:fs', 'fs', 'fs/promises', 'node:test']) {
      const { outcome, code, text } = ask(name)
      assert.deepEqual([outcome, code], ['unavailable', 1], name)
      assert.match(text, /one of Node's modules, and a module can't bundle those/)
    }
  })

  test('otherPackages', () => {
    for (const name of ['@tanstack/react-query', 'date-fns/format']) {
      const { outcome, code, text } = ask(name)
      assert.deepEqual([outcome, code], ['not-covered', 1], name)
      assert.match(text, /A module can bundle a\s+package/)
    }
    // A plain word might be a package or might not, so it's told with the search.
    assert.match(ask('zod').text, /inspect find zod[\s\S]*can bundle a\s+package/)
    const tool = ask('vite')
    assert.equal(tool.outcome, 'unavailable')
    assert.match(tool.text, /never belong in module\.js/)
    const own = ask('@bifrost-modules/module-framework/testing')
    assert.deepEqual([own.outcome, own.code], ['listed', 0])
    assert.ok(own.json.entries.some((each: { id: string }) => each.id === 'testing.runModule'))
  })
})

describe('aPropOnItsOwn', () => {
  test('saysWhichBlocksHaveIt', () => {
    const { outcome, code, json, text } = ask('onChange')
    assert.deepEqual([outcome, code, json.prop], ['listed', 0, 'onChange'])
    assert.deepEqual(
      json.blocks.map((each: { id: string }) => each.id),
      ['Segmented', 'Select', 'TextField'],
    )
    assert.match(text, /TextField +onChange: \(text: string\) => void/)
    assert.equal(ask('onpress').json.prop, 'onPress')
  })

  test('orTheNearestThatIsReal', () => {
    for (const [name, real] of [
      ['onClick', 'onPress'],
      ['onSelect', 'onChange'],
      ['onPres', 'onPress'],
      ['placeHolderText', 'placeholder'],
    ] as const) {
      const { outcome, code, json, text } = ask(name)
      assert.deepEqual([outcome, code, json.closest[0]], ['not-in-sdk', 1, real], name)
      assert.match(text, new RegExp(`No block has ${name}`))
      assert.ok(text.includes(real))
    }
    const { outcome, json, text } = ask('className')
    assert.deepEqual([outcome, json.closest], ['not-in-sdk', []])
    assert.match(text, /Bifrost draws the blocks/)
  })
})

test('anEmptyNameIsTheOverview', () => {
  for (const args of [[''], ['  ']]) {
    const command = parse(['inspect', ...args])
    assert.ok(command?.name === 'inspect' && command.asked.form !== 'project')
    assert.equal(answer(command.asked, knowledge, folder()).outcome, 'listed')
  }
})

describe('findAndList', () => {
  test('findShowsFiveWithWhyAndHowToSeeTheRest', () => {
    const { outcome, code, json, text } = ask('find slack messages')
    assert.deepEqual([outcome, code], ['matched', 0])
    assert.deepEqual(json.query, ['slack', 'messages'])
    assert.ok(json.matches.length <= 5)
    assert.ok(json.total >= json.matches.length)
    for (const each of json.matches) assert.ok(each.matched.length > 0, each.id)
    assert.match(text, /matched slack, messages/)
    if (json.total > 5) assert.match(text, /5 of \d+ matches\. Add --all to see every one\./)
    assert.equal(ask('find slack messages --all').json.matches.length, json.total)
  })

  test('anUnsureFindSaysSo', () => {
    const { json, text } = ask('find slack emoji keyboard')
    assert.equal(json.sure, false)
    assert.match(text, /^Nothing matches all of that\./)
    assert.match(text, /nothing for emoji, keyboard/)
  })

  test('findPutsABoundaryFirstWhenThatIsTheAnswer', () => {
    assert.equal(ask('find search slack').json.matches[0].id, 'boundary.slack-search')
  })

  test('listTakesAKind', () => {
    const all = ask('list')
    assert.equal(all.outcome, 'listed')
    assert.equal(all.json.kinds.hook, hooks.length)
    for (const kind of ['hook', 'hooks']) {
      const { json } = ask(`list ${kind}`)
      assert.equal(json.entries.length, hooks.length)
      assert.equal(json.entries[0].id, 'useCall')
    }
    assert.deepEqual([ask('list zebra').outcome, ask('list zebra').code], ['no-match', 1])
  })

  test('onItsOwnItSaysWhatThereIsAndWhereToStart', () => {
    const { outcome, code, json, text } = ask('')
    assert.deepEqual([outcome, code], ['listed', 0])
    assert.deepEqual([json.coverage.partial, json.coverage.missing], [false, []])
    assert.match(text, /^Bifrost module SDK \S+/)
    const calls = Object.keys(catalogue.calls).length
    const drawn = Object.keys(blocks).length
    assert.ok(text.includes(`${calls} calls  ${hooks.length} hooks  ${drawn} blocks`), text)
    assert.match(text, /inspect find <words>/)
    assert.match(text, /inspect guide +how to go about something/)
  })
})

describe('recipes', () => {
  test('listsTheOnesThereAre', () => {
    const { outcome, json, text } = ask('recipe')
    assert.equal(outcome, 'listed')
    assert.deepEqual(
      json.recipes.map((each: { name: string }) => each.name),
      ['slack-reader'],
    )
    assert.match(text, /slack-reader +slack-read/)
    const none = ask('recipe', folder(), shippedKnowledge({ recipes: '/nonexistent' }))
    assert.deepEqual([none.outcome, none.code, none.json.recipes], ['listed', 0, []])
    assert.match(none.text, /This SDK has no recipes yet\./)
  })

  test('showsOne', () => {
    const { outcome, json, text } = ask('recipe slack-reader')
    assert.equal(outcome, 'found')
    assert.deepEqual(json.recipe.permissions, ['slack-read'])
    assert.deepEqual(json.recipe.files, [
      'README.md',
      'bifrost-module.json',
      'sample-data.json',
      'src/module.tsx',
      'test/module.test.ts',
    ])
    assert.deepEqual(json.recipe.uses, ['useSlackChannels', 'useSlack', 'Select', 'ErrorLine'])
    assert.match(text, /Covers +no channels chosen/)
    assert.match(text, /bifrost-module inspect recipe slack-reader src\/module\.tsx/)
    assert.equal(ask('slack-reader').json.recipe.name, 'slack-reader')
  })

  test('printsAFileAndOnlyOneOfItsOwn', () => {
    const { outcome, json, text } = ask('recipe slack-reader src/module.tsx')
    assert.equal(outcome, 'found')
    assert.equal(json.file.path, 'src/module.tsx')
    assert.equal(json.file.text, text)
    assert.match(text, /^import \{\s+ErrorLine/)
    for (const path of ['../slack-reader/README.md', '/etc/hosts', 'src']) {
      const { outcome, code } = ask(`recipe slack-reader ${path}`)
      assert.deepEqual([outcome, code], ['no-match', 1], path)
    }
  })

  test('oneThatIsNotThereNamesTheOnesThatAre', () => {
    const { outcome, code, json } = ask('recipe zebra')
    assert.deepEqual([outcome, code, json.recipes], ['no-match', 1, ['slack-reader']])
  })

  // A recipe that's wrong is the SDK's fault, so it's never told as a refusal of the module's, and
  // it only gets in the way of somebody asking for that recipe.
  test.each([
    { name: 'noFrontMatter', file: 'README.md', text: '# Slack reader\n', why: /no front matter/ },
    {
      name: 'aKeyItDoesNotKnow',
      file: 'README.md',
      text: '---\ntitle: A\nauthor: B\n---\n',
      why: /has "author: B"/,
    },
    {
      name: 'aKeyLeftOut',
      file: 'README.md',
      text: '---\ntitle: A\nsummary: B\nuses:\n  - useSlack\n---\n',
      why: /covers isn't a list/,
    },
    {
      name: 'aUseTheSDKHasNot',
      file: 'README.md',
      text: '---\ntitle: A\nsummary: B\nuses:\n  - useSlak\ncovers:\n  - C\n---\n',
      why: /no entry useSlak/,
    },
    { name: 'aManifestBifrostRefuses', file: 'bifrost-module.json', text: '{}', why: /\S/ },
  ])('oneThatIsWrong $name', ({ file, text, why }) => {
    const copy = folder()
    cpSync(recipes, copy, { recursive: true })
    writeFileSync(join(copy, 'slack-reader', file), text)
    cpSync(join(recipes, 'slack-reader'), join(copy, 'another'), { recursive: true })
    const some = shippedKnowledge({ recipes: copy })
    const ways = ['recipe slack-reader', 'recipe slack-reader src/module.tsx', 'slack-reader']
    for (const asked of ways) {
      assert.throws(
        () => ask(asked, folder(), some),
        (error: Error) =>
          error.name === 'RecipeError' &&
          error.message.startsWith("The recipe slack-reader can't be read: ") &&
          why.test(error.message),
      )
    }
    assert.equal(ask('recipe another', folder(), some).outcome, 'found')
    assert.equal(ask('slack.history', folder(), some).outcome, 'found')
    // These go on without it and say so.
    for (const asked of ['recipe', 'list', 'list recipe', 'find channel picker']) {
      const { code, json, text } = ask(asked, folder(), some)
      assert.equal(code, 0, asked)
      assert.deepEqual(json.unreadRecipes, ['slack-reader'], asked)
      assert.match(text, /The\s+recipe\s+slack-reader\s+can't\s+be\s+read/, asked)
    }
  })

  test('everyOneThatShipsCanBeRead', () => {
    const shipped = shippedKnowledge()
    assert.deepEqual([...shipped.unreadRecipes.keys()], [])
    assert.ok(shipped.recipes.length > 0)
    assert.equal(ask('list recipe', folder(), shipped).json.unreadRecipes, undefined)
  })
})
