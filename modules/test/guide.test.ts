// The parts of the framework's guides an author copies: the manifests and sample data they show
// pass the build's own checks, and the steps from 1.7.0 name the versions, the Node and the
// settings a new module has, so an author who follows them ends up where the scaffold starts.
import assert from 'node:assert/strict'
import { mkdtempSync, readdirSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { test } from 'vitest'

import { moduleManifest, scaffold } from '../create-module/src/scaffold.ts'
import { FRAMEWORK, versions } from '../create-module/src/versions.ts'
import { checkManifest } from '../framework/src/build/manifest.ts'
import { checkSampleData } from '../framework/src/build/sample-data.ts'

const guides = join(import.meta.dirname, '..', 'framework', 'guides')
const read = (name: string) => readFileSync(join(guides, name), 'utf8')

// Each JSON block in the text. One that shows a single member of a file has no braces of its own.
function jsonBlocks(text: string): Record<string, unknown>[] {
  return [...text.matchAll(/^ *```json\n(.*?)^ *```/gms)].map(([, block = '']) => {
    const json = block.trim().replace(/,$/, '')
    return JSON.parse(json.startsWith('{') ? json : `{${json}}`)
  })
}

test('theManifestsAndSampleDataTheGuidesShowPassTheBuildsChecks', () => {
  const steps = 'releasing.md'
  const blocks = readdirSync(guides).flatMap(name => (name === steps ? [] : jsonBlocks(read(name))))
  const minimal = join(import.meta.dirname, '../framework/recipes/minimal/bifrost-module.json')
  const starter = JSON.parse(readFileSync(minimal, 'utf8'))
  const base = moduleManifest(starter, 'my-module', 'My module')
  const manifests = blocks.filter(each => 'framework' in each)
  const permissions = blocks.flatMap(each => {
    if ('permissions' in each && !('framework' in each)) return [each.permissions]
    return 'reason' in each ? [[each]] : []
  })
  const samples = blocks.filter(each => each.version === 1)
  assert.deepEqual([manifests.length, permissions.length, samples.length], [1, 2, 2])
  for (const manifest of manifests) checkManifest(manifest)
  for (const each of permissions) checkManifest({ ...base, permissions: each })
  for (const sample of samples) checkSampleData(sample)
})

// Somebody adding a module by hand copies this one, so it has to be the scaffold's own.
test('theTsconfigTheGuideShowsIsTheScaffolds', () => {
  const own = join(import.meta.dirname, '..', 'create-module', 'template', 'tsconfig.json')
  const [shown] = jsonBlocks(read('start.md')).filter(each => 'extends' in each)
  assert.deepEqual(shown, JSON.parse(readFileSync(own, 'utf8').replace(/^\/\/.*$/gm, '')))
})

test('theStepsFrom170EndWhereANewModuleStarts', async t => {
  const root = mkdtempSync(join(tmpdir(), 'module-guide-'))
  t.onTestFinished(() => rmSync(root, { recursive: true, force: true }))
  const folder = join(root, 'my-module')
  await scaffold({ folder, framework: '1.0.0' })
  const made = JSON.parse(readFileSync(join(folder, 'package.json'), 'utf8'))
  const release = readFileSync(join(folder, '.github', 'workflows', 'release.yml'), 'utf8')

  const guide = read('releasing.md')
  const start = guide.indexOf('\n## Moving a module on from 1.7.0\n')
  assert.ok(start >= 0, 'the guide has no steps from 1.7.0')
  const steps = guide.slice(start, guide.indexOf('\nTwo things in your own code', start))
  const [changes, settings] = jsonBlocks(steps)
  const { [FRAMEWORK]: _, ...dependencies } = made.dependencies
  const { '@biomejs/biome': biome, ...devDependencies } = made.devDependencies
  assert.equal(biome, versions['@biomejs/biome'])
  assert.deepEqual(changes, {
    engines: made.engines,
    scripts: { test: made.scripts.test },
    dependencies,
    devDependencies,
  })
  assert.deepEqual(settings, { extends: `${FRAMEWORK}/tsconfig.module.json` })
  const node = made.engines.node.replace('>=', '')
  assert.ok(steps.includes(`Install Node ${node} or later`), node)
  const [major] = node.split('.')
  assert.equal(release.split(`node-version: "${major}"\n          check-latest: true`).length, 3)
  assert.ok(steps.includes(`change \`node-version\` to \`"${major}"\``), major)
})
