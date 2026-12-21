// Builds the same-bundle fixture: the small module in fixtures/same-bundle, bundled with this
// framework's client as it stands, apart from the client's generated files, which come from the
// generator made against a test baseline of v1.7.0's surface rather than the release table's. So
// Slack sits above the baseline, and each Slack call is only on bifrost when the Bifrost the
// module runs on lists it. The Swift tests run that one bundle in the real module host on a
// Bifrost with Slack and on one without (SameBundleTests.swift), and they can't run Node, so the
// build is committed in their Fixtures folder. same-bundle.test.ts fails when the committed copy
// is stale, which a change to the client, the generator, the specs or the module makes it.
//
// To rebuild it, from the repo's root once pnpm install has run in modules:
//
//   node modules/framework/test/same-bundle.ts
//
// The bundle goes through the framework's own build path, with its input rule and syntax guard,
// and same-bundle.test.ts holds it to that build for the release table's baseline, so the only
// difference is the generated files. The fixture has no package.json and reaches the framework by
// a relative path, so it says what it would declare and where its declared framework is, as
// pnpm's link would, through options the command never passes; the rule itself is the same.
import { Buffer } from 'node:buffer'
import { mkdirSync, readFileSync, realpathSync, writeFileSync } from 'node:fs'
import { join, relative, resolve } from 'node:path'
import type { Plugin } from 'esbuild'
import { build } from 'esbuild'
import type { Plugin as VitePlugin } from 'vite'

import { loadSpecs } from '../../protocol/src/check.ts'
import { readLock } from '../../protocol/src/lock.ts'
import type { Baseline } from '../../protocol/src/model.ts'
import { generatedFolders, outputs } from '../../protocol/src/outputs.ts'
import { loadReleases } from '../../protocol/src/releases.ts'
import { checkSampleData, readManifest, sha256 } from '../src/build/index.ts'
import type { FixtureOptions } from '../src/build/module-build.ts'
import { bundleChecked } from '../src/build/module-build.ts'
import { esbuildTarget, isBuildFailure, report } from './esbuild.ts'

export const repo = realpathSync(join(import.meta.dirname, '..', '..', '..'))
const protocol = join(repo, 'modules', 'protocol')
const clientFolder = 'modules/framework/src/client/generated'

// The module's own folder, and where the Swift tests keep its build.
export const source = join(import.meta.dirname, 'fixtures', 'same-bundle')
export const fixture = join(
  repo,
  'Packages',
  'Bifrost',
  'Tests',
  'HeimdallTests',
  'Fixtures',
  'SameBundle',
  'built',
)

// What v1.7.0's module host answered: storage, notify, the Bifrost data reads, jobs before its
// second revision and Discuss, with no Slack and no links (the design's "What each release
// shipped"). It's only for this fixture; the real baseline stays the release table's.
export const testBaseline: Baseline = {
  storage: 1,
  notify: 1,
  'bifrost-data': 1,
  jobs: 1,
  discuss: 1,
}

// The files a build writes, by name, as buildModule writes them into a module's dist.
export const builtFiles = ['module.js', 'bifrost-module.json', 'sample-data.json'] as const
export type BuiltFiles = Record<(typeof builtFiles)[number], string>

// The client's generated files as the generator makes them against the baseline given, by their
// full path, or against the release table's own baseline when it's left out, which is what's
// committed.
export function clientFiles(baseline?: Baseline): Map<string, string> {
  const specs = loadSpecs(protocol)
  const lock = readLock(readFileSync(join(protocol, 'wire.lock.json'), 'utf8'))
  const releases = loadReleases(protocol)
  const made =
    baseline === undefined
      ? outputs(specs, lock, releases)
      : outputs(specs, lock, releases, undefined, baseline)
  const client = generatedFolders.find(each => each.folder === clientFolder)
  if (client === undefined) throw new Error(`The generator no longer writes ${clientFolder}`)
  return new Map(
    [...made]
      .filter(([path]) => path.startsWith(`${clientFolder}/`))
      .map(([path, text]) => [resolve(repo, path), text]),
  )
}

// What the fixture would declare in a package.json of its own, and where its declared framework
// is, which only the workspace's fixtures pass.
const framework = join(repo, 'modules', 'framework')
export const fixtureOnly: FixtureOptions = {
  declared: {
    dependencies: { react: '19.3.1', '@bifrost-modules/module-framework': 'workspace:*' },
  },
  fixture: { alias: { '@bifrost-modules/module-framework': join(framework, 'src', 'index.ts') } },
}

