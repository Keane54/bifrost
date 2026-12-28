// Keeps the module in test/fixtures/released-client as the SDK a release published builds it, so
// every later Bifrost and SDK can be held to it. docs/module-framework.md, "Keep a module from the
// last release", says when to run it and what to do with what it makes.
//
// Usage: node modules/scripts/keep-release.ts <tag> [--from <folder> [--rebuilt]] [--check]
//
// It takes the release's two packages from npm, or from the folder --from names, such as the
// npm-packages artifact of a release that never got to npm. --rebuilt says that they were packed
// again from the tag once that artifact had gone, and puts it in the README. It makes a module
// outside the repo with the release's own scaffold and framework, builds it twice, runs it in the
// release's own harness, and writes Fixtures/OldClients/<tag>, which it won't write over:
//
//   source/    what went into the build, with its lockfile
//   built/     what the build wrote
//   host.json  the host inventory the release's Bifrost hands a module
//   seen.json  what the module saw and drew
//   kept.json  the release, the integrity of each package and the SHA-256 of every file here
//
// --check does it all again from the source and the lockfile that are kept, and writes nothing. It
// passes only when each package is still the one kept.json names and every file comes out the same.
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  copyFileSync,
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { parseArgs } from 'node:util'

import type * as Harness from '../framework/src/testing/index.ts'

const repo = resolve(import.meta.dirname, '..', '..')
export const releasedClient = join(repo, 'modules/test/fixtures/released-client')
export const oldClients = join(repo, 'Packages/Bifrost/Tests/HeimdallTests/Fixtures/OldClients')

const framework = '@bifrost-modules/module-framework'
const create = '@bifrost-modules/create-module'
const settings = ['package.json', 'pnpm-lock.yaml', 'pnpm-workspace.yaml', 'tsconfig.json']

// kept.json.
export interface Kept {
  readonly release: string
  // Each package's integrity, as npm gives it for the version it holds.
  readonly packages: Readonly<Record<string, string>>
  // Every other file in the folder but its README, by its path.
  readonly sha256: Readonly<Record<string, string>>
}

// seen.json: the fields of each step the module reported, the texts it drew, sorted, and the props
// of its links.
export interface Seen {
  readonly reports: Readonly<Record<string, unknown>>
  readonly texts: readonly string[]
  readonly links: readonly unknown[]
}

const readJSON = (path: string) => JSON.parse(readFileSync(path, 'utf8'))
const toJSON = (value: unknown) => `${JSON.stringify(value, null, 2)}\n`

// The path of every file under the folder, with none of Finder's.
export const filesIn = (folder: string): string[] =>
  readdirSync(folder, { recursive: true, withFileTypes: true })
    .filter(each => !each.isDirectory() && each.name !== '.DS_Store')
    .map(each => join(each.parentPath, each.name).slice(folder.length + 1))
    .sort()

export const digests = (folder: string): Record<string, string> =>
  Object.fromEntries(
    filesIn(folder)
      .filter(path => path !== 'kept.json' && path !== 'README.md')
      .map(path => [
        path,
        createHash('sha256')
          .update(readFileSync(join(folder, path)))
          .digest('hex'),
      ]),
  )

// Runs a built module in a harness on the Bifrost it plays, and says what the module saw.
export async function seenBy(
  harness: Pick<typeof Harness, 'runModule' | 'sampleAnswers'>,
  built: string,
  inventory?: NonNullable<Harness.RunOptions['inventory']>,
): Promise<Seen> {
  const run = harness.runModule(readFileSync(join(built, 'module.js'), 'utf8'), {
    manifest: readJSON(join(built, 'bifrost-module.json')),
    answer: harness.sampleAnswers(readJSON(join(built, 'sample-data.json'))),
    ...(inventory === undefined ? {} : { inventory }),
  })
  await run.settle()
  const problems = [...run.refusals, ...run.errors]
  if (problems.length > 0) throw new Error(`The module went wrong: ${problems.join('\n')}`)
  const reports = Object.fromEntries(
    run.logs
      .filter(line => line.startsWith('old-client '))
      .map(line => {
        const { step, ...fields } = JSON.parse(line.slice('old-client '.length))
        return [step, fields]
      }),
  )
  if (!('done' in reports)) throw new Error(`The module never got to its end:\n${run.logs}`)
  const texts: string[] = []
  const links: unknown[] = []
  const walk = (nodes: readonly Harness.Shown[]) => {
    for (const node of nodes) {
      if (typeof node === 'string') texts.push(node)
      else {
        if (node.type === 'SourceLink') links.push(node.props)
        walk(node.children)
      }
    }
  }
  walk(run.tree())
  return { reports, texts: texts.sort(), links }
}

