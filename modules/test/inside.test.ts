// scripts/inside.sh's build, run on a copy of the script in a folder of its own with a fake pgrep
// and xcodebuild, so nothing here looks for a real app or builds one. Vitest runs this file as it
// is: pnpm exec vitest run test/inside.test.ts, from modules/.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  chmodSync,
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { delimiter, join } from 'node:path'

import { onTestFinished, test } from 'vitest'

const repo = join(import.meta.dirname, '..', '..')

// Runs a build with the app open or not. built says whether it got as far as xcodebuild, which
// fails here, as there's nothing to build.
function build(options: { open: boolean; args?: readonly string[] }) {
  const root = mkdtempSync(join(tmpdir(), 'bifrost-inside-'))
  onTestFinished(() => rmSync(root, { recursive: true, force: true }))
  for (const file of ['scripts/inside.sh', 'Config/Base.xcconfig']) {
    cpSync(join(repo, file), join(root, file))
  }
  const bin = join(root, 'bin')
  mkdirSync(bin)
  const built = join(root, 'built')
  const fakes = {
    pgrep: `exit ${options.open ? 0 : 1}`,
    xcodebuild: `: > '${built}'\nexit 1`,
  }
  for (const [name, script] of Object.entries(fakes)) {
    writeFileSync(join(bin, name), `#!/bin/sh\n${script}\n`)
    chmodSync(join(bin, name), 0o755)
  }
  const args = [join(root, 'scripts', 'inside.sh'), ...(options.args ?? ['build'])]
  const env = { PATH: [bin, process.env.PATH].join(delimiter), HOME: root }
  const done = spawnSync('sh', args, { cwd: root, env, encoding: 'utf8' })
  return { status: done.status, stderr: done.stderr, built: existsSync(built) }
}

// An open app goes on running the build it started with, and open would only bring that one to the
// front, so its files are never replaced under it.
test('anOpenAppIsNeverBuiltOver', () => {
  assert.deepEqual(build({ open: true }), {
    status: 1,
    stderr: 'inside.sh: Bifrost Inside is still running. Quit it first.\n',
    built: false,
  })
  const trial = build({ open: true, args: ['trial', 'build', 'owner/repo', '12'] })
  assert.equal(trial.stderr, 'inside.sh: Bifrost Trial is still running. Quit it first.\n')
  assert.equal(trial.built, false)
  assert.equal(build({ open: false }).built, true)
})
