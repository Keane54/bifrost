// The modules this repo ships ask for every permission they need, and BF-CAP-007 agrees: the
// recipes and the starters as an author would have them, the host check's three modules, and the
// ones the app's tests install. An author copies these, so a warning here would be wrong either
// way. Two of the installed ones make a call they don't ask for on purpose, to see Bifrost refuse
// it, and those are the only warnings. With their permissions taken out, each one is warned about,
// so a check that found nothing at all wouldn't pass. It reads the built framework, so pnpm build
// comes first. Vitest runs this file as it is: pnpm exec vitest run
// test/shipped-permissions.test.ts, from modules/.
import assert from 'node:assert/strict'
import {
  cpSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { onTestFinished, test } from 'vitest'

import { starters } from '../create-module/src/scaffold.ts'
import {
  frameworkAccess,
  frameworkCatalogue,
  frameworkSdk,
  ModuleCompiler,
} from '../framework/src/build/compiler/index.ts'
import { moduleFrom } from '../scripts/recipes.ts'

const modules = join(import.meta.dirname, '..')
const recipes = join(modules, 'framework', 'recipes')
const appFixtures = join(modules, '..', 'Packages/Bifrost/Tests/HeimdallTests/Fixtures')
const manifest = 'bifrost-module.json'

interface Shipped {
  readonly name: string
  readonly from: string
  readonly file?: string
  readonly entry?: string
}

const shipped: readonly Shipped[] = [
  ...readdirSync(recipes).map(name => ({ name: `recipe ${name}`, from: join(recipes, name) })),
  ...starters.map(name => ({
    name: `starter ${name}`,
    from: join(modules, 'create-module', 'template', 'starters', name),
  })),
  ...readdirSync(join(appFixtures, 'OldClients'), { withFileTypes: true })
    .filter(each => each.isDirectory())
    .map(({ name }) => ({
      name: `installed ${name}`,
      from: join(appFixtures, 'OldClients', name, 'source'),
    })),
  { name: 'the module kept from a release', from: join(modules, 'test/fixtures/released-client') },
  { name: 'installed same-bundle', from: join(modules, 'framework/test/fixtures/same-bundle') },
  ...[
    { file: manifest, entry: 'src/app.tsx' },
    { file: 'demo-module.json', entry: 'src/demo.tsx' },
    { file: 'slack-demo-module.json', entry: 'src/slack-demo.tsx' },
  ].map(own => ({ name: `host check ${own.file}`, from: join(modules, 'host-check'), ...own })),
]

// What a module makes without asking, to see what Bifrost says.
const onPurpose: Readonly<Record<string, readonly string[]>> = {
  'installed eb0222a9': ['SourceLink open-links', 'bifrost.sessions read-sessions'],
  'installed v1.7.0': ['bifrost.usage read-usage'],
}
// What the check can't be sure of: the demo hands these calls to a hook of its own.
const unseen: Readonly<Record<string, readonly string[]>> = {
  'host check demo-module.json': ['read-service-status', 'read-sessions', 'read-usage'],
}
// Lets a job start without a press, which no call needs.
const forNoCall = 'llm-jobs-auto'

test.each(shipped)('$name', async ({ name, from, file = manifest, entry }) => {
  const temp = realpathSync(mkdtempSync(join(tmpdir(), 'bifrost-shipped-')))
  onTestFinished(() => rmSync(temp, { recursive: true, force: true }))
  const source = join(temp, 'source')
  // Without anything built or installed, and with the settings a new module gets.
  const extra = /\/(?:dist[^/]*|node_modules|package\.json|tsconfig\.json)$/
  cpSync(from, source, { recursive: true, filter: path => !extra.test(path) })
  const root = await moduleFrom(source, join(temp, 'module'))
  // The same-bundle fixture is built inside the repo, so it takes the SDK by its path.
  const main = join(root, entry ?? 'src/module.tsx')
  const code = readFileSync(main, 'utf8')
  writeFileSync(main, code.replaceAll('../../../../src/index.ts', frameworkSdk.specifier))
  const compiler = new ModuleCompiler({
    catalogue: frameworkCatalogue,
    sdk: frameworkSdk,
    access: frameworkAccess,
  })
  onTestFinished(() => compiler.close())
  const input = { root, manifest: file, ...(entry === undefined ? {} : { entry }) }
  const missing = async () => {
    const { diagnostics } = await compiler.check(input)
    return diagnostics.flatMap(each => (each.code === 'BF-CAP-007' ? [each] : []))
  }
  const found = (await missing()).map(
    ({ block, call, permission }) => `${block ?? call} ${permission}`,
  )
  assert.deepEqual(found, onPurpose[name] ?? [])

  const { permissions = [], ...rest } = JSON.parse(readFileSync(join(root, file), 'utf8'))
  writeFileSync(join(root, file), JSON.stringify(rest))
  const warned = new Set((await missing()).map(({ permission }) => permission))
  for (const { id } of permissions as readonly { readonly id: string }[]) {
    assert.equal(warned.has(id), id !== forNoCall && !(unseen[name] ?? []).includes(id), id)
  }
})