// The host inventory a harness hands a module when the test names none, which is its own SDK's.
async function inventoryOf(harness: typeof Harness): Promise<unknown> {
  const run = harness.runModule('console.log(JSON.stringify(__bifrostEnvironment.inventory))', {
    manifest: { panels: [{ id: 'main' }] },
  })
  await run.settle()
  return JSON.parse(run.logs[0] ?? 'null')
}

const run = (command: string, args: string[], cwd: string, env = {}): string =>
  execFileSync(command, args, {
    cwd,
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'inherit'],
    env: { ...process.env, ...env },
  })

const integrityOf = (file: string) =>
  `sha512-${createHash('sha512').update(readFileSync(file)).digest('base64')}`

const tarball = (name: string, version: string) =>
  `${name.slice(1).replace('/', '-')}-${version}.tgz`

// Puts the release's two packages in the folder, each held to the integrity npm lists for it when
// it came from npm, and gives back the integrities.
function takePackages(version: string, to: string, from?: string): Record<string, string> {
  mkdirSync(to)
  const packages: Record<string, string> = {}
  for (const name of [framework, create]) {
    const file = tarball(name, version)
    if (from === undefined) run('npm', ['pack', `${name}@${version}`, '--silent'], to)
    else copyFileSync(join(resolve(from), file), join(to, file))
    const integrity = integrityOf(join(to, file))
    if (from === undefined) {
      const listed = run('npm', ['view', `${name}@${version}`, 'dist.integrity'], to).trim()
      if (listed !== integrity) {
        throw new Error(`npm lists ${name}@${version} as ${listed}, and it gave ${integrity}.`)
      }
    }
    packages[name] = integrity
  }
  return packages
}

// Makes the folder's contents in to, with everything on the way in scratch. The source is the
// module to keep, or what's kept already, which has the lockfile to install by too.
async function make(tag: string, to: string, scratch: string, source: string, from?: string) {
  const version = tag.slice(1)
  const store = join(scratch, 'packages')
  const packages = takePackages(version, store, from)
  // Named from the module's folder, so the lockfile holds no path of this Mac's.
  const spec = `file:../packages/${tarball(framework, version)}`
  const scaffold = `file:${join(store, tarball(create, version))}`
  // The scaffold has no dependencies, so a cache of its own costs nothing and goes with the rest.
  const cache = { pnpm_config_cache_dir: join(scratch, 'cache') }
  run('pnpm', ['dlx', scaffold, 'kept-release', '--framework', spec], scratch, cache)
  const module = join(scratch, 'kept-release')
  rmSync(join(module, 'src'), { recursive: true })
  const files = filesIn(source).filter(path => !settings.includes(path))
  for (const path of files) {
    mkdirSync(dirname(join(module, path)), { recursive: true })
    copyFileSync(join(source, path), join(module, path))
  }
  const lock = join(source, 'pnpm-lock.yaml')
  const locked = existsSync(lock)
  if (locked) copyFileSync(lock, join(module, 'pnpm-lock.yaml'))
  run('pnpm', ['install', locked ? '--frozen-lockfile' : '--no-frozen-lockfile'], module)
  const installed = join(module, 'node_modules', framework)
  const { version: got } = readJSON(join(installed, 'package.json'))
  if (got !== version) throw new Error(`The framework installed is ${got}, not ${version}.`)

  const built = join(to, 'built')
  const again = join(scratch, 'again')
  for (const folder of [built, again]) {
    run('pnpm', ['exec', 'bifrost-module', 'build'], module)
    cpSync(join(module, 'dist'), folder, { recursive: true })
  }
  const bytes = JSON.stringify(digests(built))
  if (bytes !== JSON.stringify(digests(again))) throw new Error('Two builds came out different.')

  for (const path of [...settings, ...files]) {
    const file = join(to, 'source', path)
    mkdirSync(dirname(file), { recursive: true })
    copyFileSync(join(module, path), file)
  }
  const testing = join(installed, 'lib', 'testing', 'index.js')
  const harness = (await import(pathToFileURL(testing).href)) as typeof Harness
  writeFileSync(join(to, 'host.json'), toJSON(await inventoryOf(harness)))
  writeFileSync(join(to, 'seen.json'), toJSON(await seenBy(harness, built)))
  const kept: Kept = { release: tag, packages, sha256: digests(to) }
  writeFileSync(join(to, 'kept.json'), toJSON(kept))
}

