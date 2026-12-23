// How a call looks in a module's source: where it sits on bifrost, its name, and its args in order.
// It's nothing the wire or a module that's installed can tell, so it isn't in the lock, and what it
// was is read from the base's own specs.
import { BaseError } from './base.ts'
import { parseClient, sdkRoot } from './model.ts'
import type { Shipped } from './released.ts'
import type { Spec } from './spec.ts'

// What a base's spec is read for. It passed the checks when it was merged, so it's only read
// loosely here.
export interface OldClient {
  sdk?: string
  calls?: Record<string, { client?: string }>
}

export function readOldClient(text: string, file: string): OldClient {
  try {
    return JSON.parse(text) as OldClient
  } catch (error) {
    throw new BaseError(`--base: ${file} isn't JSON: ${(error as Error).message}`)
  }
}

interface Look {
  path: string
  positional: string[]
  options: string[]
}

function lookOf(spec: OldClient, call: string): Look | undefined {
  const text = spec.calls?.[call]?.client
  const signature = text === undefined ? undefined : parseClient(text)
  if (signature === undefined || typeof signature === 'string') return undefined
  const { name, positional, options = [] } = signature
  return { path: `${spec.sdk ?? sdkRoot}.${name}`, positional, options }
}

const lookText = ({ path, positional, options }: Look): string => {
  const group = options.length === 0 ? [] : [`{ ${options.join(', ')} }`]
  return `${path}(${[...positional, ...group].join(', ')})`
}

// True when a call written the old way still means the same, which a new arg at the end or among
// the options leaves alone, as does the order of the options.
const readsAsBefore = (was: Look, is: Look): boolean =>
  was.path === is.path &&
  was.positional.every((arg, place) => is.positional[place] === arg) &&
  was.options.every(arg => is.options.includes(arg))

// Each call a release has shipped that an author has to write another way now, for a person to
// review, as their code stops compiling or, with two args of one type swapped, means something
// else.
export const clientChanges = (
  old: OldClient,
  now: Spec,
  shipped: readonly Shipped<{ surface: { calls: object } }>[],
): string[] =>
  Object.keys(now.calls).flatMap(call => {
    if (!shipped.some(each => Object.hasOwn(each.entry.surface.calls, call))) return []
    const was = lookOf(old, call)
    const is = lookOf(now, call)
    if (was === undefined || is === undefined || readsAsBefore(was, is)) return []
    return [`${call} was ${lookText(was)}, now ${lookText(is)}`]
  })
