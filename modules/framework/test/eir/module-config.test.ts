// Moving a tsconfig made before the SDK's module config onto it, through Eir, on the compiler
// fixture's project with older settings in place of its own: the scaffold's tsconfig from before
// the module config, one with comments and an extends chain, and one whose extends is already a
// list. The module config goes into extends, last, the settings the tsconfig sets itself that
// would override it come out, comments and every other setting stay, a config it extends is named
// and never edited, and one outside the module's folder isn't touched at all. Vitest runs this file
// as it is: pnpm exec vitest run framework/test/eir/module-config.test.ts, from modules/.
import assert from 'node:assert/strict'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'

import { onTestFinished, test } from 'vitest'

import type { Result } from '../../src/eir/index.ts'
import { apply, plan } from '../../src/eir/index.ts'
import { catalogue, project, sdk, tree } from '../module-compiler-fixture.ts'

const t = { onTestFinished }
const options = { catalogue, sdk }
const migrate = { remedy: 'extend-module-config' } as const
const config = '"@bifrost-modules/module-framework/tsconfig.module.json"'

// The scaffold's tsconfig before the module config, with its own target, lib and types.
const scaffold = [
  "// Checks the module's code as Bifrost runs it, with no DOM and no Node, so fetch, document or",
  '// process is a type error.',
  '{',
  '  "compilerOptions": {',
  '    "strict": true,',
  '    "target": "es2022",',
  '    "lib": ["es2022"],',
  '    "types": [],',
  '    "module": "preserve",',
  '    "moduleResolution": "bundler",',
  '    "jsx": "react-jsx",',
  '    "verbatimModuleSyntax": true,',
  '    "noEmit": true,',
  '    "paths": { "~/*": ["./src/*"] }',
  '  },',
  '  "include": ["src"]',
  '}',
  '',
].join('\n')

// A tsconfig that extends one of the module's own beside it, which sets lib, with comments on
// both sides of what changes.
const chained = [
  '{',
  "  // Shared with the module's tests.",
  '  "extends": "./tsconfig.base.json",',
  '  "compilerOptions": {',
  '    "target": "es2022", /* the old default */',
  '    "strict": true,',
  '    "module": "preserve",',
  '    "moduleResolution": "bundler",',
  '    "jsx": "react-jsx",',
  '    "paths": { "~/*": ["./src/*"] }',
  '  },',
  '  "include": ["src"]',
  '}',
  '',
].join('\n')
const base = '{\n  "compilerOptions": {\n    "lib": ["es2022", "dom"]\n  }\n}\n'

function planned(result: Result): Extract<Result, { outcome: 'planned' }> {
  assert.equal(result.outcome, 'planned', JSON.stringify(result))
  return result as Extract<Result, { outcome: 'planned' }>
}

