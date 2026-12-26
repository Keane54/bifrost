// The search behind `bifrost-module inspect find`: the 36 questions an author or an agent is known
// to ask, each with the entries a good answer has in the first five it shows, and what it does
// when it isn't sure. It reads the reference the build wrote, so pnpm build has to have run.
// Vitest runs this file as it is: pnpm exec vitest run framework/test/inspect-search.test.ts, from
// modules/.
import assert from 'node:assert/strict'

import { describe, test } from 'vitest'

import { shippedKnowledge } from '../src/reference/knowledge.ts'
import { search, words } from '../src/reference/search.ts'

const knowledge = shippedKnowledge()
const shown = (query: string) => search(query.split(' '), knowledge).matches.slice(0, 5)

const history = ['useSlack', 'bifrost.slack.history']
const channels = ['useSlackChannels', 'bifrost.slack.channels']
const store = ['useStorage', 'bifrost.storage.set']
const notify = ['useNotify', 'bifrost.notify']

const suite: readonly (readonly [string, readonly string[]])[] = [
  ['messages', history],
  ['slack messages', history],
  ['latest messages from a channel', history],
  ['channel picker', channels],
  ['choose a channel', channels],
  ['open the original message', ['SourceLink']],
  ['link to a slack message', ['SourceLink']],
  ['slack disconnected', ['refusal.slack-not-connected']],
  ['permission denied', ['refusal.not-allowed']],
  ['save settings', store],
  ['summarise text with ai', ['useModuleJob', 'bifrost.job']],
  ['show a notification', notify],
  ['session list', ['bifrost.sessions']],
  ['retry', ['useSlack', 'useRefresh']],
  ['loading spinner', ['Loading']],
  ['nothing to show', ['EmptyState']],
  ['dropdown', ['Select']],
  ['text input', ['TextField']],
  ['refresh', ['useRefresh']],
  ['thread replies', ['bifrost.slack.thread']],
  ['error message', ['ErrorLine']],
  ['older bifrost optional call', ['BF-CAP-001']],
  ['http request', ['runtime.fetch', 'boundary.network']],
  ['testing', ['guide.testing']],
  ['persist a preference', store],
  ['show a list of running sessions', ['bifrost.sessions']],
  ['get replies to a message', ['bifrost.slack.thread']],
  ['open a web page', ['SourceLink', 'permission.open-links', 'capability.links']],
  ['how much usage do I have left', ['bifrost.usage']],
  ['display a badge', ['Badge']],
  ['tell me when the service is down', ['bifrost.serviceStatus']],
  ['who wrote this message', ['useSlackUser', 'bifrost.slack.user']],
  ['permission revoked', ['refusal.not-allowed']],
  ['selected channel was removed', ['refusal.channel-not-chosen', ...channels]],
  ['show a placeholder when the list is empty', ['EmptyState']],
  ['send a push notification', notify],
]

// The one question that has to be answered whatever else a change to the ranking gains.
const guard = 'older bifrost optional call'

test('theKnownQuestionsAreAnsweredInTheFirstFive', () => {
  const misses: string[] = []
  let first = 0
  for (const [query, wanted] of suite) {
    const ids = shown(query).map(each => each.id)
    if (ids[0] !== undefined && wanted.includes(ids[0])) first += 1
    if (!ids.some(id => wanted.includes(id))) misses.push(`${query}: ${ids.join(' ')}`)
  }
  console.log(`inspect find: ${suite.length - misses.length} of 36 shown, ${first} of them first`)
  assert.equal(suite.length, 36)
  assert.ok(misses.length <= 2, misses.join('\n'))
  // These two are asked all the time, so they aren't among the ones that can miss.
  for (const query of ['error message', 'selected channel was removed']) {
    assert.ok(!misses.some(miss => miss.startsWith(query)), misses.join('\n'))
  }
  assert.ok(!misses.some(miss => miss.startsWith(guard)), misses.join('\n'))
})

// What somebody who'd never seen the SDK asked while they wrote a Slack reader and a monitor, and
// what they were after, which has to come first.
test.each([
  ['render the app', ['render']],
  ['every minute', ['useCall']],
  ['poll', ['useCall']],
  ['stop polling', ['recipe.monitor', 'useCall']],
  ['retry', ['useSlack', 'useCall', 'useRefresh', 'useSlackChannels']],
  ['test a module', ['testing.openModule']],
  ['sample-data.json format', ['guide.testing', 'testing.sampleAnswers']],
  ['vite config', ['guide.build']],
  ['optional permission', ['guide.permissions']],
  ['add a module by hand', ['guide.start']],
  ['package.json', ['guide.start']],
  ['tsconfig.json', ['guide.start']],
  ['date format', ['guide.panels']],
  ['intl', ['guide.panels']],
  ['slack reader', ['recipe.slack-reader']],
  ['checkbox', ['Segmented']],
])('%s is answered in the first line', (query, wanted) => {
  const ids = shown(query).map(each => each.id)
  assert.ok(wanted.includes(ids[0] ?? ''), ids.join(' '))
})

