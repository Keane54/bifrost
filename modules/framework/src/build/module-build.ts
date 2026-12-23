// How a module is built: everything behind the build entry's bundle and buildModule, in one path.
// It's internal, as the package's exports map doesn't reach it, so what the build records along
// the way, such as which package owns each file it bundled, and the fixture-only options, serve
// the workspace's own tests without becoming part of the published API. index.ts wraps it and
// re-exports the public parts.
//
// The order: the out folder, the manifest and the sample data are read and checked, the module
// compiler's check runs, then the bundle step, which is Vite (vite.ts), the input rule on what it
// read (inputs.ts) and the syntax guard on the code it made (syntax.ts), then the 4 MiB limit and
// codeSha256 on module.js's real bytes, and only then does publish.ts put the build in the out
// folder. The check and the bundle each read the files for themselves, so a build with a file that
// was saved in between starts again rather than publish code the check never saw. Each refusal of
// the bundle step's is a finding with a stable code, Bifrost's own BF code or Rolldown's as it
// came, all rendered by format.ts, apart from one about a file the input rule didn't let in, as
// Rolldown's quote the code they're about, which gives way to the rule's refusal of the file.
//
// The dev command builds through this same path for every edit, with a session (BuildSession) that
// changes where the check runs, which lock the publication uses and when a newer edit makes the
// build outdated, and hears what the bundle read, and nothing about the order or what stops a
// build.

import { Buffer } from 'node:buffer'
import { existsSync, lstatSync, readFileSync, realpathSync, statSync } from 'node:fs'
import { basename, dirname, isAbsolute, join, relative, resolve, sep } from 'node:path'
import { moduleLimits } from '../blocks/schema.ts'
import { changedSince } from '../dev/watch.ts'
import type { Finding } from '../format.ts'
import { buildFailed, formatText, sizeAgainstLimit } from '../format.ts'
import type { Diagnose, Validation } from './check.ts'
import { checkModule } from './check.ts'
import type { ModuleDiagnostic } from './compiler/index.ts'
import { checkReact } from './compiler/toolchain.ts'
import { remedy, say } from './diagnostics.ts'
import { BuildError, buildDefaults, sha256 } from './files.ts'
import type { Declarations, InputRecord, Judged, Owner } from './inputs.ts'
import { checkInputs, inputCodes } from './inputs.ts'
import { byCodePoint, readManifest } from './manifest.ts'
import type { HeldLock, PublicationFiles } from './publish.ts'
import { publish } from './publish.ts'
import { readSampleData } from './sample-data.ts'
import { bytesBySource } from './sizes.ts'
import type { HostName, Place, SourceMap } from './syntax.ts'
import { cantRun, forms, placesIn, readSyntax, syntaxCodes, syntaxFinding } from './syntax.ts'
import type { BundlerLog, FixtureOverlay, SemanticChange } from './vite.ts'
import { bundleWithVite, parser } from './vite.ts'

export { bundleTarget } from './vite.ts'

/** Which module to bundle. */
export interface BundleOptions {
  /** The module's folder, which the entry and its imports resolve from. */
  root: string
  /** The module's code, src/module.tsx when it's left out. */
  entry?: string
}

// What only the workspace's own fixtures pass, through bundleFixture, and never the command or the
// build entry: what a module with no package.json declares, and the aliases and plugins it's built
// with, as the SameBundle fixture declares the framework it reaches by a relative path and loads
// its generated client.
export interface FixtureOptions {
  declared?: Declarations
  fixture?: FixtureOverlay
}

// What the bundle step takes besides the module: the out folder the input rule keeps out of the
// bundle, and the heading a refusal goes under.
export type BundleStepOptions = BundleOptions & {
  readonly out?: string
  readonly heading?: string
  // Told every file the bundle read, as BuildSession's bundled is.
  readonly read?: (files: readonly string[]) => void
}

// The code a limit of the build's own refuses with.
export const limitCodes = Object.freeze({
  // module.js is over the 4 MiB Bifrost takes.
  codeBytes: 'BF-LIM-001',
})

