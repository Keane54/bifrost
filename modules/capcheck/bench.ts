// Measures what the module compiler costs, which the write-ups record. It's run by hand, never by
// the tests, with node --expose-gc bench.ts [runs] so memory after disposal can be read after a
// collection. For the fixture as it is, and with React's real types, it measures:
//   - a cold check through the thin caller in a process of its own, against tsc --noEmit and a
//     bare Node, timed with nothing else running and then, in separate runs, with the peak memory
//     of the whole process tree;
//   - where a cold check's time goes, through the adapter step by step;
//   - checks and derived previews in a warm process;
//   - the second check a // @ts-expect-error in the module brings with it;
//   - a long run of checks and previews, with the process's memory and children as it goes, and
//     memory after close, with the compiler's process gone;
//   - for the N26 spike, the widening search on top of a check, which node --expose-gc bench.ts
//     [runs] widening measures on its own.
//
// Each round runs the two projects in turn, swapping which goes first, so neither always pays for
// the disk cache the other warms. Every run's exit code and output are checked, so a run that
// fails fast can't pass for a fast one. The first round is shown on its own, as the caches are
// whatever the machine had, and the medians come from the rounds after it.
//
// Caveats, which the output repeats: memory is sampled with ps, and a sample came every 89 to
// 120 ms when the B2R figures were taken, so the sampler's real interval is far longer than its
// 10 ms timer (the output gives it) and a short peak, such as most of a tsc run, can be missed. A
// warm check still starts a compiler process of its own, as every check does. Both projects are
// tiny, so the ratios say little about a real module.
import { execFileSync, spawn, spawnSync } from 'node:child_process'
import { mkdirSync, readFileSync, realpathSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'

import { CompilerSession } from '../framework/src/build/compiler/adapter.ts'
import { clientDeclarations } from '../framework/src/build/compiler/declarations.ts'
import { ModuleCompiler } from '../framework/src/build/compiler/index.ts'
import { minimumsFor } from '../framework/src/build/compiler/requirements.ts'
import {
  catalogue,
  extendingTsconfig,
  moduleConfig,
  project,
  sdk,
} from '../framework/test/module-compiler-fixture.ts'
import type { ProjectChanges } from '../framework/test/module-compiler-fixture.ts'

const runs = Math.max(2, Number(process.argv[2] ?? 5))
const cycles = 100
const cleanups: (() => void)[] = []
const after = (cleanup: () => void) => {
  cleanups.push(cleanup)
}
const tsc = join(import.meta.dirname, '..', 'framework', 'node_modules', '.bin', 'tsc')
const demo = join(import.meta.dirname, 'src', 'demo.ts')
const gc = (globalThis as { gc?: () => void }).gc

interface Run {
  readonly ms: number
  readonly status: number | null
  readonly stdout: string
  readonly stderr: string
}

// One process run to its end, timed from spawn to exit, with nothing else running in this process.
async function timed(command: string, args: string[], cwd: string): Promise<Run> {
  const started = performance.now()
  const child = spawn(command, args, { cwd, stdio: ['ignore', 'pipe', 'pipe'] })
  let [stdout, stderr] = ['', '']
  child.stdout.on('data', chunk => (stdout += chunk))
  child.stderr.on('data', chunk => (stderr += chunk))
  const status = await new Promise<number | null>(resolve => child.on('close', resolve))
  return { ms: performance.now() - started, status, stdout, stderr }
}

// The peak resident memory of a process and everything it starts, sampled with ps on a 10 ms
// timer, with the mean gap between samples, which ps itself stretches.
async function sampled(command: string, args: string[], cwd: string) {
  const child = spawn(command, args, { cwd, stdio: 'ignore' })
  let peak = 0
  const times: number[] = []
  const sample = () => {
    times.push(performance.now())
    const table = execFileSync('ps', ['-A', '-o', 'pid=,ppid=,rss='], { encoding: 'utf8' })
    const rows = table
      .trim()
      .split('\n')
      .map(line => line.trim().split(/\s+/).map(Number) as [number, number, number])
    const tree = new Set([child.pid])
    for (let grew = true; grew; ) {
      grew = false
      for (const [pid, parent] of rows) {
        if (tree.has(parent) && !tree.has(pid)) {
          tree.add(pid)
          grew = true
        }
      }
    }
    const total = rows.filter(([pid]) => tree.has(pid)).reduce((sum, [, , rss]) => sum + rss, 0)
    peak = Math.max(peak, total)
  }
  const timer = setInterval(sample, 10)
  const status = await new Promise<number | null>(resolve => child.on('exit', resolve))
  clearInterval(timer)
  const gaps = times.slice(1).map((time, index) => time - (times[index] ?? time))
  const gap = gaps.length === 0 ? NaN : gaps.reduce((sum, each) => sum + each, 0) / gaps.length
  return { mb: peak / 1024, gap, samples: times.length, status }
}

// What each command has to give back for its run to count.
function expectCheck(run: Run, label: string): void {
  let codes: string[] = []
  try {
    codes = (JSON.parse(run.stdout) as { code: string }[]).map(each => each.code)
  } catch {
    codes = []
  }
  const fine = run.status === 1 && run.stderr === '' && codes.join(' ') === 'BF-CAP-001 TS2322'
  if (!fine) {
    throw new Error(`${label}: the check exited ${run.status} with ${JSON.stringify(codes)}, ` +
      `stderr ${JSON.stringify(run.stderr.slice(0, 300))}`)
  }
}

function expectTsc(run: Run, label: string): void {
  if (run.status !== 2 || !run.stdout.includes('TS2322')) {
    throw new Error(`${label}: tsc exited ${run.status}, stdout ${JSON.stringify(run.stdout)}`)
  }
}

function expectBare(run: Run, label: string): void {
  if (run.status !== 0) throw new Error(`${label}: node exited ${run.status}`)
}

const median = (values: number[]) =>
  [...values].sort((a, b) => a - b)[Math.floor(values.length / 2)] ?? NaN
const ms = (values: number[]) => `${median(values).toFixed(0)} ms`
const mb = (values: number[]) => `${median(values).toFixed(0)} MB`
const spread = (values: number[]) => {
  const sorted = [...values].sort((a, b) => a - b)
  return `${ms(values)} (${sorted[0]?.toFixed(0)} to ${sorted.at(-1)?.toFixed(0)})`
}

// This process's children, from ps, less ps itself: the live ones with their memory, and the ones
// that have exited and are waiting for the event loop to reap them.
function children(): string {
  const done = spawnSync('ps', ['-A', '-o', 'pid=,ppid=,rss=,stat='], { encoding: 'utf8' })
  const rows = done.stdout
    .trim()
    .split('\n')
    .map(line => line.trim().split(/\s+/))
    .filter(([pid, parent]) => Number(parent) === process.pid && Number(pid) !== done.pid)
  const live = rows.filter(([, , , stat]) => !stat?.startsWith('Z'))
  const memory = live.reduce((sum, [, , rss]) => sum + Number(rss ?? 0), 0) / 1024
  return `${live.length} live (${memory.toFixed(0)} MB), ${rows.length - live.length} exited`
}

const turn = () => new Promise(resolve => setTimeout(resolve, 200))

// This process's own memory after a collection, when there's a collector to ask.
function own(): string {
  gc?.()
  const { rss, heapUsed } = process.memoryUsage()
  return `rss ${(rss / 2 ** 20).toFixed(0)} MB, heap ${(heapUsed / 2 ** 20).toFixed(1)} MB`
}

// The fixture with the workspace's own React and its real types in place of the stand-in.
function withRealReact(root: string): void {
  const require = createRequire(join(import.meta.dirname, '..', 'framework', 'package.json'))
  const react = dirname(realpathSync(require.resolve('react/package.json')))
  const workspace = createRequire(join(import.meta.dirname, '..', 'package.json'))
  const types = dirname(realpathSync(workspace.resolve('@types/react/package.json')))
  rmSync(join(root, 'node_modules', 'react'))
  symlinkSync(react, join(root, 'node_modules', 'react'))
  mkdirSync(join(root, 'node_modules', '@types'), { recursive: true })
  symlinkSync(types, join(root, 'node_modules', '@types', 'react'))
}

// One cold check through the adapter, timed step by step: the compiler's process starting, the
// project's settings and the SDK's import read, the declarations made, the program made over the
// layer, the diagnostics read, and the process closed.
function steps(root: string): Record<string, number> {
  const files = {
    root,
    tsconfig: join(root, 'tsconfig.json'),
    entry: join(root, 'src', 'module.tsx'),
  }
  const times: Record<string, number> = {}
  let started = performance.now()
  const lap = (name: string) => {
    const now = performance.now()
    times[name] = now - started
    started = now
  }
  const session = CompilerSession.open(root)
  lap('start the compiler')
  session.load(files, sdk)
  lap('read settings, resolve the SDK')
  const declarations = clientDeclarations(catalogue, sdk, minimumsFor({ slack: 2 }, catalogue))
  lap('make the declarations')
  session.baseline(declarations.text)
  lap('make the program')
  session.diagnostics()
  lap('check and read diagnostics')
  session.close()
  lap('close')
  return times
}

// Checks and previews of one project in this process, warm: the check, then a preview to each
// revision, by revision, as a preview back to the manifest's own Slack 2 costs less than one that
// changes the client.
async function warm(root: string, count: number) {
  const compiler = new ModuleCompiler({ catalogue, sdk })
  const checks: number[] = []
  const previews: Record<number, number[]> = { 1: [], 2: [], 3: [] }
  try {
    for (let cycle = 0; cycle < count; cycle++) {
      let lap = performance.now()
      await compiler.check({ root })
      checks.push(performance.now() - lap)
      for (const slack of [3, 2, 1]) {
        lap = performance.now()
        await compiler.simulate({ root }, { requires: { slack } })
        previews[slack]?.push(performance.now() - lap)
      }
    }
  } finally {
    compiler.close()
  }
  return { checks, previews }
}

// Spike for N26: what the widening search costs on top of a check, each in a session of its own,
// as a build's one check would have it. The projects extend the module config, with the stand-in
// React and with its real types, and then import each leaky package, which is the only time the
// search reads the files' references. The search keeps what it read of TypeScript's lib files
// for the life of the process, so the first run is shown on its own.
function wideningCost(): void {
  const allowed = JSON.parse(readFileSync(moduleConfig, 'utf8')).compilerOptions.lib as string[]
  const extending = (changes: ProjectChanges = {}) => project({ after }, {
    slack: 3,
    ...changes,
    files: { 'tsconfig.json': extendingTsconfig, ...changes.files },
  })
  const leaked = (name: 'leaky-lib' | 'leaky-node') => extending({
    leaky: [name],
    files: { 'src/leak.ts': `import type {} from '${name}'\n` },
  })
  const realReact = extending()
  withRealReact(realReact)
  const projects = [
    { label: 'the module config', root: extending() },
    { label: 'with real React types', root: realReact },
    { label: 'importing leaky-lib', root: leaked('leaky-lib') },
    { label: 'importing leaky-node', root: leaked('leaky-node') },
  ]
  console.log('The widening search, each run in a session of its own:')
  for (const { label, root } of projects) {
    const tsconfig = join(root, 'tsconfig.json')
    const files = { root, tsconfig, entry: join(root, 'src', 'module.tsx') }
    const declarations = clientDeclarations(catalogue, sdk, minimumsFor({ slack: 3 }, catalogue))
    const check: number[] = []
    const search: number[] = []
    const again: number[] = []
    let found = 0
    for (let run = 0; run < runs; run++) {
      const session = CompilerSession.open(root)
      try {
        session.load(files, sdk)
        let started = performance.now()
        session.baseline(declarations.text)
        session.diagnostics()
        check.push(performance.now() - started)
        started = performance.now()
        found = session.widening(allowed).length
        search.push(performance.now() - started)
        started = performance.now()
        session.widening(allowed)
        again.push(performance.now() - started)
      } finally {
        session.close()
      }
    }
    const later = (values: number[]) => ms(values.slice(1))
    console.log(`  ${label}: ${found} found; first run: check ${check[0]?.toFixed(0)} ms, ` +
      `search ${search[0]?.toFixed(0)} ms; later runs, median: check ${later(check)}, ` +
      `search ${later(search)}, the same search again in the session ${later(again)}`)
  }
}

try {
  // The widening search on its own, which cleans up first, as exit skips the finally below.
  if (process.argv[3] === 'widening') {
    wideningCost()
    for (const cleanup of cleanups) cleanup()
    process.exit(0)
  }
  const projects = [
    { label: 'fixture', root: project({ after }) },
    { label: 'fixture with real React types', root: project({ after }) },
  ]
  withRealReact(projects[1]?.root ?? '')
  const bare: number[] = []
  const first: Record<string, { check: number; tsc: number }> = {}
  const cold: Record<string, { check: number[]; tsc: number[] }> = {}
  for (const { label } of projects) cold[label] = { check: [], tsc: [] }
  for (let round = 0; round < runs; round++) {
    const order = round % 2 === 0 ? projects : [...projects].reverse()
    const nothing = await timed(process.execPath, ['-e', ''], import.meta.dirname)
    expectBare(nothing, 'bare node')
    if (round > 0) bare.push(nothing.ms)
    for (const { label, root } of order) {
      const check = await timed(process.execPath, [demo, '--json', root], root)
      expectCheck(check, label)
      const plain = await timed(tsc, ['-p', 'tsconfig.json', '--noEmit', '--pretty', 'false'], root)
      expectTsc(plain, label)
      if (round === 0) first[label] = { check: check.ms, tsc: plain.ms }
      else {
        cold[label]?.check.push(check.ms)
        cold[label]?.tsc.push(plain.ms)
      }
    }
  }
  console.log(`${runs} rounds, each project in turn, the order swapped every round; ` +
    'every run exited as expected.')
  console.log('Both projects are tiny, so the ratios say little about a real module.')
  console.log(`bare node, after the first round: ${spread(bare)}`)
  for (const { label } of projects) {
    const { check, tsc: plain } = cold[label] ?? { check: [], tsc: [] }
    const once = first[label]
    console.log(`\n${label}:`)
    console.log(`  first round (${projects[0]?.label === label ? 'ran first' : 'ran second'}): ` +
      `cold check ${once?.check.toFixed(0)} ms, tsc --noEmit ${once?.tsc.toFixed(0)} ms`)
    console.log(`  later rounds, median (range): cold check, own process ${spread(check)}, ` +
      `tsc --noEmit ${spread(plain)}`)
  }

  console.log('\npeak memory of the process tree, in runs of their own:')
  for (const { label, root } of projects) {
    const check = []
    const plain = []
    for (let run = 0; run < runs; run++) {
      check.push(await sampled(process.execPath, [demo, '--json', root], root))
      plain.push(await sampled(tsc, ['-p', 'tsconfig.json', '--noEmit'], root))
    }
    if (!check.every(each => each.status === 1) || !plain.every(each => each.status === 2)) {
      throw new Error(`${label}: a memory run didn't exit as expected`)
    }
    const gap = median([...check, ...plain].map(each => each.gap))
    console.log(`  ${label}: cold check ${mb(check.map(each => each.mb))}, ` +
      `tsc --noEmit ${mb(plain.map(each => each.mb))} ` +
      `(a sample every ${gap.toFixed(0)} ms, not 10)`)
  }

  for (const { label, root } of projects) {
    console.log(`\n${label}, in a warm process:`)
    const laps: Record<string, number[]> = {}
    for (let run = 0; run < runs; run++) {
      for (const [name, time] of Object.entries(steps(root))) (laps[name] ??= []).push(time)
    }
    console.log('  a cold check through the adapter, step by step:')
    for (const [name, times] of Object.entries(laps)) console.log(`    ${name}: ${ms(times)}`)

    const { checks, previews } = await warm(root, 30)
    console.log(`  a whole check, which still starts its own compiler process: ${ms(checks)} ` +
      `(${checks.length} checks)`)
    console.log(`  a derived preview to Slack 3 ${ms(previews[3] ?? [])}, ` +
      `Slack 1 ${ms(previews[1] ?? [])}, ` +
      `back to the manifest's Slack 2 ${ms(previews[2] ?? [])} (${checks.length} each)`)
  }

  // A @ts-expect-error over an unrelated error is enough to bring in the second check, which
  // looks for calls the directives hide.
  const main = readFileSync(join(projects[0]?.root ?? '', 'src', 'module.tsx'), 'utf8')
  for (const { label, root } of projects) {
    const directed = project({ after })
    if (label !== 'fixture') withRealReact(directed)
    writeFileSync(join(directed, 'src', 'module.tsx'),
      `${main}\n// @ts-expect-error\nexport const quiet: number = 'x'\n`)
    const without = await warm(root, 30)
    const withIt = await warm(directed, 30)
    console.log(`\n${label}, the cost of a directive (30 each, warm): ` +
      `check ${ms(without.checks)} without, ${ms(withIt.checks)} with; ` +
      `preview to Slack 3 ${ms(without.previews[3] ?? [])} without, ` +
      `${ms(withIt.previews[3] ?? [])} with`)
  }

  for (const { label, root } of projects) {
    const compiler = new ModuleCompiler({ catalogue, sdk })
    const early: number[] = []
    const late: number[] = []
    try {
      await turn()
      console.log(`\n${label}, ${cycles} cycles of a check and three previews:`)
      console.log(`  before: ${own()}, children ${children()}`)
      for (let cycle = 0; cycle < cycles; cycle++) {
        const started = performance.now()
        await compiler.check({ root })
        for (const slack of [3, 2, 1]) await compiler.simulate({ root }, { requires: { slack } })
        const whole = performance.now() - started
        if (cycle < 10) early.push(whole)
        if (cycle >= cycles - 10) late.push(whole)
        if (cycle === cycles / 2 - 1) console.log(`  halfway: ${own()}, children ${children()}`)
      }
      console.log(`  after ${cycles}, still open: ${own()}, children ${children()}`)
    } finally {
      compiler.close()
    }
    console.log(`  just after close: ${own()}, children ${children()}`)
    await turn()
    console.log(`  after one turn of the event loop: ${own()}, children ${children()}`)
    console.log(`  a cycle: first 10 ${ms(early)}, last 10 ${ms(late)}`)
  }
} finally {
  for (const cleanup of cleanups) cleanup()
}
