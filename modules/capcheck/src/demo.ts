// A thin caller of the framework's module compiler, to show in a terminal what the bifrost-module
// command can't yet, as every real call is in the baseline: a call that came in later, unguarded.
// It checks a module against the compiler tests' synthetic catalogue, where slack.search arrives in
// Slack 3, and prints each diagnostic in a readable form of its own, or all of them as JSON with
// --json, with nothing else on stdout. --preview slack@3 shows what the module would get with that
// minimum instead. bench.ts times it as a cold check. It has no compiler code of its own: selecting
// the inputs and printing the results is all it does.
//
// Usage: node src/demo.ts [--json] [--manifest <file>] [--entry <file>]
//   [--preview <capability>@<revision>] <module folder>
// Exit 0: nothing found. 1: diagnostics. 2: a usage the command doesn't take, a manifest the
// build would refuse, or a module the compiler can't check, with the reason on stderr.
import { parseArgs } from 'node:util'
import type {
  Diagnostics,
  ExtraDeclarationsDiagnostic,
  ModuleDiagnostic,
  UnavailableDiagnostic,
} from '../../framework/src/build/compiler/index.ts'
import {
  ManifestError,
  ModuleCompiler,
  ModuleCompilerError,
} from '../../framework/src/build/compiler/index.ts'
import { catalogue, sdk } from '../../framework/test/module-compiler-fixture.ts'

const usage =
  'Usage: node src/demo.ts [--json] [--manifest <file>] [--entry <file>] ' +
  '[--preview <capability>@<revision>] <module folder>'

// The machine-readable form, version 1: one object per diagnostic.
export function asJSON({ diagnostics }: Diagnostics): object[] {
  return diagnostics.map(each => {
    const { code, file, line, column } = each
    if (each.code === 'BF-CAP-001') {
      const { operation, minimum, introduced, source, manifest, fixes, suppressedBy } = each
      const capability = { operation, minimum, introduced, source, manifest, fixes }
      const hidden = suppressedBy === undefined ? {} : { suppressedBy }
      return { schemaVersion: 1, code, file, line, column, ...capability, ...hidden }
    }
    if (each.code === 'BF-CAP-002') {
      const { message, capability, requested, supported } = each
      return {
        schemaVersion: 1,
        code,
        file,
        line,
        column,
        message,
        capability,
        requested,
        supported,
      }
    }
    if (each.code === 'BF-CAP-003') {
      return { schemaVersion: 1, code, file, line, column, setting: each.setting }
    }
    if (each.code === 'BF-CAP-004') {
      const { reason, tsconfig } = each
      const project = each.project === undefined ? {} : { project: each.project }
      return { schemaVersion: 1, code, file, line, column, reason, ...project, tsconfig }
    }
    if (each.code === 'BF-CAP-005') {
      const { message, dependency, setting, names, remove } = each
      const details = { dependency, setting, extends: each.extends, remove, names }
      const given = Object.fromEntries(
        Object.entries(details).filter(([, value]) => value !== undefined),
      )
      return { schemaVersion: 1, code, file, line, column, message, ...given }
    }
    if (each.code === 'BF-CAP-006') {
      const { message, api, macOS, declaration, suppressedBy } = each
      const details = { macOS, declaration, suppressedBy }
      const given = Object.fromEntries(
        Object.entries(details).filter(([, value]) => value !== undefined),
      )
      return { schemaVersion: 1, code, file, line, column, message, api, ...given }
    }
    return { schemaVersion: 1, code, file, line, column, message: each.message }
  })
}

// The form an author reads, with the words the plan proposes for BF-CAP-001.
export function asText({ diagnostics }: Diagnostics): string {
  return diagnostics.map(text).join('\n\n')
}

