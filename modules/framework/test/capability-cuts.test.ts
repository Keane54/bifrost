// Pins each number a capability spec shares with a value Heimdall keeps by hand rather than from
// the generator, so raising either one alone fails: a list answer's most and the cut Heimdall makes
// to it, and the most targets a permission can have and the caps on a record and a manifest.
// Everything else a spec says is generated on both sides. Vitest runs this file as it is:
// pnpm exec vitest run framework/test/capability-cuts.test.ts, from modules/.
import assert from 'node:assert/strict'
import { join } from 'node:path'

import { test } from 'vitest'

import { loadSpecs } from '../../protocol/src/check.ts'
import { openLinksTarget } from '../src/testing/generated/links.ts'
import { findLet, readSwift } from './swift-source.ts'

const repo = join(import.meta.dirname, '..', '..', '..')

// The most rows a list answer can hold is the cut Heimdall makes to it, which for sessions.list is
// SessionSummary.listRows, so raising either one alone fails here. Every answer with a most of its
// own has to be in cuts, so a new one can't go unpinned.
test('eachListsMostIsHeimdallsCut', () => {
  const cuts: Record<string, unknown> = {
    'sessions.list': findLet(readSwift('Heimdall/Model/BifrostData.swift'), 'listRows'),
  }
  const pinned: string[] = []
  for (const spec of loadSpecs(join(repo, 'modules', 'protocol')).specs) {
    for (const [name, call] of Object.entries(spec.calls)) {
      const answer = call.answer
      if (typeof answer !== 'object' || !('list' in answer)) continue
      if (typeof answer.most !== 'number') continue
      assert.ok(Object.hasOwn(cuts, name), `${name} has no cut to pin its most to`)
      assert.equal(answer.most, cuts[name], name)
      pinned.push(name)
    }
  }
  assert.deepEqual(pinned, Object.keys(cuts))
})

// The most channels slack-read can be given is ModuleRecord.mostChannels, which caps a record's
// chosen channels, the picker's ticks and a sample's channel list, so raising either alone fails.
test('slackReadsMostIsARecordsMost', () => {
  const slack = loadSpecs(join(repo, 'modules', 'protocol')).specs.find(
    spec => spec.capability === 'slack',
  )
  const most = slack?.permissions['slack-read']?.target?.most
  assert.equal(most, findLet(readSwift('Heimdall/Model/ModuleRecord.swift'), 'mostChannels'))
})

// The most hosts open-links can name is LinkHost.most, which caps a manifest's hosts as Bifrost
// loads it and as the build checks it, so raising either alone fails.
test('openLinksMostIsLinkHostsMost', () => {
  const links = loadSpecs(join(repo, 'modules', 'protocol')).specs.find(
    spec => spec.capability === 'links',
  )
  const target = links?.permissions['open-links']?.target
  const most = findLet(readSwift('Heimdall/Model/LinkHost.swift'), 'most')
  assert.equal(target?.most, most)
  assert.equal(openLinksTarget.most, most)
  assert.deepEqual([target?.kind, target?.chosenBy], ['hosts', 'manifest'])
})
