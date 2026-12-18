// A thin caller of the framework's module compiler, to show its diagnostics in a terminal before
// the bifrost-module command takes them on. It checks a module against the compiler tests'
// synthetic catalogue, where slack.search arrives in Slack 3, and prints each diagnostic as an
// author reads it, or all of them as JSON with --json, with nothing else on stdout. --preview
// slack@3 shows what the module would get with that minimum instead. It has no compiler code of
// its own: selecting the inputs and printing the results is all it does.
//
// Usage: node src/demo.ts [--json] [--manifest <file>] [--entry <file>]
//   [--preview <capability>@<revision>] <module folder>
// Exit 0: nothing found. 1: diagnostics. 2: a usage the command doesn't take, or a module the
// compiler can't check, with the reason on stderr.
import { parseArgs } from 'node:util'

import { ModuleCompiler, ModuleCompilerError } from '../../framework/src/build/compiler/index.ts'
import type { Diagnostics, ModuleDiagnostic } from '../../framework/src/build/compiler/index.ts'
import { catalogue, sdk } from '../../framework/test/module-compiler-fixture.ts'

const usage =
  'Usage: node src/demo.ts [--json] [--manifest <file>] [--entry <file>] ' +
  '[--preview <capability>@<revision>] <module folder>'

// The machine-readable form, version 1: one object per diagnostic.
export function asJSON({ diagnostics }: Diagnostics): object[] {
  return diagnostics.map(each => {
    const { code, file, line, column } = each
    if (each.code === 'BF-CAP-001') {
      const { operation, minimum, introduced, manifest, fixes, suppressedBy } = each
      const capability = { operation, minimum, introduced, manifest, fixes }
      const hidden = suppressedBy === undefined ? {} : { suppressedBy }
      return { schemaVersion: 1, code, file, line, column, ...capability, ...hidden }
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
      const { message, names } = each
      const by = each.setting === undefined ? { dependency: each.dependency }
        : { setting: each.setting }
      return { schemaVersion: 1, code, file, line, column, message, ...by, names }
    }
    if (each.code === 'BF-CAP-006') {
      const { message, api, macOS, declaration } = each
      const since = macOS === undefined ? {} : { macOS }
      const from = declaration === undefined ? {} : { declaration }
      return { schemaVersion: 1, code, file, line, column, message, api, ...since, ...from }
    }
    return { schemaVersion: 1, code, file, line, column, message: each.message }
  })
}

// The form an author reads, with the words the plan proposes for BF-CAP-001.
export function asText({ diagnostics }: Diagnostics): string {
  return diagnostics.map(text).join('\n\n')
}

function text(each: ModuleDiagnostic): string {
  const place = each.line === null ? each.file : `${each.file}:${each.line}:${each.column}`
  const where = each.file === null ? each.code : `${place}  ${each.code}`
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
  const title = catalogue.capabilities.find(({ name }) => name === each.capability)?.title ?? ''
  const call = each.operation.slice(each.capability.length + 1)
  const [older, newer] = [`${title} ${each.minimum}`, `${title} ${each.introduced}`]
  return [
    where,
    `${each.operation} needs ${newer}. This module guarantees ${older}.`,
    `  Keep ${older} support by guarding ${call} and choosing a fallback.`,
    `  Require ${newer} to call it directly. Older hosts will reject this update.`,
    ...(each.suppressedBy === undefined ? [] : [
      `  // @${each.suppressedBy} above hides TypeScript's error for this call, not this check.`,
    ]),
  ].join('\n')
}

async function main(args: string[]): Promise<number> {
  let parsed
  try {
    parsed = parseArgs({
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
    if (!(error instanceof ModuleCompilerError)) throw error
    console.error(error.message)
    return 2
  } finally {
    compiler.close()
  }
}

if (import.meta.main) process.exitCode = await main(process.argv.slice(2))