// Copies the folder to beside, which has to be on the same disk as to, and then moves it there, so
// a copy that's cut off never looks like a release that's kept.
export function putInPlace(made: string, to: string, beside: string): void {
  rmSync(beside, { recursive: true, force: true })
  cpSync(made, beside, { recursive: true })
  renameSync(beside, to)
}

// Where the packages came from, for the README.
const origins = {
  npm: 'They came from npm.',
  run: "They came from the release's own run, as it never got to npm.",
  rebuilt: `They were packed again from
the tag, as the release never got to npm and its run no longer had them.`,
}

const readme = (tag: string, origin: string) => `# The module kept from ${tag}

This is modules/test/fixtures/released-client as it was then, built with the packages of ${tag} by
\`node modules/scripts/keep-release.ts ${tag}\`. ${origin}

Don't rebuild it or change anything in here, as the whole point is that it stays as that SDK made
it. \`kept.json\` holds the integrity of both packages and the SHA-256 of every file, which
modules/test/kept-releases.test.ts checks. To see that this is what those packages build, run the
same command with \`--check\`.
`

async function main(): Promise<void> {
  const { values, positionals } = parseArgs({
    allowPositionals: true,
    options: {
      from: { type: 'string' },
      rebuilt: { type: 'boolean', default: false },
      check: { type: 'boolean', default: false },
    },
  })
  const [tag = '', ...more] = positionals
  if (!/^v\d+\.\d+\.\d+$/.test(tag) || more.length > 0) {
    throw new Error('Name the release, such as v2.0.0.')
  }
  if (values.rebuilt && values.from === undefined) {
    throw new Error('--rebuilt needs --from, with the folder the packages were packed in.')
  }
  const folder = join(oldClients, tag)
  if (existsSync(folder) !== values.check) {
    throw new Error(`${folder} ${values.check ? "isn't there to check" : 'is already kept'}.`)
  }
  const scratch = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-keep-release-')))
  try {
    const made = join(scratch, 'made')
    mkdirSync(made)
    const source = values.check ? join(folder, 'source') : releasedClient
    await make(tag, made, scratch, source, values.from)
    if (values.check) {
      const differ = [...new Set([...filesIn(folder), ...filesIn(made)])].filter(
        path =>
          path !== 'README.md' &&
          !(
            existsSync(join(folder, path)) &&
            existsSync(join(made, path)) &&
            readFileSync(join(folder, path)).equals(readFileSync(join(made, path)))
          ),
      )
      if (differ.length > 0) throw new Error(`These came out different: ${differ.join(', ')}.`)
      console.log(`${tag}'s packages still make exactly what's kept.`)
      return
    }
    const origin = values.rebuilt ? 'rebuilt' : values.from === undefined ? 'npm' : 'run'
    writeFileSync(join(made, 'README.md'), readme(tag, origins[origin]))
    putInPlace(made, folder, join(repo, '.build', `keep-release-${tag}`))
    console.log(`Kept ${tag} in ${folder}.`)
  } finally {
    rmSync(scratch, { recursive: true, force: true })
  }
}

if (import.meta.main) {
  await main().catch(error => {
    console.error(error instanceof Error ? error.message : error)
    process.exitCode = 1
  })
}
