// Works out the next wire lock from the lock at a base commit and the specs, so nobody types a
// revision or a since. Anything whose fingerprint differs from the base's goes up by one from the
// base, however many edits made the difference, so running it again changes nothing and taking
// every edit back gives the base's revision back. A capability the base doesn't have starts at 1.
// Each item the base has keeps the revision the base gave it, and an item the base hasn't seen
// came with the new revision. A change that narrows what a module relies on is refused whatever
// else it does, and then the plan's lock means nothing and nothing is written. A change to a
// policy that was already there takes the next revision and is listed for a person to review, as is
// an arg that skips the target of its call's permission.

import type { CoreIntroduced, Introduced, Item, Lock, LockEntry } from './lock.ts'
import {
  capabilityItems,
  changes,
  coreChanges,
  coreFingerprint,
  coreItems,
  coreNarrowing,
  coreSurface,
  emptyCoreIntroduced,
  emptyIntroduced,
  fingerprint,
  generatedBy,
  historyOf,
  itemText,
  limitNarrowing,
  lockVersion,
  narrowing,
  policy,
  policyChanges,
  rateNarrowing,
  revisionOf,
  skippedTargets,
  surface,
  targetNarrowing,
} from './lock.ts'
import { capabilityModel } from './model.ts'
import type { Specs } from './spec.ts'

// What the plan does to the core or to one capability.
export interface EntryPlan {
  name: string
  // The base's revision, or undefined for a capability the base doesn't have.
  from?: number
  to: number
  // Each item the base doesn't have, with the revision it comes in.
  added: { item: string; revision: number }[]
  // What the change did to what was already there, where the comparison says it directly, such as
  // a limit that went up or an arg that takes more. A change it doesn't cover has no line here.
  changes: string[]
  // Each way the change narrows what a module relies on, any of which stops the whole plan.
  refused: string[]
  // Each change to policy that was already there, or a unit only the docs read, and each new arg
  // that skips its target, which a person reviews.
  review: string[]
}

export interface Plan {
  lock: Lock
  // The core's plan, then each capability's in core.json's order.
  entries: EntryPlan[]
  // Every refused line, after the spec file to edit, as "capabilities/slack.json: ...", and a
  // line in core.json for each capability that's gone. When there's any, the lock means nothing
  // and nothing may be written.
  breaches: string[]
}

// The file that holds what an entry of the plan is made from: core.json, or a capability's spec.
export const specFile = (name: string) =>
  name === 'core' ? 'core.json' : `capabilities/${name}.json`

// The items the base has no revision for, with the one they come in.
function added(
  items: Item[],
  base: Introduced | CoreIntroduced | undefined,
  revision: number,
): EntryPlan['added'] {
  return items
    .filter(item => base === undefined || revisionOf(base, item) === undefined)
    .map(item => ({ item: itemText(item), revision }))
}

export function planLock(base: Lock, specs: Specs): Plan {
  const entries: EntryPlan[] = []

  const coreNow = coreSurface(specs.core)
  const coreSha = coreFingerprint(specs.core)
  const coreRevision = coreSha === base.core.sha256 ? base.core.revision : base.core.revision + 1
  const coreList = coreItems(coreNow)
  const core = {
    revision: coreRevision,
    sha256: coreSha,
    surface: coreNow,
    introduced: historyOf(emptyCoreIntroduced(), coreList, base.core.introduced, coreRevision),
  }
  entries.push({
    name: 'core',
    from: base.core.revision,
    to: coreRevision,
    added: added(coreList, base.core.introduced, coreRevision),
    changes: coreChanges(base.core.surface, coreNow),
    refused: coreNarrowing(base.core.surface, coreNow),
    review: [],
  })

  const capabilities: Record<string, LockEntry> = {}
  for (const spec of specs.specs) {
    const name = spec.capability
    const old = base.capabilities[name]
    const now = surface(spec, specs.core)
    const nowPolicy = policy(spec, specs.core)
    const sha256 = fingerprint(spec, specs.core)
    const revision = old === undefined ? 1 : sha256 === old.sha256 ? old.revision : old.revision + 1
    const items = capabilityItems(now, Object.keys(nowPolicy.limits))
    capabilities[name] = {
      revision,
      sha256,
      surface: now,
      policy: nowPolicy,
      introduced: historyOf(emptyIntroduced(), items, old?.introduced, revision),
    }
    const model = capabilityModel(spec, specs.core)
    entries.push({
      name,
      from: old?.revision,
      to: revision,
      added: added(items, old?.introduced, revision),
      changes: old === undefined ? [] : changes(old.surface, old.policy, now, nowPolicy),
      refused:
        old === undefined
          ? []
          : [
              ...narrowing(old.surface, now, model),
              ...targetNarrowing(old.policy, nowPolicy),
              ...rateNarrowing(old.policy, nowPolicy),
              ...limitNarrowing(old.surface, old.policy, now, nowPolicy),
            ],
      review: [
        ...(old === undefined ? [] : policyChanges(old.surface, old.policy, now, nowPolicy)),
        ...skippedTargets(old?.policy, now, nowPolicy),
      ],
    })
  }

  const breaches = entries.flatMap(entry =>
    entry.refused.map(line => `${specFile(entry.name)}: ${line}`),
  )
  const listed = new Set(specs.specs.map(spec => spec.capability))
  for (const name of Object.keys(base.capabilities).filter(each => !listed.has(each))) {
    breaches.push(`core.json: the capability ${name} is gone`)
  }
  return { lock: { generatedBy, lockVersion, core, capabilities }, entries, breaches }
}

