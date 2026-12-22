// Every file the generator writes, by its path from the repo's root. Nothing is written for a
// capability core.json doesn't list, so with no specs listed nothing is written at all. Each file
// is checked as it's made: an output line over 100 columns, or one holding anything outside ASCII,
// fails generation naming the file and the line, rather than landing for check_rules to find. The
// docs are the one file the generator only writes part of, so only their tables are held to ASCII,
// and a table row can be as long as it needs, as Markdown can't wrap one.
import { tsBaseline } from './emit-baseline.ts'
import { tsBlockRules, tsBlocks } from './emit-blocks.ts'
import { catalogueText, tsCatalogue } from './emit-catalogue.ts'
import { docsPath, filledDocs } from './emit-docs.ts'
import { protocolReferenceText } from './emit-reference.ts'
import { laterSignals, tsSignals } from './emit-signals.ts'
import { swiftBlocks, swiftCapabilities, swiftCapability, swiftExamples } from './emit-swift.ts'
import { tsClient, tsClientIndex, tsTesting, tsTestingIndex } from './emit-ts.ts'
import { lineMost } from './layout.ts'
import type { Lock } from './lock.ts'
import type { Baseline } from './model.ts'
import {
  aboveBaseline,
  firstUI,
  hasService,
  laterArgs,
  laterFields,
  laterUI,
  lockBaseline,
  models,
} from './model.ts'
import type { Released } from './released.ts'
import type { Releases } from './releases.ts'
import { framework } from './releases.ts'
import type { Specs } from './spec.ts'

// A folder the generator owns files in, and how to tell its files from hand-written ones beside
// them.
interface GeneratedFolder {
  folder: string
  isGenerated: (name: string) => boolean
}

export const generatedFolders: readonly GeneratedFolder[] = [
  {
    folder: 'Packages/Bifrost/Sources/Heimdall/Model/Capabilities',
    isGenerated: name => name.endsWith('.generated.swift'),
  },
  {
    folder: 'Packages/Bifrost/Tests/HeimdallTests/Model',
    isGenerated: name => name.endsWith('.generated.swift'),
  },
  {
    folder: 'modules/framework/src/client/generated',
    isGenerated: name => name.endsWith('.ts') || name.endsWith('.json'),
  },
  { folder: 'modules/framework/src/testing/generated', isGenerated: name => name.endsWith('.ts') },
  {
    folder: 'modules/framework/src/reference/generated',
    isGenerated: name => name.endsWith('.json'),
  },
  { folder: 'modules/framework/src/blocks/generated', isGenerated: name => name.endsWith('.ts') },
]

export class OutputError extends Error {}

