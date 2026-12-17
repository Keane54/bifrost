// Vitest runs this once before host-check's tests. It builds the three module folders with
// node build.ts, in Node as an author's build runs, since the tests read what it writes. Its
// output stays out of the way unless the build fails, so a --reporter=json run keeps clean JSON.
import { execFileSync } from 'node:child_process'
import { join } from 'node:path'

export default function setup(): void {
  execFileSync(process.execPath, ['build.ts'], {
    cwd: join(import.meta.dirname, '..'),
    stdio: ['ignore', 'pipe', 'pipe'],
  })
}
