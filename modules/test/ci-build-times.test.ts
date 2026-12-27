// scripts/ci_build_times.py on a repo of its own with two builds that are only a few files. What
// matters is which files look older than a build: one that looks older but has changed since would
// leave a stale build, and the two builds can come from different runs.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  utimesSync,
  writeFileSync,
} from 'node:fs'
import { devNull, tmpdir } from 'node:os'
import { join } from 'node:path'

import type { TestContext } from 'vitest'
import { test } from 'vitest'

const script = join(import.meta.dirname, '..', '..', 'scripts', 'ci_build_times.py')
const caches = {
  tests: ['.build/pkg/object', '.build/ci-build-times-tests.json'],
  apps: ['.build/xcode/object', '.build/xcode-release/object', '.build/ci-build-times-apps.json'],
}
type Build = keyof typeof caches

// A runner whose clock the test sets: each run checks files out at its own second.
function runner(t: TestContext) {
  const root = mkdtempSync(join(tmpdir(), 'bifrost-build-times-'))
  t.onTestFinished(() => rmSync(root, { recursive: true, force: true }))
  const repo = join(root, 'repo')
  mkdirSync(repo)
  const run = (command: string, ...args: string[]) => {
    const env = {
      PATH: process.env.PATH ?? '',
      HOME: root,
      GIT_CONFIG_GLOBAL: devNull,
      GIT_CONFIG_NOSYSTEM: '1',
    }
    const done = spawnSync(command, args, { cwd: repo, env, encoding: 'utf8' })
    assert.equal(done.status, 0, done.stdout + done.stderr)
    return done.stdout
  }
  run('git', 'init', '-q')
  writeFileSync(join(repo, '.gitignore'), '.build/\n')
  const author = ['-c', 'user.name=t', '-c', 'user.email=t@t']
  const commit = () => run('git', ...author, 'commit', '-qm', 'files', '--allow-empty')
  const times = (...args: string[]) => run('python3', '-I', script, ...args)
  return {
    repo,
    times,
    // The files as a checkout leaves them, all new at that second, with no build.
    checkout(second: number, files: Record<string, string>) {
      rmSync(join(repo, '.build'), { recursive: true, force: true })
      for (const [name, text] of Object.entries(files)) {
        writeFileSync(join(repo, name), text)
        utimesSync(join(repo, name), second, second)
      }
      run('git', 'add', '.')
    },
    // Builds, saves and puts the cache away, with the time of the save set to the second.
    save(build: Build, second: number, cache: string) {
      for (const path of caches[build].slice(0, -1)) {
        mkdirSync(join(repo, path, '..'), { recursive: true })
        writeFileSync(join(repo, path), `${build} at ${second}`)
      }
      commit()
      times('save', build)
      const json = join(repo, caches[build].at(-1) ?? '')
      const saved = JSON.parse(readFileSync(json, 'utf8')) as { saved: number }
      writeFileSync(json, JSON.stringify({ ...saved, saved: second * 1e9 }))
      caches[build].forEach((path, index) => {
        copyFileSync(join(repo, path), join(root, `${cache}-${build}-${index}`))
      })
    },
    restoreCache(build: Build, cache: string) {
      caches[build].forEach((path, index) => {
        mkdirSync(join(repo, path, '..'), { recursive: true })
        copyFileSync(join(root, `${cache}-${build}-${index}`), join(repo, path))
      })
    },
    second: (name: string) => statSync(join(repo, name)).mtimeMs / 1000,
    has: (path: string) => existsSync(join(repo, path)),
    commit,
  }
}

test('unchangedFilesGetTheirTimesBackAndChangedOnesStayNew', t => {
  const mac = runner(t)
  mac.checkout(1000, { same: 'a', changed: 'a' })
  mac.save('tests', 1100, 'one')
  mac.save('apps', 1200, 'one')

  mac.checkout(2000, { same: 'a', changed: 'b' })
  mac.commit()
  mac.restoreCache('tests', 'one')
  mac.restoreCache('apps', 'one')
  mac.times('restore')
  assert.deepEqual([mac.second('same'), mac.second('changed')], [1000, 2000])
  assert.ok(mac.has('.build/pkg/object') && mac.has('.build/xcode/object'))
})

