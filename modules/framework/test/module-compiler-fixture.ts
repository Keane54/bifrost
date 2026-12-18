// What the module compiler's tests check against, none of it real. module-compiler/sdk stands in
// for the framework's client under its real import name, with a Slack client whose search arrives
// in a synthetic revision 3 (slack.search doesn't exist in Bifrost), module-compiler/react is just
// enough of React's types for JSX, and module-compiler/project is a module shaped like the
// scaffold's that requires Slack 2 and calls search unguarded next to an ordinary type error.
// Each test gets its own copy of the project in a temporary folder, with the other two linked
// into its node_modules from a store beside it, as pnpm would.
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
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import type { TestContext } from 'node:test'

import type { Catalogue, SdkBinding } from '../src/build/compiler/index.ts'

const fixture = join(import.meta.dirname, 'module-compiler')

export const catalogue: Catalogue = Object.freeze({
  capabilities: [{ name: 'slack', title: 'Slack', baseline: 1, latest: 3 }],
  operations: [
    {
      name: 'slack.channels',
      capability: 'slack',
      member: 'channels',
      introduced: 1,
      type: '() => Promise<SlackChannel[]>',
    },
    {
      name: 'slack.history',
      capability: 'slack',
      member: 'history',
      introduced: 1,
      type: '(channel: string) => Promise<SlackPage>',
    },
    {
      name: 'slack.thread',
      capability: 'slack',
      member: 'thread',
      introduced: 2,
      type: '(channel: string, ts: string) => Promise<SlackPage>',
    },
    {
      name: 'slack.search',
      capability: 'slack',
      member: 'search',
      introduced: 3,
      type: '(query: string) => Promise<SlackPage>',
    },
  ],
})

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
  // Settings to add to the tsconfig's compilerOptions.
  readonly compilerOptions?: Readonly<Record<string, unknown>>
}

// A new copy of the fixture project, with its real path, as the compiler reports real paths.
export function project(t: Pick<TestContext, 'after'>, changes: ProjectChanges = {}): string {
  const temp = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-module-compiler-')))
  t.after(() => rmSync(temp, { recursive: true, force: true }))
  const root = join(temp, 'module')
  cpSync(join(fixture, 'project'), root, { recursive: true })
  for (const name of ['sdk', 'react']) {
    cpSync(join(fixture, name), join(temp, 'store', name), { recursive: true })
  }
  mkdirSync(join(root, 'node_modules', '@bifrost-modules'), { recursive: true })
  symlinkSync(join(temp, 'store', 'sdk'), join(root, 'node_modules', sdk.specifier))
  symlinkSync(join(temp, 'store', 'react'), join(root, 'node_modules', 'react'))
  edit(root, changes)
  return root
}

// Changes a project in place, as an author would.
export function edit(root: string, changes: ProjectChanges): void {
  for (const [path, text] of Object.entries(changes.files ?? {})) {
    mkdirSync(join(root, path, '..'), { recursive: true })
    writeFileSync(join(root, path), text)
  }
  if (changes.slack !== undefined) {
    const manifest = JSON.parse(readFileSync(join(root, 'bifrost-module.json'), 'utf8'))
    if (changes.slack === null) delete manifest.requires
    else manifest.requires = { slack: changes.slack }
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
