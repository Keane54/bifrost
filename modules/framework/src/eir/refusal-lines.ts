// What an author or an agent reads when Eir refuses: what happened, that nothing was written, and
// the one thing to do next, the same words in the text and in the JSON's message. The table has a
// line for every Refusal by its type, so a new one doesn't compile until it has its own, and
// refusals.test.ts does what each line says to show it works.
import type { ModuleDiagnostic } from '../build/compiler/index.ts'
import type { Refusal, Request, Result } from './index.ts'

export type Refused = Extract<Result, { readonly outcome: 'refused' }>

const lines: Readonly<Record<Refusal, (result: Refused) => readonly [string, string]>> = {
  'stale-plan': ({ request }) => [
    'This plan is out of date, as something it rests on has changed.',
    askAgain(request, 'one'),
  ],
  // The command with a plan's id would only find the plan stale now, so it needs a new one.
  changed: ({ request, file, plan }) => [
    `${file} changed while fix ran.`,
    plan === undefined ? 'Run the command again.' : askAgain(request, 'plan'),
  ],
  unsupported: ({ diagnostics, request }) => {
    const unmet = found(diagnostics, 'BF-CAP-002', each => each.capability === asked(request))
    if (unmet === undefined) {
      return ["This framework can't meet this change.", 'Update the framework, then try again.']
    }
    const { capability, requested, supported } = unmet
    if (supported === null) {
      return [
        `This framework doesn't know a capability called ${capability}.`,
        'Ask for one of those BF-CAP-002 lists.',
      ]
    }
    return [
      `This framework doesn't have ${capability}@${requested}, as it stops at ` +
        `${capability}@${supported}.`,
      'Update the framework if a newer one has it.',
    ]
  },
  unresolved: ({ diagnostics, extends: config }) => {
    const file = found(diagnostics, 'BF-CAP-005', each => each.setting === 'extends')?.file
    return [
      `${file ?? 'tsconfig.json'} still wouldn't use the framework's module settings after this ` +
        'change.',
      `Make sure ${config} is installed, then try again.`,
    ]
  },
  // A manifest is only ever outside the module through a link. A tsconfig can be shared on purpose,
  // so that's the author's to change.
  'outside-module': ({ diagnostics, file, request }) => [
    `${file} isn't the module's own file, so fix won't change it.`,
    request.remedy === 'raise-minimum'
      ? 'Put a copy of it in place of the link, then run the command again.'
      : configChange(diagnostics),
  ],
  'outside-dependencies': ({ findings = [] }) => {
    const files = [
      ...new Set(findings.flatMap(({ file }) => (typeof file === 'string' ? file : []))),
    ]
    const packages = [...new Set(files.flatMap(file => packageOf(file) ?? []))]
    const loose = files.filter(file => packageOf(file) === undefined)
    const steps = [
      ...(loose.length === 0
        ? []
        : [`move ${listed(loose)} into the module or take out what reads it`]),
      ...(packages.length === 0 ? [] : [`add ${listed(packages)} to package.json`]),
      'run the command again',
    ]
    return [
      `The check read ${listed(files)}, outside the module and its declared dependencies, so fix ` +
        "can't vouch for this change.",
      sentence(steps),
    ]
  },
}

export function refusalLine(result: Refused): string {
  const [happened, next] = lines[result.refusal](result)
  return `${happened} Nothing was written. ${next}`
}

// How to get a plan for the request now: with --json, as only that gives the plan's id. The
// capability is safe to put in a command, as a plan is only made for a name that's an id.
function askAgain(request: Request, what: 'one' | 'plan'): string {
  if (request.remedy !== 'raise-minimum') return `Ask for a new ${what}.`
  const { capability, revision } = request
  const command = `pnpm exec bifrost-module fix --require ${capability}@${revision}`
  return `Run ${command} --dry-run --json for a new ${what}.`
}

const asked = (request: Request) =>
  request.remedy === 'raise-minimum' ? request.capability : undefined

// What BF-CAP-005 says to change in a tsconfig, as its own lines have it.
function configChange(diagnostics: readonly ModuleDiagnostic[]): string {
  const config = found(diagnostics, 'BF-CAP-005', each => each.setting === 'extends')
  if (config?.extends === undefined) return 'Change it yourself.'
  const { remove = [] } = config
  const taken = remove.length === 0 ? '' : ` and take out ${listed(remove)}`
  return `Set "extends": "${config.extends}" in it yourself${taken}.`
}

type Coded<C> = Extract<ModuleDiagnostic, { readonly code: C }>
function found<C extends 'BF-CAP-002' | 'BF-CAP-005'>(
  diagnostics: readonly ModuleDiagnostic[],
  code: C,
  is: (each: Coded<C>) => boolean,
): Coded<C> | undefined {
  return diagnostics.find((each): each is Coded<C> => each.code === code && is(each as Coded<C>))
}

// The package a file belongs to, which is what follows the last node_modules in its path.
function packageOf(file: string): string | undefined {
  return /.*(?:^|\/)node_modules\/((?:@[^/]+\/)?[^/]+)\//.exec(file)?.[1]
}

function listed(names: readonly string[]): string {
  if (names.length <= 2) return names.join(' and ')
  return `${names.slice(0, -1).join(', ')} and ${names.at(-1)}`
}

// Steps in order as a sentence, such as "Move a into the module, then run the command again."
function sentence(steps: readonly string[]): string {
  const text = steps.join(', then ')
  return `${text.charAt(0).toUpperCase()}${text.slice(1)}.`
}