// The second run was cancelled after it saved the tests' build, so the apps' is from the first.
test('aFileIsNeverOlderThanABuildThatDidNotSeeIt', t => {
  const mac = runner(t)
  mac.checkout(1000, { same: 'a', changed: 'a', undone: 'a' })
  mac.save('tests', 1100, 'one')
  mac.save('apps', 1200, 'one')
  mac.checkout(2000, { same: 'a', changed: 'b', undone: 'b', added: 'a' })
  mac.commit()
  mac.restoreCache('tests', 'one')
  mac.restoreCache('apps', 'one')
  mac.times('restore')
  mac.save('tests', 2100, 'two')

  mac.checkout(3000, { same: 'a', changed: 'b', undone: 'a', added: 'a' })
  mac.commit()
  mac.restoreCache('tests', 'two')
  mac.restoreCache('apps', 'one')
  mac.times('restore')
  // The tests' build has both of these already, and to the apps' they're newer than it is.
  assert.deepEqual([mac.second('changed'), mac.second('added')], [2000, 2000])
  assert.equal(mac.second('same'), 1000)
  // This one is what the apps' build saw, but at that time it'd look older than the tests' build,
  // which saw the other text.
  assert.equal(mac.second('undone'), 3000)
})

test('aBuildThatIsNotCompleteGoesAndTheOtherStays', t => {
  const mac = runner(t)
  mac.checkout(1000, { same: 'a' })
  mac.save('tests', 1100, 'one')
  mac.save('apps', 1200, 'one')

  mac.checkout(2000, { same: 'a' })
  mac.commit()
  mac.restoreCache('tests', 'one')
  mac.restoreCache('apps', 'one')
  rmSync(join(mac.repo, '.build/xcode-release/object'))
  mac.times('restore')
  assert.deepEqual([mac.has('.build/pkg/object'), mac.has('.build/xcode')], [true, false])
  assert.equal(mac.second('same'), 1000)

  // Times that can't be read, and none at all.
  writeFileSync(join(mac.repo, '.build/ci-build-times-tests.json'), '{')
  mac.times('restore')
  assert.equal(mac.has('.build/pkg'), false)
  mac.restoreCache('tests', 'one')
  rmSync(join(mac.repo, '.build/ci-build-times-tests.json'))
  mac.times('restore')
  assert.equal(mac.has('.build/pkg'), false)
})

// A plan holds the path of the Metal compiler, and that's another one on every machine.
test('aRestoredBuildLosesItsPlansAndKeepsTheRest', t => {
  const mac = runner(t)
  const data = '.build/pkg/out/Intermediates.noindex/XCBuildData'
  mac.checkout(1000, { same: 'a' })
  mkdirSync(join(mac.repo, data, 'a.xcbuilddata'), { recursive: true })
  writeFileSync(join(mac.repo, data, 'a.xcbuilddata', 'manifest.json'), '{}')
  writeFileSync(join(mac.repo, data, 'build.db'), 'what was built')
  mac.save('tests', 1100, 'one')
  assert.ok(mac.has(`${data}/a.xcbuilddata`), 'the rest of this run can still use it')

  mac.times('restore')
  assert.equal(mac.has(`${data}/a.xcbuilddata`), false)
  assert.ok(mac.has(`${data}/build.db`) && mac.has('.build/pkg/object'))
})

test('aBuildFromAChangedTreeIsNotDescribed', t => {
  const mac = runner(t)
  mac.checkout(1000, { same: 'a' })
  mac.save('tests', 1100, 'one')
  writeFileSync(join(mac.repo, 'same'), 'b')
  assert.match(mac.times('save', 'tests'), /::warning::/)
  assert.equal(mac.has('.build/ci-build-times-tests.json'), false)
})
