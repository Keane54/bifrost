// The scaffold's checks, what it writes and the command around it. Each refusal is checked to
// leave the disk as it was, and the id and name rules are held to the framework's checkManifest,
// which they're copied from.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  chmodSync,
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import type { TestContext } from 'vitest'
import { test } from 'vitest'

import {
  checkManifest,
  ManifestError,
  manifestRefusals,
  manifestRules,
} from '../../framework/src/build/manifest.ts'
import { maxMarksPerCharacter } from '../../framework/src/testing/call-args.ts'
import { hiddenRanges } from '../../framework/src/text.ts'
import {
  badNameText,
  madeNameText,
  moduleManifest,
  nameRules,
  reservedNameText,
  ScaffoldError,
  scaffold,
  starters,
} from '../src/scaffold.ts'
import { FRAMEWORK, isTooOld, packageManager, versions } from '../src/versions.ts'

const createModule = join(import.meta.dirname, '..')
const workspace = join(createModule, '..')
const main = join(createModule, 'src', 'main.ts')

const recipes = join(workspace, 'framework', 'recipes')

const readJSON = (path: string) => JSON.parse(readFileSync(path, 'utf8'))
const minimal = readJSON(join(recipes, 'minimal', 'bifrost-module.json'))

function tempFolder(t: TestContext): string {
  const folder = mkdtempSync(join(tmpdir(), 'create-module-'))
  t.onTestFinished(() => rmSync(folder, { recursive: true, force: true }))
  return folder
}

// Every file under the folder, as paths relative to it, sorted.
function filesIn(folder: string): string[] {
  return readdirSync(folder, { recursive: true, withFileTypes: true })
    .filter(entry => entry.isFile())
    .map(entry => join(entry.parentPath, entry.name).slice(folder.length + 1))
    .sort()
}

// Runs the command as pnpm create would, with Node and the folder given.
function runMain(args: string[], cwd: string) {
  const done = spawnSync(process.execPath, [main, ...args], { cwd, encoding: 'utf8' })
  return { status: done.status, stdout: done.stdout, stderr: done.stderr }
}

const refusal = (text: string) => (error: unknown) =>
  error instanceof ScaffoldError && error.message === text

test('theIdComesFromTheFolderName', async t => {
  const root = tempFolder(t)
  const made = await scaffold({ folder: join(root, 'hello-module'), framework: '1.4.0' })
  assert.deepEqual(made, {
    folder: join(root, 'hello-module'),
    id: 'hello-module',
    name: 'Hello module',
  })
  // Every file a module gets, with no config for Vite or Vitest among them, as bifrost-module build
  // and bifrost-module test bring the framework's own.
  assert.deepEqual(filesIn(made.folder), [
    '.github/workflows/release.yml',
    '.gitignore',
    'AGENTS.md',
    'CLAUDE.md',
    'README.md',
    'bifrost-module.json',
    'biome.json',
    'package.json',
    'pnpm-workspace.yaml',
    'sample-data.json',
    'src/module.tsx',
    'test/module.test.ts',
    'tsconfig.json',
  ])
  const manifest = readJSON(join(made.folder, 'bifrost-module.json'))
  assert.deepEqual(manifest, {
    id: 'hello-module',
    name: 'Hello module',
    version: '0.1.0',
    framework: 1,
    panels: [{ id: 'main', title: 'Hello module', icon: 'puzzle' }],
  })
  assert.equal(readJSON(join(made.folder, 'package.json')).name, 'bifrost-module-hello-module')
  const readme = readFileSync(join(made.folder, 'README.md'), 'utf8')
  assert.equal(readme.split('\n')[0], '# Hello module')
  const costs = await scaffold({ folder: join(root, 'costs'), name: 'Costs $&', framework: 'x' })
  assert.equal(readFileSync(join(costs.folder, 'README.md'), 'utf8').split('\n')[0], '# Costs $&')
  // Every other file is the template's, byte for byte, with its dot back where it had one.
  const template = join(createModule, 'template')
  for (const [from, to] of [
    ['gitignore', '.gitignore'],
    ['github/workflows/release.yml', '.github/workflows/release.yml'],
    ['pnpm-workspace.yaml', 'pnpm-workspace.yaml'],
    ['tsconfig.json', 'tsconfig.json'],
  ] as const) {
    const copied = readFileSync(join(made.folder, to), 'utf8')
    assert.equal(copied, readFileSync(join(template, from), 'utf8'), to)
  }
})