test.each<{
  how: string
  files: Record<string, string>
  after: string
  removes: string[]
  inherited: string[]
}>([
  {
    how: "the scaffold's tsconfig from before the module config",
    files: { 'tsconfig.json': scaffold },
    after: scaffold
      .replace('{\n  "compilerOptions"', `{\n  "extends": ${config},\n  "compilerOptions"`)
      .replace('    "target": "es2022",\n', '')
      .replace('    "lib": ["es2022"],\n', ''),
    removes: ['target', 'lib'],
    inherited: [],
  },
  {
    how: 'a tsconfig with comments and an extends chain',
    files: { 'tsconfig.json': chained, 'tsconfig.base.json': base },
    after: chained
      .replace(
        '"extends": "./tsconfig.base.json"',
        `"extends": ["./tsconfig.base.json", ${config}]`,
      )
      .replace('"target": "es2022", ', ''),
    removes: ['target'],
    inherited: ['lib'],
  },
  {
    how: 'a tsconfig that extends a list',
    files: {
      'tsconfig.json': chained.replace('"./tsconfig.base.json"', '["./tsconfig.base.json"]'),
      'tsconfig.base.json': base,
    },
    after: chained
      .replace(
        '"extends": "./tsconfig.base.json"',
        `"extends": ["./tsconfig.base.json", ${config}]`,
      )
      .replace('"target": "es2022", ', ''),
    removes: ['target'],
    inherited: ['lib'],
  },
])('$how moves onto the module config', async ({ files, after, removes, inherited }) => {
  const root = project(t, { files })
  const before = readFileSync(join(root, 'tsconfig.json'), 'utf8')
  const folder = tree(dirname(root))
  const result = planned(await plan({ root }, migrate, options))
  assert.deepEqual(result.changes, [{ file: 'tsconfig.json', before, after }])
  assert.deepEqual(
    { extends: result.extends, removes: result.removes, inherited: result.inherited },
    { extends: config.slice(1, -1), removes, inherited },
  )
  // The preview reads the new text in place of the file, and no longer asks for the module config.
  assert.equal(
    result.diagnostics.some(each => each.code === 'BF-CAP-005'),
    false,
  )
  assert.deepEqual(tree(dirname(root)), folder)
  // Applied, the file is what the plan said, the config it extends is as it was, and the check
  // afterwards finds what the preview did.
  const applied = await apply({ root }, migrate, { ...options, plan: result.planId })
  assert.equal(applied.outcome, 'applied', JSON.stringify(applied))
  assert.equal(applied.previewed, true)
  assert.equal(readFileSync(join(root, 'tsconfig.json'), 'utf8'), after)
  if ('tsconfig.base.json' in files) {
    assert.equal(readFileSync(join(root, 'tsconfig.base.json'), 'utf8'), base)
  }
  assert.equal((await apply({ root }, migrate, options)).outcome, 'unchanged')
})

// The settings a tsconfig of the fixture needs, and the two the module config replaces, which
// come out wherever they are: target, and a lib with the DOM in it, which brings in the APIs that
// make BF-CAP-005 ask for the module config.
const kept = [
  '"strict": true',
  '"module": "preserve"',
  '"moduleResolution": "bundler"',
  '"jsx": "react-jsx"',
  '"noEmit": true',
  '"paths": { "~/*": ["./src/*"] }',
]
const target = '"target": "es2022"'
const lib = '"lib": ["es2022", "dom"]'

// A tsconfig with compilerOptions as given, each member on a line of its own or all on one line,
// and the same with the module config added, which is what the migration should leave once the
// members it takes out are left out of the second list.
const onLines = (members: readonly string[], extra = '') =>
  [
    '{',
    `  ${extra}"compilerOptions": {`,
    ...members.map((member, index) => `    ${member}${index < members.length - 1 ? ',' : ''}`),
    '  },',
    '  "include": ["src"]',
    '}',
    '',
  ].join('\n')
const onOneLine = (members: readonly string[], extra = '') =>
  `{\n  ${extra}"compilerOptions": { ${members.join(', ')} },\n  "include": ["src"]\n}\n`
const extended = `"extends": ${config},\n  `

