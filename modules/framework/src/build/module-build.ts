// How a module is built: everything behind the build entry's bundle and buildModule. It's internal,
// as the package's exports map doesn't reach it, so what the build records along the way, such as
// how much of module.js each bundled file gave, can serve the workspace's own tests without
// becoming part of the published API. index.ts wraps it and re-exports the public parts.
import { Buffer } from 'node:buffer'
import { lstatSync, mkdirSync, realpathSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { dirname, isAbsolute, join, relative, resolve, sep } from 'node:path'

import type { BuildFailure, Message } from 'esbuild'
import { build, formatMessagesSync } from 'esbuild'

import { moduleLimits } from '../blocks/schema.ts'
import type { Validation } from './check.ts'
import { checkModule } from './check.ts'
import type { ModuleDiagnostic } from './compiler/index.ts'
import { BuildError, sha256 } from './files.ts'
import { readManifest } from './manifest.ts'
import { readSampleData } from './sample-data.ts'

export interface BundleOptions {
  // The module's folder, which the entry and its imports resolve from.
  root: string
  // The module's code, src/module.tsx when it's left out.
  entry?: string
}

// The edition a bundle is for: ES2025, the newest esbuild 0.28.2 takes, as it refuses es2026. The
// test modules' own bundles use it too, so they can't drift from the build.
export const bundleTarget = 'es2025'

// The bundle, and every file esbuild read to make it, as esbuild's metafile names them (paths
// from the module's folder, with / between folders), with how many bytes of the bundle each one
// gave it.
export async function bundleWithInputs(
  options: BundleOptions,
): Promise<{ code: string; inputs: Record<string, number> }> {
  const result = await build({
    absWorkingDir: resolve(options.root),
    entryPoints: [options.entry ?? 'src/module.tsx'],
    write: false,
    bundle: true,
    format: 'iife',
    target: bundleTarget,
    jsx: 'automatic',
    minify: true,
    define: { 'process.env.NODE_ENV': '"production"' },
    logLevel: 'silent',
    metafile: true,
  }).catch((error: unknown) => {
    if (isBuildFailure(error)) report(error.warnings, error.errors)
    throw error
  })
  report(result.warnings, [])
  const [output] = result.outputFiles
  if (output === undefined) throw new BuildError('esbuild gave no output for the module.')
  const inputs: Record<string, number> = {}
  for (const path of Object.keys(result.metafile.inputs)) inputs[path] = 0
  for (const { inputs: parts } of Object.values(result.metafile.outputs)) {
    for (const [path, { bytesInOutput }] of Object.entries(parts)) {
      inputs[path] = (inputs[path] ?? 0) + bytesInOutput
    }
  }
  return { code: output.text, inputs }
}

// esbuild 0.28.2 doesn't know ES2026 as a target, and warns whenever a tsconfig it reads says it,
// which the framework's module config does for every module. It means nothing here, as the bundle
// has a target of its own, so only that exact warning is left out, and everything else esbuild
// has to say reaches the author, other tsconfig warnings included. The same-bundle fixture's build
// in the tests prints through it too, as the workspace's own tsconfigs say ES2026 as well.
const es2026Target = /^Unrecognized target environment "es2026"$/i

export function report(warnings: readonly Message[], errors: readonly Message[]): void {
  const shown = warnings.filter(
    each => each.id !== 'tsconfig.json' || !es2026Target.test(each.text),
  )
  const color = process.stderr.isTTY === true
  for (const [kind, messages] of [
    ['warning', shown],
    ['error', errors],
  ] as const) {
    if (messages.length === 0) continue
    process.stderr.write(formatMessagesSync([...messages], { kind, color }).join(''))
  }
}

export function isBuildFailure(error: unknown): error is BuildFailure {
  return error instanceof Error && 'errors' in error && 'warnings' in error
}

export interface BuildModuleOptions extends BundleOptions {
  // The manifest, bifrost-module.json when it's left out.
  manifest?: string
  // The sample data, sample-data.json when the module has one. A file named here has to be there.
  sampleData?: string
  // The folder the build writes, dist when it's left out.
  out?: string
  // The tsconfig the type check reads, tsconfig.json when it's left out.
  tsconfig?: string
  // Lets a module with files the type check can't look at (BF-CAP-004) build all the same, as a
  // module with JavaScript it doesn't want checked can, so it's only partially validated.
  allowUnchecked?: boolean
}

export interface Built {
  // The folder it wrote, as a full path.
  out: string
  // The SHA-256 of module.js in lower-case hex, as the built manifest gives it.
  codeSha256: string
  // The size of module.js.
  bytes: number
  // partial when the build allowed files the type check couldn't look at, which diagnostics names.
  validation: Validation
  // What the type check found that didn't stop the build, such as warnings, or the unchecked
  // files a build that allows them lets through.
  diagnostics: readonly ModuleDiagnostic[]
}

// What buildModuleWithInputs gives the workspace's tests on top: every file esbuild read to make
// module.js, as a path from the module's folder with / between folders, and how many bytes of
// module.js came from it, 0 for one that added nothing.
export interface BuiltWithInputs extends Built {
  inputs: Readonly<Record<string, number>>
}

// The one real build, which buildModule wraps. It checks the manifest and the sample data, type
// checks the module through the module compiler, bundles the code, checks the out folder holds none
// of the files the code was bundled from, and only then empties it and writes exactly module.js,
// bifrost-module.json with codeSha256, and sample-data.json when there's one, so a build that's
// refused leaves the last one as it was.
export async function buildModuleWithInputs(options: BuildModuleOptions): Promise<BuiltWithInputs> {
  const root = resolve(options.root)
  const entry = options.entry ?? 'src/module.tsx'
  const manifestName = options.manifest ?? 'bifrost-module.json'
  const sampleName = options.sampleData ?? 'sample-data.json'
  const out = outFolder(root, options.out ?? 'dist', [entry, manifestName, sampleName])

  const manifest = readManifest(root, manifestName)
  const sample = readSampleData(root, options.sampleData)
  const module = { root, manifest: manifestName, entry, tsconfig: options.tsconfig }
  const folder = relative(root, out).split(sep).join('/')
  const allowUnchecked = options.allowUnchecked === true
  const { diagnostics, validation } = await checkModule(module, { folder, allowUnchecked })
  const bundled = await bundleWithInputs({ root, entry })
  const code = Buffer.from(bundled.code, 'utf8')
  if (code.length > moduleLimits.codeBytes) {
    throw new BuildError(`module.js is ${code.length} bytes, and Bifrost takes up to 4 MiB.`)
  }
  refuseAnOutTheCodeUses(root, out, options.out ?? 'dist', Object.keys(bundled.inputs))
  const codeSha256 = sha256(code)

  rmSync(out, { recursive: true, force: true })
  mkdirSync(out)
  writeFileSync(join(out, 'module.js'), code)
  const built = { ...manifest, codeSha256 }
  writeFileSync(join(out, 'bifrost-module.json'), `${JSON.stringify(built, null, 2)}\n`)
  if (sample !== null) writeFileSync(join(out, 'sample-data.json'), sample)
  return { out, codeSha256, bytes: code.length, validation, diagnostics, inputs: bundled.inputs }
}

// The build empties its out folder first, so it has to be a folder of its own at the top of the
// module: not the module itself or anywhere outside it, not a folder the module's own files are
// in, and not one that holds something else, such as src, test, node_modules or a dot folder.
// Names are compared ignoring case, as a Mac's disk does, but a disk can fold more than that
// (\u017Fsrc is src on APFS), so a folder that's there is also checked on the disk: it has to be
// a plain folder, not a file or a link, and not the same one as any of the folders above.
function outFolder(root: string, out: string, files: readonly string[]): string {
  const path = resolve(root, out)
  const inside = relative(root, path)
  if (inside === '' || inside === '..' || inside.startsWith(`..${sep}`) || isAbsolute(inside)) {
    const shown = inside === '' ? 'the module folder itself' : out
    throw new BuildError(`The out folder has to be a folder inside the module, and ${shown} isn't.`)
  }
  const name = inside.toLowerCase()
  const taken = new Set(['src', 'test', 'node_modules'])
  const protectedPaths = [root, ...[...taken].map(each => join(root, each))]
  for (const file of files) {
    const full = resolve(root, file)
    const parts = relative(root, full).split(sep)
    if (parts.length > 1) {
      taken.add((parts[0] ?? '').toLowerCase())
      protectedPaths.push(join(root, parts[0] ?? ''))
    }
    protectedPaths.push(dirname(full))
  }
  const notOwn = () =>
    new BuildError(
      `The out folder can't be ${out}, as the build empties it first, so use a folder of its ` +
        'own at the top of the module, such as dist.',
    )
  if (inside.includes(sep) || name.startsWith('.') || taken.has(name)) throw notOwn()

  const found = lookAt(path)
  if (found === null) return path
  if (!found.isDirectory()) throw notOwn()
  const same = statSync(path)
  for (const other of protectedPaths) {
    const there = lookAt(other, true)
    if (there !== null && there.dev === same.dev && there.ino === same.ino) throw notOwn()
  }
  return path
}

// The bundle comes before the out folder's emptied, so an out folder that holds a file the code
// imports, such as a lib folder of the module's own, is refused rather than emptied. Both sides
// go through the disk's real path, which on a Mac also settles the case of each name.
function refuseAnOutTheCodeUses(
  root: string,
  out: string,
  shown: string,
  inputs: readonly string[],
): void {
  const realOut = realPath(out)
  if (realOut === null) return
  for (const input of inputs) {
    const real = realPath(resolve(root, input))
    if (real !== null && real.startsWith(realOut + sep)) {
      throw new BuildError(
        `The out folder can't be ${shown}, as the module's code uses ${input} from it and the ` +
          'build empties it first, so use a folder of its own at the top of the module, such as ' +
          'dist.',
      )
    }
  }
}

function realPath(path: string): string | null {
  try {
    return realpathSync.native(path)
  } catch {
    return null
  }
}

// What's at the path, or null when there's nothing, with a link as a link unless follow says to
// look through it.
function lookAt(path: string, follow = false) {
  try {
    return follow ? statSync(path) : lstatSync(path)
  } catch {
    return null
  }
}
