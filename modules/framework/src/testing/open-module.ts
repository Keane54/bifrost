// openModule, which opens an author's module in a test in one line: the manifest and the sample
// data read from its folder as the build reads them, its code bundled once for the test file, and
// runModule run with the sample's answers. A test that wants a bundle, a manifest or an answer of
// its own calls runModule itself. The build entry only loads Vite once it bundles, so importing
// /testing never does.
import { resolve } from 'node:path'

import { bundle, readManifest, readSampleData } from '../build/index.ts'
import { parseModuleJSON } from '../build/manifest.ts'
import type { Json } from '../client/calls.ts'
import { listed } from './check-answer.ts'
import { callPermissions } from './generated/index.ts'
import type { ModuleRun, RunOptions } from './index.ts'
import { runModule } from './index.ts'
import type { Answer, AnswerContext } from './sample.ts'
import { sampleAnswers } from './sample.ts'

/**
 * Bifrost's side of one call in a test, for `openModule`'s `answers`. It gets the call's args, a
 * `context` whose `now()` is the time by the module's clock, and `fromSample`, which gives what the
 * sample data answers. It gives back the answer or a promise of it, or calls `refuse`. An answer
 * that never comes plays a call that's still waiting.
 */
export type CallAnswer = (
  args: Json,
  context: AnswerContext & { now(): number },
  fromSample: () => Json | Promise<Json>,
) => Json | Promise<Json>

/** What `openModule` takes, all of it optional. */
export interface OpenOptions extends Omit<RunOptions, 'manifest' | 'answer'> {
  /** The module's folder, the one the tests run in when left out. */
  root?: string
  /** Sample data to use in place of the folder's `sample-data.json`, as `JSON.parse` gives it. */
  sample?: unknown
  /**
   * The calls to answer another way, by Bifrost's own names, such as
   * `{ 'storage.set': () => refuse('call-failed') }`. The rest come from the sample data. A name
   * that isn't a call throws.
   */
  answers?: { readonly [Name in keyof typeof callPermissions]?: CallAnswer }
  /**
   * An earlier run from `openModule`, to play the user opening the panel again: this one starts
   * with what that one saved. Give `answers` again if it needs them. It can't go with `sample`.
   */
  after?: ModuleRun
}

// The sample's answers each run was given, as they hold what it saved, which a run doesn't show.
const samples = new WeakMap<ModuleRun, Answer>()

// Each folder's code, bundled once for the test file, as Vitest gives each file its own copy of
// this one.
const bundles = new Map<string, Promise<string>>()

function codeOf(root: string): Promise<string> {
  const code = bundles.get(root) ?? bundle({ root })
  bundles.set(root, code)
  return code
}

/**
 * Opens your module in a test and waits until it's drawn, with its calls answered from its sample
 * data: `const run = await openModule()`, then `run.press(run.find('Button', 'Save'))`,
 * `await run.settle()` and `expect(run.refusals).toEqual([])`.
 *
 * It reads `bifrost-module.json` and `sample-data.json` from the module's folder and bundles
 * `src/module.tsx`, once for each test file. To refuse a call or answer it another way, name it in
 * `answers`, as in `openModule({ answers: { 'storage.set': () => refuse('call-failed') } })`.
 * `openModule({ after: run })` plays the user opening the panel again.
 *
 * It throws when the module has an error it didn't catch, as one that fails while it loads just
 * draws nothing. For a bundle or a manifest of your own, use `runModule`. `inspect guide testing`
 * has the rest.
 */
export async function openModule(options: OpenOptions = {}): Promise<ModuleRun> {
  const { root = '.', sample, answers = {}, after, ...others } = options
  const folder = resolve(root)
  const calls = Object.keys(callPermissions)
  for (const name of Object.keys(answers)) {
    if (calls.includes(name)) continue
    throw new Error(
      `answers names ${JSON.stringify(name)}, which isn't a call. The calls are ${listed(calls)}.`,
    )
  }
  const manifest = readManifest(folder)
  const given = sampleFor(folder, sample, after)
  const answer: Answer = (name, args, context) => {
    const fromSample = () => given(name, args, context)
    const own = answers[name as keyof typeof callPermissions]
    // A run always hands its answers a context, with its clock in it.
    return own === undefined ? fromSample() : own(args, context as Context, fromSample)
  }
  const run = runModule(await codeOf(folder), { ...others, manifest, answer })
  samples.set(run, given)
  await run.settle()
  if (run.errors.length > 0) {
    throw new Error(`The module has an error it didn't catch:\n${run.errors.join('\n')}`)
  }
  return run
}

type Context = Parameters<CallAnswer>[1]

// The sample's answers for a run: the ones an earlier run has saved into, or new ones, from the
// test's own sample, the folder's or, for a module with none, an empty one.
function sampleFor(folder: string, sample: unknown, after: ModuleRun | undefined): Answer {
  if (after === undefined) {
    if (sample !== undefined) return sampleAnswers(sample)
    const bytes = readSampleData(folder)
    return sampleAnswers(bytes === null ? { version: 1 } : parseModuleJSON(bytes)?.value)
  }
  if (sample !== undefined) {
    throw new Error('after starts with what the earlier run saved, so it takes no sample.')
  }
  const saved = samples.get(after)
  if (saved === undefined) throw new Error('after takes a run that openModule gave.')
  return saved
}
