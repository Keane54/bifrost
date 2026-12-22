// The built-ins a module's runtime lacks, as entries inspect can look up and find. The tables in
// build/module-runtime.ts are the one place that says which they are, and why each is missing.
import {
  behindEngineFlags,
  floorLimited,
  minimumMacOS,
  networkApis,
  withheldByHost,
} from '../build/module-runtime.ts'
import type { Entry } from './format.ts'

// Why one's missing: the host doesn't give it to a module, JavaScriptCore has it switched off, or
// it's in a later macOS than the oldest one Bifrost runs on.
export type Missing = 'withheld-by-host' | 'behind-engine-flag' | 'later-macos'

const instead: Readonly<Record<string, string>> = {
  setInterval: 'Set another setTimeout at the end of each one.',
  clearInterval: 'Set another setTimeout at the end of each one, and clear that.',
  setImmediate: 'Use queueMicrotask, or setTimeout with 0.',
  localStorage: "Use useStorage, which keeps a module's own values with no permission.",
  sessionStorage: 'Keep it in React state, which lasts until the last panel closes.',
  document: 'Draw with the building blocks, such as Stack, Text and Button.',
  process:
    'process.env.NODE_ENV on its own is fine, as the build puts "production" in its place. ' +
    'Nothing else on process is there, so keep a setting in useStorage.',
  window: 'Draw with the building blocks, such as Stack, Text and Button.',
}
const ownCode =
  'Write what you need of it in your own code, or import it by name from a package that has it.'

function entry(name: string, why: Missing, macOS?: string): readonly [string, Entry] {
  const says = {
    'withheld-by-host': "isn't in the module runtime, as Bifrost doesn't give it to a module.",
    'behind-engine-flag':
      "is switched off in JavaScriptCore on macOS 26, so a module can't count on it.",
    'later-macos': `needs macOS ${macOS}, and a module has to work on macOS ${minimumMacOS}.`,
  }[why]
  const online = networkApis.includes(name)
  return [
    `runtime.${name}`,
    {
      kind: 'runtime',
      name,
      why,
      summary: `${name} ${says}${online ? " A module can't access the network directly." : ''}`,
      instead: online
        ? 'Use a capability that reads what you need, such as slack, or a SourceLink for the ' +
          'user to open the page.'
        : (instead[name] ?? ownCode),
      ...(macOS === undefined ? {} : { macOS }),
      minimumMacOS,
      related: online ? ['boundary.network', 'SourceLink'] : [],
      sources: ['modules/framework/src/build/module-runtime.ts'],
    },
  ]
}

export const runtimeEntries: Readonly<Record<string, Entry>> = Object.fromEntries([
  ...withheldByHost.map(name => entry(name, 'withheld-by-host')),
  ...behindEngineFlags.map(name => entry(name, 'behind-engine-flag')),
  ...floorLimited.map(({ name, macOS }) => entry(name, 'later-macos', macOS)),
])

// The entry for a name as code writes it: itself, a member of it, as in crypto.randomUUID, or a
// built-in's method by the name alone, as in getOrInsert.
export function runtimeEntry(name: string): string | undefined {
  const parts = name.replace(/^(?:globalThis|window|self)\.(?=.)/, '').split('.')
  for (let length = parts.length; length > 0; length -= 1) {
    const id = `runtime.${parts.slice(0, length).join('.')}`
    if (Object.hasOwn(runtimeEntries, id)) return id
  }
  const [method] = parts
  if (parts.length !== 1 || method === undefined) return undefined
  return Object.keys(runtimeEntries).find(id => id.endsWith(`.prototype.${method}`))
}
