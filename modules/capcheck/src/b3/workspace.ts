// A temporary workspace for B3: a test SDK per candidate, built from the framework's own client
// with the fixture's generated files and the candidate's in place of the real ones, and module
// projects that install it, as an author's module installs the framework. React, its reconciler
// and React's types are linked in from this workspace's install, so the SDK builds, a module
// typechecks and the build bundles exactly as they would for a real module, with the SDK and each
// module declaring what the framework and a scaffolded module declare.
import { spawnSync } from 'node:child_process'
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import type { Candidate } from './emit.ts'
import {
  clientText,
  model,
  moduleClientText,
  sdkSpecifier,
  surfaceText,
  tablesText,
} from './emit.ts'
import { fixtureRoot } from './fixture.ts'

const modules = join(import.meta.dirname, '..', '..', '..')
const framework = join(modules, 'framework')
const tsc = join(modules, 'capcheck', 'node_modules', '.bin', 'tsc')

// The framework sources an author's module gets, which its tsconfig.build.json builds.
const clientSources = ['index.ts', 'globals.ts', 'text.ts', 'blocks', 'renderer', 'client']

// The hand-written prototype files each candidate's SDK takes from b3/sdk.
const ownFiles: Record<Candidate, readonly string[]> = {
  supports: ['b3-support.ts', 'b3-options.ts', 'b3-supports.ts'],
  'with-options': ['b3-support.ts', 'b3-with-options.ts'],
  revision: ['b3-support.ts', 'b3-options.ts', 'b3-revision.ts'],
  separate: ['b3-support.ts'],
}

// A new workspace in a temporary folder, with its real path.
export function workspace(): string {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-b3-')))
  const links: [string, string][] = [
    ['react', join(framework, 'node_modules', 'react')],
    ['react-reconciler', join(framework, 'node_modules', 'react-reconciler')],
    ['@types/react', join(modules, 'node_modules', '@types', 'react')],
  ]
  for (const [name, target] of links) {
    mkdirSync(dirname(join(root, 'node_modules', name)), { recursive: true })
    symlinkSync(realpathSync(target), join(root, 'node_modules', name))
  }
  return root
}

// What the framework's package.json declares, which the lab's SDK declares the same way.
function frameworkPackage(): {
  dependencies: Record<string, string>
  peerDependencies: Record<string, string>
} {
  return JSON.parse(readFileSync(join(framework, 'package.json'), 'utf8'))
}

export function removeWorkspace(root: string): void {
  rmSync(root, { recursive: true, force: true })
}

// The real calls.ts with bifrost built by the candidate's b3-client.ts, typed as b3-surface.ts
// says. Everything above bifrostFor, the call function, BifrostCallError and job's overloads,
// stays as the framework has it. The framework's support.ts goes, as the lab answers from its own
// tables through b3-support.ts.
function patchedCalls(text: string): string {
  const anchor = '// Every call a module can make, as a host with the support given has it.'
  const supportImports = [
    "import { hostFrom, support } from './support.ts'\n",
    "import type { Support } from './support.ts'\n",
  ]
  const at = text.indexOf(anchor)
  const firstImport = text.indexOf('\nimport ')
  if (at === -1 || firstImport === -1 || supportImports.some(line => !text.includes(line))) {
    throw new Error("The framework's calls.ts has moved on.")
  }
  const kept = supportImports.reduce(
    (made, line) => made.replace(line, ''),
    text.slice(firstImport + 1, at),
  )
  return [
    text.slice(0, firstImport + 1),
    "import { supportFor } from './b3-support.ts'\n",
    "import { clientFor } from './b3-client.ts'\n",
    "import type { Bifrost } from './b3-surface.ts'\n",
    kept,
    "// B3 prototype: bifrost comes from the candidate's generated b3-client.ts.\n",
    "const job = typedJob(jobsCalls(call, supportFor('jobs')).job)\n",
    'export type JobCall = typeof job\n',
    'export const bifrost: Bifrost = clientFor(call, job)\n',
  ].join('')
}