// Other things are about details and settings too, and the guide to panels has a part on the two
// that names the recipe, so it only has to be on the first screen.
test.each(['list with details', 'details', 'settings page'])('%s shows its recipe', query => {
  const ids = shown(query).map(each => each.id)
  assert.ok(ids.includes('recipe.service-watch'), ids.join(' '))
})

// Retry is a reload for whichever read failed, so it's more than the hook that hears Refresh.
test('retryFindsTheReadsThatReload', () => {
  const ids = search(['retry'], knowledge).matches.map(each => each.id)
  for (const id of ['useCall', 'useSlack']) assert.ok(ids.includes(id), ids.join(' '))
})

// A boundary shares slack and message with half the SDK, so it's only offered to a question that
// asks for what it says no to.
test('aBoundaryOnlyAnswersAQuestionAboutIt', () => {
  const kinds = (query: string) => shown(query).map(each => each.kind)
  for (const query of ['slack messages', 'slack channel', 'open panels', 'list my sessions']) {
    assert.ok(!kinds(query).includes('boundary'), query)
  }
  for (const [query, id] of [
    ['search slack', 'boundary.slack-search'],
    ['send a slack message', 'boundary.slack-post'],
    ['read direct messages', 'boundary.slack-direct-messages'],
    ['run in the background', 'boundary.closed-panels'],
    ['start a session', 'boundary.session-control'],
    ['copy to clipboard', 'boundary.clipboard'],
  ] as const) {
    assert.ok(
      shown(query).some(each => each.id === id),
      `${query}: ${shown(query).map(e => e.id)}`,
    )
  }
})

test('everyTargetIsAnEntry', () => {
  for (const id of new Set(suite.flatMap(([, wanted]) => wanted))) {
    assert.ok(knowledge.entries[id] !== undefined, id)
  }
})

describe('anExactNameComesFirst', () => {
  test.each(['bifrost.slack.history', 'slack.history', 'useSlack', 'SourceLink', 'open-links'])(
    '%s',
    name => {
      const [first] = search([name], knowledge).matches
      const id = name === 'slack.history' ? 'bifrost.slack.history' : name
      assert.equal(first?.id, id === 'open-links' ? 'permission.open-links' : id)
    },
  )
})

test('everyAnswerSaysWhyItMatched', () => {
  const { matches, sure } = search(['persist', 'a', 'preference'], knowledge)
  assert.equal(sure, true)
  for (const { matched } of matches) assert.ok(matched.length > 0)
  assert.deepEqual(matches[0]?.matched, [
    { word: 'persist', as: 'storage' },
    { word: 'preference', as: 'storage' },
  ])
})

// Whoever asks acts on the first line, so it's something to write a module with whenever there is
// one, or a type that holds the answer, rather than a refusal, a limit, a permission or a signal
// that shares the words.
test('theFirstLineIsSomethingToUse', () => {
  const usable = ['hook', 'call', 'block', 'function', 'boundary', 'recipe', 'type']
  const failures = [
    'slack disconnected',
    'permission denied',
    'permission revoked',
    'selected channel was removed',
  ]
  for (const [query] of suite) {
    const [first] = shown(query)
    const kinds = failures.includes(query) ? ['refusal'] : usable
    assert.ok(first !== undefined && kinds.includes(first.kind), `${query}: ${first?.id}`)
  }
})

// Nothing here answers the whole question, so it gives at most three, says what it found of it and
// what it didn't, and never fills the space with whatever holds one of the words.
test('anUnsureSearchGivesFewerAnswersAndSaysWhatIsMissing', () => {
  const { matches, sure } = search(['slack', 'emoji', 'keyboard'], knowledge)
  assert.equal(sure, false)
  assert.ok(matches.length > 0 && matches.length <= 3, String(matches.length))
  for (const { matched, unmatched } of matches) {
    assert.deepEqual(matched, [{ word: 'slack' }])
    assert.deepEqual(unmatched, ['emoji', 'keyboard'])
  }
})

test('aSearchWithNothingGivesNothing', () => {
  assert.deepEqual(search(['zebra', 'xylophone'], knowledge).matches, [])
})

test('theOrderIsTheSameEveryTime', () => {
  const backwards = {
    ...knowledge,
    entries: Object.fromEntries(Object.entries(knowledge.entries).reverse()),
  }
  for (const [query] of suite) {
    const ids = (from: typeof knowledge) =>
      search(query.split(' '), from).matches.map(each => each.id)
    assert.deepEqual(ids(backwards), ids(knowledge), query)
  }
})

// A question and the reference have to come to the same words, or neither can find the other.
test('wordsSplitNamesAndTakeEndingsOff', () => {
  assert.deepEqual(words('useSlackChannels'), words('use slack channel'))
  assert.deepEqual(words('messages'), words('message'))
  assert.deepEqual(words('running replies'), words('run reply'))
  assert.deepEqual(words('slack-not-connected'), words('Slack not connect'))
  assert.deepEqual(words('adding'), words('add'))
  assert.deepEqual(words('access'), ['access'])
})
