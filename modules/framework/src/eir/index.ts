// Eir, the module's remedies for what ModuleCompiler finds. Asked for one, such as raising the
// module's minimum of a capability, it works the change out from a fresh check, previews it through
// the compiler's simulate, says what it means for older hosts, and writes only when it's told to,
// and then only if nothing it rests on has changed: a plan's id is a digest of what the check and
// the preview read, the remedy, the change and the tools, worked out again on apply, so a stale
// plan is refused before anything's written and nothing has to be kept between runs. The preview's
// own inputs count as well as the check's, as new settings can bring in a config the module's check
// never read, and the plan rests on what the preview found there. A write is compare-and-swap, the
// module is checked again afterwards, and a second apply finds nothing left to do. Eir only
// produces data, with a line of words for each refusal (refusal-lines.ts), which the formatter
// renders and the bifrost-module command prints.
//
// Each remedy is a small module of its own behind one interface, and only the remedies agreed for
// the framework are here: raising a minimum, the module config for a tsconfig made before it, and
// hints that change nothing. Eir reaches the compiler only through compiler/index.ts and reads
// manifests through the build's own reader, so it never loads TypeScript itself or a bundler, and
// neither the compiler nor the build imports it; module-compiler.test.ts holds both.
import type {
  Catalogue,
  Diagnostics,
  ModuleDiagnostic,
  ModuleInput,
  ProposedChanges,
  SdkBinding,
} from '../build/compiler/index.ts'
import {
  changedInput,
  frameworkCatalogue,
  frameworkSdk,
  ModuleCompiler,
} from '../build/compiler/index.ts'
import { readManifest } from '../build/manifest.ts'
import type { Read } from './files.ts'
import { encode, sha256 } from './files.ts'
import type { Hint } from './hints.ts'
import { hintsFor } from './hints.ts'
import { Changed, Look } from './look.ts'
import { moduleConfig } from './module-config.ts'
import { canonical, planIdOf, toolchainOf } from './plan-id.ts'
import { raiseMinimum } from './raise-minimum.ts'
import { writeAll } from './write-all.ts'

export type { Hint } from './hints.ts'
export { refusalLine } from './refusal-lines.ts'

// What an author asks Eir for: the module's minimum of a capability raised to a revision, as
// bifrost-module fix --require slack@3 asks, or its tsconfig moved onto the SDK's module config.
export type Request =
  | { readonly remedy: 'raise-minimum'; readonly capability: string; readonly revision: number }
  | { readonly remedy: 'extend-module-config' }

// Why Eir didn't make a change it was asked for: the plan it was given isn't the one the module
// gives now; a file changed after Eir read it, so the write would have lost an edit, or a tsconfig
// changed while the compiler read the settings, so nothing can vouch for the check; the preview
// shows this SDK can't meet the change, or still has what the change was for; the change would be
// to a file outside the module; or the check it rests on read a file outside the module and its
// declared dependencies, so what it found can't be shown, and nothing can vouch for the change.
export type Refusal =
  | 'stale-plan'
  | 'changed'
  | 'unsupported'
  | 'unresolved'
  | 'outside-module'
  | 'outside-dependencies'

// A file a plan changes, with its text before, which is empty for a new one, and after.
export interface Change {
  readonly file: string
  readonly before: string
  readonly after: string
}

// What Eir did, as data, with what each remedy adds beside it, such as the releases a raised
// minimum leaves behind. diagnostics are the preview's for a plan, the fresh check's after an
// apply, and the module's as it is otherwise, each as far as the caller's shown lets them show,
// with its findings beside them when it gives any.
export type Result = (
  | { readonly outcome: 'planned'; readonly planId: string; readonly changes: readonly Change[] }
  | {
      readonly outcome: 'applied'
      readonly planId: string
      readonly changes: readonly Change[]
      // Whether the check after the write found what the preview did.
      readonly previewed: boolean
      // false when the check after the write read a file outside the module and its declared
      // dependencies, so the change was made but what the check found can't be shown to vouch for
      // it, and left out when it could be.
      readonly verified?: false
    }
  | { readonly outcome: 'unchanged' }
  | { readonly outcome: 'refused'; readonly refusal: Refusal }
) & {
  readonly request: Request
  readonly diagnostics: readonly ModuleDiagnostic[]
  readonly findings?: readonly Finding[]
  readonly hints: readonly Hint[]
  readonly [detail: string]: unknown
}

// A change a remedy would make: what the compiler previews, and the text each file would have. read
// is undefined for a file that isn't there yet.
export interface Edit {
  readonly file: string
  readonly read: Read | undefined
  readonly after: string
}

export type Proposal =
  | { readonly kind: 'unchanged'; readonly details: Readonly<Record<string, unknown>> }
  | {
      readonly kind: 'refused'
      readonly refusal: Refusal
      readonly details: Readonly<Record<string, unknown>>
    }
  | {
      readonly kind: 'change'
      readonly changes: ProposedChanges
      readonly edits: readonly Edit[]
      readonly details: Readonly<Record<string, unknown>>
    }