// The plan as the generator prints it: each entry that changes, with what it adds, then the ones
// that stay as they were on one line, and last what needs review. An entry that's refused is left
// out, as the generator prints each of its breaches once, by its spec file, after this.
export function summaryLines(entries: EntryPlan[]): string[] {
  const lines: string[] = []
  const unchanged: string[] = []
  const review = entries.flatMap(entry =>
    entry.refused.length > 0 ? [] : entry.review.map(line => `  ${entry.name}: ${line}`),
  )
  for (const entry of entries) {
    const { name, from, to } = entry
    if (entry.refused.length > 0) continue
    if (from === to) {
      unchanged.push(`${name} at ${to}`)
      continue
    }
    lines.push(from === undefined ? `${name} is new, at ${to}` : `${name} ${from} -> ${to}`)
    lines.push(...entry.changes.map(line => `  ${line}`))
    lines.push(
      ...entry.added.map(({ item, revision }) => `  + ${item} (since ${name} ${revision})`),
    )
    if (entry.changes.length === 0 && entry.added.length === 0 && entry.review.length === 0) {
      lines.push('  Existing contract updated.')
    }
  }
  if (unchanged.length > 0) lines.push(`Unchanged: ${unchanged.join(', ')}`)
  if (review.length > 0) lines.push('Needs review:', ...review)
  return lines
}

// What CI's step summary shows of a run, as Markdown, so it sits with the PR's evidence: a heading
// for anything refused, the release table's refusals under one of their own, one for anything
// that needs review and one when the base had no lock, which only the commit that brings the lock
// in should see. A run with none of them shows nothing.
export function stepSummary(
  entries: EntryPlan[],
  breaches: string[],
  bootstrap: boolean,
  releaseRefusals: string[] = [],
): string {
  const sections: string[] = []
  if (bootstrap) {
    sections.push(
      '## Wire lock: bootstrap\n\nThe base has no `modules/protocol/wire.lock.json`, so this run ' +
        'used the reviewed seed as its base. Only the commit that adds the lock should see this.',
    )
  }
  if (breaches.length > 0) {
    sections.push(
      [
        '## Wire lock: refused',
        '',
        'Nothing was written.',
        '',
        ...breaches.map(line => `- ${line}`),
      ].join('\n'),
    )
  }
  if (releaseRefusals.length > 0) {
    sections.push(
      [
        '## Release table: refused',
        '',
        'Nothing was written.',
        '',
        ...releaseRefusals.map(line => `- ${line}`),
      ].join('\n'),
    )
  }
  const review = entries.flatMap(entry =>
    entry.refused.length > 0 ? [] : entry.review.map(line => `- ${entry.name}: ${line}`),
  )
  if (review.length > 0) {
    sections.push(
      ['## Wire lock: needs review', '', 'Check each before this merges.', '', ...review].join(
        '\n',
      ),
    )
  }
  return sections.length === 0 ? '' : `${sections.join('\n\n')}\n`
}