function text(each: ModuleDiagnostic): string {
  const place = [each.file, each.line, each.column].filter(part => part !== null).join(':')
  const where = each.file === null ? each.code : `${place}  ${each.code}`
  if (each.code === 'BF-CAP-002') return `${where}\n${each.message}`
  if (each.code === 'BF-CAP-005') return [where, each.message, ...extraDetails(each)].join('\n')
  if (each.code === 'BF-CAP-006') return [where, each.message, ...useDetails(each)].join('\n')
  if (each.code === 'BF-CAP-003') {
    return [
      where,
      `Capability calls aren't checked: ${each.setting} is off.`,
      `  Set "${each.setting}": true in ${each.file}.`,
    ].join('\n')
  }
  if (each.code === 'BF-CAP-004') {
    const { project, tsconfig } = each
    // A referenced project's remedy already says why, so its first line doesn't repeat it.
    const [lead, fix] = {
      'ts-nocheck': [
        "Capability calls in this file aren't checked: it has // @ts-nocheck.",
        'Remove // @ts-nocheck.',
      ],
      checkJs: [
        "Capability calls in this file aren't checked: checkJs is off.",
        `Set "checkJs": true in ${tsconfig}, or add // @ts-check to the file.`,
      ],
      references: [
        "Capability calls in this file weren't checked.",
        `This file belongs to ${project}. Configure ${tsconfig} to check it directly.`,
      ],
    }[each.reason]
    return [where, lead, `  ${fix}`].join('\n')
  }
  if (each.code !== 'BF-CAP-001') return `${where}\n${each.message}`
  // The demo's catalogue has calls and no blocks.
  if (each.operation === undefined) return where
  const title = catalogue.capabilities.find(({ name }) => name === each.capability)?.title ?? ''
  const call = each.operation.slice(each.capability.length + 1)
  const [older, newer] = [`${title} ${each.minimum}`, `${title} ${each.introduced}`]
  return [
    where,
    `${each.operation} needs ${newer}. This module guarantees ${older}.`,
    `  Keep ${older} support by guarding ${call} and choosing a fallback.`,
    `  Require ${newer} to call it directly. Older hosts will reject this update.`,
    ...(each.suppressedBy === undefined
      ? []
      : [
          `  // @${each.suppressedBy} above hides TypeScript's error ` +
            'for this call, not this check.',
        ]),
  ].join('\n')
}

// The args as parseArgs reads them, or undefined when they don't parse.
function read(args: string[]) {
  try {
    return parseArgs({
      args,
      allowPositionals: true,
      options: {
        json: { type: 'boolean' },
        manifest: { type: 'string' },
        entry: { type: 'string' },
        preview: { type: 'string' },
      },
    })
  } catch {
    return undefined
  }
}

// What BF-CAP-005 gives beyond its message: the first ten APIs, or for a tsconfig that doesn't
// use the module config, the extends to add and the settings of its own to take out.
function extraDetails(each: ExtraDeclarationsDiagnostic): string[] {
  const lines: string[] = []
  const names = each.names ?? []
  if (names.length > 0) {
    const more = names.length > 10 ? ` and ${names.length - 10} more` : ''
    lines.push(`  APIs: ${names.slice(0, 10).join(', ')}${more}.`)
  }
  if (each.extends !== undefined) lines.push(`  Set "extends": "${each.extends}".`)
  const remove = each.remove ?? []
  if (remove.length > 0) lines.push(`  Remove these overrides: ${remove.join(', ')}.`)
  return lines
}

// What BF-CAP-006 gives beyond its message: where the declaration the use reached is, what
// brought it in, and the directive that hides TypeScript's error, when there's one.
function useDetails(each: UnavailableDiagnostic): string[] {
  const lines: string[] = []
  const { declaration } = each
  if (declaration !== undefined) {
    lines.push(`  Declared at ${declaration.file}:${declaration.line}.`)
    if (declaration.dependency !== undefined) {
      lines.push(`  Types added by ${declaration.dependency}.`)
    } else if (declaration.setting === 'extends') {
      lines.push("  tsconfig.json doesn't extend the SDK's module configuration.")
    } else if (declaration.setting !== undefined) {
      lines.push(`  Types added by "${declaration.setting}" in tsconfig.json.`)
    }
  }
  if (each.suppressedBy !== undefined) {
    const directive = `// @${each.suppressedBy}`
    lines.push(`  ${directive} suppresses TypeScript errors. Runtime checks still apply.`)
  }
  return lines
}

async function main(args: string[]): Promise<number> {
  const parsed = read(args)
  if (parsed === undefined) {
    console.error(usage)
    return 2
  }
  const { values, positionals } = parsed
  const preview = values.preview?.match(/^([a-z][a-z0-9-]*)@(\d+)$/)
  if (positionals.length !== 1 || (values.preview !== undefined && preview === null)) {
    console.error(usage)
    return 2
  }
  const module = { root: positionals[0] ?? '', manifest: values.manifest, entry: values.entry }
  const compiler = new ModuleCompiler({ catalogue, sdk })
  try {
    const result =
      preview === null || preview === undefined
        ? await compiler.check(module)
        : await compiler.simulate(module, { requires: { [preview[1] ?? '']: Number(preview[2]) } })
    if (values.json) console.log(JSON.stringify(asJSON(result), null, 2))
    else if (result.diagnostics.length > 0) console.log(asText(result))
    return result.diagnostics.length > 0 ? 1 : 0
  } catch (error) {
    if (!(error instanceof ModuleCompilerError || error instanceof ManifestError)) throw error
    console.error(error.message)
    return 2
  } finally {
    compiler.close()
  }
}

if (import.meta.main) process.exitCode = await main(process.argv.slice(2))
