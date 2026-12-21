// Eir, the module's remedies for what ModuleCompiler finds. Asked for one, such as raising the
// module's minimum of a capability, it works the change out from a fresh check, previews it
// through the compiler's simulate, says what it means for older hosts, and writes only when it's
// told to, and then only if nothing it rests on has changed: a plan's id is a digest of what the
// check and the preview read, the remedy, the change and the tools, worked out again on apply, so
// a stale plan is refused before anything's written and nothing has to be kept between runs. The
// preview's own inputs count as well as the check's, as new settings can bring in a config the
// module's check never read, and the plan rests on what the preview found there. A write is
// compare-and-swap, the module is checked again afterwards, and a second apply finds nothing left
// to do. Eir only produces data, which the formatter renders and the bifrost-module command prints.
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
import { frameworkCatalogue, frameworkSdk, ModuleCompiler } from '../build/compiler/index.ts'
import { readManifest } from '../build/manifest.ts'
import type { Read } from './files.ts'
import { compareAndSwap, encode, sha256 } from './files.ts'
import type { Hint } from './hints.ts'
import { hintsFor } from './hints.ts'
import { Changed, Look } from './look.ts'
import { moduleConfig } from './module-config.ts'
import { canonical, planIdOf, toolchainOf } from './plan-id.ts'
import { raiseMinimum } from './raise-minimum.ts'

export type { Hint } from './hints.ts'

// What an author asks Eir for: the module's minimum of a capability raised to a revision, as
// bifrost-module fix --require slack@3 asks, or its tsconfig moved onto the SDK's module config.
export type Request =
  | { readonly remedy: 'raise-minimum'; readonly capability: string; readonly revision: number }
  | { readonly remedy: 'extend-module-config' }

// Why Eir didn't make a change it was asked for: the plan it was given isn't the one the module
// gives now; a file changed after Eir read it, so the write would have lost an edit; the preview
// shows this SDK can't meet the change, or still has what the change was for; or the change would
// be to a file outside the module.
export type Refusal = 'stale-plan' | 'changed' | 'unsupported' | 'unresolved' | 'outside-module'

// A file a plan changes, with its text before and after.
export interface Change {
  readonly file: string
  readonly before: string
  readonly after: string
}

// What Eir did, as data, with what each remedy adds beside it, such as the releases a raised
// minimum leaves behind. diagnostics are the preview's for a plan, the fresh check's after an
// apply, and the module's as it is otherwise.
export type Result = (
  | { readonly outcome: 'planned'; readonly planId: string; readonly changes: readonly Change[] }
  | {
      readonly outcome: 'applied'
      readonly planId: string
      readonly changes: readonly Change[]
      // Whether the check after the write found what the preview did.
      readonly previewed: boolean
    }
  | { readonly outcome: 'unchanged' }
  | { readonly outcome: 'refused'; readonly refusal: Refusal }
) & {
  readonly request: Request
  readonly diagnostics: readonly ModuleDiagnostic[]
  readonly hints: readonly Hint[]
  readonly [detail: string]: unknown
}

// A change a remedy would make: what the compiler previews, and the text each file would have.
export interface Edit {
  readonly file: string
  readonly read: Read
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
  propose(look: Look, request: R): Promise<Proposal>
  refusal(preview: Diagnostics, request: R): Refusal | undefined
}

export interface Options {
  // The catalogue and SDK the module is judged against, the framework's own unless they're given.
  readonly catalogue?: Catalogue
  readonly sdk?: SdkBinding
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
    let shared: { readonly request: Request; readonly hints: readonly Hint[] }
    let proposal: Proposal
    try {
      shared = { request, hints: hintsFor(look.checked, look.manifest().manifest) }
      proposal = await propose(look, request)
    } catch (error) {
      if (!(error instanceof Changed)) throw error
      const nothing = { request, hints: [] }
      return refused(nothing, 'changed', look.checked.diagnostics, { file: error.file })
    }
    if (proposal.kind === 'unchanged') {
      return {
        outcome: 'unchanged',
        ...shared,
        ...proposal.details,
        diagnostics: look.checked.diagnostics,
      }
    }
    if (proposal.kind === 'refused') {
      return refused(shared, proposal.refusal, look.checked.diagnostics, proposal.details)
    }
    const preview = await compiler.simulate(module, proposal.changes, { fingerprint: true })
    const refusal = refusalOf(request, preview)
    if (refusal !== undefined)
      return refused(shared, refusal, preview.diagnostics, proposal.details)
    const changes = proposal.edits.map(({ file, read, after }) => ({
      file,
      before: read.text,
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
        before: read.sha256,
        after: sha256(encode(after, read)),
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
        diagnostics: preview.diagnostics,
      }
    }
    if (how.plan !== undefined && how.plan !== planId) {
      return refused(shared, 'stale-plan', preview.diagnostics, { plan: how.plan })
    }
    for (const { file, read, after } of proposal.edits) {
      if (!compareAndSwap(look.pathOf(file), read.sha256, encode(after, read))) {
        return refused(shared, 'changed', preview.diagnostics, { file })
      }
    }
    const checked = await compiler.check(module)
    return {
      outcome: 'applied',
      planId,
      changes,
      previewed: canonical(checked.diagnostics) === canonical(preview.diagnostics),
      ...shared,
      ...proposal.details,
      hints: hintsFor(checked, readManifest(module.root, look.manifestFile)),
      diagnostics: checked.diagnostics,
    }
  } finally {
    compiler.close()
  }
}

function propose(look: Look, request: Request): Promise<Proposal> {
  switch (request.remedy) {
    case 'raise-minimum':
      return raiseMinimum.propose(look, request)
    case 'extend-module-config':
      return moduleConfig.propose(look, request)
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
  diagnostics: readonly ModuleDiagnostic[],
  details: Readonly<Record<string, unknown>>,
): Result {
  return { outcome: 'refused', refusal, ...shared, ...details, diagnostics }
}
