// A preview derived from a check gives exactly what a fresh check of the manifest saved with the
// change gives, both ways round, raising Slack from 2 to 3 and lowering it from 3 to 2, wherever
// the call sits: at the top level, inside a wrapper, in a callback as a hook takes one, and behind
// a guard, which has to stay as it is once the minimum guarantees the call. Each case is the
// compiler fixture's project with its module swapped for the case's. Vitest runs this file as it
// is: pnpm exec vitest run framework/test/preview-matrix.test.ts, from modules/.
import assert from 'node:assert/strict'

import { describe, onTestFinished, test } from 'vitest'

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

function compiler(): ModuleCompiler {
  const made = new ModuleCompiler({ catalogue, sdk })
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
