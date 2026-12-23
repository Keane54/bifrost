// The real publication, driven step by step from outside, for the tests that hold it against a
// reader: Bifrost's PublicationWriterTests and this workspace's own publish tests. It publishes the
// three files given into the folder given, as `bifrost-module build` does, and needs nothing but
// Node, as publish.ts imports nothing outside Node, so Swift's tests can run it before the
// workspace is installed.
//
//   node modules/framework/test/publish-stop.ts <out> <module.js> <manifest> <sample-data.json|->
//     [--stop <step>] [--pause] [--lock-wait <ms>]
//
// With --stop it kills itself as soon as it has passed that step, as a crash or a closed terminal
// would, so its lock, marker and staged files stay where they were. --lock-wait says how long it
// waits for another writer's lock before it refuses, 10 seconds without it. With --pause it says
// each step on its own line and waits for a line on stdin before going on. Each line goes out with
// a write that's finished before anything else happens, so a reader sees it even when the next
// thing is the kill. At the end it says "published" and the names it changed.
import { Buffer } from 'node:buffer'
import { readFileSync, writeSync } from 'node:fs'
import { createInterface } from 'node:readline'

import type { PublishStep } from '../src/build/publish.ts'
import { publish } from '../src/build/publish.ts'

const [out, code, manifest, sample, ...rest] = process.argv.slice(2)
if (out === undefined || code === undefined || manifest === undefined || sample === undefined) {
  writeSync(
    2,
    'Usage: publish-stop.ts <out> <code> <manifest> <sample|-> [--stop <step>] [--pause]\n',
  )
  process.exit(2)
}
const stopIndex = rest.indexOf('--stop')
const stop = stopIndex >= 0 ? rest[stopIndex + 1] : undefined
const pause = rest.includes('--pause')
const waitIndex = rest.indexOf('--lock-wait')
const lockWait = waitIndex >= 0 ? Number(rest[waitIndex + 1]) : undefined

const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]()

const say = (line: string) => writeSync(1, `${line}\n`)

async function afterStep(step: PublishStep): Promise<void> {
  if (step === stop) {
    say(`stopped ${step}`)
    process.kill(process.pid, 'SIGKILL')
  }
  if (!pause) return
  say(step)
  await lines.next()
}

const published = await publish(
  out,
  {
    code: readFileSync(code),
    manifest: readFileSync(manifest),
    sample: sample === '-' ? null : Buffer.from(readFileSync(sample)),
  },
  { afterStep, ...(lockWait === undefined ? {} : { lockWait }) },
)
say(`published ${published.changed.join(' ')}`.trimEnd())
process.exit(0)
