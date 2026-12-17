// Measures what the module compiler costs next to a plain tsc of the same project, which the B2
// write-up records. It's run by hand, never by the tests. For each project, the fixture as it is
// and the fixture with React's real types, it times a cold check through the thin caller in a
// process of its own and tsc --noEmit, both with the peak memory of the whole process tree, then
// in one process a check followed by a run of previews derived from it.
//
// Usage: node bench.ts [runs], 5 runs when it's left out.
import { spawn } from 'node:child_process'
import { execFileSync } from 'node:child_process'
import { mkdirSync, realpathSync, rmSync, symlinkSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'

import { ModuleCompiler } from '../framework/src/build/compiler/index.ts'
import { catalogue, project, sdk } from '../framework/test/module-compiler-fixture.ts'

const runs = Number(process.argv[2] ?? 5)
const cleanups: (() => void)[] = []
const after = (cleanup: () => void) => {
  cleanups.push(cleanup)
}
const tsc = join(import.meta.dirname, '..', 'framework', 'node_modules', '.bin', 'tsc')
const demo = join(import.meta.dirname, 'src', 'demo.ts')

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

// The fixture with the workspace's own React and its real types in place of the stand-in.
function withRealReact(root: string): void {
  const require = createRequire(join(import.meta.dirname, '..', 'framework', 'package.json'))
  const react = dirname(realpathSync(require.resolve('react/package.json')))
  const types = dirname(realpathSync(createRequire(join(import.meta.dirname, '..', 'package.json'))
    .resolve('@types/react/package.json')))
  rmSync(join(root, 'node_modules', 'react'))
  symlinkSync(react, join(root, 'node_modules', 'react'))
  mkdirSync(join(root, 'node_modules', '@types'), { recursive: true })
  symlinkSync(types, join(root, 'node_modules', '@types', 'react'))
}

try {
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
    const compiler = new ModuleCompiler({ catalogue, sdk })
    const checks = []
    const previews = []
    try {
      for (let run = 0; run < runs; run++) {
        let started = performance.now()
        await compiler.check({ root })
        checks.push(performance.now() - started)
        for (const slack of [3, 2, 3, 1]) {
          started = performance.now()
          await compiler.simulate({ root }, { requires: { slack } })
          previews.push(performance.now() - started)
        }
      }
    } finally {
      compiler.close()
    }
    const ms = (values: number[]) => `${median(values).toFixed(0)} ms`
    const mb = (values: number[]) => `${median(values).toFixed(0)} MB`
    console.log(`${label}, median of ${runs}:`)
    const both = (values: { ms: number; mb: number }[]) =>
      `${ms(values.map(each => each.ms))}, peak ${mb(values.map(each => each.mb))}`
    console.log(`  cold check, own process: ${both(cold)}`)
    console.log(`  tsc --noEmit:            ${both(plain)}`)
    console.log(`  check in a warm process: ${ms(checks)}`)
    console.log(`  derived preview:         ${ms(previews)} (${previews.length} previews)`)
  }
} finally {
  for (const cleanup of cleanups) cleanup()
}
