// A preview derived from a check gives exactly what a fresh check of the manifest saved with the
// change gives, both ways round, raising Slack from 2 to 3 and lowering it from 3 to 2, wherever
// the call sits: at the top level, inside a wrapper, in a callback as a hook takes one, and behind
// a guard, which has to stay as it is once the minimum guarantees the call. Each case is the
// compiler fixture's project with its module swapped for the case's. Vitest runs this file as it
// is: pnpm exec vitest run framework/test/preview-matrix.test.ts, from modules/.
import assert from 'node:assert/strict'

import { describe, onTestFinished, test } from 'vitest'
import type { Catalogue } from '../src/build/compiler/index.ts'
import { ModuleCompiler } from '../src/build/compiler/index.ts'
import { catalogue, edit, project, sdk } from './module-compiler-fixture.ts'

const module = (...body: string[]) =>
  ["import { bifrost } from '@bifrost-modules/module-framework'", '', ...body, ''].join('\n')

const places = [
  { where: 'at the top level', code: module("export const found = bifrost.slack.search('x')") },
  {
    where: 'inside a wrapper',
    code: module(
      'export function wrapped<T>(run: () => T): T {',
      '  return run()',
      '}',
      "export const found = wrapped(() => bifrost.slack.search('x'))",
    ),
  },
  {
    where: 'in a callback a hook takes',
    code: module(
      'export function useLoaded<T>(load: () => T): () => T {',
      '  return load',
      '}',
      "export const loaded = useLoaded(() => bifrost.slack.search('x'))",
    ),
  },
  {
    where: 'behind a guard',
    code: module(
      'export function find() {',
      '  if (bifrost.slack.search) {',
      "    return bifrost.slack.search('x')",
      '  }',
      '  return null',
      '}',
    ),
  },
]

const directions = [
  { change: 'raising Slack from 2 to 3', from: 2, to: 3 },
  { change: 'lowering Slack from 3 to 2', from: 3, to: 2 },
]

function compiler(against: Catalogue = catalogue): ModuleCompiler {
  const made = new ModuleCompiler({ catalogue: against, sdk })
  onTestFinished(() => made.close())
  return made
}

describe.each(places)('a call $where', ({ code }) => {
  test.each(directions)('previewing $change matches a fresh check', async ({ from, to }) => {
    const files = { 'src/module.tsx': code }
    const root = project({ onTestFinished }, { files, slack: from })
    const service = compiler()
    await service.check({ root })
    const preview = await service.simulate({ root }, { requires: { slack: to } })
    const saved = project({ onTestFinished }, { files, slack: from })
    edit(saved, { slack: to })
    assert.deepEqual(preview, await compiler().check({ root: saved }))
  })
})

// An optional whole operation that later gains an option: search, which came with Slack 3, takes
// since from Slack 4 through withOptions, as the generator types a later option. A module reaches
// it with optional chaining, which stays as it is when Slack 3 is required, and a module that
// doesn't is TypeScript's own error below Slack 3. Either way a preview gives what a fresh check
// gives.
const withSince = Object.freeze({
  ...catalogue,
  operations: catalogue.operations.map(each =>
    each.name === 'slack.search'
      ? {
          ...each,
          type:
            '((query: string) => Promise<SlackPage>) & { withOptions(option: "since"): ' +
            '((query: string, options: { since: number }) => Promise<SlackPage>) | undefined }',
        }
      : each,
  ),
})

const reaching = [
  {
    how: 'through optional chaining',
    code: module(
      'export async function recent(query: string) {',
      "  const search = bifrost.slack.search?.withOptions('since')",
      '  return search === undefined ? null : search(query, { since: 1 })',
      '}',
    ),
  },
  {
    how: 'with no guard on the call',
    code: module(
      'export async function recent(query: string) {',
      "  const search = bifrost.slack.search.withOptions('since')",
      '  return search === undefined ? null : search(query, { since: 1 })',
      '}',
    ),
  },
]

describe.each(reaching)('a later call that later gains an option, reached $how', ({ code }) => {
  test.each(directions)('previewing $change matches a fresh check', async ({ from, to }) => {
    const files = { 'src/module.tsx': code }
    const root = project({ onTestFinished }, { files, slack: from })
    const service = compiler(withSince)
    await service.check({ root })
    const preview = await service.simulate({ root }, { requires: { slack: to } })
    const saved = project({ onTestFinished }, { files, slack: from })
    edit(saved, { slack: to })
    assert.deepEqual(preview, await compiler(withSince).check({ root: saved }))
  })
})

// What each of them gives at each end: nothing for the chained one, and for the unguarded one,
// TypeScript's possibly-undefined error at Slack 2 and nothing once Slack 3 guarantees the call.
test.each([
  { how: 'through optional chaining', slack: 2, codes: [] },
  { how: 'through optional chaining', slack: 3, codes: [] },
  { how: 'with no guard on the call', slack: 2, codes: ['TS18048'] },
  { how: 'with no guard on the call', slack: 3, codes: [] },
])('reached $how at Slack $slack, it gives $codes', async ({ how, slack, codes }) => {
  const code = reaching.find(each => each.how === how)?.code ?? ''
  const root = project({ onTestFinished }, { files: { 'src/module.tsx': code }, slack })
  const { diagnostics } = await compiler(withSince).check({ root })
  assert.deepEqual(
    diagnostics.map(each => each.code),
    codes,
  )
})
