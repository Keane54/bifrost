#!/usr/bin/env node
// The bifrost-module command, run in a module's folder. build type checks the module and writes
// dist, the folder Bifrost Dev loads, and release <tag> builds it and attaches it to the GitHub
// release for that tag, which the module's release workflow runs on a pushed tag. Both take
// --allow-unchecked, which lets a build go ahead with files the type check can't look at, only
// partially validated, and build takes --json, which puts the outcome on stdout as the
// formatter's versioned JSON and nothing else. What the check found goes to stderr as the
// formatter renders it, so stdout keeps the one line it always had, or the JSON.
//
// dev builds the module as build does, then again after every edit until it's stopped with Ctrl-C,
// so Bifrost Dev reloads it each time. It takes --allow-unchecked and --json, and with --json each
// build's outcome goes to stdout as one line of the formatter's JSON as the build finishes. Without
// it, what each build found goes to stderr as build shows it, and a build that went ahead says
// nothing else until the words for it are approved.
//
// test runs the module's tests with Vitest's own command, `vitest run`, and the config the SDK
// ships, so the module needs no config file of its own. What comes after test goes on to Vitest,
// such as a file name to run or --watch, apart from what would swap the SDK's config or folder for
// another (--config, --configLoader, --root, --dir and --project, in every form Vitest reads them,
// -r and --r among them) and --json, which are a usage it doesn't take. It exits with Vitest's own
// status. Only test loads Vitest, in a process of its own, so no other command ever does.
//
// analyze bundles the module as build does, without the type check, and writes nothing. It shows
// module.js's real size against Bifrost's limit, then an estimate of how many of those bytes each
// package accounts for, from the bundle's hidden source map, with the bytes the map gives no
// package on a line of their own. --json gives the same as data, each estimate as estimatedBytes.
//
// fix --require <capability>@<revision> asks Eir to raise the module's minimum of a capability.
// With --dry-run it previews the change and writes nothing; with --apply it makes it, and with
// --plan <planId> as well only if the plan a dry run gave is still the one the module gives. The
// change goes to stdout as a diff and the preview's, or the fresh check's, diagnostics to stderr,
// and --json gives the same as the formatter's JSON, with the planId.
//
// The exit codes: 0 when it built, released, analysed, planned, applied or found nothing to change,
// or when Ctrl-C stopped dev, 1 when it refused, as for a build the type check stopped, a manifest
// Bifrost wouldn't take or a fix whose plan is stale, 2 for a usage it doesn't take, with the usage
// on stderr, and 3 when something went wrong in the tools themselves rather than in the module,
// such as TypeScript or Vitest missing or a bug, apart from test, whose status is Vitest's once
// Vitest is running. With --json anywhere in the args, stdout holds one JSON document whatever
// happens, a usage it doesn't take included, apart from dev, which gives a line of it for each
// build.
// Each command loads its own code only when it runs, so only building and analyze load the bundler,
// and only test loads Vitest.
import { realpathSync } from 'node:fs'
import { relative } from 'node:path'

const usage = 'Usage: bifrost-module build, or bifrost-module release <tag>'

const exitCodes = Object.freeze({ done: 0, refused: 1, usage: 2, internal: 3 })

type Format = typeof import('./format.ts')
type Finding = import('./format.ts').Finding
type ModuleDiagnostic = NonNullable<import('./format.ts').Report['diagnostics']>[number]

type Command =
  | {
      readonly name: 'build' | 'release' | 'dev'
      readonly tag: string
      readonly json: boolean
      readonly allowUnchecked: boolean
    }
  | { readonly name: 'test'; readonly json: false; readonly args: readonly string[] }
  | { readonly name: 'analyze'; readonly json: boolean }
  | {
      readonly name: 'fix'
      readonly json: boolean
      readonly capability: string
      readonly revision: number
      readonly apply: boolean
      readonly plan: string | undefined
    }

