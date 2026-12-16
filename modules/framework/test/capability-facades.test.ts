// Pins what the generator writes for each capability to the framework's hand-written values that
// modules use today: each client limit to limits, each refusal code to refusalCodes in its order,
// each refusal text to refusalTexts and each call's permission to callPermissions. A spec that
// drifts from today's framework fails here, until each capability's step 8 part makes the
// hand-written values from the generated ones. Node runs this file as it is:
// node --test 'test/*.test.ts'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'

import { loadSpecs } from '../../protocol/src/check.ts'
import { limits, refusalCodes } from '../src/client/calls.ts'
import { bifrostDataLimits, bifrostDataRefusalCodes } from '../src/client/generated/bifrost-data.ts'
import { discussLimits, discussRefusalCodes } from '../src/client/generated/discuss.ts'
import { jobsLimits, jobsRefusalCodes } from '../src/client/generated/jobs.ts'
import { linksLimits, linksRefusalCodes } from '../src/client/generated/links.ts'
import { notifyLimits, notifyRefusalCodes } from '../src/client/generated/notify.ts'
import { slackLimits, slackRefusalCodes } from '../src/client/generated/slack.ts'
import { storageLimits, storageRefusalCodes } from '../src/client/generated/storage.ts'
import {
  bifrostDataCallPermissions,
  bifrostDataRefusalTexts,
} from '../src/testing/generated/bifrost-data.ts'
import { discussCallPermissions, discussRefusalTexts } from '../src/testing/generated/discuss.ts'
import { jobsCallPermissions, jobsRefusalTexts } from '../src/testing/generated/jobs.ts'
import {
  linksCallPermissions,
  linksRefusalTexts,
  openLinksTarget,
} from '../src/testing/generated/links.ts'
import { notifyCallPermissions, notifyRefusalTexts } from '../src/testing/generated/notify.ts'
import { slackCallPermissions, slackRefusalTexts } from '../src/testing/generated/slack.ts'
import { storageCallPermissions, storageRefusalTexts } from '../src/testing/generated/storage.ts'
import { callPermissions, refusalTexts } from '../src/testing/sample.ts'
import { findLet, readSwift } from './swift-source.ts'

// What the generator wrote for each spec core.json lists.
const generated = [
  {
    capability: 'storage',
    limits: storageLimits,
    codes: storageRefusalCodes,
    texts: storageRefusalTexts,
    permissions: storageCallPermissions,
  },
  {
    capability: 'notify',
    limits: notifyLimits,
    codes: notifyRefusalCodes,
    texts: notifyRefusalTexts,
    permissions: notifyCallPermissions,
  },
  {
    capability: 'bifrost-data',
    limits: bifrostDataLimits,
    codes: bifrostDataRefusalCodes,
    texts: bifrostDataRefusalTexts,
    permissions: bifrostDataCallPermissions,
  },
  {
    capability: 'jobs',
    limits: jobsLimits,
    codes: jobsRefusalCodes,
    texts: jobsRefusalTexts,
    permissions: jobsCallPermissions,
  },
  {
    capability: 'discuss',
    limits: discussLimits,
    codes: discussRefusalCodes,
    texts: discussRefusalTexts,
    permissions: discussCallPermissions,
  },
  {
    capability: 'slack',
    limits: slackLimits,
    codes: slackRefusalCodes,
    texts: slackRefusalTexts,
    permissions: slackCallPermissions,
  },
  {
    capability: 'links',
    limits: linksLimits,
    codes: linksRefusalCodes,
    texts: linksRefusalTexts,
    permissions: linksCallPermissions,
  },
]

const repo = join(import.meta.dirname, '..', '..', '..')

test('everySpecIsPinned', () => {
  const core = JSON.parse(readFileSync(join(repo, 'modules/protocol/core.json'), 'utf8')) as {
    capabilities: string[]
  }
  assert.deepEqual(
    generated.map(each => each.capability),
    core.capabilities,
  )
})

test('eachLimitIsTodays', () => {
  for (const each of generated) {
    for (const [name, value] of Object.entries(each.limits)) {
      assert.ok(Object.hasOwn(limits, name), `${each.capability}: limits has no ${name}`)
      assert.equal(value, limits[name as keyof typeof limits], `${each.capability}: ${name}`)
    }
  }
})

// A spec's codes are some of today's, in today's order.
test('eachRefusalCodeIsTodaysInItsOrder', () => {
  for (const each of generated) {
    const places = each.codes.map(code => (refusalCodes as readonly string[]).indexOf(code))
    assert.ok(!places.includes(-1), `${each.capability}: ${each.codes.join(', ')}`)
    assert.deepEqual(places, [...places].sort((a, b) => a - b), each.capability)
  }
})

// refusalTexts has only the codes the sample answers give, so a text is compared only for those.
test('eachRefusalTextIsTodays', () => {
  for (const each of generated) {
    for (const [code, text] of Object.entries(each.texts)) {
      if (!Object.hasOwn(refusalTexts, code)) continue
      assert.equal(text, refusalTexts[code as keyof typeof refusalTexts], code)
    }
  }
})

test('eachCallNeedsTodaysPermission', () => {
  for (const each of generated) {
    for (const [call, permission] of Object.entries(each.permissions)) {
      assert.ok(Object.hasOwn(callPermissions, call), `callPermissions has no ${call}`)
      assert.equal(permission, callPermissions[call as keyof typeof callPermissions], call)
    }
  }
})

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
