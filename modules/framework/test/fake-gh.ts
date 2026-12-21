// Writes a fake gh into a new temporary folder for the release tests, so attachRelease runs
// against something that answers as GitHub's CLI does without reaching the network or a real repo.
// It logs the arguments of every call, and keeps one release in a JSON file beside it:
// - api repos/{owner}/{repo}/releases/tags/<tag> prints the release, or says HTTP 404 and exits 1
//   when there isn't one.
// - release create <tag> <files> makes the release with those files, and release upload <tag>
//   <files> adds them to it. Each file gets the checksum GitHub would give it, sha256: and its
//   hash, unless the test asks for a wrong one or none.
// - hang makes any call whose arguments start with it wait 30 seconds without answering, and
//   ignoreTerm makes it ignore SIGTERM while it waits, as a stuck gh can.
// - noList makes the release it prints leave out its assets.
// - pause makes the first call whose arguments start with it wait until the test resumes it, so a
//   test can change the module while the release waits on GitHub.
// - fail makes any call whose arguments start with it print a server error and exit 1.
// Anything else exits 1 too. Each call notes its end, so a test can wait until none is running,
// and a paused call whose folder has gone ends rather than waiting for ever.
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import type { TestContext } from 'vitest'

export interface FakeAsset {
  name: string
  digest: string | null
}

export interface FakeGhOptions {
  // The release that's there before the test, none when it's left out.
  release?: { assets: FakeAsset[] } | null
  // The checksums the files that go up get, the real ones when it's left out.
  digests?: 'right' | 'wrong' | 'missing'
  fail?: string
  hang?: string
  ignoreTerm?: boolean
  noList?: boolean
  pause?: string
}

export interface FakeGh {
  // The gh to run.
  readonly gh: string
  // The arguments of every call so far, in order.
  calls(): string[][]
  // paused resolves once the call pause names is waiting, and resume lets it go on.
  paused(): Promise<void>
  resume(): void
  // finished resolves once every call so far has ended, however it ended.
  finished(): Promise<void>
  // The release as it is now, null when there isn't one.
  release(): { assets: FakeAsset[] } | null
}

const script = `
import { createHash } from 'node:crypto'
import { appendFileSync, existsSync, readFileSync, writeFileSync } from 'node:fs'
import { basename, join } from 'node:path'

const folder = process.argv[2]
const args = process.argv.slice(3)
appendFileSync(join(folder, 'calls.jsonl'), JSON.stringify(args) + '\\n')
// The call notes its end however it ends, a crash included, unless its folder has already gone.
process.on('exit', () => {
  try {
    appendFileSync(join(folder, 'ended'), 'ended\\n')
  } catch {}
})
const statePath = join(folder, 'state.json')
const state = JSON.parse(readFileSync(statePath, 'utf8'))
const stop = text => {
  process.stderr.write(text + '\\n')
  process.exit(1)
}
if (state.fail && args.join(' ').startsWith(state.fail)) {
  stop('gh: Server Error (HTTP 500)\\nThe server had a problem.')
}
if (state.pause && args.join(' ').startsWith(state.pause) && !existsSync(join(folder, 'paused'))) {
  writeFileSync(join(folder, 'paused'), '')
  // A test that ends without letting the call go takes the folder with it, and the call ends too.
  while (!existsSync(join(folder, 'resume'))) {
    if (!existsSync(folder)) process.exit(1)
    await new Promise(resolve => setTimeout(resolve, 10))
  }
}
if (state.hang && args.join(' ').startsWith(state.hang)) {
  if (state.ignoreTerm) process.on('SIGTERM', () => {})
  await new Promise(resolve => setTimeout(resolve, 30_000))
}
const asset = file => {
  const hash = createHash('sha256').update(readFileSync(file)).digest('hex')
  const digest = { right: 'sha256:' + hash, wrong: 'sha256:' + '0'.repeat(64), missing: null }
  return { name: basename(file), digest: digest[state.digests] }
}
const files = args.slice(3).filter(arg => !arg.startsWith('--'))
if (args[0] === 'api' && args[1].startsWith('repos/{owner}/{repo}/releases/tags/')) {
  if (state.release === null) {
    process.stdout.write('{"message":"Not Found","status":"404"}')
    stop('gh: Not Found (HTTP 404)')
  }
  const release = state.noList ? {} : state.release
  process.stdout.write(JSON.stringify({ tag_name: args[1].split('/').at(-1), ...release }))
} else if (args[0] === 'release' && args[1] === 'create') {
  state.release = { assets: files.map(asset) }
} else if (args[0] === 'release' && args[1] === 'upload' && state.release !== null) {
  state.release.assets.push(...files.map(asset))
} else {
  stop('fake gh: unknown call ' + args.join(' '))
}
writeFileSync(statePath, JSON.stringify(state))
`

export function fakeGh(t: TestContext, options: FakeGhOptions = {}): FakeGh {
  const folder = mkdtempSync(join(tmpdir(), 'fake-gh-'))
  t.onTestFinished(() => rmSync(folder, { recursive: true, force: true }))
  const state = {
    release: options.release ?? null,
    digests: options.digests ?? 'right',
    fail: options.fail ?? null,
    hang: options.hang ?? null,
    ignoreTerm: options.ignoreTerm ?? false,
    noList: options.noList ?? false,
    pause: options.pause ?? null,
  }
  writeFileSync(join(folder, 'state.json'), JSON.stringify(state))
  writeFileSync(join(folder, 'gh.mjs'), script)
  // A shell script runs the fake with this test's own node, whatever the PATH holds.
  const quote = (text: string) => `'${text.replaceAll("'", "'\\''")}'`
  const gh = join(folder, 'gh')
  const run = [process.execPath, join(folder, 'gh.mjs'), folder].map(quote).join(' ')
  writeFileSync(gh, `#!/bin/sh\nexec ${run} "$@"\n`)
  chmodSync(gh, 0o755)
  // The lines in one of the fake's files, none when it isn't there yet.
  const lines = (name: string) => {
    try {
      return readFileSync(join(folder, name), 'utf8')
        .split('\n')
        .filter(line => line !== '')
    } catch {
      return []
    }
  }
  return {
    gh,
    calls() {
      let text = ''
      try {
        text = readFileSync(join(folder, 'calls.jsonl'), 'utf8')
      } catch {
        return []
      }
      return text
        .split('\n')
        .filter(line => line !== '')
        .map(line => JSON.parse(line) as string[])
    },
    async paused() {
      const end = Date.now() + 20_000
      while (!existsSync(join(folder, 'paused'))) {
        if (Date.now() > end) throw new Error('the fake gh never paused')
        await new Promise(resolve => setTimeout(resolve, 10))
      }
    },
    resume: () => writeFileSync(join(folder, 'resume'), ''),
    async finished() {
      const end = Date.now() + 20_000
      while (lines('ended').length < lines('calls.jsonl').length) {
        if (Date.now() > end) throw new Error('a call to the fake gh never ended')
        await new Promise(resolve => setTimeout(resolve, 10))
      }
    },
    release() {
      const state = JSON.parse(readFileSync(join(folder, 'state.json'), 'utf8'))
      return state.release as { assets: FakeAsset[] } | null
    },
  }
}