// The command the args ask for, or undefined for a usage it doesn't take: build or dev with --json
// and --allow-unchecked, each once at most, release with one tag and --allow-unchecked, analyze
// with --json at most once, test, or fix.
function parse(args: readonly string[]): Command | undefined {
  const [name, ...rest] = args
  if (name === 'fix') return parseFix(rest)
  if (name === 'test') return parseTest(rest)
  if (name === 'analyze') {
    if (rest.length === 0 || (rest.length === 1 && rest[0] === '--json')) {
      return { name, json: rest.length === 1 }
    }
    return undefined
  }
  const flags = rest.filter(arg => arg.startsWith('--'))
  const given = rest.filter(arg => !arg.startsWith('--'))
  const building = name === 'build' || name === 'dev'
  const known = building ? ['--json', '--allow-unchecked'] : ['--allow-unchecked']
  if (new Set(flags).size !== flags.length || flags.some(flag => !known.includes(flag))) return
  const json = flags.includes('--json')
  const allowUnchecked = flags.includes('--allow-unchecked')
  if ((name === 'build' || name === 'dev') && given.length === 0) {
    return { name, tag: '', json, allowUnchecked }
  }
  const [tag] = given
  if (name === 'release' && tag !== undefined && given.length === 1) {
    return { name, tag, json, allowUnchecked }
  }
  return undefined
}

// test with whatever Vitest takes after it, apart from the options that would swap the SDK's
// config or the module's folder for another, and --json, which the command keeps for its own JSON.
// Vitest's parser reads each of those by its long name and by its one-letter alias with one dash or
// two (-r and --r for --root, -c and --c for --config, -p and --p for --project), with no- in
// front, a value after = or a field after a dot, and a one-letter alias in a cluster (-wr), so
// every one of those is refused, and so is any shorter start of a long name (--roo), in case a
// later parser takes unique prefixes. What comes after a -- is Vitest's alone.
const keptFromVitest = ['config', 'configLoader', 'config-loader', 'root', 'dir', 'project', 'json']

function parseTest(args: readonly string[]): Command | undefined {
  const end = args.indexOf('--')
  const options = end === -1 ? args : args.slice(0, end)
  const swaps = (arg: string) => {
    if (!arg.startsWith('--')) return /^-[A-Za-z]*[crp]/.test(arg)
    const name = arg.slice(2).replace(/^no-/, '').split(/[=.]/)[0] ?? ''
    return name !== '' && keptFromVitest.some(each => each.startsWith(name))
  }
  return options.some(swaps) ? undefined : { name: 'test', json: false, args }
}

// fix with --require <capability>@<revision> and one of --dry-run or --apply, --plan <planId> only
// with --apply, and --json, each once at most.
function parseFix(args: readonly string[]): Command | undefined {
  const values = new Map<string, string>()
  const flags = new Set<string>()
  for (let index = 0; index < args.length; index += 1) {
    const arg = args[index] ?? ''
    if (arg === '--require' || arg === '--plan') {
      const value = args[index + 1]
      if (value === undefined || values.has(arg)) return undefined
      values.set(arg, value)
      index += 1
    } else if (['--dry-run', '--apply', '--json'].includes(arg) && !flags.has(arg)) {
      flags.add(arg)
    } else {
      return undefined
    }
  }
  const required = /^([^@]+)@([0-9]+)$/.exec(values.get('--require') ?? '')
  const plan = values.get('--plan')
  const apply = flags.has('--apply')
  if (required === null || apply === flags.has('--dry-run')) return undefined
  if (plan !== undefined && (!apply || !/^[0-9a-f]{64}$/.test(plan))) return undefined
  const [, capability = '', revision = ''] = required
  return {
    name: 'fix',
    json: flags.has('--json'),
    capability,
    revision: Number(revision),
    apply,
    plan,
  }
}

