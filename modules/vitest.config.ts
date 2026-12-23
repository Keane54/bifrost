// The module workspace's one Vitest config, with a project for each package's tests and one for
// the workspace's own. Every test runs in Node and imports test, expect and vi itself, as globals
// stay off. Spies, stubbed globals and env, and fake timers go back to normal between tests, so
// nothing one test does reaches the next.
import { availableParallelism } from 'node:os'
import { basename, join } from 'node:path'

import { configDefaults, defineConfig } from 'vitest/config'

// A package's tests are every *.test.ts under its test folder, in subfolders too, as Eir keeps its
// own in test/eir, but never one in a folder of fixtures, which only stand in for a module or hold
// generated files a test compares against.
const packageTests = {
  include: ['test/**/*.test.ts'],
  exclude: [...configDefaults.exclude, 'test/fixtures/**', 'test/module-compiler/**'],
}

// Each package gets a project for its tests, named after its folder, and one for its type tests,
// named <folder>:types, which tsc checks rather than Node runs, and the framework a second,
// framework:types-exact. The type tests need a project of their own, as Vitest doesn't pass
// --typecheck on to projects, and it means a plain vitest run checks them too.
const projects = [
  {
    test: {
      name: 'host-check',
      root: 'host-check',
      ...packageTests,
      // The tests read the module folders build.ts makes, so it runs first, as it did before.
      globalSetup: ['test/build-first.ts'],
    },
  },
  {
    test: {
      name: 'host-check:types',
      root: 'host-check',
      // The type tests check in the module's own program, the tsconfig src is checked with, never
      // with Node's types, so they see only what a module really gets.
      typecheck: {
        enabled: true,
        only: true,
        tsconfig: 'test/tsconfig.types.json',
        include: ['test/**/*.test-d.ts?(x)'],
      },
    },
  },
  {
    test: {
      name: 'capcheck',
      root: 'capcheck',
      ...packageTests,
      // The slowest test takes about 1.5 s on a quiet machine, and several times that under load,
      // so 30 s only stops a hang.
      testTimeout: 30_000,
    },
  },
  {
    test: {
      name: 'protocol',
      root: 'protocol',
      ...packageTests,
      // The slowest tests start about 60 git processes one after another. That takes about 7 s on a
      // fairly busy Mac and three times as long with builds beside it, so 30 s only stops a hang.
      // One that nears it is doing too much, so split it or start it from a copy of a repo (copies
      // in releases-repo.ts).
      testTimeout: 30_000,
      // The emit tests run the TypeScript the generator writes to their scratch folder, and Node
      // loads it there rather than Vite, so Node's own type stripping and imports still judge it.
      server: { deps: { external: [/\/bifrost-protocol-emit-[^/]+\//] } },
    },
  },
  {
    test: {
      name: 'workspace',
      root: '.',
      include: ['test/*.test.ts'],
      // The packages test has a project of its own, below.
      exclude: ['test/packages.test.ts'],
      // The slowest test, the old clients' workflow step, takes about 6 s on a quiet machine, so a
      // minute only stops a hang.
      testTimeout: 60_000,
    },
  },
  {
    test: {
      // pack.ts clears the framework's lib/ and builds it again, and host-check's tests and the
      // framework's SDK tests read it, so no test runs it: test/pack-first.ts packs both packages
      // once, before any test starts, and the tests that read them take them from there, in this
      // project or create-module's, which name it. A project of its own keeps the packing out of a
      // run of the workspace's other tests. test/vitest-config.test.ts holds the tests to that.
      name: 'workspace:packages',
      root: '.',
      include: ['test/packages.test.ts'],
      globalSetup: ['test/pack-first.ts'],
      // The set-up unpacks both tarballs, in under a second on a quiet machine, so a minute only
      // stops a hang.
      testTimeout: 60_000,
      hookTimeout: 60_000,
    },
  },
  {
    test: {
      name: 'create-module',
      root: 'create-module',
      ...packageTests,
      // The clean-machine test installs a module from both packages as npm gets them, which
      // test/pack-first.ts packs before any test starts.
      globalSetup: ['../test/pack-first.ts'],
      // The scaffold and workflow tests take under a second on a quiet machine, and many times
      // that under load, so 30 s only stops a hang. The clean-machine tests set their own.
      testTimeout: 30_000,
    },
  },
  {
    test: {
      name: 'framework',
      root: 'framework',
      ...packageTests,
      // The slowest test replays every capability example in about 3 s on a quiet machine, several
      // times that under load, so 30 s only stops a hang.
      testTimeout: 30_000,
    },
  },
  {
    test: {
      name: 'framework:types',
      root: 'framework',
      // The SDK's type tests, in the module-facing program, as host-check's are.
      typecheck: {
        enabled: true,
        only: true,
        tsconfig: 'test/tsconfig.types.json',
        include: ['test/**/*.test-d.ts?(x)'],
      },
    },
  },
  {
    test: {
      name: 'framework:types-exact',
      root: 'framework',
      // The same files with exactOptionalPropertyTypes on, as a module's own tsconfig can have it
      // either way, and some of the SDK's guarantees only hold one way unless they're built to.
      typecheck: {
        enabled: true,
        only: true,
        tsconfig: 'test/tsconfig.types-exact.json',
        include: ['test/**/*.test-d.ts?(x)'],
      },
    },
  },
]

// The tests check.sh's modules step leaves out, as they need a Mac and CI runs that step on Linux.
// It names them in this variable, and a step on the Mac runs them (mac_module_tests in
// scripts/check-tests.sh). A project's own exclude hides the --exclude flag, so they're added to
// each one here. The variable goes once it's read, so a Vitest that a test starts has every test.
const leftOut = (process.env.BIFROST_LEFT_OUT_TESTS ?? '').split(' ').filter(Boolean)
delete process.env.BIFROST_LEFT_OUT_TESTS
const runProjects = projects.map(({ test }) => ({
  test: {
    ...test,
    exclude: [
      ...('exclude' in test ? test.exclude : configDefaults.exclude),
      ...leftOut.map(file => `**/${basename(file)}`),
    ],
  },
}))

// The source coverage covers: each package's src, by project name less anything after a colon,
// and the workspace's scripts for its own tests.
const coveredSource = [
  ...new Set(projects.map(project => project.test.name.replace(/:.*$/, ''))),
].map(name => (name === 'workspace' ? 'scripts' : `${name}/src`))

// CI's runners are small, so CI keeps two workers. On a Mac the tests spend most of their time on
// child processes, git and the compiler, so more workers help until the machine is busy: on a
// 10-core Mac six were as quick as eight and used less memory. So it's the cores less four, from
// two up to eight. VITEST_MAX_WORKERS or --maxWorkers picks another number either way.
const onCI = !['', '0', 'false'].includes(process.env.CI ?? '')
const maxWorkers = onCI ? 2 : Math.min(8, Math.max(2, availableParallelism() - 4))

export default defineConfig({
  test: {
    environment: 'node',
    globals: false,
    maxWorkers,
    restoreMocks: true,
    unstubGlobals: true,
    unstubEnvs: true,
    setupFiles: [join(import.meta.dirname, 'vitest.setup.ts')],
    // test.each puts a case's name in its title in full, rather than cutting it at 40 characters,
    // so every case keeps the name it had under node:test.
    taskTitleValueFormatTruncate: 0,
    coverage: {
      provider: 'v8',
      reporter: ['text', 'html', 'json', 'json-summary'],
      // Each package's source and the workspace's scripts, never the tests and their fixtures.
      include: coveredSource.map(folder => `${folder}/**`),
    },
    projects: runProjects,
  },
})
