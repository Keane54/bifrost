// A plan's id: a digest of everything the plan rests on, the same for the same module, request,
// change and tools in any folder and any process, so apply can work it out again from what's there
// now and refuse a plan that no longer matches, with nothing kept between the two runs. It binds
// the fingerprint of every input the check read and of every input the preview read, a config the
// change newly extends among them, the request, each change as the file it's in with the hashes of
// its bytes before and after, and the tools: the TypeScript that checked the module, this
// framework's version, and the catalogue and SDK binding it judged the module against.
import { readFileSync } from 'node:fs'

import type { Catalogue, Fingerprint, SdkBinding } from '../build/compiler/index.ts'
import { byCodePoint } from '../build/manifest.ts'
import { sha256 } from './files.ts'
import type { Request } from './index.ts'

// The framework's version, from its package.json, which is two folders up from src/eir and from
// the built lib/eir alike.
const framework: string = JSON.parse(
  readFileSync(new URL('../../package.json', import.meta.url), 'utf8'),
).version

export interface Toolchain {
  readonly typescript: string
  readonly framework: string
  readonly catalogue: string
  readonly sdk: string
}

export function toolchainOf(
  fingerprint: Fingerprint,
  catalogue: Catalogue,
  sdk: SdkBinding,
): Toolchain {
  return {
    typescript: fingerprint.typescript,
    framework,
    catalogue: sha256(canonical(catalogue)),
    sdk: sha256(canonical(sdk)),
  }
}

export interface Planned {
  readonly inputs: string
  readonly preview: string
  readonly request: Request
  readonly changes: readonly {
    readonly file: string
    readonly before: string
    readonly after: string
  }[]
  readonly toolchain: Toolchain
}

export function planIdOf(planned: Planned): string {
  return sha256(canonical({ plan: 1, ...planned }))
}

// JSON with every object's keys in code point order, so the same values always give the same text.
export function canonical(value: unknown): string {
  if (Array.isArray(value)) return `[${value.map(canonical).join(',')}]`
  if (value !== null && typeof value === 'object') {
    const fields = Object.entries(value).filter(([, each]) => each !== undefined)
    fields.sort(([one], [other]) => byCodePoint(one, other))
    return `{${fields.map(([key, each]) => `${JSON.stringify(key)}:${canonical(each)}`).join(',')}}`
  }
  return JSON.stringify(value) ?? 'null'
}