// The refusals a module can earn, by the name of the error that carries one. Anything else is the
// tools' own failure, and so is a ModuleCompilerError the compiler marks as the toolchain's.
const refusals = new Set([
  'BuildError',
  'CheckError',
  'ManifestError',
  'SampleDataError',
  'ModuleCompilerError',
  'ReleaseError',
  'PublishError',
])

// The formatter, and each capability's title from the SDK's catalogue, so BF-CAP-001 says Slack.
async function formatter(): Promise<{ format: Format; capabilities: Capability[] }> {
  const format = await import('./format.ts')
  const { catalogue } = await import('./client/generated/catalogue.ts')
  const capabilities = Object.entries(catalogue.capabilities).map(([name, { title }]) => ({
    name,
    title,
  }))
  return { format, capabilities }
}

interface Capability {
  readonly name: string
  readonly title: string
}

// What the check and the bundler found, to stderr, as an author reads it.
async function show(
  diagnostics: readonly ModuleDiagnostic[],
  findings: readonly Finding[] = [],
): Promise<void> {
  if (diagnostics.length === 0 && findings.length === 0) return
  const { format, capabilities } = await formatter()
  console.error(format.formatText({ diagnostics, findings }, { capabilities }))
}

async function main(command: Command): Promise<number> {
  const root = process.cwd()
  if (command.name === 'fix') return fix(command, root)
  if (command.name === 'dev') return dev(command, root)
  if (command.name === 'analyze') return analyze(command, root)
  if (command.name === 'test') {
    const { runTests } = await import('./testing/run-tests.ts')
    return runTests(root, command.args)
  }
  if (command.name === 'build') {
    const { buildModule } = await import('./build/index.ts')
    const built = await buildModule({ root, allowUnchecked: command.allowUnchecked })
    const folder = relative(root, built.out)
    const { bytes, codeSha256, validation, diagnostics, findings } = built
    if (command.json) {
      const { format, capabilities } = await formatter()
      const fields = { outcome: 'built', out: folder, bytes, codeSha256, validation }
      const options = { capabilities, allowUnchecked: command.allowUnchecked }
      console.log(format.formatJSON({ diagnostics, findings }, fields, options))
      return exitCodes.done
    }
    await show(diagnostics, findings)
    console.log(`Built ${folder}: module.js is ${bytes} bytes, with codeSha256 ${codeSha256}.`)
    return exitCodes.done
  }
  const { attachRelease } = await import('./release/index.ts')
  const { allowUnchecked, tag } = command
  const released = await attachRelease(tag, { root, allowUnchecked })
  await show(released.diagnostics, released.findings)
  const files = 'bifrost-module.json and module.js'
  console.log(`Released ${tag} with ${files}, and GitHub's checksums match them.`)
  return exitCodes.done
}

// What Eir did, as the formatter reads it: the change's diff on stdout and the diagnostics that
// go with it on stderr, or JSON, with the planId and every field Eir gives. A refusal exits 1, and
// anything else 0, a fix with nothing to change included, as running it again is safe.
async function fix(command: Extract<Command, { name: 'fix' }>, root: string): Promise<number> {
  const eir = await import('./eir/index.ts')
  const request = {
    remedy: 'raise-minimum',
    capability: command.capability,
    revision: command.revision,
  } as const
  // What of Eir's checks can show, judged as a build judges its own.
  const { inView } = await import('./build/check.ts')
  const shown = (read: import('./eir/index.ts').CheckRead) => {
    const { diagnostics, refusals } = inView(root, read)
    return { diagnostics, findings: refusals }
  }
  const result = command.apply
    ? await eir.apply({ root }, request, { plan: command.plan, shown })
    : await eir.plan({ root }, request, { shown })
  const code = eir.refusedBy(result) ? exitCodes.refused : exitCodes.done
  const { format, capabilities } = await formatter()
  const { diagnostics, findings = [], changes, ...fields } = result
  const changed = Array.isArray(changes) ? (changes as Change[]) : []
  if (command.json) {
    const shown = changed.map(change => ({ file: change.file, diff: format.formatDiff(change) }))
    const report = { ...fields, ...(changes === undefined ? {} : { changes: shown }) }
    console.log(format.formatJSON({ diagnostics, findings }, report, { capabilities }))
    return code
  }
  const report = { ...fields, diagnostics, findings, changes: changed }
  const { out, err } = format.formatFix(report, { capabilities })
  if (out !== '') console.log(out)
  if (err !== '') console.error(err)
  return code
}

