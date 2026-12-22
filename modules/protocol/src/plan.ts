// Works out the next wire lock from the lock at a base commit and the specs, so nobody types a
// revision or a since. Anything whose fingerprint differs from the base's goes up by one from the
// base, however many edits made the difference, so running it again changes nothing and taking
// every edit back gives the base's revision back. A capability the base doesn't have starts at 1.
// Each item the base has keeps the revision the base gave it, and an item the base hasn't seen
// came with the new revision.
//
// The base says what's new and the released contracts say what can't go. A change that narrows
// anything a release shipped is refused whatever the base has and whatever else the change does,
// and then the plan's lock means nothing and nothing is written. One that only narrows what's on
// the base breaks nobody's module, so it takes the next revision and is listed for a person to
// review, as is a change to a policy that was already there and an arg that skips a permission's
// target. No revision comes from a release's version.

import {
  changes,
  coreChanges,
  coreNarrowing,
  entryNarrowing,
  manifestCapsMoved,
  openedEnums,
  policyChanges,
  skippedTargets,
  uiRefused,
  widerCalls,
} from './compare.ts'
import type { CoreIntroduced, Introduced, Item, Lock, LockEntry } from './lock.ts'
import {
  capabilityItems,
  childrenItems,
  contractSha,
  coreFingerprint,
  coreItems,
  coreSurface,
  emptyCoreIntroduced,
  emptyIntroduced,
  generatedBy,
  historyOf,
  itemText,
  lockVersion,
  policy,
  revisionOf,
  surface,
} from './lock.ts'
import { capabilityModel } from './model.ts'
import type { Released, Shipped } from './released.ts'
import { breachKey, releasedBreaches, shippedBy } from './released.ts'
import type { Specs } from './spec.ts'
import { newSignalKeys } from './ui.ts'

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
  // Each way the change narrows what a release shipped, any of which stops the whole plan.
  refused: string[]
  // Each way it narrows only what the base has, which starts "unreleased:", each change to policy
  // that was already there, or a unit only the docs read, each call that takes more, each new key
  // of a signal that was already there, each cap a manifest is held to that went up, each new arg
  // that skips its target, and each released call an author has to write another way (client.ts),
  // which a person reviews.
  review: string[]
  // Whether it does anything to the base that a release would refuse once it had shipped it, so
  // it's only all right while nothing that shipped is missing from the release table: it takes
  // something away, opens an enum, or gives ui something a build could never tell a module about.
  narrows: boolean
}

