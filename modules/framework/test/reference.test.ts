// Tests the reference the build writes for `bifrost-module inspect`, made here from the package's
// own built declarations: that every public export is in it, that what it says of a call, a hook, a
// block and a type is what the specs, access.ts and the schema say, that every link goes somewhere,
// and that a build nobody released says so. It reads lib/, so pnpm build has to have run. Vitest
// runs this file as it is: pnpm exec vitest run framework/test/reference.test.ts, from modules/.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { readdirSync, readFileSync } from 'node:fs'
import { join, sep } from 'node:path'

import { test } from 'vitest'

import { blocks } from '../src/blocks/schema.ts'
import { hookCalls, hooksGivenACall } from '../src/client/access.ts'
import { catalogue } from '../src/client/generated/catalogue.ts'
import * as client from '../src/index.ts'
import type { Entry, Reference } from '../src/reference/format.ts'
import { exportsOf } from '../src/reference/knowledge.ts'
import * as testing from '../src/testing/index.ts'
import { readReference, referenceText, sourceOf } from '../tools/reference.ts'

const framework = join(import.meta.dirname, '..')
const modules = join(framework, '..')
const local = { name: '@bifrost-modules/module-framework', version: '0.0.0' }
const source = { revision: 'a'.repeat(40), dirty: false }

let made: Reference | undefined
const reference = () => {
  made ??= readReference(framework, local, source)
  return made
}
const entry = (id: string): Entry => {
  const found = reference().entries[id]
  assert.ok(found !== undefined, `the reference has no ${id}`)
  return found
}

// Every name an author can import, from each entry point the package gives.
function publicNames(): string[] {
  const text = readFileSync(join(framework, 'package.json'), 'utf8')
  const { exports } = JSON.parse(text) as { exports: Record<string, string | { types: string }> }
  const typed = Object.values(exports).filter(each => typeof each !== 'string')
  assert.equal(typed.length, 4)
  return typed.flatMap(({ types }) => [...exportsOf(join(framework, types))])
}

test('itSaysWhichSdkItsFor', () => {
  const { referenceVersion, sdk, coverage } = reference()
  assert.equal(referenceVersion, 1)
  assert.deepEqual(sdk, {
    package: '@bifrost-modules/module-framework',
    version: '0.0.0',
    framework: 1,
    catalogueVersion: catalogue.catalogueVersion,
    build: 'local',
    verified: false,
    revision: 'a'.repeat(40),
    dirty: false,
  })
  // everyPublicExportHasAnEntry and everythingInItIsDescribed are what make this true.
  assert.deepEqual(coverage, { partial: false, missing: [], undescribed: [] })
})

// The Release workflow writes the version in before it builds, which also leaves the checkout
// dirty, so a release has no word on that. Nothing has checked its revision against a tag yet, so
// it isn't verified either.
test('aReleaseIsntALocalBuildAndStillIsntVerified', () => {
  const { sdk } = readReference(framework, { ...local, version: '2.0.0' }, source)
  assert.equal(sdk.version, '2.0.0')
  assert.equal(sdk.build, 'release')
  assert.equal(sdk.verified, false)
  assert.ok(!Object.hasOwn(sdk, 'dirty'))
})

test('theRevisionIsTheCheckoutsOrNothing', () => {
  const head = execFileSync('git', ['-C', framework, 'rev-parse', 'HEAD'], { encoding: 'utf8' })
  assert.equal(sourceOf(framework).revision, head.trim())
  assert.deepEqual(sourceOf('/'), { revision: null, dirty: null })
})

test('everyPublicExportHasAnEntry', () => {
  const { entries, aliases } = reference()
  const covered = (name: string) =>
    [name, `type.${name}`].some(id => Object.hasOwn(entries, id)) || Object.hasOwn(aliases, name)
  // What the code exports, and the types, which only the declarations show.
  for (const name of Object.keys(client)) assert.ok(covered(name), name)
  for (const name of Object.keys(testing)) assert.ok(covered(name), name)
  const names = publicNames()
  for (const name of ['SlackPage', 'SourceLinkProps', 'CallState', 'ModuleRun', 'Manifest']) {
    assert.ok(names.includes(name), name)
  }
  for (const name of names) assert.ok(covered(name), name)
  assert.equal(entry('testing.runModule').from, '@bifrost-modules/module-framework/testing')
  assert.equal(entry('build.buildModule').from, '@bifrost-modules/module-framework/build')
  assert.equal(entry('release.attachRelease').from, '@bifrost-modules/module-framework/release')
  // One export of two entry points, declared once, is one entry.
  assert.ok(!Object.hasOwn(entries, 'testing.Json'))
})