// A bundle the input rule and the guard let through: module.js, which package owns each file the
// bundle read, by its path from the module's folder (null for the module's own), and the
// bundler's warnings, which didn't stop it. analyze reads the hidden source map and the owners by
// the bundler's own ids too.
export interface CheckedBundle {
  readonly code: string
  readonly inputs: Readonly<Record<string, OwnedBy | null>>
  readonly findings: readonly Finding[]
  readonly map: SourceMap | null
  readonly owners: ReadonlyMap<string, Owner>
}

export interface OwnedBy {
  readonly package: string
  readonly version: string | null
}

// The bundle step: Vite's bundle, then the input rule on what it read and the guard on what it
// made, with what Vite said that changes how the code runs refused as well. A refusal throws a
// BuildError with every finding, the bundler's warnings among them, under the heading given, or
// with no heading, as bundle() has no folder to name, the findings themselves as the formatter
// renders them. It takes no fixture options, so an object that carries them changes nothing here.
export async function bundleChecked(options: BundleStepOptions): Promise<CheckedBundle> {
  return bundleStep(options, {})
}

// The same bundle step for the workspace's own fixtures, with the fixture options given apart from
// the module's, so they can't arrive in an options object. Nothing the package exports calls it.
export async function bundleFixture(
  options: BundleStepOptions,
  fixtureOnly: FixtureOptions,
): Promise<CheckedBundle> {
  return bundleStep(options, fixtureOnly)
}

async function bundleStep(
  options: BundleStepOptions,
  { declared, fixture }: FixtureOptions,
): Promise<CheckedBundle> {
  const root = realpathSync.native(resolve(options.root))
  const entry = options.entry ?? buildDefaults.entry
  const { out } = options
  const rule = {
    root,
    ...(out === undefined ? {} : { out }),
    ...(declared === undefined ? {} : { declared }),
  }
  const bundled = await bundleWithVite<Judged>({
    root,
    entry,
    ...(fixture === undefined ? {} : { fixture }),
    inspect: (record, resolveName) => checkInputs(record, rule, resolveName),
  })
  const shown = (path: string) => fromModule(root, path)
  const refuse = (findings: readonly Finding[]): never => {
    throw new BuildError(options.heading ?? formatText({ findings }), findings)
  }
  // The rule's verdict on what the bundle read, as far as it got, or on nothing at all for one
  // that stopped before the rule ran, which leaves only the module's own files to show.
  const judged = bundled.inspected ?? (await checkInputs(nothingRead, rule, async () => null))
  options.read?.(filesRead(bundled.record, judged.owners))
  // Ahead of everything else, as the wrong React can be why the rest went wrong.
  for (const owner of judged.owners.values()) {
    if (!owner.module && owner.name === 'react') checkReact(owner.version)
  }
  // Rolldown's logs, its changes and the guard's refusals each say which file they're about, and
  // Rolldown's quote the code there, so one about a file the rule didn't let in is left out, and
  // the file is refused in its place, unless the rule already refused it.
  const refused = [...judged.findings]
  const shownOnly = <T>(items: readonly T[], names: (item: T) => readonly (string | undefined)[]) =>
    items.filter(item => {
      const outside = names(item).flatMap(name => {
        const finding = name === undefined ? null : judged.outside(name)
        return finding === null ? [] : [finding]
      })
      for (const each of outside) {
        if (!refused.some(finding => finding.input === each.input)) refused.push(each)
      }
      return outside.length === 0
    })
  const logs = shownOnly(bundled.logs, namesOf)
  // Rolldown can refuse the bundle after the input rule has run, as when it writes the chunk, or
  // before it, as when it can't parse a file, so what the rule found goes with Rolldown's errors.
  if (bundled.code === null || bundled.inspected === null) {
    return refuse([...refused, ...unreported(logs, refused).map(log => logFinding(log, shown))])
  }
  const { changes } = bundled
  const { code, map } = stamped(bundled.code, bundled.map)
  const owners = judged.owners
  const parse = await parser()
  const { refusals: unparsed, names } = readSyntax(code, parse)
  const whereIs = placesIn(code, map)
  const placed = unparsed.map(refusal => ({ refusal, place: whereIs(refusal.offset) }))
  const guarded = shownOnly(placed, ({ place }) => [place.file]).map(({ refusal, place }) => {
    const owner = owners.get(place.file) ?? null
    const file = isAbsolute(place.file) ? shown(place.file) : place.file
    return syntaxFinding(refusal, { ...place, file }, owner?.module === false ? owner : null)
  })
  const changed = shownOnly(changes, change => namesOf(change.log)).map(change =>
    changeFinding(change, shown, owners),
  )
  const refusals = [...refused, ...changed, ...guarded]
  if (refusals.length > 0) {
    refuse([...refusals, ...unreported(logs, refusals).map(log => logFinding(log, shown))])
  }
  const missing = missingFromHost(names, whereIs, owners).map(each => ({
    ...each,
    file: shown(each.file),
  }))
  const warnings = [...logs.map(log => logFinding(log, shown)), ...missing]
  const inputs = Object.fromEntries(
    [...owners].map(([path, owner]) => [shown(path), owned(owner)] as const),
  )
  return { code, inputs, findings: warnings, map, owners }
}

