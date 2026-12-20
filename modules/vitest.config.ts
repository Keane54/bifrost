// The module workspace's one Vitest config, with projects for each package whose tests have moved
// over from node:test. Every test runs in Node and imports test, expect and vi itself, as globals
// stay off. Spies, stubbed globals and env, and fake timers go back to normal between tests, so
// nothing one test does reaches the next. Workers stay few, as builds share this machine and CI's.
import { join } from 'node:path'

import { defineConfig } from 'vitest/config'

// Each package gets a project for its tests, named after its folder, and one for its type tests,
// named <folder>:types, which tsc checks rather than Node runs. The type tests need a project of
// their own, as Vitest doesn't pass --typecheck on to projects, and it means a plain vitest run
// checks them too. Packages without projects still run under node:test inside pnpm test, until
// they move over.
const projects = [
  {
    test: {
      name: 'host-check',
      root: 'host-check',
      include: ['test/*.test.ts'],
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
      include: ['test/*.test.ts'],
      // The slowest test takes about 3 s on a quiet machine and the slowest set-up about 1.5 s,
      // and both take several times that under load, so 30 s only stops a hang.
      testTimeout: 30_000,
      hookTimeout: 30_000,
    },
  },
  {
    test: {
      name: 'protocol',
      root: 'protocol',
      include: ['test/*.test.ts'],
      // The slowest tests make git repos and take about 4 s on a quiet machine, several times that
      // under load, so 30 s only stops a hang.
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
      // The slowest test, the old clients' workflow step, takes about 6 s on a quiet machine, and
      // the packages test's set-up builds and packs both packages in about 3 s, so a minute only
      // stops a hang.
      testTimeout: 60_000,
      hookTimeout: 60_000,
      // The packages test's pack.ts clears and rebuilds the framework's lib/ and runs pnpm build,
      // which host-check's tests read, so this project runs in a group after theirs.
      sequence: { groupOrder: 1 },
    },
  },
  {
    test: {
      name: 'create-module',
      root: 'create-module',
      include: ['test/*.test.ts'],
      // The scaffold and workflow tests take under a second on a quiet machine, and many times
      // that under load, so 30 s only stops a hang. The clean-machine tests set their own.
      testTimeout: 30_000,
      // The clean-machine test packs both packages, which clears and rebuilds lib/ as the
      // workspace's packages test does, and installs a module offline, so the files run one at a
      // time, in a group after the workspace's.
      fileParallelism: false,
      sequence: { groupOrder: 2 },
    },
  },
  {
    test: {
      name: 'framework',
      root: 'framework',
      include: ['test/*.test.ts'],
      // These still run under node:test, in the framework's own test script, until they move.
      exclude: [
        'test/client.test.ts',
        'test/testing.test.ts',
        'test/build.test.ts',
        'test/module-compiler.test.ts',
        'test/module-runtime.test.ts',
        'test/module-compiler-sdk.test.ts',
      ],
      // The slowest test replays every capability example in about 3 s on a quiet machine, several
      // times that under load, so 30 s only stops a hang.
      testTimeout: 30_000,
    },
  },
]

// The packages on Vitest, by project name less :types, which scripts/vitest-partial.ts reads to
// say what a partial run skips. The workspace's own tests in test/ are the workspace project.
// The framework's tests move in steps, and until the last some still run on node:test, so the
// partial runs go on naming it as skipped and coverage leaves its source out.
const partlyMoved = ['framework']
export const vitestPackages = [
  ...new Set(projects.map(project => project.test.name.replace(/:types$/, ''))),
].filter(name => !partlyMoved.includes(name))

// The source coverage covers for each of them: a package's src, or the workspace's scripts.
export const coveredSource = vitestPackages.map(name =>
  name === 'workspace' ? 'scripts' : `${name}/src`,
)

export default defineConfig({
  test: {
    environment: 'node',
    globals: false,
    maxWorkers: 2,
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
      // Only the source of the packages above, so the report never reads as the whole workspace's.
      include: coveredSource.map(folder => `${folder}/**`),
    },
    projects,
  },
})
