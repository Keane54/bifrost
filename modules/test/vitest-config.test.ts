// Holds the workspace's Vitest config to what a real run can't check for itself. Vitest passes a
// run whose type project finds no files, so long as another project has some, so a type project
// whose include matches nothing would check nothing while pnpm test stayed green. And it finds a
// type project's files with its own include but checks them by running tsc on the project's
// tsconfig, so a file the tsconfig leaves out is found, never checked, and reported as passed.
// Vitest's own search is asked for the files, and tsc for the program, so theirs are the rules
// tested. The same goes for every other test file, which has to be in a program pnpm typecheck
// checks, and for the packing that rebuilds lib/, which has to finish before any test reads it.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, readdirSync, readFileSync, realpathSync } from 'node:fs'
import { availableParallelism } from 'node:os'
import { join, relative, resolve, sep } from 'node:path'

import { test, vi } from 'vitest'
import type { TestProject, TestSpecification, Vitest } from 'vitest/node'
import { createVitest } from 'vitest/node'

const workspace = join(import.meta.dirname, '..')
const tsc = join(workspace, 'node_modules', '.bin', 'tsc')

// Every file in a tsconfig's program, as tsc lists it without checking anything, by real path.
function programFiles(tsconfig: string): Set<string> {
  const listed = spawnSync(tsc, ['-p', tsconfig, '--listFilesOnly'], { encoding: 'utf8' })
  assert.equal(listed.status, 0, listed.stdout + listed.stderr)
  const files = listed.stdout.split('\n').filter(line => line !== '')
  return new Set(files.map(file => realpathSync(file)))
}

// The type projects there have to be, kept here by hand so the config can't drop one unnoticed.
// A type project is any whose tests tsc checks rather than Node runs, whatever its name.
const expected = ['framework:types', 'framework:types-exact', 'host-check:types']
const isTypeProject = (project: TestProject) =>
  project.config.typecheck.enabled && project.config.typecheck.only

test('everyTypeProjectFindsAndChecksItsOwnTypeTests', async () => {
  const vitest = await createVitest('test', {
    root: workspace,
    config: join(workspace, 'vitest.config.ts'),
    watch: false,
  })
  try {
    const found = await vitest.globTestSpecifications()
    const projects = vitest.projects.filter(isTypeProject)
    assert.deepEqual(projects.map(project => project.name).sort(), expected)
    for (const project of projects) {
      const { include, tsconfig = 'tsconfig.json' } = project.config.typecheck
      const files = found.filter(each => each.project.name === project.name)
      assert.ok(files.length > 0, `${project.name} finds no type tests in ${include.join(', ')}.`)
      const config = join(project.config.root, tsconfig)
      assert.ok(existsSync(config), `${project.name}: ${tsconfig}`)
      // Each file Vitest found has to be in the program tsc checks, or it's never checked.
      const program = programFiles(config)
      const unchecked = files
        .map(each => each.moduleId)
        .filter(file => !program.has(realpathSync(file)))
      assert.deepEqual(unchecked, [], `${project.name}: ${tsconfig} leaves out ${unchecked}`)
      // Type tests can hold JSX, as the framework's hooks and blocks need.
      assert.ok(
        include.every(glob => glob.endsWith('.test-d.ts?(x)')),
        include.join(', '),
      )
    }
    // The framework's two projects check every file both ways, with exactOptionalPropertyTypes off
    // and on, so neither can leave one out.
    const filesOf = (name: string) =>
      found
        .filter(each => each.project.name === name)
        .map(each => relative(workspace, each.moduleId))
        .sort()
    assert.deepEqual(filesOf('framework:types-exact'), filesOf('framework:types'))
  } finally {
    await vitest.close()
  }
})

// Asks Vitest itself, with the workspace's config, for its projects and every test file they find.
async function withSearch(check: (vitest: Vitest, found: TestSpecification[]) => void) {
  const vitest = await createVitest('test', {
    root: workspace,
    config: join(workspace, 'vitest.config.ts'),
    watch: false,
  })
  try {
    check(vitest, await vitest.globTestSpecifications())
  } finally {
    await vitest.close()
  }
}

const fileOf = (each: TestSpecification) => relative(workspace, each.moduleId)

// The tsconfigs pnpm typecheck runs tsc on, read from the typecheck script of each package and of
// the workspace, so a new one counts as soon as a script names it.
function typecheckConfigs(): string[] {
  const packages = readFileSync(join(workspace, 'pnpm-workspace.yaml'), 'utf8')
    .split('\n')
    .flatMap(line => /^ {2}- (\S+)$/.exec(line)?.[1] ?? [])
  return ['.', ...packages].flatMap(folder => {
    const manifest = JSON.parse(readFileSync(join(workspace, folder, 'package.json'), 'utf8'))
    const script: string = manifest.scripts?.typecheck ?? ''
    return [...script.matchAll(/\btsc -p (\S+)/g)].map(match =>
      join(workspace, folder, match[1] ?? ''),
    )
  })
}

