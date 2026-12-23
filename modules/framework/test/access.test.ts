// Holds client/access.ts to what it describes: each hook to the calls it really makes, seen where
// the host would take them, and each block to the permission Bifrost's own Swift reads before a
// press of it does anything. A new hook, or a new block that reaches past its panel, fails here
// until access.ts says what it needs. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/access.test.ts, from modules/.
import assert from 'node:assert/strict'
import { readdirSync, readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import React from 'react'

import { describe, test } from 'vitest'

import { blocks } from '../src/blocks/schema.ts'
import type { BlockAccess } from '../src/client/access.ts'
import { blockAccess, hookCalls, hooksGivenACall } from '../src/client/access.ts'
import { catalogue } from '../src/client/generated/catalogue.ts'
import * as client from '../src/client/index.ts'
import { createRoot } from '../src/renderer/renderer.ts'
import { record, settle } from './harness.ts'
import { readCases, readSwift } from './swift-source.ts'

const framework = join(import.meta.dirname, '..')
const {
  useCall,
  useDiscuss,
  useFocus,
  useModuleJob,
  useNotify,
  usePanels,
  useRefresh,
  useSlack,
  useSlackChannels,
  useSlackUser,
  useStorage,
} = client

const paths = new Map<string, string>(
  Object.entries(catalogue.calls).map(([path, { wire }]) => [wire, path]),
)

// Each hook used in full: what a component runs on every render, and then everything the hook
// handed back that makes a call.
const uses: Record<string, () => (() => unknown) | undefined> = {
  useCall: () => useCall(client.bifrost.usage).reload,
  useDiscuss: () => {
    const { request } = useDiscuss()
    return () => request('Tidy up')
  },
  useFocus: () => {
    useFocus(() => {})
    return undefined
  },
  useModuleJob: () => {
    const { run } = useModuleJob()
    return () => run({ prompt: 'Sum it up.' })
  },
  useNotify: () => {
    const notify = useNotify()
    return () => notify('Done')
  },
  usePanels: () => {
    usePanels()
    return undefined
  },
  useRefresh: () => {
    useRefresh(() => {})
    return undefined
  },
  useSlack: () => {
    useSlack('C0123ABCD')
    return undefined
  },
  useSlackChannels: () => {
    useSlackChannels()
    return undefined
  },
  useSlackUser: () => {
    useSlackUser('U0123ABCD')
    return undefined
  },
  useStorage: () => {
    const [, set] = useStorage('note', '')
    return () => set('hello')
  },
}

// The least each hook takes without an error of its own.
const answers: Record<string, unknown> = {
  'slack.channels': [],
  'slack.history': { messages: [], fetchedAt: null, pending: false },
}

test('everyPublicHookIsListed', () => {
  const hooks = Object.keys(client).filter(name => /^use[A-Z]/.test(name))
  assert.deepEqual([...Object.keys(hookCalls), ...hooksGivenACall].sort(), hooks.sort())
  assert.deepEqual(Object.keys(uses).sort(), hooks.sort())
})

test.each(Object.keys(uses))('%s makes the calls listed for it', async name => {
  const host = globalThis as { __bifrostCall?: (wire: string) => Promise<unknown> }
  const made = new Set<string>()
  host.__bifrostCall = wire => {
    made.add(paths.get(wire) ?? wire)
    return Promise.resolve(answers[wire] ?? null)
  }
  let act: (() => unknown) | undefined
  // biome-ignore lint/correctness/noComponentHookFactories: made by the test, not inside a render
  function Probe() {
    act = uses[name]?.()
    return null
  }
  record()
  const root = createRoot()
  root.render(React.createElement(Probe))
  await settle()
  await act?.()
  await settle()
  root.render(null)
  // One that's given its call makes that one and no other.
  const given = { ...hookCalls, useCall: ['bifrost.usage'] }
  assert.deepEqual([...made].sort(), [...given[name as keyof typeof given]].sort())
})

// The test above can only see a call it makes happen, so every call the hooks' code names, comments
// aside, has to be one of the listed ones too.
test('noHookFileNamesACallThatIsntListed', () => {
  const named = ['hooks.ts', 'panels.ts', 'slack.ts', 'stored-values.ts'].flatMap(file =>
    readFileSync(join(framework, 'src', 'client', file), 'utf8')
      .split('\n')
      .filter(line => !/^\s*(?:\/\/|\/?\*)/.test(line))
      .flatMap(line => [...line.matchAll(/\bbifrost\.\w+(?:\.\w+)?/g)].map(([path]) => path)),
  )
  assert.deepEqual([...new Set(named)].sort(), [...new Set(Object.values(hookCalls).flat())].sort())
})

describe('eachBlockNeedsWhatBifrostReads', () => {
  const ui = 'Heimdall/UI/Blocks'
  const hub = readSwift('Heimdall/UI/ModuleHub.swift')
  const permissions = new Map(
    readCases(
      readSwift('Heimdall/Model/Capabilities/Capabilities.generated.swift'),
      'ModulePermission',
    ).map(({ name, value }) => [name, value]),
  )
  // The body of one of the hub's functions, by the text its declaration starts with.
  const body = (start: string) => {
    const text = hub.text.slice(hub.text.indexOf(start))
    assert.ok(text.startsWith(start), `ModuleHub has no ${start}`)
    return text.slice(0, text.indexOf('\n    }\n'))
  }
  const permission = (name: string | undefined) => {
    const id = permissions.get(name ?? '')
    assert.ok(id, `${name} isn't a permission`)
    return id
  }

  // A block whose press goes to Bifrost rather than the module takes a sink of its own from the
  // panel. One that tells the module about a press takes moduleEvents, which needs nothing.
  test('theBlocksThatReachPastThePanel', () => {
    const folder = join(framework, '..', '..', 'Packages', 'Bifrost', 'Sources', ui)
    const views = readdirSync(folder).flatMap(file => {
      const { text } = readSwift(`${ui}/${file}`)
      return [...text.matchAll(/struct (\w+): View \{([\s\S]*?)\n\}/g)]
        .filter(([, , inside]) => /@Environment\(\\\.module(?!Events\b)\w+\)/.test(inside ?? ''))
        .map(([, view]) => view)
    })
    const drawn = readSwift(`${ui}/BlockView.swift`).text
    const kinds = new Map(
      readCases(readSwift('Heimdall/Model/Capabilities/Blocks.generated.swift'), 'BlockKind').map(
        each => [each.name, each.value],
      ),
    )
    const reaching = views.map(view => {
      const kind = new RegExp(`case \\.(\\w+): ${view}\\(`).exec(drawn)?.[1]
      return kinds.get(kind ?? '')
    })
    assert.deepEqual(reaching.sort(), Object.keys(blockAccess).sort())
  })

  test('discussButton', () => {
    const read = [...body('package func canDiscuss').matchAll(/grants\.has\(\.(\w+)/g)]
    assert.deepEqual(blockAccess.DiscussButton, [{ permission: permission(read[0]?.[1]) }])
    assert.equal(read.length, 1)
  })

  test('sourceLink', () => {
    const sample = body('package func canOpenLink')
    const asked = [...sample.matchAll(/case \.(\w+)[^:]*:\s*return asks\(\.(\w+)\)/g)]
    // The props each target comes from, as SourceLinkTarget.of matches (href, slack).
    const rule = readSwift('Heimdall/Model/LinkRule.swift').text
    assert.match(rule, /func of\(href: WireValue\?, slack: WireValue\?\)/)
    assert.match(rule, /case \(\.string\(let text\)\?, nil\): .*SourceLinkTarget\.web\)/)
    assert.match(rule, /case \(nil, let ref\?\): slackRef\(ref\)/)
    const props: Record<string, string> = { web: 'href', slack: 'slack' }
    const wanted: BlockAccess[] = asked.map(([, target, name]) => ({
      permission: permission(name),
      prop: props[target ?? ''],
    }))
    assert.deepEqual(blockAccess.SourceLink, wanted)
    assert.deepEqual(blocks.SourceLink.exactlyOne, Object.values(props))

    // That's sample mode, which has no grants to read. A real press reads the same two.
    const core = readSwift('Heimdall/Services/HeimdallCore.swift').text
    const web = readSwift('Heimdall/Model/ModuleRecord.swift').text
    assert.match(core, /func slackLink\([^{]*\{[^}]*?grants\.has\(\.slackRead,/)
    assert.match(web, /func allowedHosts\([^{]*\{[^}]*?grants\.has\(\.openLinks,/)
  })
})

test('everyCallAndPermissionNamedIsOneTheCatalogueHas', () => {
  for (const path of Object.values(hookCalls).flat()) {
    assert.ok(Object.hasOwn(catalogue.calls, path), path)
  }
  const known = Object.values(catalogue.capabilities).flatMap(each => Object.keys(each.permissions))
  for (const { permission } of Object.values(blockAccess).flat()) {
    assert.ok(known.includes(permission), permission)
  }
})

// It's for tools, so nothing a module's bundle starts from reaches it.
test('aModuleNeverCarriesIt', () => {
  const reached = new Set<string>()
  const follow = (file: string) => {
    if (reached.has(file)) return
    reached.add(file)
    const imports = readFileSync(file, 'utf8').matchAll(/\bfrom\s*'(\.[^']+\.ts)'/g)
    for (const [, path = ''] of imports) follow(join(dirname(file), path))
  }
  follow(join(framework, 'src', 'index.ts'))
  assert.ok(reached.has(join(framework, 'src', 'client', 'hooks.ts')))
  assert.ok(!reached.has(join(framework, 'src', 'client', 'access.ts')))
})
