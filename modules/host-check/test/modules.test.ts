// Tests the modules as Bifrost gets them: the test module's script, bundled the way build.ts
// bundles it, the demo's manifest, and the Slack demo run against its sample data. The modules
// take the framework from its built lib/, as an author's module does, so run pnpm build in
// modules first, as pnpm test there does itself.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'
import vm from 'node:vm'

import { bundle } from '@bifrost-modules/module-framework/build'
import { runModule, sampleAnswers } from '@bifrost-modules/module-framework/testing'
import type { Shown, ShownNode } from '@bifrost-modules/module-framework/testing'

import { slackDemo, testModule } from '../build.ts'

// An op as the host gets it: its name, then the node ids and values it carries.
type Op = [string, ...unknown[]]

const readJSON = (name: string) =>
  JSON.parse(readFileSync(join(import.meta.dirname, '..', name), 'utf8'))

// The nodes a first batch appends to the root, node 0, each with the type and props it was
// created with. The first batch carries the whole first tree, so each of them is created in it.
function rootsOf(batch: Op[]) {
  return batch.flatMap(op => {
    if (op[0] !== 'append' || op[1] !== 0) return []
    const created = batch.find(each => each[0] === 'create' && each[1] === op[2])
    assert.ok(created, `node ${op[2]} wasn't created`)
    return [{ type: created[2], props: created[3] }]
  })
}

// Bundles app.tsx the way build.ts does and runs it in a context of its own, with only what the
// host gives a module, so this is the script the host gets.
test('theAppHasOnePanelAtTheRoot', async () => {
  const code = await bundle({ root: join(import.meta.dirname, '..'), entry: testModule.entry })
  const batches: Op[][] = []
  const errors: unknown[] = []
  const context = vm.createContext({
    __bifrostSend: (ops: Op[]) => batches.push(JSON.parse(JSON.stringify(ops))),
    __bifrostCall: () => new Promise(() => {}),
    __bifrostEnvironment: Object.freeze({ locale: 'en-GB', timeZone: 'Europe/London' }),
    console: { log: () => {}, error: (...args: unknown[]) => errors.push(args) },
    setTimeout,
    clearTimeout,
    queueMicrotask,
  })
  vm.runInContext(code, context)
  await new Promise(resolve => setTimeout(resolve, 20))

  assert.deepEqual(errors, [])
  assert.ok(batches.length > 0, 'the app sent its first tree')
  assert.deepEqual(rootsOf(batches[0]), [{ type: 'Panel', props: { id: 'main' } }])
  const panels = readJSON('bifrost-module.json').panels as { id: string }[]
  assert.deepEqual(
    panels.map(each => each.id),
    ['main'],
  )
})

// The raw values of ModulePermission's Standard cases, in the order Bifrost lists them. The Slack
// demo asks for the two Permissive ones.
const PERMISSIONS = [
  'notify',
  'read-sessions',
  'read-usage',
  'read-service-status',
  'llm-jobs',
  'llm-jobs-auto',
  'discuss',
]

test('theDemoManifestAsksForEveryStandardPermission', () => {
  const manifest = readJSON('demo-module.json')
  assert.equal(manifest.framework, 1)
  assert.equal(manifest.id, 'heimdall-demo')
  assert.equal(manifest.name, 'Heimdall demo')
  assert.deepEqual(
    manifest.panels.map((panel: { id: string }) => panel.id),
    ['main'],
  )

  const permissions = manifest.permissions as Record<string, unknown>[]
  assert.deepEqual(
    permissions.map(permission => permission.id),
    PERMISSIONS,
  )
  // Each reason is what Load takes: 1 to 200 units on one line with no hidden character, and in
  // plain text that names no provider and has no em dash.
  for (const permission of permissions) {
    assert.deepEqual(Object.keys(permission).sort(), ['id', 'reason'])
    const reason = permission.reason
    assert.ok(typeof reason === 'string' && reason.trim().length > 0, String(permission.id))
    assert.ok(reason.length <= 200, reason)
    assert.doesNotMatch(reason, /[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\u2014]/u)
    assert.doesNotMatch(reason, /claude|anthropic/i)
  }

  // suggests holds only the keys Load reads, each a value it takes.
  const suggests = manifest.suggests as Record<string, unknown>
  assert.ok(Object.keys(suggests).every(key => key === 'model' || key === 'dailyCap'))
  if ('model' in suggests) assert.ok(['opus', 'sonnet', 'haiku'].includes(String(suggests.model)))
  if ('dailyCap' in suggests) {
    const cap = suggests.dailyCap
    assert.ok(Number.isInteger(cap) && (cap as number) >= 1 && (cap as number) <= 500)
  }
})

// Every node of the type on screen, in the order a reader goes down the tree.
function every(shown: readonly Shown[], type: string): ShownNode[] {
  return shown.flatMap(item => {
    if (typeof item === 'string') return []
    return [...(item.type === type ? [item] : []), ...every(item.children, type)]
  })
}