// Every test file Vitest runs is in a program pnpm typecheck checks. Vite's loader drops an import
// that only types use where Node or tsc would refuse it, so a test file no tsconfig takes in can go
// wrong without anything saying so. The type tests are held to their own tsconfig above.
test('everyTestFileIsInAProgramPnpmTypecheckChecks', async () => {
  const checked = new Set(typecheckConfigs().flatMap(config => [...programFiles(config)]))
  await withSearch((_, found) => {
    const files = found.filter(each => !isTypeProject(each.project))
    assert.ok(files.length > 0)
    const unchecked = files.filter(each => !checked.has(realpathSync(each.moduleId))).map(fileOf)
    assert.deepEqual(unchecked, [])
  })
})

// CI's runners keep two workers whatever the machine, and a run anywhere else takes the cores less
// four, from two up to eight, unless VITEST_MAX_WORKERS picks another number.
test.each([
  { where: 'on CI', ci: 'true', workers: 2 },
  { where: 'off CI', ci: '', workers: Math.min(8, Math.max(2, availableParallelism() - 4)) },
])('theWorkersSuitWhereTheSuiteRuns ($where)', async ({ ci, workers }) => {
  vi.stubEnv('CI', ci)
  vi.stubEnv('VITEST_MAX_WORKERS', undefined)
  await withSearch(vitest => assert.equal(vitest.config.maxWorkers, workers))
})

// Every test file in a test folder runs, in a subfolder too, such as the framework's test/eir, as a
// project that only looked at the top of its folder would skip the rest and still pass. Folders of
// fixtures are left out, as they only stand in for a module, and so is a test the type projects
// check rather than run.
test('everyTestFileInATestFolderIsFound', async () => {
  const fixtures = ['test/fixtures/', 'test/module-compiler/']
  const folders = ['.', 'capcheck', 'create-module', 'framework', 'host-check', 'protocol']
  const written = folders.flatMap(folder => {
    const tests = join(workspace, folder, 'test')
    return readdirSync(tests, { recursive: true })
      .map(path => String(path).split(sep).join('/'))
      .filter(path => /\.test\.tsx?$/.test(path))
      .filter(path => !fixtures.some(each => `test/${path}`.startsWith(each)))
      .filter(path => !path.split('/').includes('node_modules'))
      .map(path => relative(workspace, join(tests, path)))
  })
  const eir = join('framework', 'test', 'eir')
  assert.ok(
    written.some(file => file.startsWith(eir)),
    `no tests in ${eir}`,
  )
  await withSearch((_, found) => {
    const ran = new Set(found.filter(each => !isTypeProject(each.project)).map(fileOf))
    assert.deepEqual(
      written.filter(file => !ran.has(file)),
      [],
    )
  })
})

// pack.ts clears the framework's lib/ and builds it again, and host-check's tests and the
// framework's SDK tests read lib/, so no test runs it: test/pack-first.ts packs both packages once,
// as a global set-up, which Vitest finishes before any test starts, and a test that reads them
// takes them from it with Vitest's inject, in a project that names that set-up. The check looks for
// a test that builds pack.ts's path, or has pnpm run pack-all or build, which rebuilds lib/ too. A
// module's own pnpm build is fine, and the clean-machine test runs it in the module's folder.
const readers = [
  'create-module/test/clean-machine.test.ts',
  'create-module/test/discovery.test.ts',
  'test/packages.test.ts',
]
const packSetUp = join(workspace, 'test', 'pack-first.ts')

test('onlyTheGlobalSetUpRunsPackTs', async () => {
  await withSearch((_, found) => {
    const files = found.filter(each => !isTypeProject(each.project))
    const code = (each: TestSpecification) => readFileSync(each.moduleId, 'utf8')
    const rebuildsLib = [
      /'scripts\/pack\.ts'|'scripts', 'pack\.ts'/,
      /'pnpm',\s*\[[^\]]*'(?:pack-all|build)'[^\]]*\](?!,\s*folder\b)/,
      /\(\s*['"`]pnpm [^'"`]*\b(?:pack-all|build)\b/,
    ]
    const running = files.filter(each => rebuildsLib.some(way => way.test(code(each))))
    assert.deepEqual(running.map(fileOf), [])
    const reading = files.filter(each => /\binject\(\s*'packed'\s*\)/.test(code(each)))
    assert.deepEqual(reading.map(fileOf).sort(), readers)
    for (const each of reading) {
      const { globalSetup, root } = each.project.config
      const setUps = [globalSetup].flat().map(path => resolve(root, path))
      assert.ok(setUps.includes(packSetUp), `${each.project.name} doesn't run test/pack-first.ts`)
    }
  })
})