test('aCallHasItsSpecAndItsSignature', () => {
  const history = entry('bifrost.slack.history')
  assert.equal(history.kind, 'call')
  assert.equal(history.permission, 'slack-read')
  assert.equal(history.since, 1)
  assert.match(String(history.signature), /^history\(channel: string, options\?: \{.*SlackPage>$/)
  assert.match(history.summary ?? '', /^The channel's newest messages, newest first/)
  assert.ok(history.related.includes('useSlack'), history.related.join(', '))
  assert.ok(history.related.includes('type.SlackPage'))
  assert.ok(history.related.includes('permission.slack-read'))
  assert.deepEqual(history.sources, ['modules/protocol/capabilities/slack.json'])
  for (const path of Object.keys(catalogue.calls)) assert.ok(entry(path).signature, path)
})

test('aSignalNamesTheSpecItCameFrom', () => {
  const from = (name: string) => [
    entry(`signal.${name}`).capability,
    entry(`signal.${name}`).sources,
  ]
  assert.deepEqual(from('update'), ['slack', ['modules/protocol/capabilities/slack.json']])
  assert.deepEqual(from('refresh'), ['ui', ['modules/protocol/capabilities/ui.json']])
})

test('aHookHasItsCallsAndWhatTheyNeed', () => {
  const useSlack = entry('useSlack')
  assert.equal(useSlack.kind, 'hook')
  assert.deepEqual(useSlack.calls, ['bifrost.slack.history'])
  assert.deepEqual(useSlack.permissions, ['slack-read'])
  assert.deepEqual(useSlack.sources, ['modules/framework/src/client/slack.ts'])
  assert.match(String(useSlack.signature), /^useSlack\(channel: string \| null, /)
  assert.deepEqual(entry('useStorage').permissions, [])
  const hooks = Object.entries(reference().entries).filter(([, each]) => each.kind === 'hook')
  const known = [...Object.keys(hookCalls), ...hooksGivenACall].sort()
  assert.deepEqual(hooks.map(([id]) => id).sort(), known)
  // What it's given is what it calls, so it lists none, which isn't the same as calling nothing.
  const { givenCall, calls, permissions } = entry('useCall')
  assert.deepEqual([givenCall, calls, permissions], [true, undefined, undefined])
})

test('aBlockHasItsPropsAndWhatEachNeeds', () => {
  for (const [name, rule] of Object.entries(blocks)) {
    const block = entry(name)
    assert.equal(block.kind, 'block', name)
    assert.equal(block.children, rule.children, name)
    assert.deepEqual(Object.keys(block.props as object), Object.keys(rule.props), name)
  }
  const { props, exactlyOne } = entry('SourceLink') as unknown as {
    props: Record<string, { required: boolean; permission?: string; type: string }>
    exactlyOne: string[]
  }
  assert.deepEqual(exactlyOne, ['href', 'slack'])
  assert.equal(props.label?.required, true)
  assert.equal(props.href?.permission, 'open-links')
  assert.equal(props.slack?.permission, 'slack-read')
  assert.match(props.slack?.type ?? '', /SlackRef/)
  assert.deepEqual(entry('DiscussButton').permissions, ['discuss'])
  assert.deepEqual(entry('Button').permissions, [])
  assert.deepEqual(reference().aliases.SourceLinkProps, ['SourceLink'])
})

test('aTypeHasItsFieldsWithTheRevisionOfEach', () => {
  const message = entry('type.SlackMessage') as unknown as { fields: { name: string }[] }
  assert.ok(message.fields.some(field => field.name === 'threadTs'))
  // What an error class adds, and not what it has from Error.
  const error = entry('BifrostCallError') as unknown as { fields: { name: string }[] }
  assert.deepEqual(
    error.fields.map(field => field.name),
    ['code'],
  )
  const state = entry('type.CallState') as unknown as { fields: { name: string; type: string }[] }
  assert.deepEqual(
    state.fields.map(field => field.name),
    ['loading', 'error'],
  )
  assert.match(String(entry('type.SignalName').definition), /'refresh'|"refresh"/)
})

test('aNameWithoutItsPrefixFindsItsEntry', () => {
  const { aliases } = reference()
  assert.deepEqual(aliases['slack.history'], ['bifrost.slack.history'])
  assert.deepEqual(aliases['sessions.list'], ['bifrost.sessions'])
  assert.deepEqual(aliases['slack-read'], ['permission.slack-read'])
  assert.deepEqual(aliases['not-allowed'], ['refusal.not-allowed'])
  assert.deepEqual(aliases.SlackMessage, ['type.SlackMessage'])
  assert.deepEqual(aliases.runModule, ['testing.runModule'])
  assert.deepEqual(aliases.history, ['bifrost.slack.history'])
  assert.deepEqual(aliases.discuss, ['bifrost.discuss', 'capability.discuss', 'permission.discuss'])
})

test('everyLinkGoesSomewhere', () => {
  const { entries, aliases } = reference()
  for (const [id, { related }] of Object.entries(entries)) {
    for (const other of related) {
      assert.ok(Object.hasOwn(entries, other), `${id} links to ${other}`)
      assert.notEqual(other, id)
    }
  }
  for (const [name, ids] of Object.entries(aliases)) {
    assert.ok(!Object.hasOwn(entries, name), `${name} is an entry and an alias`)
    for (const id of ids) assert.ok(Object.hasOwn(entries, id), `${name} leads to ${id}`)
  }
  // A limit with no doc still says how much.
  assert.equal(entry('limit.slackHistory').summary, '1 to 50')
})

// With everyPublicExportHasAnEntry, this is what lets the reference say it's whole: an author can
// look up anything they can import, and read what it does. A type of the specs says what its fields
// mean in its own doc.
test('everythingInItIsDescribed', () => {
  const { entries, coverage } = reference()
  assert.deepEqual(coverage.undescribed, [])
  for (const [id, { summary, fields, sources }] of Object.entries(entries)) {
    assert.match(summary ?? '', /\S/, id)
    if (sources.some(path => path.includes('protocol'))) continue
    for (const { name, doc } of (fields ?? []) as { name: string; doc?: string }[]) {
      assert.ok(doc, `${id}.${name}`)
    }
  }
})

test('itsTheSameEveryTimeAndPlainAscii', () => {
  const text = referenceText(reference())
  assert.equal(referenceText(readReference(framework, local, source)), text)
  assert.doesNotMatch(text, /[^\x20-\x7e\n]/)
  assert.ok(!text.includes(modules), 'no path of this machine')
  assert.equal(JSON.parse(text).referenceVersion, 1)
})

// The build runs the tool after tsc, and nothing an author gets or runs reaches it: not the SDK's
// source, the CLI among it, nor the scaffold, the generator or the host check.
test('onlyTheBuildRunsTheTool', () => {
  const { scripts } = JSON.parse(readFileSync(join(framework, 'package.json'), 'utf8'))
  assert.match(scripts.build, /&& pnpm reference$/)
  assert.equal(scripts.reference, 'node tools/reference.ts')
  const files = ['framework/src', 'create-module', 'protocol', 'host-check', 'scripts'].flatMap(
    folder =>
      readdirSync(join(modules, folder), { recursive: true })
        .map(path => join(modules, folder, String(path)))
        .filter(path => /\.(ts|tsx|json)$/.test(path))
        .filter(path => !path.split(sep).some(part => ['node_modules', 'lib'].includes(part))),
  )
  assert.ok(files.length > 100, `only ${files.length} files`)
  const reaching = files.filter(path =>
    readFileSync(path, 'utf8')
      .split('\n')
      .some(line => line.includes('tools/reference') && !line.trimStart().startsWith('//')),
  )
  assert.deepEqual(reaching, [])
})