export interface Plan {
  lock: Lock
  // The core's plan, then each capability's in core.json's order.
  entries: EntryPlan[]
  // Every refused line, after the spec file to edit and before the release that shipped what it
  // takes away, as "capabilities/slack.json: the call slack.user is gone (2.0.0 shipped slack 1)".
  // A capability that's gone is core.json's. When there's any, the lock means nothing and nothing
  // may be written.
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

// The revision an entry takes: the base's when its contract is the base's, and otherwise one above
// it. A release can have shipped something else under a number the base used or never got to, from
// a branch of its own, and then it's one above that too, as a revision only ever means one thing.
function revisionFor<Entry extends { revision: number }>(
  old: Entry | undefined,
  shipped: readonly Shipped<Entry>[],
  same: (entry: Entry) => boolean,
): number {
  const newest = shipped.at(-1)
  const highest = Math.max(old?.revision ?? 0, newest?.revision ?? 0)
  const taken = shipped.some(each => each.revision === old?.revision && !same(each.entry))
  if (old?.revision === highest && !taken && same(old)) return highest
  if (newest?.revision === highest && old?.revision !== highest && same(newest.entry)) {
    return highest
  }
  return highest + 1
}

// The revision that brought an item: the one a release shipped it with, or else the base's, unless
// a release shipped that revision or a later one without the item, which makes it new.
function sinceIn(
  base: Introduced | CoreIntroduced | undefined,
  shipped: readonly Shipped<{ introduced: Introduced | CoreIntroduced }>[],
  revision: number,
) {
  return (item: Item): number => {
    for (const { entry } of shipped) {
      const since = revisionOf(entry.introduced, item)
      if (since !== undefined) return since
    }
    const since = base === undefined ? undefined : revisionOf(base, item)
    return since === undefined || shipped.some(each => each.revision >= since) ? revision : since
  }
}

export function planLock(base: Lock, specs: Specs, released: Released): Plan {
  const entries: EntryPlan[] = []

  const coreNow = coreSurface(specs.core)
  const coreSha = coreFingerprint(specs.core)
  const coreRevision = revisionFor(base.core, released.core, entry => entry.sha256 === coreSha)
  const coreList = coreItems(coreNow)
  const core = {
    revision: coreRevision,
    sha256: coreSha,
    surface: coreNow,
    introduced: historyOf(
      emptyCoreIntroduced(),
      coreList,
      sinceIn(base.core.introduced, released.core, coreRevision),
    ),
  }
  const listed = new Set(specs.specs.map(spec => spec.capability))
  const gone = Object.keys(base.capabilities).filter(name => !listed.has(name))
  // What each entry takes away from the base, which is refused if a release shipped it.
  const cuts = new Map<string, string[]>([
    [
      'core',
      [
        ...coreNarrowing(base.core.surface, coreNow),
        ...gone.map(name => `the capability ${name} is gone`),
      ],
    ],
  ])
  entries.push({
    name: 'core',
    from: base.core.revision,
    to: coreRevision,
    added: added(coreList, base.core.introduced, coreRevision),
    changes: coreChanges(base.core.surface, coreNow),
    refused: [],
    review: manifestCapsMoved('core', base.core.surface, specs.core),
    narrows: false,
  })

  const capabilities: Record<string, LockEntry> = {}
  for (const spec of specs.specs) {
    const name = spec.capability
    const old = base.capabilities[name]
    const shipped = shippedBy(released, name)
    const now = { surface: surface(spec, specs.core), policy: policy(spec, specs.core) }
    const sha256 = contractSha(now)
    const revision = revisionFor(old, shipped, entry => entry.sha256 === sha256)
    const before = [...(old === undefined ? [] : [old]), ...shipped.map(each => each.entry)]
    const items = [
      ...capabilityItems(now.surface, Object.keys(now.policy.limits)),
      ...childrenItems(now.surface, block =>
        before.some(
          ({ surface: had, introduced }) =>
            had.blocks?.[block]?.children === 'none' ||
            introduced.props?.[block]?.children !== undefined,
        ),
      ),
    ]
    capabilities[name] = {
      revision,
      sha256,
      ...now,
      introduced: historyOf(emptyIntroduced(), items, sinceIn(old?.introduced, shipped, revision)),
    }
    cuts.set(name, old === undefined ? [] : entryNarrowing(old, now))
    entries.push({
      name,
      from: old?.revision,
      to: revision,
      added: added(items, old?.introduced, revision),
      changes: old === undefined ? [] : changes(old.surface, old.policy, now.surface, now.policy),
      refused: [],
      review: [
        ...(old === undefined
          ? []
          : [
              ...policyChanges(old.surface, old.policy, now.surface, now.policy),
              ...widerCalls(old.surface, now.surface, now.policy),
              ...newSignalKeys(old.surface, now.surface),
              ...manifestCapsMoved(name, { ...old.policy, enums: old.surface.enums }, spec),
            ]),
        ...skippedTargets(old?.policy, spec, now.policy, capabilityModel(spec, specs.core)),
      ],
      narrows: old !== undefined && openedEnums(old.surface, now.surface).length > 0,
    })
  }

  const lock = { generatedBy, lockVersion, core, capabilities }
  const found = releasedBreaches(released, lock)
  for (const entry of entries) {
    const taken = cuts.get(entry.name) ?? []
    entry.narrows ||= taken.length > 0
    if (entry.name === 'ui') entry.narrows ||= uiRefused(base.capabilities, capabilities).length > 0
    entry.refused = found.filter(each => each.name === entry.name).map(each => each.line)
    const refused = new Set(entry.refused.map(breachKey))
    entry.review.unshift(
      ...taken.filter(line => !refused.has(breachKey(line))).map(line => `unreleased: ${line}`),
    )
  }
  const breaches = found.map(({ name, line, shipped }) => `${specFile(name)}: ${line} (${shipped})`)
  return { lock, entries, breaches }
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