type Change = import('./eir/index.ts').Change

// What analyze found: the size and the estimates on stdout, with what the bundler said on stderr as
// build shows it, or with --json, the same as data, outcome analyzed. Over the limit is still an
// analysis, so it exits 0, and the JSON's bytes and limit say whether it fits.
async function analyze(command: { readonly json: boolean }, root: string): Promise<number> {
  const { analyzeModule } = await import('./build/module-build.ts')
  const { findings, ...analysis } = await analyzeModule({ root })
  const { format } = await formatter()
  if (command.json) {
    console.log(format.formatJSON({ findings }, { outcome: 'analyzed', ...analysis }))
    return exitCodes.done
  }
  await show([], findings)
  console.log(format.formatAnalysis(analysis))
  return exitCodes.done
}

// The dev session, until Ctrl-C or a TERM stops it, with each build's outcome shown as build shows
// its own: what a build that went ahead found, when it isn't what the last one showed, and a
// refusal or a failure in full, or with --json, a line of JSON for each build. A Ctrl-C or a TERM
// while it stops ends it at once.
async function dev(
  command: { readonly json: boolean; readonly allowUnchecked: boolean },
  root: string,
): Promise<number> {
  const { startDev } = await import('./dev/dev.ts')
  const { format, capabilities } = await formatter()
  const options = { capabilities, allowUnchecked: command.allowUnchecked }
  // The session works from the module folder's real path, so the out folder is named from it.
  const real = realpathSync.native(root)
  let shown = ''
  const report = (event: DevEvent) => {
    const { generation, seenAt, startedAt } = event
    const stamp = { generation, seenAt, startedAt }
    if (event.outcome === 'stopped') {
      const failure = failureOf(event.error)
      shown = ''
      if (command.json) {
        const fields = { outcome: failure.outcome, ...stamp }
        console.log(JSON.stringify(format.machineReport(failure.json, fields, options)))
        return
      }
      if (failure.message !== '') console.error(failure.message)
      const text = format.formatText(failure.text, { capabilities })
      if (text !== '') console.error(text)
      return
    }
    if (event.outcome === 'outdated') {
      if (command.json)
        console.log(JSON.stringify(format.machineReport({}, { outcome: 'outdated', ...stamp })))
      return
    }
    const { out, bytes, codeSha256, validation, diagnostics, findings, changed, timings } =
      event.built
    if (command.json) {
      const fields = {
        outcome: 'built',
        ...stamp,
        out: relative(real, out),
        bytes,
        codeSha256,
        validation,
        changed,
        timings,
      }
      const line = format.machineReport({ diagnostics, findings }, fields, options)
      console.log(JSON.stringify(line))
      return
    }
    const text = format.formatText({ diagnostics, findings }, { capabilities })
    if (text !== shown && text !== '') console.error(text)
    shown = text
  }
  const session = await startDev({ root, allowUnchecked: command.allowUnchecked, report })
  await new Promise<void>(resolve => {
    // The first signal stops the session and the second ends the process as it would any other, so
    // a Ctrl-C after a TERM, or a second Ctrl-C, doesn't wait for a build. It keeps listening until
    // the second, as two can be waiting by the time a busy session looks, and one that had stopped
    // listening after the first would never see the other.
    let stopping = false
    const onSignal = (signal: NodeJS.Signals) => {
      if (!stopping) {
        stopping = true
        resolve()
        return
      }
      process.off('SIGINT', onSignal)
      process.off('SIGTERM', onSignal)
      process.kill(process.pid, signal)
    }
    process.on('SIGINT', onSignal)
    process.on('SIGTERM', onSignal)
  })
  await session.close()
  return exitCodes.done
}