// lock is the one the generator writes for the specs, which says when each thing came, and
// releases the release table, whose baseline and rows go into the catalogue and the docs. released
// is what each release shipped, which gives the values its limits had. It has no default, as a
// caller that left it out would get the right files only until the first limit went up after a
// release, so one with nothing released says nothingReleased. docs is the text of
// docs/behaviour/modules.md as it is now, whose tables are filled in from the specs, and a repo
// without the file, such as a test's own, gets no docs. baseline is the framework baseline the
// client is made against: the release table's frozen one, or the lock's own revisions while the
// table has none.
export function outputs(
  specs: Specs,
  lock: Lock,
  releases: Releases,
  released: Released,
  docs?: string,
  baseline: Baseline = releases.baselines[framework] ?? lockBaseline(lock),
): Map<string, string> {
  const files = new Map<string, string>()
  if (specs.specs.length === 0) return files
  const [model, tests, client, testing, reference, blocks] = generatedFolders.map(
    each => each.folder,
  )
  for (const capability of models(specs)) {
    const name = capability.spec.capability
    const fields = laterFields(capability, lock)
    for (const type of capability.types) {
      for (const [field, since] of fields.get(type.name) ?? []) {
        if (Object.hasOwn(type.sample, field)) continue
        throw new OutputError(
          `capabilities/${name}.json: ${type.name}\nGive "${field}" a value in the type's ` +
            `"sample". A sample-data.json from before ${name} ${since} leaves it out.`,
        )
      }
    }
    if (hasService(capability.spec)) {
      const swift = swiftCapability(capability, fields)
      files.set(`${model}/${capability.pascal}.generated.swift`, swift)
      files.set(`${testing}/${name}.ts`, tsTesting(capability, fields))
    }
    if (Object.keys(capability.spec.blocks).length > 0) {
      files.set(`${model}/Blocks.generated.swift`, swiftBlocks(capability.spec))
      const own = baseline.ui ?? 1
      const since = laterUI(lock, Math.min(own, firstUI(releases.baselines)))
      const later = { since, baseline: own }
      files.set(`${blocks}/rules.ts`, tsBlockRules(capability.spec, later))
      files.set(`${blocks}/blocks.ts`, tsBlocks(capability.spec, later))
    }
    const above = aboveBaseline(capability, lock, baseline)
    const later = laterArgs(capability, lock, baseline)
    // withOptions only names and gates a call's { } group, so a later arg by position would be
    // typed as if every host took it.
    for (const call of capability.calls) {
      const loose = (later.get(call.wire) ?? []).find(
        arg => !(call.client.options ?? []).includes(arg.name),
      )
      if (loose === undefined) continue
      throw new OutputError(
        `capabilities/${name}.json: ${call.wire}\nMove "${loose.name}" into ` +
          'the options object. Later arguments must support withOptions().',
      )
    }
    files.set(`${client}/${name}.ts`, tsClient(capability, above, later, fields, baseline[name]))
  }
  files.set(`${model}/Capabilities.generated.swift`, swiftCapabilities(specs, lock))
  files.set(`${client}/index.ts`, tsClientIndex(specs))
  // The release table's baseline whatever baseline the client is made against, as it's about which
  // Bifrosts there are.
  const supported = releases.baselines[framework] ?? lockBaseline(lock)
  for (const spec of specs.specs) {
    for (const name of laterSignals(spec, lock, supported).keys()) {
      if (Object.hasOwn(spec.signalsWithout, name)) continue
      throw new OutputError(
        `capabilities/${spec.capability}.json: ${name}\nSay in "signalsWithout" what a module ` +
          "does on a Bifrost that never sends it. If it can't do without, give it a call.",
      )
    }
  }
  files.set(`${client}/signals.ts`, tsSignals(specs, lock, supported))
  files.set(`${client}/baseline.ts`, tsBaseline(specs, lock, baseline, released))
  files.set(`${client}/catalogue.ts`, tsCatalogue(specs, lock, releases, released))
  files.set(`${client}/catalogue.json`, catalogueText(specs, lock, releases, released))
  files.set(`${reference}/protocol.json`, protocolReferenceText(specs, lock, supported))
  files.set(`${testing}/index.ts`, tsTestingIndex(specs))
  files.set(`${tests}/CapabilityExamples.generated.swift`, swiftExamples(specs))
  for (const [path, text] of files) checkOutput(path, text)
  if (docs !== undefined) {
    const filled = filledDocs(docs, specs, lock, releases)
    if ('problem' in filled) {
      const at = filled.line === undefined ? '' : `:${filled.line}`
      throw new OutputError(`${docsPath}${at}: ${filled.problem}`)
    }
    files.set(docsPath, filled.text)
  }
  return files
}

// Throws when a line of the file is over 100 columns or holds anything outside ASCII.
export function checkOutput(path: string, text: string): void {
  text.split('\n').forEach((line, place) => {
    if (line.length > lineMost) {
      throw new OutputError(
        `${path}:${place + 1}: the line is ${line.length} columns, over ` +
          `the ${lineMost} a line can have`,
      )
    }
    const outside = /[\x80-\uffff]/.exec(line)
    if (outside !== null) {
      throw new OutputError(
        `${path}:${place + 1}: the line holds a character outside ASCII, ` +
          'which needs to be an escape',
      )
    }
  })
}
