// Holds the shared pack in pack-first.ts to what the tests that read it rely on: a rerun in watch
// mode reads what was packed for it, even when a package's name or version has changed, and the
// folder stays until the last project has finished with it and never outlives a failed pack. The
// packing itself is a stand-in here, as only pack-first.ts runs the real pack.ts.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { join } from 'node:path'

import { beforeEach, test, vi } from 'vitest'
import type { TestProject, TestSpecification } from 'vitest/node'

import type { Tarballs } from './pack-first.ts'
import { shareTarballs } from './pack-first.ts'

const workspace = join(import.meta.dirname, '..')

// A temp folder of the test's own, so what's left in it is only ever this test's. It's inside the
// workspace, so the Vitest one test starts there resolves.
let temp = ''
beforeEach(t => {
  temp = mkdtempSync(join(workspace, 'pack-first-'))
  vi.stubEnv('TMPDIR', temp)
  t.onTestFinished(() => rmSync(temp, { recursive: true, force: true }))
})

// Stands in for a project: what it was given last, and its rerun hooks.
function projectOf(name: string) {
  const given: { packed?: Tarballs } = {}
  const hooks: ((specifications: TestSpecification[]) => unknown)[] = []
  const project = {
    name,
    provide: (_: string, value: Tarballs) => {
      given.packed = value
    },
    onTestsRerun: (hook: (typeof hooks)[number]) => void hooks.push(hook),
  } as unknown as TestProject
  return { project, given, hooks }
}

// Packs two tarballs named after a version, which the test moves on.
function packer() {
  const state = { version: 1, packs: 0 }
  const pack = (out: string): Tarballs => {
    state.packs += 1
    const [framework = '', create = ''] = ['framework', 'create'].map(name => {
      const path = join(out, `${name}-${state.version}.tgz`)
      writeFileSync(path, '')
      return path
    })
    return { framework, create, printed: `${framework}\n${create}\n` }
  }
  return { state, pack }
}

const rerun = (hooks: ReturnType<typeof projectOf>['hooks'], ...projects: TestProject[]) => {
  for (const hook of hooks) hook(projects.map(project => ({ project }) as TestSpecification))
}

test('theFolderStaysUntilTheLastProjectHasFinished', () => {
  for (const firstOut of [0, 1]) {
    const { state, pack } = packer()
    const users = [projectOf('one'), projectOf('two')]
    const done = users.map(({ project }) => shareTarballs(project, pack))
    assert.equal(state.packs, 1)
    const { framework = '' } = users[0]?.given.packed ?? {}
    assert.equal(users[1]?.given.packed?.framework, framework)
    done[firstOut]?.()
    // Finishing twice doesn't stand in for the other project.
    done[firstOut]?.()
    assert.ok(existsSync(framework), 'the folder went while a project still used it')
    done[1 - firstOut]?.()
    assert.deepEqual(readdirSync(temp), [])
  }
})

test('aFirstPackThatFailsLeavesNoFolder', () => {
  const { project } = projectOf('one')
  const fail = () => {
    throw new Error('the pack failed')
  }
  assert.throws(() => shareTarballs(project, fail), /the pack failed/)
  assert.deepEqual(readdirSync(temp), [])
  // The next set-up starts afresh.
  const { state, pack } = packer()
  shareTarballs(project, pack)()
  assert.equal(state.packs, 1)
})

test('aProjectThatJoinsAfterARerunGetsAFreshPack', t => {
  const { state, pack } = packer()
  const [one, two] = [projectOf('one'), projectOf('two')]
  t.onTestFinished(shareTarballs(one.project, pack))
  // This rerun reaches neither project, so there's nothing to pack for yet.
  rerun(one.hooks, projectOf('other').project)
  assert.equal(state.packs, 1)
  state.version = 2
  t.onTestFinished(shareTarballs(two.project, pack))
  assert.ok(two.given.packed?.framework.endsWith('framework-2.tgz'))
  assert.deepEqual(one.given.packed, two.given.packed)
})

test('aRerunWhosePackFailsStopsBeforeAnyTest', t => {
  const { pack } = packer()
  const one = projectOf('one')
  let fails = false
  t.onTestFinished(
    shareTarballs(one.project, out => {
      if (fails) throw new Error('the pack failed')
      return pack(out)
    }),
  )
  fails = true
  assert.throws(() => rerun(one.hooks, one.project), /the pack failed/)
})

// The same through Vitest itself, in a process of its own with two projects sharing the pack: the
// first run reads version 1, then a rerun reads version 2, though version 1's tarballs are still
// there, and closing Vitest takes the folder away. The inject in the test it writes has double
// quotes, as vitest-config.test.ts looks for the real readers by single ones.
test('aRerunInVitestReadsThePackagesNewTarballs', () => {
  const log = join(temp, 'read.log')
  const version = join(temp, 'version')
  mkdirSync(join(temp, 'tmp'))
  const set = `
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { shareTarballs } from ${JSON.stringify(join(import.meta.dirname, 'pack-first.ts'))}
export default project => shareTarballs(project, out => {
  const path = join(out, readFileSync(${JSON.stringify(version)}, 'utf8') + '.tgz')
  writeFileSync(path, '')
  return { framework: path, create: path, printed: path }
})
`
  const reads = `
import { appendFileSync, existsSync } from 'node:fs'
import { basename } from 'node:path'
import { inject, test } from 'vitest'
test('reads', ({ task }) => {
  const { framework } = inject("packed")
  const line = [task.file.projectName, basename(framework), existsSync(framework)].join(' ')
  appendFileSync(${JSON.stringify(log)}, line + '\\n')
})
`
  const drive = `
import { readdirSync, writeFileSync } from 'node:fs'
import { createVitest } from 'vitest/node'
const project = name => ({ test: { name, include: ['reads.test.ts'], globalSetup: ['./set.ts'] } })
const root = ${JSON.stringify(temp)}
const test = { projects: [project('one'), project('two')], maxWorkers: 1 }
const vitest = await createVitest('test', { root, config: false, watch: false }, { test })
await vitest.start()
writeFileSync(${JSON.stringify(version)}, '2')
await vitest.rerunTestSpecifications(await vitest.globTestSpecifications())
await vitest.close()
const left = readdirSync(${JSON.stringify(join(temp, 'tmp'))})
console.log('left: ' + left.filter(name => name.startsWith('bifrost-packed-')).length)
`
  writeFileSync(version, '1')
  writeFileSync(join(temp, 'set.ts'), set)
  writeFileSync(join(temp, 'reads.test.ts'), reads)
  writeFileSync(join(temp, 'drive.ts'), drive)
  const env = Object.fromEntries(
    Object.entries(process.env).filter(([name]) => !name.startsWith('VITEST')),
  )
  const done = spawnSync(process.execPath, [join(temp, 'drive.ts')], {
    cwd: temp,
    env: { ...env, TMPDIR: join(temp, 'tmp'), NO_COLOR: '1' },
    encoding: 'utf8',
    timeout: 50_000,
  })
  const output = done.stdout + done.stderr
  assert.equal(done.status, 0, output)
  assert.deepEqual(readFileSync(log, 'utf8').trim().split('\n').sort(), [
    'one 1.tgz true',
    'one 2.tgz true',
    'two 1.tgz true',
    'two 2.tgz true',
  ])
  assert.match(output, /left: 0/)
})
