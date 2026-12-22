// What inspect says of a name that isn't the SDK's: React's own, a global the host gives a module,
// a module of Node's or a package. An author asks for these as readily as for the SDK's, and "isn't
// in the SDK" would be true and send them the wrong way.
import { builtinModules } from 'node:module'

import { buildTools } from '../build/inputs.ts'
import { inModules, untried } from './react.ts'

export interface Outside {
  readonly outcome: 'found' | 'unavailable' | 'not-covered'
  readonly kind: 'react' | 'global' | 'package'
  readonly name: string
  readonly from?: string
  readonly says: string
}

// The four the host adds to a module's context, and what its console has.
const globals: Readonly<Record<string, string>> = {
  setTimeout: 'It runs while the module does, which is while one of its panels is open.',
  clearTimeout: '',
  queueMicrotask: '',
  console: "It has log, info, warn, error and debug, and its lines go to Bifrost's Event log.",
}

// What a module can bundle, for a package nothing here knows.
export const bundling =
  "A module can bundle a package that's in the dependencies of its package.json, as long as the " +
  "package doesn't need Node, a web page, a stylesheet, a worker or the network."

export function globalNamed(name: string): Outside | undefined {
  const of = /^console\.(?:log|info|warn|error|debug)$/.test(name) ? 'console' : name
  const more = Object.hasOwn(globals, of) ? globals[of] : undefined
  if (more === undefined) return undefined
  const says = `The host gives a module ${of}, so a module can use it. ${more}`.trim()
  return { outcome: 'found', kind: 'global', name: of, says }
}

// Dates, numbers and sorting, by the names people look for. JavaScript has them, and the host gives
// each one that takes a locale the user's own when the module leaves it out.
export function formattingNamed(name: string): Outside | undefined {
  const [, of = '', member] = /^(Date|Intl)(?:\.(?:prototype\.)?(\w+))?$/.exec(name) ?? []
  const has =
    of === ''
      ? /^(?:locales?|time-?zone)$/i.test(name) || (/locale/i.test(name) && inPrototypes(name))
      : member === undefined || inBuiltIn(of === 'Date' ? Date : Intl, member)
  if (!has) return undefined
  const says =
    'Date, Intl, toLocaleString and localeCompare all work in a module. They follow the ' +
    "user's language, region and time zone when you leave the locale out, as in new " +
    "Date(at).toLocaleString(undefined, { dateStyle: 'medium' }). bifrost-module inspect guide " +
    'panels has more on it.'
  return { outcome: 'found', kind: 'global', name, says }
}

const inPrototypes = (name: string) =>
  [Date, Number, String, Array].some(each => Object.hasOwn(each.prototype, name))
const inBuiltIn = (of: typeof Date | typeof Intl, name: string) =>
  Object.hasOwn(of, name) || (of === Date && Object.hasOwn(Date.prototype, name))

export function reactNamed(asked: string): Outside | undefined {
  const name = asked.replace(/^React\./, '')
  const about = { kind: 'react', name, from: 'react' } as const
  if (inModules.includes(name)) {
    const says = `${name} is part of React, and a module can use it. Import it from react.`
    return { ...about, outcome: 'found', says }
  }
  // A plain word such as version is only React's when it's asked for as React's.
  if (!untried.includes(name) || (name === asked && /^[a-z]+$/.test(name))) return undefined
  const says =
    `${name} is part of React, but nobody has tried it in a module, so this says nothing either ` +
    'way.'
  return { ...about, outcome: 'not-covered', says }
}

// A name that can only be a package's, by how it's written, or one Node or the build has.
export function packageNamed(name: string): Outside | undefined {
  const about = { kind: 'package', name } as const
  if (name.startsWith('node:') || builtinModules.includes(name)) {
    const says =
      `${name} is one of Node's modules, and a module can't bundle those. Its tests run in Node, ` +
      'so they can use it.'
    return { ...about, outcome: 'unavailable', says }
  }
  const [first = '', second = ''] = name.split('/')
  const owner = first.startsWith('@') ? `${first}/${second}` : first
  if (buildTools.test(owner)) {
    const says = `${owner} is a build or test tool, and those never belong in module.js.`
    return { ...about, outcome: 'unavailable', says }
  }
  if (owner === 'react') {
    const says = "React is the module's own dependency, and a module can use it."
    return { ...about, outcome: 'found', says }
  }
  if (owner === 'react-dom') {
    const says =
      "react-dom draws in a web page, which a module hasn't got. A module draws with the SDK's " +
      'render, Panels and blocks.'
    return { ...about, outcome: 'unavailable', says }
  }
  if (!/^@[^/]+\/.|^[a-z][\w.-]*\/./.test(name)) return undefined
  return { ...about, outcome: 'not-covered', says: `${name} isn't part of the SDK. ${bundling}` }
}
