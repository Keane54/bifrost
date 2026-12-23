// bifrost-module test: the module's tests through Vitest's own command, `vitest run`, with the
// config the SDK ships beside this file, so a module needs no config file. Vitest is the module's
// own, found from its folder as Node would find it, and runs in a process of its own, so nothing
// else the command does ever loads it. Vitest has the terminal to itself while it runs, and the
// command exits with Vitest's own status.
import { spawn } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { constants } from 'node:os'
import { dirname, extname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const own = fileURLToPath(import.meta.url)

// The shipped config, as a .ts beside the source or a .js beside the built file.
export const testConfigFile = join(dirname(own), `vitest.config${extname(own)}`)

// Vitest's command, from the module's own Vitest. Node's error says so when there isn't one.
export function vitestCommand(root: string): string {
  const manifest = createRequire(join(root, 'package.json')).resolve('vitest/package.json')
  const { bin } = JSON.parse(readFileSync(manifest, 'utf8')) as {
    bin: string | Record<string, string>
  }
  return join(dirname(manifest), typeof bin === 'string' ? bin : (bin.vitest ?? ''))
}

// Runs the tests, with the arguments given after Vitest's own, and gives back the status to exit
// with: Vitest's, or 128 plus the signal's number when a signal ended it. A Ctrl-C reaches Vitest
// from the terminal, so this process only waits for it, and a TERM sent to this one alone is
// passed on.
export function runTests(root: string, args: readonly string[]): Promise<number> {
  const config = ['--config', testConfigFile, '--configLoader', 'native']
  const child = spawn(process.execPath, [vitestCommand(root), 'run', ...config, ...args], {
    cwd: root,
    stdio: 'inherit',
  })
  const wait = () => {}
  const pass = () => child.kill('SIGTERM')
  process.on('SIGINT', wait)
  process.on('SIGTERM', pass)
  return new Promise((resolve, reject) => {
    const done = () => {
      process.off('SIGINT', wait)
      process.off('SIGTERM', pass)
    }
    child.on('error', error => {
      done()
      reject(error)
    })
    child.on('exit', (code, signal) => {
      done()
      resolve(signal === null ? (code ?? 1) : 128 + (constants.signals[signal] ?? 0))
    })
  })
}
