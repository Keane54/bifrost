// A module that uses an option which came after its call, as an author would once a later Bifrost
// adds one, for later-options.test.ts. No real call has a later option yet, so the SDK the module
// installs is this framework's own source with one file changed: client/generated/slack.ts is the
// one the generator makes for the protocol fixture's next step (fixtures/generated/slack.ts),
// whose slack.history takes cursor from Slack 2 and since from Slack 3 while the baseline has Slack
// 1. Everything else, from bifrost and its hooks to the module config, is the framework's as it
// stands, built with the framework's own tsconfig.build.json, so the module compiler, the bundler
// and an editor's tsc each meet the package an author installs. The SDK and the modules go in one
// temporary folder laid out as this workspace is, with its installed packages linked in.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  cpSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createContext, runInContext } from 'node:vm'

import { frameworkSdk } from '../src/build/compiler/index.ts'
import type { CatalogueInventory } from '../src/client/generated/catalogue.ts'
import type { Op } from '../src/renderer/renderer.ts'
import { manifest } from './temp-module.ts'

const framework = join(import.meta.dirname, '..')
const modules = join(framework, '..')
const installed = JSON.parse(readFileSync(join(framework, 'package.json'), 'utf8'))
export const tsc = join(modules, 'node_modules', '.bin', 'tsc')
export const fixture = join(import.meta.dirname, 'module-compiler', 'later-options')

// Builds the SDK in a new temporary folder and gives the folder, for the caller to remove.
export function laterWorkspace(): string {
  const later = join(import.meta.dirname, 'fixtures', 'generated', 'slack.ts')
  return sdkWorkspace({ 'client/generated/slack.ts': readFileSync(later, 'utf8') })
}

// The same with the files given in place of the framework's own, by their path in its src, and
// built with each of the tsconfigs named.
export function sdkWorkspace(
  files: Readonly<Record<string, string>>,
  programs: readonly string[] = ['tsconfig.build.json'],
): string {
  const workspace = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-later-options-')))
  const sdk = join(workspace, 'framework')
  cpSync(join(framework, 'src'), join(sdk, 'src'), { recursive: true })
  for (const [path, text] of Object.entries(files)) writeFileSync(join(sdk, 'src', path), text)
  for (const name of ['package.json', 'tsconfig.json', 'tsconfig.module.json', ...programs]) {
    cpSync(join(framework, name), join(sdk, name))
  }
  for (const name of ['tsconfig.base.json', 'tsconfig.node.json']) {
    cpSync(join(modules, name), join(workspace, name))
  }
  symlinkSync(join(modules, 'node_modules'), join(workspace, 'node_modules'))
  symlinkSync(join(framework, 'node_modules'), join(sdk, 'node_modules'))
  for (const program of programs) {
    const built = spawnSync(tsc, ['-p', program, '--pretty', 'false'], {
      cwd: sdk,
      encoding: 'utf8',
    })
    assert.equal(built.status, 0, `${built.stdout}${built.stderr}`)
  }
  return workspace
}

// A module in the workspace that installs the SDK and React, with the scaffold's tsconfig, and
// exactOptionalPropertyTypes on when it's asked for. It starts as the src of this file's own
// fixture, or of the one in the folder named, and files adds to that or replaces parts of it, by
// their path in the module.
export function laterModule(
  workspace: string,
  name: string,
  options: {
    readonly exact?: boolean
    readonly from?: string
    readonly files?: Readonly<Record<string, string>>
  } = {},
): string {
  const root = join(workspace, name)
  cpSync(join(options.from ?? fixture, 'src'), join(root, 'src'), { recursive: true })
  mkdirSync(join(root, 'node_modules', '@bifrost-modules'), { recursive: true })
  symlinkSync(join(workspace, 'framework'), join(root, 'node_modules', frameworkSdk.specifier))
  const react = realpathSync(join(framework, 'node_modules', 'react'))
  symlinkSync(react, join(root, 'node_modules', 'react'))
  const template = join(modules, 'create-module', 'template', 'tsconfig.json')
  cpSync(template, join(root, 'tsconfig.json'))
  if (options.exact === true) {
    const exact = { extends: './tsconfig.scaffold.json', include: ['src'] }
    const compilerOptions = { exactOptionalPropertyTypes: true }
    cpSync(template, join(root, 'tsconfig.scaffold.json'))
    writeFileSync(join(root, 'tsconfig.json'), JSON.stringify({ ...exact, compilerOptions }))
  }
  const dependencies = {
    [frameworkSdk.specifier]: installed.version,
    react: installed.peerDependencies.react,
  }
  const files = {
    'package.json': JSON.stringify({ name, private: true, type: 'module', dependencies }),
    'bifrost-module.json': JSON.stringify(
      manifest({ permissions: [{ id: 'slack-read', reason: 'For the tests.' }] }),
    ),
    ...options.files,
  }
  for (const [path, text] of Object.entries(files)) writeFileSync(join(root, path), text)
  return root
}

type Args = Record<string, unknown>

export interface LaterHost {
  // What the Bifrost hands the module: an inventory, an environment without one, or no
  // __bifrostEnvironment at all, as a runner of the author's own might.
  readonly inventory: CatalogueInventory | 'none' | 'no-environment'
  // Refuses a call with the code it gives, or answers it when it gives nothing. A call's place
  // counts from 1.
  readonly refuse?: (place: number) => string | undefined
}

// The module's side of globalThis.later, which the fixture's module.tsx puts there.
interface Reads {
  readonly bifrost: {
    readonly slack: {
      readonly history: { withOptions(...options: string[]): unknown }
    }
  }
  olderThan(channel: string, cursor: string): Promise<unknown>
  between(channel: string, cursor: string, since: number): Promise<unknown>
  olderThanRetrying(channel: string, cursor: string): Promise<unknown>
}

// Runs a module's bundle in a context of its own, as the host does. The test harness can't stand
// in here, as it holds slack.history to the real Slack 1's args, so this host only records what
// it's sent and answers every call with one message, whose text says whether it was asked for
// older ones.
export function runLater(code: string, { inventory, refuse }: LaterHost) {
  const calls: [string, Args][] = []
  const batches: Op[][] = []
  const answer = async (name: string, args: Args) => {
    calls.push([name, { ...args }])
    const code = refuse?.(calls.length)
    if (code !== undefined) throw Object.assign(new Error(`Refused with ${code}.`), { code })
    const older = args.cursor !== undefined
    const [ts, text] = older ? ['1765101500.000100', 'Earlier'] : ['1765101600.000100', 'Newest']
    const message = { ts, user: null, text, threadTs: null, replies: 0, edited: false }
    return { messages: [message], fetchedAt: null, pending: false }
  }
  const environment =
    inventory === 'no-environment'
      ? {}
      : { __bifrostEnvironment: inventory === 'none' ? {} : { inventory } }
  const context = createContext({
    console,
    setTimeout,
    clearTimeout,
    queueMicrotask,
    __bifrostCall: answer,
    __bifrostSend: (ops: Op[]) => batches.push(JSON.parse(JSON.stringify(ops))),
    ...environment,
  })
  runInContext(code, context)
  const { later, __bifrostOnEvent, __bifrostOnSignal } = context as unknown as {
    later: Reads
    __bifrostOnEvent(handler: number, value: unknown): void
    __bifrostOnSignal(name: string, value: unknown): void
  }
  // Every Bifrost says which panels are open straight after the code, and none is drawn before.
  __bifrostOnSignal('panels', ['main'])
  return { calls, batches, reads: later, send: __bifrostOnEvent }
}