// The fixture's module through the framework's own build path, with its client made against the
// baseline given, or against the release table's when it's left out. The bundle has to have taken
// the baseline and the Slack calls from the generator's files, or it isn't the client these tests
// are about.
export async function bundleAgainst(baseline: Baseline | undefined): Promise<string> {
  const files = clientFiles(baseline)
  const served = new Set<string>()
  const generated: VitePlugin = {
    name: 'same-bundle-generated-client',
    enforce: 'pre',
    load(id) {
      const path = id.split('?')[0] ?? id
      if (!/[\\/]framework[\\/]src[\\/]client[\\/]generated[\\/]/.test(path)) return null
      const text = files.get(path)
      if (text === undefined) this.error(`The generator made no ${relative(repo, path)}`)
      served.add(relative(repo, path))
      return text
    },
  }
  const plugins = [generated]
  const options = { ...fixtureOnly, fixture: { ...fixtureOnly.fixture, plugins } }
  const { code } = await bundleChecked({ root: source, entry: 'src/module.tsx', ...options })
  for (const name of ['baseline.ts', 'slack.ts']) {
    if (!served.has(`${clientFolder}/${name}`)) {
      throw new Error(`The bundle didn't load ${name} from the generator's files`)
    }
  }
  return code
}

// Loads each of the client's generated files from files rather than from disk, and records which
// it served, for the esbuild bundle of a module given as text. A generated file the generator
// didn't make fails the build.
function generatedFrom(files: ReadonlyMap<string, string>, served: Set<string>): Plugin {
  return {
    name: 'same-bundle-generated-client',
    setup(esbuild) {
      esbuild.onLoad({ filter: /[\\/]framework[\\/]src[\\/]client[\\/]generated[\\/]/ }, args => {
        const text = files.get(args.path)
        if (text === undefined) {
          return { errors: [{ text: `The generator made no ${relative(repo, args.path)}` }] }
        }
        served.add(relative(repo, args.path))
        return { contents: text, loader: args.path.endsWith('.json') ? 'json' : 'ts' }
      })
    },
  }
}

// A module's code as text bundled with its client made against the baseline given, its imports
// resolving from this folder as the framework's other test bundles' do. It's esbuild's bundle, as
// the test modules' own still are (esbuild.ts), with what esbuild says printed less its ES2026
// target warning.
export async function bundleTextAgainst(
  baseline: Baseline | undefined,
  code: string,
): Promise<string> {
  const served = new Set<string>()
  const result = await build({
    stdin: {
      contents: code,
      loader: 'tsx' as const,
      resolveDir: import.meta.dirname,
      sourcefile: 'module.tsx',
    },
    write: false,
    bundle: true,
    format: 'iife',
    target: esbuildTarget,
    jsx: 'automatic',
    minify: true,
    define: { 'process.env.NODE_ENV': '"production"' },
    logLevel: 'silent',
    plugins: [generatedFrom(clientFiles(baseline), served)],
  }).catch((error: unknown) => {
    if (isBuildFailure(error)) report(error.warnings, error.errors)
    throw error
  })
  report(result.warnings, [])
  const [output] = result.outputFiles
  if (output === undefined) throw new Error('esbuild gave no output for the module')
  for (const name of ['baseline.ts', 'slack.ts']) {
    if (!served.has(`${clientFolder}/${name}`)) {
      throw new Error(`The bundle didn't load ${name} from the generator's files`)
    }
  }
  return output.text
}

// The module's three built files, with its client made against the baseline given, or against
// the release table's when it's left out. The manifest and sample data go through the same checks
// buildModule gives them.
export async function sameBundle(baseline?: Baseline): Promise<BuiltFiles> {
  const code = await bundleAgainst(baseline)
  const manifest = readManifest(source)
  const sample = readFileSync(join(source, 'sample-data.json'), 'utf8')
  checkSampleData(JSON.parse(sample))
  const codeSha256 = sha256(Buffer.from(code, 'utf8'))
  return {
    'module.js': code,
    'bifrost-module.json': `${JSON.stringify({ ...manifest, codeSha256 }, null, 2)}\n`,
    'sample-data.json': sample,
  }
}

// Node says whether a script was run directly from 24.2, and the workspace needs 26.13 or later
// anyway. On an older one this would quietly write nothing, so it stops instead.
if (import.meta.main === undefined) {
  throw new Error('same-bundle.ts needs Node 26.13 or later, which sets import.meta.main.')
}
if (import.meta.main) {
  const files = await sameBundle(testBaseline)
  mkdirSync(fixture, { recursive: true })
  for (const name of builtFiles) writeFileSync(join(fixture, name), files[name])
  console.log(
    `Wrote ${relative(repo, fixture)}: module.js is ${Buffer.byteLength(
      files['module.js'],
    )} bytes.`,
  )
}