type DevEvent = import('./dev/dev.ts').DevEvent

// What a refusal or a failure comes to, as the formatter reads it: the module's refusal or the
// tools' own failure, its message, what to show under the message, and what goes into the JSON,
// where a refusal is a finding, or a refused bundle's findings each one.
function failureOf(error: unknown) {
  const name = error instanceof Error ? error.name : ''
  const toolchain = error instanceof Error && 'toolchain' in error && error.toolchain === true
  const refused = refusals.has(name) && !toolchain
  const checked = name === 'CheckError'
  const diagnostics = checked ? (error as { diagnostics: ModuleDiagnostic[] }).diagnostics : []
  const found = findingsOf(error)
  const findings = checked || found.length > 0 ? found : [finding(error)]
  return {
    refused,
    outcome: refused ? 'refused' : 'failed',
    message: error instanceof Error ? error.message : String(error),
    text: { diagnostics, findings: found },
    json: { diagnostics, findings },
  }
}

// What a failed command says and exits with. A refusal prints its text, and for a build the type
// check stopped or a bundle the build refused, what it found. In JSON the same go on stdout, a
// refusal as a finding, or the findings of a refused bundle each as one.
async function failed(error: unknown, command: Command): Promise<number> {
  const failure = failureOf(error)
  const code = failure.refused ? exitCodes.refused : exitCodes.internal
  if (command.json) {
    const { format, capabilities } = await formatter()
    const allowUnchecked = 'allowUnchecked' in command && command.allowUnchecked
    const options = { capabilities, allowUnchecked }
    console.log(format.formatJSON(failure.json, { outcome: failure.outcome }, options))
    return code
  }
  // A refused bundle with no heading has its findings to show and nothing of its own to say.
  if (failure.message !== '') console.error(failure.message)
  await show(failure.text.diagnostics, failure.text.findings)
  return code
}

// A refusal as a finding, with the file it's about, the refusal's name, and a publication's code
// and details, where it has them.
function finding(error: unknown): Finding {
  if (!(error instanceof Error)) return { message: String(error) }
  const refusal = 'refusal' in error && typeof error.refusal === 'string' ? error.refusal : null
  const code = 'code' in error && typeof error.code === 'string' ? error.code : null
  const details = 'details' in error && isRecord(error.details) ? error.details : {}
  const files: Record<string, string> = {
    ManifestError: 'bifrost-module.json',
    SampleDataError: 'sample-data.json',
  }
  const file = files[error.name]
  return {
    ...details,
    ...(code === null || error.name !== 'PublishError' ? {} : { code }),
    ...(file === undefined ? {} : { file }),
    message: error.message,
    ...(refusal === null ? {} : { refusal }),
  }
}

// The findings a refused bundle carries, each a finding with a code, or a check that read a file
// outside the module's view, or none for any other error.
function findingsOf(error: unknown): readonly Finding[] {
  const carries = error instanceof Error && ['BuildError', 'CheckError'].includes(error.name)
  if (!carries || !('findings' in error)) return []
  return Array.isArray(error.findings) ? (error.findings as Finding[]) : []
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

const args = process.argv.slice(2)
const command = parse(args)
if (command === undefined) {
  console.error(usage)
  if (args.includes('--json')) {
    try {
      const { format } = await formatter()
      console.log(format.formatJSON({ findings: [{ message: usage }] }, { outcome: 'usage' }))
    } catch (error) {
      console.error(error instanceof Error ? error.message : String(error))
    }
  }
  process.exitCode = exitCodes.usage
} else {
  try {
    process.exitCode = await main(command)
  } catch (error) {
    try {
      process.exitCode = await failed(error, command)
    } catch (reporting) {
      console.error(reporting instanceof Error ? reporting.message : String(reporting))
      process.exitCode = exitCodes.internal
    }
  }
}