// Every file the bundle read, or as far as it got when it was refused, by full path, with the
// package.json of each package that's outside node_modules, as one linked from a workspace is. What
// that declares decides what the package may import, and it's the author's own to change, where an
// installed package only changes with an install.
function filesRead(
  record: InputRecord | null,
  owners: ReadonlyMap<string, Owner>,
): readonly string[] {
  const files = (record?.modules ?? []).map(({ id }) => id.split('?')[0] ?? id).filter(isAbsolute)
  const linked = [...owners.values()].flatMap(({ module, dir }) =>
    module || dir.split(sep).includes('node_modules') ? [] : [join(dir, 'package.json')],
  )
  return [...new Set([...files, ...linked])]
}

// The framework's name and version, from its package.json, which is two folders up from src/build
// and from the built lib/build alike.
const framework: { readonly name: string; readonly version: string } = JSON.parse(
  readFileSync(new URL('../../package.json', import.meta.url), 'utf8'),
)

// module.js with a first line that names the framework it was built with. The framework is in every
// module.js, so a fault in one version is in every module built with it, and this is how to tell
// which those are. It says nothing else, so the same code still builds to the same bytes. The map
// gets a line with nothing in it to match.
function stamped(code: string, map: SourceMap | null): { code: string; map: SourceMap | null } {
  return {
    code: `/*! ${framework.name} ${framework.version} */\n${code}`,
    map: map === null ? null : { ...map, mappings: `;${map.mappings}` },
  }
}

// A warning for each thing a dependency uses that the module host hasn't got, at the first place it
// does. A package that asks typeof about one before it uses it knows it may not be there, so it's
// left alone, but only for that name and only in that package. The module's own code is the type
// check's to judge, as none of these are in a module's types.
function missingFromHost(
  { used, tested }: { readonly used: readonly HostName[]; readonly tested: readonly HostName[] },
  whereIs: (offset: number) => Place,
  owners: ReadonlyMap<string, Owner>,
): (Finding & { readonly file: string })[] {
  const placed = ({ name, offset }: HostName) => {
    const place = whereIs(offset)
    const owner = owners.get(place.file)
    if (owner === undefined || owner.module) return []
    const { name: dependency, version } = owner
    return [{ name, place, dependency, version, key: JSON.stringify([dependency, version, name]) }]
  }
  const seen = new Set(tested.flatMap(placed).map(each => each.key))
  return used.flatMap(placed).flatMap(({ name, place, dependency, version, key }) => {
    if (seen.has(key)) return []
    seen.add(key)
    const who = version === null ? dependency : `${dependency} ${version}`
    return [
      {
        code: syntaxCodes.host,
        level: 'warn',
        ...place,
        message: say(syntaxCodes.host, 'host', { who, name }),
        name,
        package: dependency,
        version,
      },
    ]
  })
}

