// Records what a module built with SDK 1.7.0 holds of Bifrost's side in bifrost-1.7.0-client.json:
// the caps it hard-codes and each call it makes with the arg keys it sends. It reads the sources
// of the v1.7.0 tag out of git as text and never runs them, and stops at anything it can't read
// rather than leave it out. The tag doesn't move, so it's only there to show where the numbers
// came from. From the repo's root, with --check to compare without writing:
// node modules/framework/test/fixtures/record-sdk-1.7.0.ts
import { execFileSync } from 'node:child_process'
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

const tag = 'v1.7.0'
const file = join(import.meta.dirname, 'bifrost-1.7.0-client.json')
const calls = 'modules/framework/src/client/calls.ts'
const schema = 'modules/framework/src/blocks/schema.ts'

const git = (...args: string[]) =>
  execFileSync('git', args, { cwd: import.meta.dirname, encoding: 'utf8' })

const source = (path: string) => git('show', `${tag}:${path}`)

// The caps in one frozen object, each a whole number or a product of them.
function capsIn(text: string, name: string): Record<string, number> {
  const body = text.split(`export const ${name} = Object.freeze({\n`)[1]?.split('\n})')[0]
  if (body === undefined) throw new Error(`${tag} has no ${name}`)
  const lines = body.split('\n').map(line => line.trim())
  const caps = lines.filter(line => line !== '' && !line.startsWith('//'))
  return Object.fromEntries(
    caps.map(line => {
      const [, key, value] = /^(\w+): ([\d_]+(?: \* [\d_]+)*),$/.exec(line) ?? []
      if (key === undefined || value === undefined) throw new Error(`Can't read ${line}`)
      const factors = value.split(' * ').map(each => Number(each.replaceAll('_', '')))
      return [key, factors.reduce((product, each) => product * each, 1)]
    }),
  )
}

// Every call('name', { key, key: value }) in the client, with its keys sorted.
function callsIn(text: string): Record<string, string[]> {
  const made = [...text.matchAll(/\bcall\('([\w.]+)'(?:, \{ ([^}]*) \})?\)/g)]
  const written = [...text.matchAll(/\bcall\('/g)]
  if (made.length === 0 || made.length !== written.length) {
    throw new Error(`Read ${made.length} of the ${written.length} calls`)
  }
  return Object.fromEntries(
    made.map(([, name = '', args = '']) => {
      const keys = args.split(', ').filter(each => each !== '')
      return [name, keys.map(each => each.split(':')[0] ?? '').sort()]
    }),
  )
}

const client = source(calls)
const recorded = {
  bifrost: tag.slice(1),
  commit: git('rev-parse', `${tag}^{commit}`).trim(),
  from: Object.fromEntries(
    [calls, schema].map(path => [path, git('rev-parse', `${tag}:${path}`).trim()]),
  ),
  limits: capsIn(client, 'limits'),
  moduleLimits: capsIn(source(schema), 'moduleLimits'),
  calls: callsIn(client),
}

if (process.argv.includes('--check')) {
  const kept: unknown = JSON.parse(readFileSync(file, 'utf8'))
  const same = JSON.stringify(kept) === JSON.stringify(recorded)
  console.log(same ? 'The recording is what the tag holds.' : "The recording isn't the tag's.")
  if (!same) process.exitCode = 1
} else {
  writeFileSync(file, `${JSON.stringify(recorded, null, 2)}\n`)
}
