// Measures what the module compiler costs, which the write-ups record. It's run by hand, never by
// the tests, with node --expose-gc bench.ts [runs] so memory after disposal can be read after a
// collection. For the fixture as it is, and with React's real types, it times:
//   - a cold check through the thin caller in a process of its own, against tsc --noEmit and a
//     bare Node, each with the peak memory of the whole process tree;
//   - where a cold check's time goes, through the adapter step by step;
//   - a check and a derived preview in a warm process;
//   - a long run of checks and previews, with the process's memory and children as it goes;
//   - memory after close, with the compiler's process gone.
import { execFileSync, spawn, spawnSync } from 'node:child_process'
import { mkdirSync, realpathSync, rmSync, symlinkSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'

import { CompilerSession } from '../framework/src/build/compiler/adapter.ts'
import { clientDeclarations } from '../framework/src/build/compiler/declarations.ts'
import { ModuleCompiler } from '../framework/src/build/compiler/index.ts'
import { minimumsFor } from '../framework/src/build/compiler/requirements.ts'
import { catalogue, project, sdk } from '../framework/test/module-compiler-fixture.ts'

const runs = Number(process.argv[2] ?? 5)
const cycles = 100
const cleanups: (() => void)[] = []
const after = (cleanup: () => void) => {
  cleanups.push(cleanup)
}
const tsc = join(import.meta.dirname, '..', 'framework', 'node_modules', '.bin', 'tsc')
const demo = join(import.meta.dirname, 'src', 'demo.ts')
const gc = (globalThis as { gc?: () => void }).gc

// The peak resident memory of a process and everything it starts, sampled every 10 ms, with its
// wall time.
async function measure(command: string, args: string[], cwd: string) {
  const started = performance.now()
  const child = spawn(command, args, { cwd, stdio: 'ignore' })
  let peak = 0
  const sample = () => {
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
  await new Promise(resolve => child.on('exit', resolve))
  clearInterval(timer)
  return { ms: performance.now() - started, mb: peak / 1024 }
}

const median = (values: number[]) =>
  [...values].sort((a, b) => a - b)[Math.floor(values.length / 2)] ?? 0
const ms = (values: number[]) => `${median(values).toFixed(0)} ms`
const mb = (values: number[]) => `${median(values).toFixed(0)} MB`
const both = (values: { ms: number; mb: number }[]) =>
  `${ms(values.map(each => each.ms))}, peak ${mb(values.map(each => each.mb))}`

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

try {
  const bare = []
  for (let run = 0; run < runs; run++) {
    bare.push(await measure(process.execPath, ['-e', ''], import.meta.dirname))
  }
  console.log(`bare node, median of ${runs}: ${both(bare)}`)
  const projects = [
    ['fixture', false],
    ['fixture with real React types', true],
  ] as const
  for (const [label, real] of projects) {
    const root = project({ after })
    if (real) withRealReact(root)
    const cold = []
    const plain = []
    for (let run = 0; run < runs; run++) {
      cold.push(await measure(process.execPath, [demo, '--json', root], root))
      plain.push(await measure(tsc, ['-p', 'tsconfig.json', '--noEmit'], root))
    }
    console.log(`\n${label}, median of ${runs}:`)
    console.log(`  cold check, own process: ${both(cold)}`)
    console.log(`  tsc --noEmit:            ${both(plain)}`)

    const laps: Record<string, number[]> = {}
    for (let run = 0; run < runs; run++) {
      for (const [name, time] of Object.entries(steps(root))) (laps[name] ??= []).push(time)
    }
    console.log('  a cold check in a warm process, step by step:')
    for (const [name, times] of Object.entries(laps)) console.log(`    ${name}: ${ms(times)}`)

    const compiler = new ModuleCompiler({ catalogue, sdk })
    const checks: number[] = []
    const previews: number[] = []
    const early: number[] = []
    const late: number[] = []
    try {
      await turn()
      console.log(`  before the long run: ${own()}, children ${children()}`)
      for (let cycle = 0; cycle < cycles; cycle++) {
        const started = performance.now()
        let lap = performance.now()
        await compiler.check({ root })
        checks.push(performance.now() - lap)
        for (const slack of [3, 2, 1]) {
          lap = performance.now()
          await compiler.simulate({ root }, { requires: { slack } })
          previews.push(performance.now() - lap)
        }
        const whole = performance.now() - started
        if (cycle < 10) early.push(whole)
        if (cycle >= cycles - 10) late.push(whole)
        if (cycle === cycles / 2 - 1) console.log(`  halfway: ${own()}, children ${children()}`)
      }
      console.log(`  after ${cycles} cycles, still open: ${own()}, children ${children()}`)
    } finally {
      compiler.close()
    }
    console.log(`  just after close: ${own()}, children ${children()}`)
    await turn()
    console.log(`  after one turn of the event loop: ${own()}, children ${children()}`)
    console.log(`  warm check: ${ms(checks)}, derived preview: ${ms(previews)} ` +
      `(${checks.length} checks, ${previews.length} previews)`)
    console.log(`  a cycle of a check and three previews: first 10 ${ms(early)}, ` +
      `last 10 ${ms(late)}`)
  }
} finally {
  for (const cleanup of cleanups) cleanup()
}
