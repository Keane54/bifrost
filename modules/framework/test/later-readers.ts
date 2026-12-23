// The harness's readers of a sample file as the generator writes them once some answers have gained
// a field, for later-fields.test.ts to put in place of the real ones, as no real answer has a later
// field yet. It's the real specs with a field added to three of their types, planned against the
// real lock as a branch is, so each capability goes up a revision and the fields come in with it.
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { loadSpecs } from '../../protocol/src/check.ts'
import { readLock } from '../../protocol/src/lock.ts'
import { outputs } from '../../protocol/src/outputs.ts'
import { planLock } from '../../protocol/src/plan.ts'
import { loadReleased } from '../../protocol/src/released.ts'
import { loadReleases } from '../../protocol/src/releases.ts'

const protocol = join(import.meta.dirname, '..', '..', 'protocol')
const testing = join(import.meta.dirname, '..', 'src', 'testing')

const specs = loadSpecs(protocol)
const type = (capability: string, name: string) => {
  const found = specs.specs.find(spec => spec.capability === capability)?.types[name]
  if (found === undefined) throw new Error(`${capability}.json has no type ${name}`)
  return found
}
const session = type('bifrost-data', 'Session')
session.fields.pinned = 'bool'
session.sample = { ...session.sample, pinned: false }
const message = type('slack', 'SlackMessage')
message.fields.pins = { int: [0, 1000] }
message.sample = { ...message.sample, pins: 0 }
const channel = type('slack', 'SlackChannel')
channel.fields.topic = { kept: 80 }
channel.sample = { ...channel.sample, topic: '' }

const releases = loadReleases(protocol)
const released = loadReleased(protocol, releases)
const base = readLock(readFileSync(join(protocol, 'wire.lock.json'), 'utf8'))
const { lock } = planLock(base, specs, released)
const files = outputs(specs, lock, releases, released)

// The revision each capability's new fields came in with.
export const since = {
  data: lock.capabilities['bifrost-data']?.revision ?? 0,
  slack: lock.capabilities.slack?.revision ?? 0,
}

// The generated file itself, run from a scratch folder, with its imports still the framework's own.
export async function laterReader(name: 'bifrost-data' | 'slack'): Promise<object> {
  const text = files.get(`modules/framework/src/testing/generated/${name}.ts`)
  if (text === undefined) throw new Error(`The generator wrote no readers for ${name}`)
  const folder = mkdtempSync(join(tmpdir(), 'bifrost-later-readers-'))
  try {
    const file = join(folder, `${name}.ts`)
    writeFileSync(
      file,
      text
        .replaceAll("from '../../", `from '${join(testing, '..')}/`)
        .replaceAll("from '../", `from '${testing}/`),
    )
    return await import(file)
  } finally {
    rmSync(folder, { recursive: true, force: true })
  }
}