// The one interface every remedy has: what it would change for a request, worked out from a fresh
// look, and whether a preview of that change refuses it.
export interface Remedy<R extends Request> {
  propose(look: Look, request: R, sdk: SdkBinding): Promise<Proposal>
  refusal(preview: Diagnostics, request: R): Refusal | undefined
}

export interface Options {
  // The catalogue and SDK the module is judged against, the framework's own unless they're given.
  readonly catalogue?: Catalogue
  readonly sdk?: SdkBinding
  // What of a check's diagnostics can show, given what the check read, as the command judges them
  // the way a build judges its own check. Every diagnostic shows when it's left out.
  readonly shown?: Shown
}

// A finding that takes the place of diagnostics that can't show, as format.ts renders it.
export interface Finding {
  readonly code?: string
  readonly message: string
  readonly [field: string]: unknown
}

// A check or a preview, with every file it read and, apart, its sources and its tsconfigs, as the
// compiler gives them.
export interface CheckRead {
  readonly diagnostics: readonly ModuleDiagnostic[]
  readonly files: readonly string[]
  readonly sourceFiles?: readonly string[]
  readonly configFiles?: readonly string[]
}

export type Shown = (read: CheckRead) => {
  readonly diagnostics: readonly ModuleDiagnostic[]
  readonly findings: readonly Finding[]
}

// Whether a result is a refusal for the command to exit 1 with: one Eir refused outright, or an
// apply whose check after the write couldn't be shown.
export function refusedBy(result: Result): boolean {
  return result.outcome === 'refused' || (result.outcome === 'applied' && result.verified === false)
}

// The plan for a request: what would change, previewed, with its id, or why nothing would.
// Nothing is written.
export function plan(
  module: ModuleInput,
  request: Request,
  options: Options = {},
): Promise<Result> {
  return run(module, request, options, { apply: false })
}

// The request carried out: a fresh plan, which has to be the one with the id given, if one is,
// written with compare-and-swap and checked again. Nothing is written when there's nothing to do.
export function apply(
  module: ModuleInput,
  request: Request,
  options: Options & { readonly plan?: string } = {},
): Promise<Result> {
  return run(module, request, options, { apply: true, plan: options.plan })
}

