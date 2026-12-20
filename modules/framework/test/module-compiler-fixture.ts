// What the module compiler's tests check against, none of it real. module-compiler/sdk stands in
// for the framework's client under its real import name, with a Slack client whose search arrives
// in a synthetic revision 3 (slack.search doesn't exist in Bifrost), and catalogueWith moves its
// baseline or brings in a slack-read permission at a revision of its own, so each source of a
// minimum can be shown deciding it on its own. module-compiler/react is just
// enough of React's types for JSX, and module-compiler/project is a module shaped like the
// scaffold's that requires Slack 2 and calls search unguarded next to an ordinary type error.
// Each test gets its own copy of the project in a temporary folder, with the other two linked
// into its node_modules from a store beside it, as pnpm would. The SDK there carries the real
// framework's tsconfig.module.json, which the project's tsconfig extends, as the scaffold's does.
// The two leaky packages stand in for dependencies whose declarations widen the module's program,
// and are only linked in when a test asks for them.
import { createHash } from 'node:crypto'
import {
  cpSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { createRequire } from 'node:module'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import type { TestContext } from 'node:test'

import type { TestContext as VitestContext } from 'vitest'

import type { Catalogue, SdkBinding } from '../src/build/compiler/index.ts'

const fixture = join(import.meta.dirname, 'module-compiler')

// The one module config, which the framework ships and a module's tsconfig extends.
export const moduleConfig = join(import.meta.dirname, '..', 'tsconfig.module.json')

// The workspace's own Node types, which the leaky-node package's reference reaches, as a real
// dependency that runs under Node would bring them.
export const nodeTypes = join(import.meta.dirname, '..', '..', 'node_modules', '@types', 'node')

export const catalogue: Catalogue = Object.freeze({
  capabilities: [{ name: 'slack', title: 'Slack', baseline: 1, latest: 3 }],
  operations: [
    {
      name: 'slack.channels',
      capability: 'slack',
      group: 'slack',
      member: 'channels',
      introduced: 1,
      type: '() => Promise<SlackChannel[]>',
    },
    {
      name: 'slack.history',
      capability: 'slack',
      group: 'slack',
      member: 'history',
      introduced: 1,
      type: '(channel: string) => Promise<SlackPage>',
    },
    {
      name: 'slack.thread',
      capability: 'slack',
      group: 'slack',
      member: 'thread',
      introduced: 2,
      type: '(channel: string, ts: string) => Promise<SlackPage>',
    },
    {
      name: 'slack.search',
      capability: 'slack',
      group: 'slack',
      member: 'search',
      introduced: 3,
      type: '(query: string) => Promise<SlackPage>',
    },
  ],
  permissions: [],
  releases: [],
})

// The catalogue with Slack's baseline at the revision given, and with slack-read brought in at
// the revision given, when one is, so asking for it guarantees that revision of Slack.
export function catalogueWith(changes: { baseline?: number; slackRead?: number }): Catalogue {
  const { baseline, slackRead } = changes
  return Object.freeze({
    ...catalogue,
    capabilities: catalogue.capabilities.map(each =>
      baseline === undefined ? each : { ...each, baseline },
    ),
    permissions:
      slackRead === undefined
        ? []
        : [{ id: 'slack-read', capability: 'slack', introduced: slackRead }],
  })
}

export const sdk: SdkBinding = Object.freeze({
  specifier: '@bifrost-modules/module-framework',
  clientDeclaration: 'module-client.d.ts',
  imports: [{ from: './types.js', names: ['SlackChannel', 'SlackPage'] }],
})

export interface ProjectChanges {
  // Files to write over the fixture's, by their path in the project.
  readonly files?: Readonly<Record<string, string>>
  // The slack revision the manifest requires, or null for none.
  readonly slack?: number | null
  // The permissions the manifest asks for, each with a reason, or none at all for an empty list.
  readonly permissions?: readonly string[]
  // Settings to add to the tsconfig's compilerOptions.
  readonly compilerOptions?: Readonly<Record<string, unknown>>
  // The leaky packages to install, which only project() can do.
  readonly leaky?: readonly ('leaky-lib' | 'leaky-node')[]
}

// A new copy of the fixture project, with its real path, as the compiler reports real paths. It
// takes either runner's test context while the tests that use it move from node:test to Vitest.
export function project(
  t: Pick<TestContext, 'after'> | Pick<VitestContext, 'onTestFinished'>,
  changes: ProjectChanges = {},
): string {
  const temp = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-module-compiler-')))
  const clean = () => rmSync(temp, { recursive: true, force: true })
  if ('onTestFinished' in t) t.onTestFinished(clean)
  else t.after(clean)
  const root = join(temp, 'module')
  cpSync(join(fixture, 'project'), root, { recursive: true })
  for (const name of ['sdk', 'react']) {
    cpSync(join(fixture, name), join(temp, 'store', name), { recursive: true })
  }
  cpSync(moduleConfig, join(temp, 'store', 'sdk', 'tsconfig.module.json'))
  mkdirSync(join(root, 'node_modules', '@bifrost-modules'), { recursive: true })
  symlinkSync(join(temp, 'store', 'sdk'), join(root, 'node_modules', sdk.specifier))
  symlinkSync(join(temp, 'store', 'react'), join(root, 'node_modules', 'react'))
  // Each leaky package goes in pnpm's layout, in a node_modules of its own in the store with its
  // dependencies beside it, which is where its reference to Node's types finds them.
  for (const name of changes.leaky ?? []) {
    const modules = join(temp, 'store', name, 'node_modules')
    cpSync(join(fixture, name), join(modules, name), { recursive: true })
    if (name === 'leaky-node') {
      mkdirSync(join(modules, '@types'), { recursive: true })
      symlinkSync(realpathSync(nodeTypes), join(modules, '@types', 'node'))
    }
    symlinkSync(join(modules, name), join(root, 'node_modules', name))
  }
  // pnpm add names a dependency in the module's package.json too.
  if ((changes.leaky ?? []).length > 0) {
    const manifest = JSON.parse(readFileSync(join(root, 'package.json'), 'utf8'))
    manifest.dependencies = Object.fromEntries((changes.leaky ?? []).map(name => [name, '1.0.0']))
    writeFileSync(join(root, 'package.json'), `${JSON.stringify(manifest, null, 2)}\n`)
  }
  edit(root, changes)
  return root
}

// The fixture project's tsconfig with the module config's settings written into it rather than
// extended, for a project that can't reach the SDK's copy.
export function selfContainedTsconfig(): string {
  const own = JSON.parse(readFileSync(join(fixture, 'project', 'tsconfig.json'), 'utf8'))
  const runtime = JSON.parse(readFileSync(moduleConfig, 'utf8')).compilerOptions
  const { extends: _, ...rest } = own
  return JSON.stringify({ ...rest, compilerOptions: { ...runtime, ...own.compilerOptions } })
}

// Puts the workspace's own React and its real types in place of the stand-in, for a project that
// should be checked as an author's would be.
export function withRealReact(root: string): void {
  const framework = createRequire(join(import.meta.dirname, '..', 'package.json'))
  const react = dirname(realpathSync(framework.resolve('react/package.json')))
  const workspace = createRequire(join(import.meta.dirname, '..', '..', 'package.json'))
  const types = dirname(realpathSync(workspace.resolve('@types/react/package.json')))
  rmSync(join(root, 'node_modules', 'react'))
  symlinkSync(react, join(root, 'node_modules', 'react'))
  mkdirSync(join(root, 'node_modules', '@types'), { recursive: true })
  symlinkSync(types, join(root, 'node_modules', '@types', 'react'))
}

// Changes a project in place, as an author would.
export function edit(root: string, changes: ProjectChanges): void {
  for (const [path, text] of Object.entries(changes.files ?? {})) {
    mkdirSync(join(root, path, '..'), { recursive: true })
    writeFileSync(join(root, path), text)
  }
  if (changes.slack !== undefined || changes.permissions !== undefined) {
    const manifest = JSON.parse(readFileSync(join(root, 'bifrost-module.json'), 'utf8'))
    if (changes.slack === null) delete manifest.requires
    else if (changes.slack !== undefined) manifest.requires = { slack: changes.slack }
    if (changes.permissions?.length === 0) delete manifest.permissions
    else if (changes.permissions !== undefined) {
      manifest.permissions = changes.permissions.map(id => ({ id, reason: 'For the tests.' }))
    }
    writeFileSync(join(root, 'bifrost-module.json'), `${JSON.stringify(manifest, null, 2)}\n`)
  }
  if (changes.compilerOptions !== undefined) {
    const tsconfig = JSON.parse(readFileSync(join(root, 'tsconfig.json'), 'utf8'))
    Object.assign(tsconfig.compilerOptions, changes.compilerOptions)
    writeFileSync(join(root, 'tsconfig.json'), JSON.stringify(tsconfig, null, 2))
  }
}

// Every file and folder under a folder, links included and not followed, with each file's size,
// time and content hash, to show that nothing was written, removed or touched.
export function tree(folder: string): string[] {
  return readdirSync(folder, { recursive: true })
    .map(String)
    .sort()
    .map(path => {
      const full = join(folder, path)
      const stat = statSync(full, { throwIfNoEntry: false })
      if (stat === undefined || !stat.isFile()) return path
      const hash = createHash('sha256').update(readFileSync(full)).digest('hex')
      return `${path} ${stat.size} ${stat.mtimeMs} ${hash}`
    })
}