test.each<{ how: string; before: string; after: string }>([
  {
    how: 'the last two settings, on lines of their own',
    before: onLines([...kept, target, lib]),
    after: onLines(kept, extended),
  },
  {
    how: 'two settings in the middle, on lines of their own',
    before: onLines([kept[0] ?? '', target, lib, ...kept.slice(1)]),
    after: onLines(kept, extended),
  },
  {
    how: 'the first and the last settings, on lines of their own',
    before: onLines([target, ...kept, lib]),
    after: onLines(kept, extended),
  },
  {
    how: 'the last two settings, on one line',
    before: onOneLine([...kept, target, lib]),
    after: onOneLine(kept, extended),
  },
  {
    how: 'two settings in the middle, on one line',
    before: onOneLine([kept[0] ?? '', target, lib, ...kept.slice(1)]),
    after: onOneLine(kept, extended),
  },
  {
    how: 'the first and the last settings, on one line',
    before: onOneLine([target, ...kept, lib]),
    after: onOneLine(kept, extended),
  },
  {
    how: 'lib, then a line of comment, then target last',
    before: onLines([...kept, lib, target]).replace(`    ${target}`, `    // why\n    ${target}`),
    after: onLines(kept, extended).replace('\n  },', '\n    // why\n  },'),
  },
  {
    how: 'the last two settings with comments after them and a trailing comma',
    before: onLines([...kept, target, lib])
      .replace(`${target},`, `${target}, // the old default`)
      .replace(`    ${lib}\n`, `    ${lib}, /* the DOM */\n`),
    after: onLines([...kept, ''], extended).replace(
      '\n    \n  },',
      '\n    // the old default\n    /* the DOM */\n  },',
    ),
  },
  {
    how: 'every setting, on lines of their own',
    before: onLines([target, lib], '"extends": "./tsconfig.base.json",\n  '),
    after: [
      '{',
      `  "extends": ["./tsconfig.base.json", ${config}],`,
      '  "compilerOptions": {',
      '  },',
      '  "include": ["src"]',
      '}',
      '',
    ].join('\n'),
  },
  {
    how: 'every setting, on one line with a trailing comma',
    before: onOneLine([target, `${lib},`], '"extends": "./tsconfig.base.json",\n  '),
    after: onOneLine([], `"extends": ["./tsconfig.base.json", ${config}],\n  `).replace(
      '{  }',
      '{ }',
    ),
  },
])('taking out $how leaves the rest as it was', async ({ before, after }) => {
  const settings = `{\n  "compilerOptions": {\n    ${kept.join(',\n    ')}\n  }\n}\n`
  const root = project(t, { files: { 'tsconfig.json': before, 'tsconfig.base.json': settings } })
  const result = planned(await plan({ root }, migrate, options))
  assert.deepEqual(result.changes, [{ file: 'tsconfig.json', before, after }])
  assert.deepEqual(result.removes, ['target', 'lib'])
  assert.equal(
    (await apply({ root }, migrate, { ...options, plan: result.planId })).outcome,
    'applied',
  )
  assert.equal(readFileSync(join(root, 'tsconfig.json'), 'utf8'), after)
})

// A tsconfig saved with CRLF gets CRLF on the line the migration adds.
test('aTsconfigWithCrlfLineBreaksKeepsThem', async () => {
  const before = onLines([...kept, target, lib]).replaceAll('\n', '\r\n')
  const root = project(t, { files: { 'tsconfig.json': before } })
  const result = planned(await plan({ root }, migrate, options))
  assert.deepEqual(result.changes, [
    { file: 'tsconfig.json', before, after: onLines(kept, extended).replaceAll('\n', '\r\n') },
  ])
})

// A preview that still asks for the module config hasn't done what the migration is for, so it's
// refused and nothing's written. Here the SDK binding names a package the module can't resolve,
// so the config the diagnostic names, which the migration adds to extends, can't be found.
test('aMigrationWhosePreviewStillAsksForTheModuleConfigIsRefused', async () => {
  const root = project(t, { files: { 'tsconfig.json': scaffold } })
  const elsewhere = { ...sdk, specifier: '@bifrost-modules/not-installed' }
  const folder = tree(dirname(root))
  for (const result of [
    await plan({ root }, migrate, { catalogue, sdk: elsewhere }),
    await apply({ root }, migrate, { catalogue, sdk: elsewhere }),
  ]) {
    assert.equal(result.outcome, 'refused', JSON.stringify(result))
    assert.equal(result.refusal, 'unresolved')
    assert.ok(result.diagnostics.some(each => each.code === 'BF-CAP-005'))
  }
  assert.deepEqual(tree(dirname(root)), folder)
})

