// `bifrost-module inspect project`: what the module in this folder declares, which Bifrost it needs
// and, with --check, what of the SDK it uses, what's wrong with it and what to do next. Every fact
// is somebody else's: the minimums are the compiler's own (requirements.ts), and so is what the
// module uses, the hints are Eir's, whether something stops a build is severity.ts's to say and the
// words for it are the formatter's. All this adds is which one to start with. Without a check it
// reads the manifest and nothing else, and it says so, so nobody takes a clean manifest for a clean
// module. The check is the build's type check, without the bundle, and it writes nothing.
import type { Uses } from '../build/compiler/catalogue.ts'
import type { Provenance } from '../build/compiler/requirements.ts'
import { floorOf, provenanceOf, unmetIn } from '../build/compiler/requirements.ts'
import { buildDefaults } from '../build/files.ts'
import type { Manifest } from '../build/manifest.ts'
import type { Report } from '../format.ts'
import { firstToFix, firstWarning, formatText, referenceOf, stopping } from '../format.ts'
import { raising, titleOf } from './cards.ts'
import { moduleIn } from './context.ts'
import type { Answer } from './inspect.ts'
import { reply } from './inspect.ts'
import type { Knowledge } from './knowledge.ts'
import type { Row } from './layout.ts'
import { ascii, listed, rows, wrap } from './layout.ts'

// The answer, with what was found beside it, which the command puts in the JSON's diagnostics.
export type ProjectAnswer = Answer & { readonly report: Report }

// What a check of the module gives, with only what can show, as a build judges it, and what of the
// SDK's the module uses, as far as the check could follow it.
export type Checked = Provenance & Required<Report> & { readonly uses?: Uses | undefined }
export type Check = (root: string) => Promise<Checked>

// A hint of Eir's, as far as this reads one. Only the command reaches Eir, so it hands them over.
interface Hint {
  readonly hint: string
  readonly capability: string
  readonly file?: string
  readonly revision?: number
}
export type Hints = (facts: Provenance, manifest: Manifest) => readonly Hint[]

const manifestName = buildDefaults.manifest
const command = 'bifrost-module'

// The build's own check. It's loaded here, as it brings the compiler in with it.
export const buildCheck: Check = async root => {
  const { freshCheck, inView } = await import('../build/check.ts')
  const checked = await freshCheck({ root }, { uses: true })
  const { diagnostics, refusals } = inView(root, checked)
  const { minimums, sources, permissions, redundant } = checked
  // A check that read something outside the module's view says that and nothing else.
  const uses = refusals.length > 0 ? undefined : checked.uses
  return { minimums, sources, permissions, redundant, diagnostics, findings: refusals, uses }
}

export async function project(
  root: string,
  knowledge: Knowledge,
  { hintsFor, check }: { readonly hintsFor: Hints; readonly check?: Check | undefined },
): Promise<ProjectAnswer> {
  const module = moduleIn(root)
  if (!module.available) {
    const { missing, reason } = module
    const says = missing ? `${reason} Run this in a module's folder.` : `${manifestName}: ${reason}`
    const report = { findings: [{ file: manifestName, message: reason }] }
    const outcome = missing ? 'no-module' : 'manifest-refused'
    const text = ascii(wrap(says, ''))
    return { ...reply(outcome, 1, knowledge, { codeChecked: false }, text), report }
  }
  const { manifest } = module
  const found = check === undefined ? fromManifest(manifest, knowledge) : await check(root)
  const { diagnostics, findings, uses, ...facts } = found
  const report = { diagnostics, findings }
  const hints = hintsFor(facts, manifest)
  const next = nextFor(report, check !== undefined, knowledge)
  const { id, name, version, panels } = manifest
  const fields = {
    module: { id, name, version },
    panels: panels.map(each => each.id),
    permissions: (manifest.permissions ?? []).map(each => ({
      id: each.id,
      capability: knowledge.catalogue.permissions.find(known => known.id === each.id)?.capability,
      ...(each.optional === true ? { optional: true } : {}),
    })),
    requires: manifest.requires ?? {},
    minimums: minimumsOf(facts),
    hints,
    codeChecked: check !== undefined,
    ...(uses === undefined ? {} : { uses: { ...uses, note: `These are ${seen}.` } }),
    next: next.fields,
  }
  const text = [
    ascii(`${id} ${version}  ${name}`),
    ascii(rows([...declared(manifest, facts, hints, knowledge), ...used(uses)])),
    ...next.text.map(ascii),
  ].join('\n\n')
  const outcome = next.blocked ? 'blocked' : check === undefined ? 'manifest-read' : 'checked'
  return { ...reply(outcome, next.blocked ? 1 : 0, knowledge, fields, text), report }
}

// What the manifest says without looking at any code, a requirement this SDK can't meet among it.
function fromManifest(manifest: Manifest, { catalogue }: Knowledge): Checked {
  const facts = provenanceOf(manifest, floorOf(manifest, catalogue))
  return { ...facts, diagnostics: unmetIn(manifest, catalogue, manifestName), findings: [] }
}

function minimumsOf({ minimums, sources, permissions = {} }: Provenance) {
  return Object.fromEntries(
    Object.entries(minimums).map(([name, revision]) => {
      const permission = permissions[name]
      const by = permission === undefined ? {} : { permission }
      return [name, { revision, source: sources[name], ...by }]
    }),
  )
}