// The Slack demo asks for slack-read and open-links with no hosts, so its web link asks first.
test('theSlackDemoManifestAsksForSlackAndLinks', () => {
  const manifest = readJSON(slackDemo.manifest)
  assert.equal(manifest.id, 'slack-demo')
  assert.equal(manifest.name, 'Channel digest')
  assert.equal(manifest.version, '0.1.0')
  assert.deepEqual(manifest.panels, [
    { id: 'main', title: 'Channel digest', icon: 'message-square' },
  ])
  assert.deepEqual(manifest.permissions, [
    { id: 'slack-read', reason: 'Shows the newest messages in the channels you choose.' },
    { id: 'open-links', reason: 'Opens the page about this demo.' },
  ])
})

// Run on its own sample, the demo shows the first channel's messages, each with its author's name,
// its replies and an Open in Slack link to it, and the link about the demo. With no channels chosen
// it shows its empty state.
test('theSlackDemoShowsSampleMessagesWithLinks', async () => {
  const root = join(import.meta.dirname, '..')
  const code = await bundle({ root, entry: slackDemo.entry })
  const manifest = readJSON(slackDemo.manifest)
  const sample = readJSON(slackDemo.sampleData)
  const run = runModule(code, { manifest, answer: sampleAnswers(sample) })
  await run.settle()
  assert.deepEqual(run.refusals, [])
  assert.deepEqual(run.logs, [])

  const [first, second] = sample.calls['slack.channels'] as { id: string; name: string }[]
  assert.deepEqual(run.find('Select').props, {
    options: [
      { value: first?.id, label: `#${first?.name}` },
      { value: second?.id, label: `#${second?.name}` },
    ],
    value: first?.id,
    onChange: run.find('Select').props.onChange,
  })
  const messages = sample.calls['slack.history'][first?.id ?? ''] as {
    ts: string
    user: string
    threadTs: string | null
    replies: number
  }[]
  const users = sample.calls['slack.user'] as Record<string, string>
  const tree = run.tree()
  const cards = every(tree, 'Card')
  assert.deepEqual(
    cards.map(card => card.props.title),
    messages.map(message => users[message.user]),
  )
  const links = every(tree, 'SourceLink')
  assert.deepEqual(
    links.map(link => link.props),
    [
      ...messages.map(message => ({
        label: 'Open in Slack',
        slack: { channel: first?.id, ts: message.ts, thread: message.threadTs },
      })),
      { label: 'About this demo', href: 'https://example.com/' },
    ],
  )
  assert.deepEqual(
    every(tree, 'Badge').map(badge => badge.children),
    [['2 replies'], ['1 reply']],
  )
  run.find('Text', 'Notes are in the doc and #releases.')
  run.find('Text', 'Standup moves to 10:30 on Thursday & Friday.')

  const none = sampleAnswers({ version: 1, calls: { 'slack.channels': [] } })
  const empty = runModule(code, { manifest, answer: none })
  await empty.settle()
  assert.deepEqual(empty.refusals, [])
  assert.deepEqual(empty.find('EmptyState').props, {
    title: 'No channels chosen yet',
    detail: 'Choose channels for this module in Settings > Modules.',
    icon: 'message-square',
  })
  assert.equal(every(empty.tree(), 'Card').length, 0)
})

// The Slack demo keeps the channel it shows in its storage, so Bifrost has something to offer to
// clear once it loses Slack. A fresh start keeps the first channel and a pick keeps the picked one,
// which the next run over the same storage opens on, reading no other channel first. A kept
// channel the user no longer has chosen gives way to the first, which it keeps then.
test('theSlackDemoKeepsTheChannelItLastShowed', async () => {
  const code = await bundle({ root: join(import.meta.dirname, '..'), entry: slackDemo.entry })
  const manifest = readJSON(slackDemo.manifest)
  const sample = readJSON(slackDemo.sampleData)
  const [first, second] = (sample.calls['slack.channels'] as { id: string }[]).map(each => each.id)
  assert.ok(first !== undefined && second !== undefined)
  const answer = sampleAnswers(sample)
  // The key slack-demo.tsx keeps it under.
  const kept = () => answer('storage.get', { key: 'last-channel' })
  const read = (run: { calls: readonly { name: string; args: unknown }[] }) =>
    run.calls
      .filter(call => call.name === 'slack.history')
      .map(call => (call.args as { channel: string }).channel)

  const run = runModule(code, { manifest, answer })
  await run.settle()
  assert.equal(run.find('Select').props.value, first)
  assert.equal(await kept(), first)
  run.press(run.find('Select'), 'onChange', second)
  await run.settle()
  assert.equal(await kept(), second)

  const again = runModule(code, { manifest, answer })
  await again.settle()
  assert.deepEqual(again.refusals, [])
  assert.equal(again.find('Select').props.value, second)
  assert.deepEqual(read(again), [second])

  const unchosen = runModule(code, { manifest, answer, slackChannels: [first] })
  await unchosen.settle()
  assert.equal(unchosen.find('Select').props.value, first)
  assert.equal(await kept(), first)
})
