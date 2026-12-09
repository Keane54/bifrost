// Pins React and react-reconciler to exact versions. The renderer is written against one
// reconciler, and a new one can ask for a host config method it hasn't got or commit in another
// order, so an upgrade is a deliberate change to these pins, which the host check then proves in
// the real host.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'

const read = (path: string) => readFileSync(join(import.meta.dirname, '..', '..', path), 'utf8')

const framework = JSON.parse(read('framework/package.json'))
const hostCheck = JSON.parse(read('host-check/package.json'))

// The versions of a package the lockfile resolves, read from the keys of its packages: sections
// as text, such as react@19.3.1 or '@types/react@19.3.0'. A key has to be the whole name, so
// react doesn't match react-reconciler@ or @types/react@.
function lockedVersions(name: string): string[] {
  const versions: string[] = []
  let inPackages = false
  for (const line of read('pnpm-lock.yaml').split('\n')) {
    if (/^\S/.test(line)) inPackages = line === 'packages:'
    const key = inPackages ? /^ {2}(['"]?)(.+)@([^@'"]+)\1:$/.exec(line) : null
    if (key !== null && key[2] === name) versions.push(key[3])
  }
  return versions
}

test('reactAndTheReconcilerArePinnedExactly', () => {
  assert.equal(framework.dependencies['react-reconciler'], '0.34.0')
  assert.equal(framework.peerDependencies.react, '19.3.1')
  // The lockfile resolves exactly one React and one reconciler, at those versions.
  assert.deepEqual(lockedVersions('react'), ['19.3.1'])
  assert.deepEqual(lockedVersions('react-reconciler'), ['0.34.0'])
  assert.equal(hostCheck.dependencies['@bifrost-modules/module-framework'], 'workspace:*')
})