function declared(
  manifest: Manifest,
  { minimums, sources, permissions = {} }: Provenance,
  hints: readonly Hint[],
  knowledge: Knowledge,
): Row[] {
  const asked = (manifest.permissions ?? []).map(({ id, optional }) =>
    optional === true ? `${id}, optional` : id,
  )
  const above = Object.keys(minimums)
    .filter(name => sources[name] !== 'baseline')
    .map(name => {
      const from = permissions[name] ?? 'requires'
      return `${titleOf(name, knowledge)} ${minimums[name]} or later, from ${from}`
    })
  const idle = hints.flatMap(each => {
    if (each.hint !== 'redundant-requires') return []
    const { capability } = each
    const by = permissions[capability]
    const covers = `${titleOf(capability, knowledge)} ${minimums[capability]}`
    const why =
      by === undefined
        ? `every Bifrost that runs modules has ${covers}`
        : `${by} already needs ${covers}`
    return [`${capability} in requires, as ${why}`]
  })
  const behind = hints.flatMap(({ hint, capability, file, revision }) =>
    hint === 'editor-types' && revision !== undefined
      ? [
          `${file} doesn't match ${manifestName}, so your editor and pnpm typecheck may be ` +
            `wrong. Run ${command} fix --require ${capability}@${revision} --apply.`,
        ]
      : [],
  )
  return [
    ['Panels', listed(manifest.panels.map(({ id }) => id))],
    ['Permissions', asked.length === 0 ? 'none' : asked],
    ['Runs on', above.length === 0 ? 'every Bifrost that runs modules' : above],
    ...(idle.length === 0 ? [] : [['Can go', idle] as const]),
    ...(behind.length === 0 ? [] : [['Editor', behind] as const]),
  ]
}

const seen = 'the ones the check could see, so there may be more'

function used(uses: Uses | undefined): Row[] {
  if (uses === undefined) return []
  const kinds = [uses.calls, uses.hooks, uses.blocks].filter(names => names.length > 0)
  if (kinds.length === 0) return [['Uses', 'nothing of the SDK that the check could see']]
  return [['Uses', [...kinds.map(names => listed(names)), `(${seen})`]]]
}

const warned = (warnings: number) =>
  warnings === 1 ? "there's 1 warning" : `there are ${warnings} warnings`

interface Next {
  readonly blocked: boolean
  readonly fields: Readonly<Record<string, unknown>>
  readonly text: readonly string[]
}

// The one thing to do next. With something to fix it's that, in the build's words, with what the
// build doesn't say: where to read more and, for a call some Bifrosts lack, the other way in.
function nextFor(report: Required<Report>, checked: boolean, knowledge: Knowledge): Next {
  const toCheck = `${command} inspect project --check`
  const unread = `This only read ${manifestName}, not the module's code.`
  const manifestOnly = `${unread} To check that too:\n${toCheck}`
  const { problems, warnings } = stopping(report)
  const { capabilities } = knowledge.catalogue
  const first = firstToFix(report, { capabilities })
  if (first === undefined) {
    if (!checked) {
      return { blocked: false, fields: { why: unread, commands: [toCheck] }, text: [manifestOnly] }
    }
    const build = `${command} build --json`
    const also = warnings === 0 ? '' : ` But ${warned(warnings)}`
    const clean = `Nothing in the manifest or the types stops the build.${also}`
    const rest = 'The build checks the bundle and the sample data too'
    const shown = firstWarning(report)
    const head = shown === undefined ? [] : [`${clean}${warnings > 1 ? '. The first is' : ''}:`]
    const then = shown === undefined ? `${clean} ${rest}` : rest
    const unseen =
      "The check warns about a permission your code needs and doesn't ask for when it can " +
      "follow the call, the hook or the block from the SDK to code that runs. It can't follow " +
      'a call you hand to a function of your own, say, and ' +
      `${command} inspect <name> always says what one needs.`
    return {
      blocked: false,
      fields: { why: `${clean}${also === '' ? '' : '.'} ${rest}. ${unseen}`, commands: [build] },
      text: [
        ...head,
        ...(shown === undefined ? [] : [formatText(shown, { capabilities })]),
        `${wrap(`${then}:`, '')}\n${build}`,
        wrap(unseen, ''),
      ],
    }
  }
  const { code, file, line, column } = first.record
  const own = typeof code === 'string' && Object.hasOwn(knowledge.entries, code)
  const [diagnostic] = first.report.diagnostics ?? []
  const raise =
    diagnostic?.code === 'BF-CAP-001'
      ? raising(diagnostic.capability, diagnostic.introduced)
      : undefined
  const reference = referenceOf(first.record)
  // The text has the reference's own line already, so only another place to read goes under it.
  const more = own && reference !== code
  const commands = [
    ...(reference === undefined ? [] : [`${command} inspect ${reference}`]),
    ...(more ? [`${command} inspect ${code}`] : []),
    ...(raise === undefined ? [] : [raise.run]),
  ]
  const shown = formatText(first.report, { capabilities })
  const stops = problems === 1 ? '1 problem stops the build' : `${problems} problems stop the build`
  const head = warnings === 0 ? stops : `${stops}, and ${warned(warnings)}`
  const why = raise === undefined ? first.message : `${first.message} ${raise.says}`
  const at = { code, file, line, column }
  return {
    blocked: true,
    fields: { why, commands, ...at },
    text: [
      problems > 1 ? `${head}. Start with this one:` : `${head}.`,
      [shown, ...(raise === undefined ? [] : [wrap(raise.says, '  ')])].join('\n'),
      ...(more ? [`More about it: ${command} inspect ${code}`] : []),
      ...(problems + warnings > 1 && checked ? [`For all of them: ${command} build --json`] : []),
      ...(checked ? [] : [manifestOnly]),
    ],
  }
}
