// What an author's editor shows on bifrost: each call's doc, where a module reads it, which is on
// the type the package ships for bifrost rather than on the generated client it's made from.
// TypeScript leaves the comments behind when it works a type out into another file's
// declarations, so calls.ts has to name each member's type. It reads lib/, so pnpm build has to
// have run. Vitest runs this file as it is: pnpm exec vitest run
// framework/test/editor-docs.test.ts, from modules/.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import type { Symbol as Declared, Type } from 'typescript/sync'
import { API, ModuleKind, ModuleResolutionKind } from 'typescript/sync'
import { onTestFinished, test } from 'vitest'

const framework = join(import.meta.dirname, '..')

test('everyCallOnBifrostShowsItsDoc', () => {
  const { operations } = JSON.parse(
    readFileSync(join(framework, 'src/reference/generated/protocol.json'), 'utf8'),
  ) as { operations: Record<string, { doc: string[] }> }
  const api = new API({ cwd: framework })
  onTestFinished(() => api.close())
  const index = join(framework, 'lib', 'index.d.ts')
  const snapshot = api.createSnapshot({
    createPrograms: [
      {
        rootFiles: [index],
        compilerOptions: {
          strict: true,
          noEmit: true,
          skipLibCheck: true,
          module: ModuleKind.NodeNext,
          moduleResolution: ModuleResolutionKind.NodeNext,
          types: [],
        },
      },
    ],
  })
  onTestFinished(() => snapshot.dispose())
  const [program] = snapshot.operation.createdPrograms
  const checker = program && snapshot.getProject(program.id)?.checker
  assert.ok(checker !== undefined)
  const file = checker.getSymbolOfSourceFile(index)
  assert.ok(file !== undefined, 'lib/ is built')
  const exported = checker.getExportsOfModule(file).find(each => each.name === 'bifrost')
  assert.ok(exported !== undefined)
  const bifrost = checker.getTypeOfSymbol(checker.getAliasedSymbol(exported))
  const silent: string[] = []
  for (const [path, { doc }] of Object.entries(operations)) {
    let type: Type = bifrost
    let shown = ''
    for (const name of path.split('.').slice(1)) {
      const members: readonly Declared[] = checker.getPropertiesOfType(type)
      const member = members.find(each => each.name === name)
      assert.ok(member !== undefined, path)
      shown = checker.getDocumentationCommentOfSymbol(member)
      type = checker.getNonNullableType(checker.getTypeOfSymbol(member))
    }
    if (shown.replace(/\s+/g, ' ').trim() !== doc.join(' ')) silent.push(path)
  }
  assert.deepEqual(silent, [])
  assert.ok(Object.keys(operations).length >= 12)
})