// Builds the candidate's SDK into <root>/sdk/<candidate> once, with tsc, as the framework's own
// build does, and gives its folder.
export function buildSdk(root: string, candidate: Candidate): string {
  const out = join(root, 'sdk', candidate)
  if (existsSync(join(out, 'lib', 'index.js'))) return out
  const src = join(out, 'src')
  for (const name of clientSources) {
    cpSync(join(framework, 'src', name), join(src, name), { recursive: true })
  }
  const client = join(src, 'client')
  rmSync(join(client, 'generated'), { recursive: true })
  mkdirSync(join(client, 'generated'))
  const made = model(candidate)
  for (const [name, text] of made.generated) writeFileSync(join(client, 'generated', name), text)
  for (const name of ownFiles[candidate]) {
    cpSync(join(fixtureRoot, 'sdk', name), join(client, name))
  }
  writeFileSync(join(client, 'b3-surface.ts'), surfaceText(made))
  writeFileSync(join(client, 'b3-tables.ts'), tablesText(made))
  writeFileSync(join(client, 'b3-client.ts'), clientText(made))
  writeFileSync(join(client, 'module-client.ts'), moduleClientText(made))
  const calls = join(client, 'calls.ts')
  writeFileSync(calls, patchedCalls(readFileSync(calls, 'utf8')))
  const base = JSON.parse(readFileSync(join(modules, 'tsconfig.base.json'), 'utf8'))
  const tsconfig = {
    compilerOptions: {
      ...base.compilerOptions,
      lib: ['es2022'],
      types: [],
      rootDir: 'src',
      outDir: 'lib',
    },
    include: ['src'],
  }
  writeFileSync(join(out, 'tsconfig.json'), `${JSON.stringify(tsconfig, null, 2)}\n`)
  const exports = { '.': { types: './lib/index.d.ts', default: './lib/index.js' } }
  const { dependencies, peerDependencies } = frameworkPackage()
  const manifest = {
    name: sdkSpecifier,
    version: '0.0.0',
    type: 'module',
    exports,
    dependencies,
    peerDependencies: { react: peerDependencies.react },
  }
  writeFileSync(join(out, 'package.json'), `${JSON.stringify(manifest, null, 2)}\n`)
  const built = spawnSync(tsc, ['-p', 'tsconfig.json', '--pretty', 'false'], {
    cwd: out,
    encoding: 'utf8',
  })
  if (built.status !== 0) {
    throw new Error(`The ${candidate} SDK doesn't build:\n${built.stdout}${built.stderr}`)
  }
  return out
}

export interface ProjectOptions {
  // The module's files, by their path in the project.
  readonly files: Readonly<Record<string, string>>
  // The manifest's requires, or none.
  readonly requires?: Readonly<Record<string, number>>
}

// A module project in <root>/modules/<name> that installs the candidate's SDK, with the
// scaffold's tsconfig and a manifest, which a test can change afterwards as an author would.
export function moduleProject(
  root: string,
  candidate: Candidate,
  name: string,
  options: ProjectOptions,
): string {
  const sdk = buildSdk(root, candidate)
  const folder = join(root, 'modules', name)
  for (const [path, text] of Object.entries(options.files)) {
    mkdirSync(dirname(join(folder, path)), { recursive: true })
    writeFileSync(join(folder, path), text)
  }
  writeManifest(folder, options.requires)
  const react = frameworkPackage().peerDependencies.react
  const own = {
    name: 'b3-example',
    private: true,
    dependencies: { [sdkSpecifier]: '0.0.0', react },
  }
  writeFileSync(join(folder, 'package.json'), `${JSON.stringify(own, null, 2)}\n`)
  // The module runtime's settings come from the framework's module config, as a scaffolded
  // module's do, so the compiler's check against that config has nothing to say about the lab.
  const tsconfig = {
    extends: join(modules, 'framework', 'tsconfig.module.json'),
    compilerOptions: {
      strict: true,
      module: 'preserve',
      moduleResolution: 'bundler',
      jsx: 'react-jsx',
      verbatimModuleSyntax: true,
      noEmit: true,
    },
    include: ['src'],
  }
  writeFileSync(join(folder, 'tsconfig.json'), `${JSON.stringify(tsconfig, null, 2)}\n`)
  mkdirSync(join(folder, 'node_modules', '@bifrost-modules'), { recursive: true })
  symlinkSync(sdk, join(folder, 'node_modules', sdkSpecifier))
  return folder
}

// Writes the module's manifest with the given requires, or none, as an apply of a fix would.
export function writeManifest(folder: string, requires?: Readonly<Record<string, number>>): void {
  const manifest = {
    framework: 1,
    id: 'b3-example',
    name: 'B3 example',
    panels: [{ id: 'main', title: 'Example', icon: 'check' }],
    ...(requires === undefined ? {} : { requires }),
    version: '0.1.0',
  }
  writeFileSync(join(folder, 'bifrost-module.json'), `${JSON.stringify(manifest, null, 2)}\n`)
}

// The examples' files for a candidate, as a module's src: the shared ones and the candidate's own,
// with workflow.tsx, example 7, only when asked for, as the entry of a project of its own.
export function exampleFiles(candidate: Candidate, workflow = false): Record<string, string> {
  const files: Record<string, string> = {}
  const folder = join(fixtureRoot, 'examples')
  if (workflow) {
    files['src/module.tsx'] = readFileSync(join(folder, candidate, 'workflow.tsx'), 'utf8')
    return files
  }
  for (const from of ['shared', candidate]) {
    for (const name of readdirSync(join(folder, from))) {
      if (name === 'workflow.tsx') continue
      files[`src/${name}`] = readFileSync(join(folder, from, name), 'utf8')
    }
  }
  return files
}