async function run(
  module: ModuleInput,
  request: Request,
  options: Options,
  how: { readonly apply: boolean; readonly plan?: string },
): Promise<Result> {
  const catalogue = options.catalogue ?? frameworkCatalogue
  const sdk = options.sdk ?? frameworkSdk
  const compiler = new ModuleCompiler({ catalogue, sdk })
  try {
    const look = await Look.take(compiler, catalogue, module)
    // Each check's diagnostics are judged by what that check read, a preview's by what the preview
    // read, a parent config new settings extend among it. The lists go on as they come, and a
    // check that didn't say what it read stops Eir, as nothing it found could be judged, rather
    // than pass as one that read nothing.
    const shown = (checked: Diagnostics): ShownFields => {
      const { diagnostics, files, sourceFiles, configFiles } = checked
      if (options.shown === undefined) return { diagnostics }
      if (files === undefined) throw new Error(unread)
      const read: CheckRead = {
        diagnostics,
        files,
        ...(sourceFiles === undefined ? {} : { sourceFiles }),
        ...(configFiles === undefined ? {} : { configFiles }),
      }
      const judged = options.shown(read)
      return judged.findings.length === 0 ? { diagnostics: judged.diagnostics } : judged
    }
    // A tsconfig the compiler couldn't vouch for, as it changed while the check read the settings,
    // is a file that changed under Eir, so nothing is planned or written on it.
    const unsteady = unvouched(look.checked, how)
    if (unsteady !== undefined) {
      const { refusal, details } = unsteady
      return refused({ request, hints: [] }, refusal, shown(look.checked), details)
    }
    let shared: { readonly request: Request; readonly hints: readonly Hint[] }
    let proposal: Proposal
    try {
      const { manifest } = look.manifest()
      shared = { request, hints: hintsFor(look.checked, manifest, { module, catalogue }) }
      proposal = await propose(look, request, sdk)
    } catch (error) {
      if (!(error instanceof Changed)) throw error
      const nothing = { request, hints: [] }
      const details = { file: error.file, ...planGiven(how) }
      return refused(nothing, 'changed', shown(look.checked), details)
    }
    if (proposal.kind === 'unchanged') {
      const found = shown(look.checked)
      if (found.findings !== undefined) {
        return refused(shared, 'outside-dependencies', found, proposal.details)
      }
      return { outcome: 'unchanged', ...shared, ...proposal.details, ...found }
    }
    if (proposal.kind === 'refused') {
      return refused(shared, proposal.refusal, shown(look.checked), proposal.details)
    }
    const preview = await compiler.simulate(module, proposal.changes, {
      fingerprint: true,
      files: true,
    })
    // Nothing is planned or written on a preview whose findings can't be shown.
    const previewed = shown(preview)
    if (previewed.findings !== undefined) {
      return refused(shared, 'outside-dependencies', previewed, proposal.details)
    }
    const unsettled = unvouched(preview, how)
    if (unsettled !== undefined) {
      const { refusal, details } = unsettled
      return refused(shared, refusal, previewed, { ...proposal.details, ...details })
    }
    const refusal = refusalOf(request, preview)
    if (refusal !== undefined) return refused(shared, refusal, previewed, proposal.details)
    const changes = proposal.edits.map(({ file, read, after }) => ({
      file,
      before: read?.text ?? '',
      after,
    }))
    if (preview.fingerprint === undefined) {
      throw new Error('Eir internal error: the preview has no fingerprint.')
    }
    const planId = planIdOf({
      inputs: look.checked.fingerprint.digest,
      preview: preview.fingerprint.digest,
      request,
      changes: proposal.edits.map(({ file, read, after }) => ({
        file,
        before: read?.sha256 ?? 'missing',
        after: sha256(bytesOf(after, read)),
      })),
      toolchain: toolchainOf(look.checked.fingerprint, catalogue, sdk),
    })
    if (!how.apply) {
      return {
        outcome: 'planned',
        planId,
        changes,
        ...shared,
        ...proposal.details,
        ...previewed,
      }
    }
    if (how.plan !== undefined && how.plan !== planId) {
      return refused(shared, 'stale-plan', previewed, { plan: how.plan })
    }
    const moved = writeAll(
      proposal.edits.map(({ file, read, after }) => ({
        file,
        path: look.pathOf(file),
        read,
        bytes: bytesOf(after, read),
      })),
    )
    if (moved !== undefined) {
      return refused(shared, 'changed', previewed, { file: moved.file, ...planGiven(how) })
    }
    // The change is written by now, so a check after it that can't be shown still reports the
    // change, as not verified.
    const checked = await compiler.check(module, { files: true })
    const found = shown(checked)
    return {
      outcome: 'applied',
      planId,
      changes,
      previewed: canonical(checked.diagnostics) === canonical(preview.diagnostics),
      ...(found.findings === undefined ? {} : { verified: false as const }),
      ...shared,
      ...proposal.details,
      hints: hintsFor(checked, readManifest(module.root, look.manifestFile), { module, catalogue }),
      ...found,
    }
  } finally {
    compiler.close()
  }
}

const bytesOf = (text: string, read: Read | undefined) => encode(text, read ?? { bom: false })

// The words a build's own check stops with when the compiler doesn't say what it read.
const unread = "Module compiler internal error: a check didn't say what it read."

// Why a check or a preview can't be planned on when the compiler marked one of its inputs as
// changed, a tsconfig that changed between its reading the settings and the fingerprint: as stale
// when a plan was given, as no plan's id can rest on it, and otherwise as changed, naming it.
function unvouched(
  checked: Diagnostics,
  how: { readonly plan?: string },
): { readonly refusal: Refusal; readonly details: Readonly<Record<string, unknown>> } | undefined {
  const file = checked.fingerprint?.inputs.find(each => each.sha256 === changedInput)?.name
  if (file === undefined) return undefined
  if (how.plan !== undefined) return { refusal: 'stale-plan', details: { plan: how.plan } }
  return { refusal: 'changed', details: { file } }
}

// The plan an apply was given, for a file that changed under it, as that plan is stale now too.
const planGiven = ({ plan }: { readonly plan?: string }) => (plan === undefined ? {} : { plan })

function propose(look: Look, request: Request, sdk: SdkBinding): Promise<Proposal> {
  switch (request.remedy) {
    case 'raise-minimum':
      return raiseMinimum.propose(look, request, sdk)
    case 'extend-module-config':
      return moduleConfig.propose(look, request, sdk)
  }
}

function refusalOf(request: Request, preview: Diagnostics): Refusal | undefined {
  switch (request.remedy) {
    case 'raise-minimum':
      return raiseMinimum.refusal(preview, request)
    case 'extend-module-config':
      return moduleConfig.refusal(preview, request)
  }
}

function refused(
  shared: { readonly request: Request; readonly hints: readonly Hint[] },
  refusal: Refusal,
  shown: ShownFields,
  details: Readonly<Record<string, unknown>>,
): Result {
  return { outcome: 'refused', refusal, ...shared, ...details, ...shown }
}

// A result's diagnostics as far as they can show, with findings only when there are any.
interface ShownFields {
  readonly diagnostics: readonly ModuleDiagnostic[]
  readonly findings?: readonly Finding[]
}