// Each starter is a recipe, so a module made from one has that recipe's code, test and sample data
// as they are, its manifest under the module's own id and name, and what it does in the README,
// without the front matter only inspect reads. Everything else is the same whichever it is.
test('aStarterIsItsRecipeUnderTheModulesOwnName', async t => {
  assert.equal(starters[0], 'minimal')
  assert.deepEqual([...starters].sort(), readdirSync(recipes).sort())
  const root = tempFolder(t)
  const files: string[][] = []
  for (const starter of starters) {
    const folder = join(root, starter)
    await scaffold({ folder, id: 'my-module', name: 'My module', framework: '1.4.0', starter })
    files.push(filesIn(folder))
    const recipe = join(recipes, starter)
    for (const file of ['src/module.tsx', 'test/module.test.ts', 'sample-data.json']) {
      const copied = readFileSync(join(folder, file), 'utf8')
      assert.equal(copied, readFileSync(join(recipe, file), 'utf8'), `${starter}: ${file}`)
    }
    const theirs = readJSON(join(recipe, 'bifrost-module.json'))
    // The panel gets the module's name, which two of them couldn't share.
    assert.equal(theirs.panels.length, 1, starter)
    const manifest = readJSON(join(folder, 'bifrost-module.json'))
    const panels = [{ ...theirs.panels[0], title: 'My module' }]
    assert.deepEqual(manifest, { ...theirs, id: 'my-module', name: 'My module', panels })
    checkManifest(manifest)

    const readme = readFileSync(join(folder, 'README.md'), 'utf8')
    const [, about = ''] = readFileSync(join(recipe, 'README.md'), 'utf8').split(/^# .+\n\n/m)
    assert.ok(about !== '' && readme.startsWith(`# My module\n\n${about}`), readme)
    assert.doesNotMatch(readme, /\{\{|^summary:/m)
  }
  for (const each of files) assert.deepEqual(each, files[0])

  const folder = join(root, 'other')
  await assert.rejects(
    scaffold({ folder, framework: '1.4.0', starter: 'calendar' }),
    refusal(
      'There\'s no starter called "calendar", so pick one of minimal, notes, monitor, ' +
        'service-watch, slack-reader.',
    ),
  )
  assert.equal(existsSync(folder), false)
})

test('aFolderThatCantBeAnIdAsksForOne', async t => {
  const root = tempFolder(t)
  const folder = join(root, 'My Module!')
  const rule = 'An id is 2 to 40 lower-case letters, digits and hyphens, starting with a letter.'
  const text =
    `The folder's name, "My Module!", can't be a module id, so pass one with --id, such as ` +
    `--id my-module. ${rule}`
  await assert.rejects(scaffold({ folder, framework: '1.4.0' }), refusal(text))
  assert.equal(existsSync(folder), false)
  const reservedFolder = join(root, 'heimdall')
  await assert.rejects(
    scaffold({ folder: reservedFolder, framework: '1.4.0' }),
    refusal(
      `The folder's name, "heimdall", is kept for Bifrost's own parts, so pick another id with ` +
        '--id.',
    ),
  )
  assert.equal(existsSync(reservedFolder), false)

  // A bad --id is quoted as it was given, with a lower-case form to try when there's a good one.
  const bad = (id: string, hint = '') =>
    `"${id}" can't be a module id, so pass another with --id${hint && `, such as --id ${hint}`}. ` +
    rule
  const texts = {
    MyModule: bad('MyModule', 'my-module'),
    'h\u{E9}llo_world': bad('h\u{E9}llo_world', 'hello-world'),
    '1abc': bad('1abc'),
    a: bad('a'),
    '': `The id can't be empty, so pass one with --id. ${rule}`,
    heimdall: `"heimdall" is kept for Bifrost's own parts, so pick another id with --id.`,
  }
  for (const [id, expected] of Object.entries(texts)) {
    await assert.rejects(scaffold({ folder, id, framework: '1.4.0' }), refusal(expected))
    assert.equal(existsSync(folder), false)
  }
  const empty = runMain(['hello-module', '--id', '', '--framework', 'x'], root)
  assert.deepEqual([empty.status, empty.stderr], [1, `${texts['']}\n`])

  const made = await scaffold({ folder, id: 'my-module', framework: '1.4.0' })
  assert.deepEqual([made.id, made.name], ['my-module', 'My module'])
})

test('aModuleNamedLikeADependencyHasAPackageNameOfItsOwn', async t => {
  const root = tempFolder(t)
  for (const id of ['react', 'vite', 'typescript']) {
    const made = await scaffold({ folder: join(root, id), framework: '1.4.0' })
    const written = readJSON(join(made.folder, 'package.json'))
    assert.equal(written.name, `bifrost-module-${id}`)
    assert.equal(written.private, true)
    const dependencies = [written.dependencies, written.devDependencies].flatMap(Object.keys)
    assert.ok(dependencies.includes(id))
    assert.ok(!dependencies.includes(written.name))
  }
})

test('aFolderWithFilesIsRefused', async t => {
  const root = tempFolder(t)
  const folder = join(root, 'hello-module')
  mkdirSync(folder)
  writeFileSync(join(folder, 'notes.txt'), 'mine')
  const text = `${folder} already has files in it, so pick a new or empty folder.`
  await assert.rejects(scaffold({ folder, framework: '1.4.0' }), refusal(text))
  assert.deepEqual(filesIn(folder), ['notes.txt'])

  // A file where the folder would go is refused the same way, and an empty folder is fine.
  const file = join(folder, 'notes.txt')
  await assert.rejects(
    scaffold({ folder: file, framework: '1.4.0' }),
    refusal(`${file} already has files in it, so pick a new or empty folder.`),
  )
  const empty = join(root, 'empty-module')
  mkdirSync(empty)
  await scaffold({ folder: empty, framework: '1.4.0' })

  // So is a repo that's just been cloned, which only looks empty.
  const cloned = join(root, 'cloned-module')
  mkdirSync(join(cloned, '.git'), { recursive: true })
  for (const file of ['.DS_Store', '.git/HEAD']) writeFileSync(join(cloned, file), 'as it was')
  await scaffold({ folder: cloned, framework: '1.4.0' })
  assert.equal(readFileSync(join(cloned, '.git/HEAD'), 'utf8'), 'as it was')
  assert.ok(existsSync(join(cloned, 'bifrost-module.json')))
})

// GitHub never runs the release workflow of a module inside another repo, and never says so.
test('aModuleInsideAnotherRepoIsToldItNeedsItsOwn', t => {
  const out = tempFolder(t)
  mkdirSync(join(out, 'app', '.git'), { recursive: true })
  mkdirSync(join(out, 'own', '.git'), { recursive: true })
  const said = (folder: string) => {
    const done = runMain([folder, '--framework', 'x'], out)
    assert.equal(done.status, 0, done.stderr)
    return done.stdout
  }
  const about = /is inside the Git repo at .*\/app, and GitHub only runs the workflows at the top/
  assert.match(said('app/modules/hello-module'), about)
  assert.doesNotMatch(said('own'), /Git repo/)
})

// An older Node has to get as far as the text about it, so nothing it hasn't got can be used as the
// files load. This one is told it's older, and import.meta.dirname came in 20.11.
test('anOldNodeIsToldWhichOneItNeeds', t => {
  const out = tempFolder(t)
  const before = join(out, 'before.mjs')
  writeFileSync(
    before,
    `import { registerHooks } from 'node:module'
Object.defineProperty(process, 'versions', { value: { ...process.versions, node: '20.10.0' } })
registerHooks({
  load(url, context, next) {
    const loaded = next(url, context)
    if (!url.startsWith('file:')) return loaded
    // On a line of its own, after the one that names Node in a command.
    const [, first, rest] = /^(#!.*\\n)?([^]*)$/.exec(String(loaded.source))
    return { ...loaded, source: \`\${first ?? ''}delete import.meta.dirname\\n\${rest}\` }
  },
})
`,
  )
  const args = ['--import', before, main, 'hello-module', '--framework', 'x']
  const done = spawnSync(process.execPath, args, { cwd: out, encoding: 'utf8' })
  assert.equal(done.stderr, 'create-module needs Node 26.13 or later, and this is 20.10.0.\n')
  assert.equal(done.status, 1)
})

test('aFolderInsideABifrostCheckoutIsRefused', async t => {
  const checkout = tempFolder(t)
  mkdirSync(join(checkout, 'Bifrost.xcodeproj'))
  writeFileSync(join(checkout, 'Bifrost.xcodeproj', 'project.pbxproj'), '// a fake marker\n')
  const folder = join(checkout, 'modules', 'hello-module')
  const text =
    `${folder} is inside a Bifrost checkout. A module lives in a repo of its own, so pick a ` +
    'folder outside it.'
  await assert.rejects(scaffold({ folder, framework: '1.4.0' }), refusal(text))
  assert.deepEqual(readdirSync(checkout), ['Bifrost.xcodeproj'])
})

test('aSymlinkIntoACheckoutIsRefused', async t => {
  const checkout = tempFolder(t)
  mkdirSync(join(checkout, 'Bifrost.xcodeproj'))
  writeFileSync(join(checkout, 'Bifrost.xcodeproj', 'project.pbxproj'), '// a fake marker\n')
  mkdirSync(join(checkout, 'modules'))
  const elsewhere = tempFolder(t)
  symlinkSync(join(checkout, 'modules'), join(elsewhere, 'modules'))
  const folder = join(elsewhere, 'modules', 'hello-module')
  const text =
    `${folder} is inside a Bifrost checkout. A module lives in a repo of its own, so pick a ` +
    'folder outside it.'
  await assert.rejects(scaffold({ folder, framework: '1.4.0' }), refusal(text))
  assert.deepEqual(readdirSync(join(checkout, 'modules')), [])
})

test('aFolderUnderAFileGetsAPlainReason', t => {
  const root = tempFolder(t)
  writeFileSync(join(root, 'notes.txt'), 'mine')
  const done = runMain(['notes.txt/hello-module', '--framework', 'x'], root)
  assert.equal(done.status, 1)
  assert.equal(
    done.stderr,
    "Couldn't write the module to notes.txt/hello-module: part of the path is a file, not a " +
      'folder.\n',
  )
  assert.deepEqual(readdirSync(root), ['notes.txt'])
})

test('aWriteThatFailsPartWayTakesOutOnlyTheFolderItMade', async t => {
  // A file mode doesn't stop root, so these failures can't be made when the test runs as root.
  if (process.getuid?.() === 0) return t.skip('runs as root')
  const root = tempFolder(t)
  // A template with a file that can't be read fails after some of the module is written. The
  // temp folder's removal still takes out the locked file and the read-only folder below, as
  // their own modes don't stop that.
  const template = join(root, 'template')
  cpSync(join(createModule, 'template'), template, { recursive: true })
  const locked = join(template, 'starters', 'minimal', 'src', 'module.tsx')
  chmodSync(locked, 0o000)
  const folder = join(root, 'new', 'hello-module')
  await assert.rejects(
    scaffold({ folder, framework: '1.4.0', template }),
    refusal(
      `Couldn't write the module to ${folder}: you haven't got permission for ${locked}. The new ` +
        "folder's been removed, so nothing's left behind.",
    ),
  )
  // mkdir made new as well as hello-module, so new goes, and nothing else.
  assert.deepEqual(readdirSync(root), ['template'])

  // An empty folder that was there already stays, and so does what's in it after a failure.
  const kept = join(root, 'kept')
  mkdirSync(kept)
  await assert.rejects(
    scaffold({ folder: kept, framework: '1.4.0', template }),
    (error: unknown) =>
      error instanceof ScaffoldError &&
      error.message.startsWith(`Couldn't write the module to ${kept}: you haven't got`) &&
      error.message.endsWith(
        'Part of the module may be in there already, so empty the folder before you try again.',
      ),
  )
  assert.ok(existsSync(kept))

  // A folder that can't be written to stays as it was, with nothing in it.
  const readOnly = join(root, 'read-only')
  mkdirSync(readOnly, 0o555)
  const denied = `Couldn't write the module to ${readOnly}: you haven't got permission for `
  await assert.rejects(
    scaffold({ folder: readOnly, framework: '1.4.0' }),
    (error: unknown) =>
      error instanceof ScaffoldError &&
      error.message.startsWith(`${denied}${readOnly}/`) &&
      // One sentence, the reason, as nothing was written and nothing needed taking out.
      /^[^ ]+\.$/.test(error.message.slice(denied.length)),
  )
  assert.deepEqual(readdirSync(readOnly), [])

  // A folder that can't be read is refused while the scaffold looks, before it writes anything.
  const unreadable = join(root, 'unreadable')
  mkdirSync(unreadable, 0o000)
  await assert.rejects(
    scaffold({ folder: unreadable, framework: '1.4.0' }),
    refusal(`Couldn't read ${unreadable}: you haven't got permission for ${unreadable}.`),
  )
  chmodSync(unreadable, 0o755)
  assert.deepEqual(readdirSync(unreadable), [])
})

test('aNameBifrostWouldRefuseIsRefusedFirst', async t => {
  const root = tempFolder(t)
  const folder = join(root, 'hello-module')
  for (const name of ['Heimdall', 'My\u{200B}notes']) {
    await assert.rejects(scaffold({ folder, name, framework: '1.4.0' }), refusal(badNameText))
    assert.equal(existsSync(folder), false)
  }
  assert.equal(badNameText, manifestRefusals.badName)
})

// A name Bifrost's side bar uses is refused with Bifrost's text naming the side bar's spelling,
// when it's passed with --name. Nobody typed one that's made from the id, so that text says where
// it came from and how to give another. Nothing's written either way.
test('aBuiltInPanelNameIsRefused', async t => {
  const root = tempFolder(t)
  const folder = join(root, 'hello-module')
  const texts = { Settings: 'Settings', 'event LOG': 'Event log', Reviews: 'Reviews' }
  for (const [name, builtIn] of Object.entries(texts)) {
    await assert.rejects(
      scaffold({ folder, name, framework: '1.4.0' }),
      refusal(reservedNameText(builtIn)),
    )
    assert.equal(existsSync(folder), false)
  }
  const fromID = join(root, 'event-log')
  await assert.rejects(
    scaffold({ folder: fromID, framework: '1.4.0' }),
    refusal(madeNameText('event-log', 'Event log')),
  )
  assert.match(madeNameText('event-log', 'Event log'), /"event-log".*"Event log".*--name/)
  assert.equal(existsSync(fromID), false)
  assert.equal(reservedNameText('Settings'), new ManifestError('reservedName', 'Settings').message)

  const done = runMain(['hello-module', '--name', 'Settings', '--framework', 'x'], root)
  assert.deepEqual(
    [done.status, done.stderr],
    [1, "bifrost-module.json can't use the name of one of Bifrost's own panels: Settings\n"],
  )
  assert.deepEqual(readdirSync(root), [])
})

test('theScaffoldsRulesAgreeWithTheFramework', async t => {
  // The copied values first, so a change on either side shows here by name.
  assert.deepEqual(nameRules.hiddenRanges, hiddenRanges)
  assert.deepEqual(nameRules.blankLetters, manifestRules.blankLetters)
  assert.deepEqual(nameRules.reserved, manifestRules.reserved)
  assert.deepEqual(nameRules.builtInNames, manifestRules.builtInNames)
  assert.deepEqual(nameRules.dashes, manifestRules.dashes)
  assert.deepEqual(nameRules.idLength, manifestRules.idLength)
  assert.deepEqual(nameRules.nameLength, manifestRules.nameLength)
  assert.equal(nameRules.maxMarksPerCharacter, maxMarksPerCharacter)

  const root = tempFolder(t)
  let count = 0
  const scaffoldTakes = async (id: string, name: string) => {
    const folder = join(root, `module-${count++}`)
    try {
      await scaffold({ folder, id, name, framework: '1.4.0' })
    } catch (error) {
      if (error instanceof ScaffoldError) return false
      throw error
    }
    assert.deepEqual(
      readJSON(join(folder, 'bifrost-module.json')),
      moduleManifest(minimal, id, name),
    )
    return true
  }
  const frameworkTakes = (id: string, name: string) => {
    try {
      checkManifest(moduleManifest(minimal, id, name))
      return true
    } catch (error) {
      if (error instanceof ManifestError) return false
      throw error
    }
  }

  const mark = '\u{301}'
  const memo = '\u{1F4DD}'
  const ids = [
    'hello-module',
    'ab',
    'a',
    'a'.repeat(40),
    'a'.repeat(41),
    'a1-',
    'x-1-2',
    '1abc',
    '-abc',
    'Hello',
    'hello_module',
    'hello.module',
    'hello module',
    'h\u{E9}llo',
    'bifrost',
    'heimdall',
    'bifrost-tools',
    'heimdall2',
    'my\u{200B}module',
    '',
  ]
  const names = [
    'Hello module',
    'H',
    'x'.repeat(40),
    'x'.repeat(41),
    '',
    ' ',
    '\u{2800}',
    'A\u{2800}',
    '\u{3164}',
    'Heimdall',
    'heimdall',
    'HEIMDALL',
    'Bifrost',
    'Bif rost',
    'Heim\u{200D}dall',
    'Bifrost tools',
    'Notes\u{200B}',
    'Notes\n',
    'Notes\t',
    'Note\u{202E}s',
    'A\u{AD}B',
    'Caf\u{E9}',
    `e${mark}`,
    `e${mark.repeat(4)}`,
    `e${mark.repeat(5)}`,
    '\u{65E5}\u{672C}',
    `${memo} Notes`,
    memo.repeat(20),
    memo.repeat(21),
    'Notes\u{FE0F}',
    '\u{200D}',
    'Settings',
    'event LOG',
    'Re\u{200C}views',
    'New\u{2800}session',
    'Settings sync',
    'Daily update - not sent',
    'Reviews \u{2013} mine',
    'Launch\u{2212}pad',
    'Reviews 2 - mine',
    'Settings-sync',
    'Launch -pad',
    'Reviews \u{200C}- mine',
    'Settings\u{2800}- sync',
    'Settings\u{200C}-sync',
    'PERFORMANCE\u{2014}Warning',
  ]
  const cases = [
    ...ids.map(id => [id, 'Demo module'] as const),
    ...names.map(name => ['demo-module', name] as const),
  ]
  const disagree: string[] = []
  const taken: boolean[] = []
  for (const [id, name] of cases) {
    const scaffolded = await scaffoldTakes(id, name)
    taken.push(scaffolded)
    if (scaffolded !== frameworkTakes(id, name)) disagree.push(JSON.stringify([id, name]))
  }
  assert.deepEqual(disagree, [])
  // Some of each, so the two can't agree by both taking everything or nothing.
  assert.ok(taken.includes(true) && taken.includes(false))
  assert.equal(await scaffoldTakes('demo-module', 'Heimdall'), false)
  assert.equal(await scaffoldTakes('demo-module', 'Daily update - not sent'), false)
  assert.equal(await scaffoldTakes('demo-module', 'Settings-sync'), true)
  assert.equal(await scaffoldTakes('hello-module', 'Hello module'), true)
})

test('theScaffoldPinsTheWorkspacesVersions', async t => {
  const root = readJSON(join(workspace, 'package.json'))
  const framework = readJSON(join(workspace, 'framework', 'package.json'))
  assert.deepEqual(versions, {
    react: framework.peerDependencies.react,
    vite: framework.peerDependencies.vite,
    vitest: root.devDependencies.vitest,
    typescript: root.devDependencies.typescript,
    '@types/react': root.devDependencies['@types/react'],
    '@biomejs/biome': root.devDependencies['@biomejs/biome'],
    pnpm: '12.3.4',
  })
  // The framework's command takes the module's own TypeScript as a peer, so the two can't differ.
  assert.equal(framework.peerDependencies.typescript, versions.typescript)
  assert.equal(framework.devDependencies.typescript, versions.typescript)
  // pnpm with its hash, the same in a new module, the workspace and the repo, so none can drift.
  const repoRoot = readJSON(join(workspace, '..', 'package.json'))
  assert.match(packageManager, /^pnpm@(\d+\.\d+\.\d+)\+sha512\.[0-9a-f]{128}$/)
  assert.equal(packageManager.slice('pnpm@'.length).split('+')[0], versions.pnpm)
  assert.equal(root.packageManager, packageManager)
  assert.equal(repoRoot.packageManager, packageManager)

  // A released copy, which is this package with its version set, pins the framework at that
  // version, and every other version as the workspace has it.
  const copy = tempFolder(t)
  cpSync(join(createModule, 'src'), join(copy, 'src'), { recursive: true })
  cpSync(join(createModule, 'template'), join(copy, 'template'), { recursive: true })
  const released = { ...readJSON(join(createModule, 'package.json')), version: '1.4.0' }
  writeFileSync(join(copy, 'package.json'), JSON.stringify(released))
  const out = tempFolder(t)
  const done = spawnSync(process.execPath, [join(copy, 'src', 'main.ts'), 'hello-module'], {
    cwd: out,
    encoding: 'utf8',
  })
  assert.equal(done.status, 0, done.stderr)
  const made = readJSON(join(out, 'hello-module', 'package.json'))
  assert.equal(made.packageManager, packageManager)
  assert.deepEqual(made.dependencies, { [FRAMEWORK]: '1.4.0', react: versions.react })
  assert.deepEqual(made.devDependencies, {
    '@biomejs/biome': versions['@biomejs/biome'],
    '@types/react': versions['@types/react'],
    typescript: versions.typescript,
    vite: versions.vite,
    vitest: versions.vitest,
  })
  const pinned = [made.dependencies.react, ...Object.values(made.devDependencies)]
  // An exact version, which can be a prerelease such as a compiler's release candidate, but never a
  // range or a tag.
  for (const version of pinned) assert.match(String(version), /^\d+\.\d+\.\d+(-[0-9A-Za-z.]+)?$/)
  assert.equal(made.private, true)
  assert.equal(made.type, 'module')
  assert.deepEqual(made.engines, { node: '>=26.13' })
  assert.deepEqual(made.scripts, {
    build: 'bifrost-module build',
    dev: 'bifrost-module dev',
    test: 'bifrost-module build && bifrost-module test',
    typecheck: 'tsc --noEmit',
    lint: 'biome check',
    format: 'biome format --write',
  })
})

// A new module lints with the workspace's own rules, so a non-null assertion or an explicit any is
// an error there too, and its config names the schema of the Biome it pins. It formats the way the
// workspace does, and the rest of the workspace's config is about its own files.
test('aNewModuleLintsAsTheWorkspaceDoes', async t => {
  const own = readJSON(join(workspace, 'biome.json'))
  assert.deepEqual(own.linter.rules.style, { noNonNullAssertion: 'error' })
  assert.deepEqual(own.linter.rules.suspicious, { noExplicitAny: 'error' })
  const made = await scaffold({ folder: join(tempFolder(t), 'hello-module'), framework: '1.4.0' })
  assert.deepEqual(readJSON(join(made.folder, 'biome.json')), {
    $schema: `https://biomejs.dev/schemas/${versions['@biomejs/biome']}/schema.json`,
    files: { includes: ['**/*.ts', '**/*.tsx'] },
    formatter: own.formatter,
    javascript: own.javascript,
    json: { formatter: { enabled: false } },
    assist: { enabled: false },
    linter: own.linter,
  })
  assert.equal(own.$schema, `https://biomejs.dev/schemas/${versions['@biomejs/biome']}/schema.json`)
})

test('anUnreleasedCopyNeedsAFramework', t => {
  assert.equal(readJSON(join(createModule, 'package.json')).version, '0.0.0')
  const out = tempFolder(t)
  const done = runMain(['hello-module'], out)
  assert.equal(done.status, 1)
  assert.equal(
    done.stderr,
    "This copy of create-module isn't a release, so pass --framework with a packed framework to " +
      'try it.\n',
  )
  assert.deepEqual(readdirSync(out), [])
})

test('theCommandMakesTheModuleAndSaysWhatsNext', t => {
  const out = tempFolder(t)
  const done = runMain(['hello-module', '--framework', 'file:/packs/framework.tgz'], out)
  assert.equal(done.status, 0, done.stderr)
  assert.equal(
    done.stdout,
    'Made Hello module in hello-module. Next, cd into it and run pnpm install, pnpm test and ' +
      'pnpm build, then load its dist folder in Bifrost with Developer mode on.\n' +
      'After that, pnpm dev builds it again each time you save, and pnpm exec bifrost-module ' +
      'inspect guide lists the guides.\n' +
      'Once pnpm install has run, commit pnpm-lock.yaml too, as the release workflow installs ' +
      'from it.\n',
  )
  const made = readJSON(join(out, 'hello-module', 'package.json'))
  assert.equal(made.dependencies[FRAMEWORK], 'file:/packs/framework.tgz')

  // --id and --name go through, and a refusal is the scaffold's text with exit 1.
  const named = runMain(['other', '--id', 'notes', '--name', 'My notes', '--framework', 'x'], out)
  assert.equal(named.status, 0, named.stderr)
  assert.deepEqual(
    [readJSON(join(out, 'other', 'bifrost-module.json')).id, named.stdout.split('.')[0]],
    ['notes', 'Made My notes in other'],
  )
  const notes = runMain(['jotter', '--starter', 'notes', '--framework', 'x'], out)
  assert.equal(notes.status, 0, notes.stderr)
  assert.equal(readJSON(join(out, 'jotter', 'bifrost-module.json')).permissions[0].id, 'llm-jobs')
  const refused = runMain(['hello-module', '--framework', 'x'], out)
  assert.equal(refused.status, 1)
  assert.equal(
    refused.stderr,
    'hello-module already has files in it, so pick a new or empty folder.\n',
  )
})

test('theCommandPrintsItsUsageForAnythingElse', t => {
  const out = tempFolder(t)
  const usage =
    'Usage: pnpm create @bifrost-modules/module <folder> ' +
    '[--starter minimal|notes|monitor|service-watch|slack-reader] [--id <id>] [--name <name>]\n'
  for (const args of [[], ['one', 'two'], ['hello-module', '--force'], ['hello-module', '--id']]) {
    const done = runMain(args, out)
    assert.deepEqual([done.status, done.stderr, done.stdout], [2, usage, ''], args.join(' '))
  }
  assert.doesNotMatch(usage, /framework/)
  assert.deepEqual(readdirSync(out), [])
})

test('anOldNodeIsTurnedAway', () => {
  for (const version of ['22.12.0', '24.2.0', '24.21.0', '25.0.0', '26.0.0', '26.9.0', '26.12.1']) {
    assert.ok(isTooOld(version), version)
  }
  for (const version of ['26.13.0', '26.13.1', '26.15.1', '27.0.0']) {
    assert.ok(!isTooOld(version), version)
  }
})

test('theLockfileGoesUpWithTheModule', () => {
  // The workflow installs with --frozen-lockfile, so the lockfile can't be ignored, and the
  // README says to commit it.
  const ignored = readFileSync(join(createModule, 'template', 'gitignore'), 'utf8')
  assert.deepEqual(ignored.split('\n'), ['node_modules/', 'dist/', ''])
  const readme = readFileSync(join(createModule, 'template', 'README.md'), 'utf8')
  assert.match(readme.replace(/\s+/g, ' '), /Commit `pnpm-lock\.yaml` too/)
  const workflow = readFileSync(
    join(createModule, 'template', 'github', 'workflows', 'release.yml'),
    'utf8',
  )
  assert.match(workflow, /pnpm install --frozen-lockfile --ignore-scripts/)
})

test('everyPackageNamesTheSameScope', () => {
  const framework = readJSON(join(workspace, 'framework', 'package.json')).name
  const create = readJSON(join(createModule, 'package.json')).name
  const hostCheck = readJSON(join(workspace, 'host-check', 'package.json')).dependencies
  const usage = readFileSync(main, 'utf8').match(/pnpm create (@[\w-]+)\/module/)?.[1]
  assert.equal(framework, FRAMEWORK)
  assert.equal(hostCheck[FRAMEWORK], 'workspace:*')
  const scopes = new Set([framework, create, FRAMEWORK].map(name => name.split('/')[0]))
  scopes.add(usage)
  assert.deepEqual([...scopes], ['@bifrost-modules'])
  // pnpm create @scope/module runs @scope/create-module.
  assert.equal(create, `${usage}/create-module`)
})