// Rolldown's warnings less the ones a refusal already says in its own words: an import the input
// rule refuses as outside the module's dependencies is one Rolldown couldn't resolve, and it warns
// that it couldn't (UNRESOLVED_IMPORT, with the importer's path from wherever the build ran) and
// that it guessed a global for it (MISSING_GLOBAL_NAME), which only repeat the refusal.
function unreported(logs: readonly BundlerLog[], refusals: readonly Finding[]): BundlerLog[] {
  const refused = new Set(
    refusals.filter(each => each.code === inputCodes.outside).map(each => each.input),
  )
  return logs.filter(log => {
    if (log.code === 'UNRESOLVED_IMPORT') return !refused.has(log.exporter)
    if (log.code === 'MISSING_GLOBAL_NAME') return !refused.has(log.id)
    return true
  })
}

// The files a log is about: where it is, the module it's about and, for an import, the module the
// import names, or for a log with none of those, such as the resolver's error about a package.json,
// every file its message names by its full path.
function namesOf(log: BundlerLog): readonly (string | undefined)[] {
  const named = [log.loc?.file, log.id, log.exporter]
  return named.some(each => each !== undefined) ? named : pathsIn(log.message)
}

// Each file a message names by its full path: from a / that starts a word to the end of the line or
// a quote, cut back a space at a time until it names a file, as a path can have spaces in it.
function pathsIn(message: string): string[] {
  const paths: string[] = []
  for (const [text] of message.matchAll(/(?<![^\s"'`(])\/[^\n"'`]*/g)) {
    for (let words = text; words !== ''; ) {
      const path = words.replace(/[\s.,:;)]+$/, '')
      if (existsSync(path)) {
        paths.push(path)
        break
      }
      const space = words.lastIndexOf(' ')
      words = space <= 0 ? '' : words.slice(0, space)
    }
  }
  return paths
}

const nothingRead: InputRecord = {
  modules: [],
  builtins: [],
  standIns: [],
  stylesheets: [],
  workers: [],
  assetUrls: [],
}

const owned = (owner: Owner): OwnedBy | null =>
  owner.module ? null : { package: owner.name, version: owner.version }

// A path from the module's folder with / between folders, as the compiler gives paths.
function fromModule(root: string, path: string): string {
  return relative(root, path).split(sep).join('/')
}

// One of the bundler's logs as a finding: Rolldown's code and fields as they came, its place from
// the module's folder, with the column counted from 1 as the formatter counts it.
function logFinding(log: BundlerLog, shown: (path: string) => string): Finding {
  const { message, code, loc, id, ...rest } = log
  const file = loc?.file ?? id
  return {
    ...rest,
    ...(code === undefined ? {} : { code }),
    ...(file === undefined || !isAbsolute(file) ? {} : { file: shown(file) }),
    ...(loc === undefined ? {} : { line: loc.line, column: loc.column + 1 }),
    ...(id === undefined ? {} : { id }),
    message,
  }
}

// A change the bundler made that a classic script would run differently: the guard's own refusal
// for a form it names, where Rolldown says it is, with the package whose file it is, or for
// another of Rolldown's unsupported features, Rolldown's own warning, refused as it came.
function changeFinding(
  change: SemanticChange,
  shown: (path: string) => string,
  owners: ReadonlyMap<string, Owner>,
): Finding {
  const { file, line, column, code } = logFinding(change.log, shown)
  if (change.form === null) return { ...logFinding(change.log, shown), level: 'error' }
  const form = forms[change.form]
  const owner = owners.get(change.log.loc?.file ?? change.log.id ?? '')
  return {
    code: syntaxCodes.form,
    ...(file === undefined ? {} : { file, line, column }),
    message: cantRun(form),
    form,
    changedBy: code,
    ...(owner === undefined || owner.module ? {} : { package: owner.name, version: owner.version }),
  }
}

/** Which module to build, and how. Everything but `root` can be left out. */
export interface BuildModuleOptions extends BundleOptions {
  /** The manifest, bifrost-module.json when it's left out. */
  manifest?: string
  /**
   * The sample data, sample-data.json when the module has one. A file named here has to be there.
   */
  sampleData?: string
  /** The folder the build writes, dist when it's left out. */
  out?: string
  /** The tsconfig the type check reads, tsconfig.json when it's left out. */
  tsconfig?: string
  /** Builds all the same when there are files the type check can't look at (BF-CAP-004). */
  allowUnchecked?: boolean
}

/** What a build made. */
export interface Built {
  /** The folder it wrote, as a full path. */
  out: string
  /** The SHA-256 of module.js in lower-case hex, as the built manifest gives it. */
  codeSha256: string
  /** The size of module.js. */
  bytes: number
  /** `partial` when it let through files the type check couldn't look at. */
  validation: Validation
  /** What the type check found that didn't stop it, such as warnings and unchecked files. */
  diagnostics: readonly ModuleDiagnostic[]
  /** What the bundler said that didn't stop it. */
  findings: readonly Finding[]
}

// What buildModuleWithInputs gives the workspace's tests, the dev command and the release command
// on top: every file the bundle read, by its path from the module's folder, with the package that
// owns it, or null for the module's own, the names the publication changed, none when the folder
// already held the build, how long each part took, and the bytes it published, which stay this
// build's whatever another build puts in the folder afterwards.
export interface BuiltWithInputs extends Built {
  inputs: Readonly<Record<string, OwnedBy | null>>
  changed: readonly string[]
  timings: BuildTimings
  published: PublicationFiles
}

// How long a build's parts took, in milliseconds to a tenth: the type check and the bundle step
// (Vite, the input rule and the guard), which overlap when the check runs in the dev command's
// worker, the publication, and the whole build from the start of its reads.
export interface BuildTimings {
  readonly check: number
  readonly bundle: number
  readonly publish: number
  readonly total: number
}

// What a long-lived caller, the dev command, changes about a build, and nothing else.
export interface BuildSession {
  // The type check run somewhere else, the dev command's worker, which frees this thread, so the
  // bundle step runs beside it. What it finds is judged here all the same.
  readonly diagnose?: Diagnose
  // The out folder's lock, which the session holds for its whole life.
  readonly lock?: HeldLock
  // Whether the build is still the one wanted, asked before it bundles and again before it
  // publishes. Once it isn't, the build throws an OutdatedBuild and publishes nothing.
  readonly current?: () => boolean
  // Told every file the bundle step read, by full path, as soon as it has read them all and before
  // anything refuses it, so the dev command can watch what a refused build read as well.
  readonly bundled?: (files: readonly string[]) => void
}

// A build a newer edit made outdated before it published, which says nothing, as the newer one's
// build is what counts.
export class OutdatedBuild extends Error {
  constructor() {
    super('')
    this.name = 'OutdatedBuild'
  }
}

// The one real build, which buildModule wraps (see the top of this file for its order), so a build
// that's refused leaves the last one as it was, and the out folder ends up holding only what it
// published. A session says for itself when a save made its build outdated. Any other build looks
// at the files it read once it has read them all, and starts again when one was saved meanwhile,
// up to three times.
export async function buildModuleWithInputs(
  options: BuildModuleOptions,
  session: BuildSession = {},
): Promise<BuiltWithInputs> {
  const started = performance.now()
  const settled = session.current === undefined ? new Settled() : null
  let ready = await prepare(options, session)
  for (let tries = 1; settled !== null; tries += 1) {
    const saved = settled.savedSince(ready.since, ready.files)
    if (saved === null) break
    if (tries === 3) {
      const file = fromModule(realpathSync.native(ready.root), saved)
      const message = say(inputCodes.changing, 'changing', { file })
      const remedies = [remedy(inputCodes.changing, 'settle', {})]
      throw new BuildError(buildFailed(ready.folder), [
        { code: inputCodes.changing, file, message, remedies },
      ])
    }
    ready = await prepare(options, session)
  }
  if (session.current?.() === false) throw new OutdatedBuild()
  const lock = session.lock
  const { out, folder, publication, checked, bundled } = ready
  const published = await timed(() =>
    publish(out, publication, { folder, ...(lock ? { lock } : {}) }),
  )
  const { findings, inputs } = bundled.value
  const timings = {
    check: tenths(checked.ms),
    bundle: tenths(bundled.ms),
    publish: tenths(published.ms),
    total: tenths(performance.now() - started),
  }
  const { changed } = published.value
  const { diagnostics, validation } = checked.value
  const { code } = publication
  const outcome = { out, codeSha256: sha256(code), bytes: code.length, validation }
  return { ...outcome, diagnostics, findings, inputs, changed, timings, published: publication }
}

// Which of the files a build read was saved since it began, from one try to the next. A package
// manager's own folders are left out, as dev leaves them. A file that's gone counts as saved, and
// one that has only kept the change an earlier try started again for doesn't count twice, so a
// disk with coarse times or a clock ahead of this Mac's can't hold a build back.
class Settled {
  readonly #seen = new Map<string, string>()

  savedSince(since: number, files: readonly string[]): string | null {
    let saved: string | null = null
    for (const file of files) {
      if (file.split(sep).includes('node_modules')) continue
      const found = statSync(file, { bigint: true, throwIfNoEntry: false })
      const now = found === undefined ? 'gone' : `${found.ino} ${found.size} ${found.ctimeNs}`
      const before = this.#seen.get(file)
      this.#seen.set(file, now)
      if (now === before || (found !== undefined && !changedSince(found.ctimeNs, since))) continue
      saved ??= file
    }
    return saved
  }
}

// One try at a build, up to the bytes to publish, with every file it read and when it began. A
// refusal from the check comes ahead of one from the bundle step, whichever finished first.
async function prepare(options: BuildModuleOptions, session: BuildSession) {
  const since = Date.now()
  const root = resolve(options.root)
  const { entry, manifest: manifestName, tsconfig } = buildFiles(options)
  const out = buildOutFolder(options)

  const manifest = readManifest(root, manifestName)
  const sample = readSampleData(root, options.sampleData)
  const module = { root, manifest: manifestName, entry, tsconfig }
  const folder = relative(root, out).split(sep).join('/')
  const allowUnchecked = options.allowUnchecked === true
  const heading = buildFailed(folder)
  const stillWanted = () => {
    if (session.current?.() === false) throw new OutdatedBuild()
  }
  const checking = timed(() => checkModule(module, { folder, allowUnchecked }, session.diagnose))
  const files: string[] = []
  const read = (all: readonly string[]) => {
    files.push(...all)
    session.bundled?.(all)
  }
  const step = { root, entry, out, heading, read }
  const bundle = () => timed(() => bundleChecked(step))
  // A build's own check holds this thread while it runs, so its bundle waits for it.
  let bundling = session.diagnose === undefined ? null : bundle()
  bundling?.catch(() => {})
  let checked: Awaited<typeof checking>
  let bundled: Timed<CheckedBundle>
  try {
    checked = await checking
    stillWanted()
    bundling ??= bundle()
    bundled = await bundling
  } catch (error) {
    // Nothing the build started outlives it.
    await bundling?.catch(() => {})
    throw error
  }
  files.push(...checked.value.files)
  // Nothing above reads the sample data, and one that's new since is as much a save.
  const sampleFile = resolve(root, options.sampleData ?? buildDefaults.sampleData)
  if (sample !== null || existsSync(sampleFile)) files.push(sampleFile)
  const code = Buffer.from(bundled.value.code, 'utf8')
  if (code.length > moduleLimits.codeBytes) {
    const message = sizeAgainstLimit(code.length)
    const limit = {
      code: limitCodes.codeBytes,
      message,
      bytes: code.length,
      limit: moduleLimits.codeBytes,
    }
    throw new BuildError(heading, [limit, ...bundled.value.findings])
  }
  const codeSha256 = sha256(code)

  const built = Buffer.from(`${JSON.stringify({ ...manifest, codeSha256 }, null, 2)}\n`)
  const publication: PublicationFiles = { code, manifest: built, sample }
  return { root, out, folder, publication, checked, bundled, files, since }
}

// What bifrost-module analyze reports: module.js's real size, which is exact, the most Bifrost
// takes, and an estimate of how many of its bytes each package accounts for (sizes.ts), the
// module's own code as one of them, with the bytes the source map gives no package apart. The
// estimates add up to the real size. Packages come largest first, then by name and version, so the
// same bundle always reads the same, and one the map credits with nothing is left out.
export interface Analysis {
  readonly bytes: number
  readonly limit: number
  readonly packages: readonly PackageBytes[]
  readonly unattributed: { readonly estimatedBytes: number }
  // What the bundler said that didn't stop it, as build shows it.
  readonly findings: readonly Finding[]
}

export interface PackageBytes {
  // The package's name, the module's own from its package.json, or its folder's name when it has
  // none.
  readonly package: string
  readonly version: string | null
  // True for the module's own code.
  readonly module: boolean
  readonly estimatedBytes: number
}

// The build's own bundle step, with the input rule's out folder as build has it, and nothing else:
// no type check, so a module with a type error can still be measured, and no publication, so it
// writes nothing. A refused bundle throws as build's does, though with no heading, as analyze
// leaves every folder as it was anyway.
export async function analyzeModule(options: BuildModuleOptions): Promise<Analysis> {
  const root = realpathSync.native(resolve(options.root))
  const { entry } = buildFiles(options)
  const out = buildOutFolder(options)
  const { code, map, owners, findings } = await bundleChecked({ root, entry, out, heading: '' })
  const { sources, unmapped } = bytesBySource(code, map)
  const rows = new Map<string, PackageBytes>()
  let unattributed = unmapped
  for (const [index, estimatedBytes] of sources.entries()) {
    const owner = owners.get(map?.sources[index] ?? '')
    if (owner === undefined) {
      unattributed += estimatedBytes
      continue
    }
    const name = owner.module && owner.name === '' ? basename(root) : owner.name
    const key = JSON.stringify([owner.module, name, owner.version])
    const row = rows.get(key)
    const sum = (row?.estimatedBytes ?? 0) + estimatedBytes
    const { module, version } = owner
    rows.set(key, { package: name, version, module, estimatedBytes: sum })
  }
  const packages = [...rows.values()].filter(row => row.estimatedBytes > 0).sort(byEstimate)
  return {
    bytes: Buffer.byteLength(code, 'utf8'),
    limit: moduleLimits.codeBytes,
    packages,
    unattributed: { estimatedBytes: unattributed },
    findings,
  }
}

function byEstimate(one: PackageBytes, other: PackageBytes): number {
  return (
    other.estimatedBytes - one.estimatedBytes ||
    byCodePoint(one.package, other.package) ||
    byCodePoint(one.version ?? '', other.version ?? '') ||
    Number(one.module) - Number(other.module)
  )
}

interface Timed<T> {
  readonly value: T
  readonly ms: number
}

const tenths = (ms: number) => Math.round(ms * 10) / 10

async function timed<T>(work: () => Promise<T>): Promise<Timed<T>> {
  const started = performance.now()
  const value = await work()
  return { value, ms: performance.now() - started }
}

// The files a build with these options reads and the folder it writes, from the module's folder.
// The sample data is optional unless the options name it, but this is its name either way.
export interface BuildFiles {
  readonly entry: string
  readonly manifest: string
  readonly sampleData: string
  readonly tsconfig: string
  readonly out: string
}

export function buildFiles(options: BuildModuleOptions): BuildFiles {
  return {
    entry: options.entry ?? buildDefaults.entry,
    manifest: options.manifest ?? buildDefaults.manifest,
    sampleData: options.sampleData ?? buildDefaults.sampleData,
    tsconfig: options.tsconfig ?? buildDefaults.tsconfig,
    out: options.out ?? buildDefaults.out,
  }
}

// The folder a build with these options writes, by its full path, refused as the build refuses it.
export function buildOutFolder(options: BuildModuleOptions): string {
  const { entry, manifest, sampleData, out } = buildFiles(options)
  return outFolder(resolve(options.root), out, [entry, manifest, sampleData])
}

// The build leaves only what it published in its out folder, so it has to be a folder of its own
// at the top of the module: not the module itself or anywhere outside it, not a folder the
// module's own files are in, and not one that holds something else, such as src, test,
// node_modules or a dot folder.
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

// What's at the path, or null when there's nothing, with a link as a link unless follow says to
// look through it.
function lookAt(path: string, follow = false) {
  try {
    return follow ? statSync(path) : lstatSync(path)
  } catch {
    return null
  }
}