// The fixture's own tsconfig already extends the module config, so there's nothing to do.
test('aTsconfigThatExtendsTheModuleConfigChangesNothing', async () => {
  const root = project(t)
  const result = await plan({ root }, migrate, options)
  assert.equal(result.outcome, 'unchanged')
  assert.equal(result.reason, 'extends-module-config')
})

// A tsconfig the module shares from beside its folder belongs to more than the module, so it's
// refused rather than edited.
test('aTsconfigOutsideTheModuleIsNeverEdited', async () => {
  const root = project(t)
  const shared = join(dirname(root), 'shared')
  writeFileSync(join(root, 'tsconfig.json'), scaffold)
  mkdirSync(shared)
  const outside = scaffold
    .replace('"./src/*"', '"../module/src/*"')
    .replace('"include": ["src"]', '"include": ["../module/src"]')
  writeFileSync(join(shared, 'tsconfig.json'), outside)
  const folder = tree(dirname(root))
  for (const result of [
    await plan({ root, tsconfig: '../shared/tsconfig.json' }, migrate, options),
    await apply({ root, tsconfig: '../shared/tsconfig.json' }, migrate, options),
  ]) {
    assert.equal(result.outcome, 'refused', JSON.stringify(result))
    assert.equal(result.refusal, 'outside-module')
    assert.equal(result.file, '../shared/tsconfig.json')
  }
  assert.deepEqual(tree(dirname(root)), folder)
})

// A plan from before the tsconfig was edited is refused, and the edit stays.
test('anApplyAfterAnEditToTheTsconfigRefusesTheStalePlan', async () => {
  const root = project(t, { files: { 'tsconfig.json': scaffold } })
  const { planId } = planned(await plan({ root }, migrate, options))
  const edited = scaffold.replace('"noEmit": true', '"noEmit": false')
  writeFileSync(join(root, 'tsconfig.json'), edited)
  const result = await apply({ root }, migrate, { ...options, plan: planId })
  assert.equal(result.refusal, 'stale-plan')
  assert.equal(readFileSync(join(root, 'tsconfig.json'), 'utf8'), edited)
})

// The plan's id is bound to what its preview read, and the module config the migration brings in
// is read only by the preview, so a change to it is another plan. Here the SDK's module config
// starts to refuse unused locals, which the preview then finds where it found nothing before, and
// the plan from before is refused with every file as it was. The plan from after still applies,
// and the same module in another folder has the same plan.
test('aChangeToTheModuleConfigTheMigrationBringsInMakesTheOldPlanStale', async () => {
  const unused = 'const unused = 1\nexport {}\n'
  const files = { 'tsconfig.json': scaffold, 'src/unused.ts': unused }
  const root = project(t, { files })
  const unusedLocal = (result: Result) => result.diagnostics.some(each => each.code === 'TS6133')
  const before = planned(await plan({ root }, migrate, options))
  assert.equal(unusedLocal(before), false)
  const elsewhere = project(t, { files })
  assert.equal(planned(await plan({ root: elsewhere }, migrate, options)).planId, before.planId)
  const sdkConfig = join(dirname(root), 'store', 'sdk', 'tsconfig.module.json')
  const settings = JSON.parse(readFileSync(sdkConfig, 'utf8'))
  settings.compilerOptions.noUnusedLocals = true
  writeFileSync(sdkConfig, `${JSON.stringify(settings, null, 2)}\n`)
  const after = planned(await plan({ root }, migrate, options))
  assert.equal(unusedLocal(after), true)
  assert.notEqual(after.planId, before.planId)
  const folder = tree(dirname(root))
  const stale = await apply({ root }, migrate, { ...options, plan: before.planId })
  assert.equal(stale.outcome, 'refused', JSON.stringify(stale))
  assert.equal(stale.refusal, 'stale-plan')
  assert.deepEqual(tree(dirname(root)), folder)
  const applied = await apply({ root }, migrate, { ...options, plan: after.planId })
  assert.equal(applied.outcome, 'applied', JSON.stringify(applied))
  assert.equal(applied.previewed, true)
})
