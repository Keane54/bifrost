// Reads wire.lock.json as a git commit has it, so the lock a change is compared with comes from
// a base the change can't touch, such as the PR's base commit in CI, rather than from the same
// checkout as the specs, where a narrowing could be committed together with a lock rewritten to
// match it.
import { execFileSync } from 'node:child_process'

export class BaseError extends Error {}

export interface Base {
  // The ref as it was given, and the commit it names.
  ref: string
  commit: string
  // The lock's text at that commit, or undefined when it has none, which only the commit that
  // brings the lock in should see.
  lock: string | undefined
}

function git(repo: string, args: string[]): string {
  return execFileSync('git', args, {
    cwd: repo,
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe'],
    maxBuffer: 16 * 1024 * 1024,
  })
}

// The commit a ref names in the repo, or undefined when it doesn't name one.
function commitOf(repo: string, ref: string): string | undefined {
  try {
    return git(repo, ['rev-parse', '--verify', '--quiet', `${ref}^{commit}`]).trim()
  } catch {
    return undefined
  }
}

// The lock at lockFile, a path from the repo's root, as the commit ref names has it. Throws
// BaseError for a ref that doesn't name a commit here, and for any other trouble git has reading
// it, such as a tree a shallow fetch left out, as a base that can't be read mustn't quietly turn
// into a base without a lock, which would check the specs against the checkout's own.
export function readBase(repo: string, ref: string, lockFile: string): Base {
  // A ref starting with a dash would reach git as an option.
  const commit = ref.startsWith('-') ? undefined : commitOf(repo, ref)
  if (commit === undefined) {
    throw new BaseError(`--base: "${ref}" isn't a commit git can find here, so fetch it first`)
  }
  // ls-tree lists nothing and succeeds when the commit has no such file, and fails when git
  // can't read the commit's tree at all.
  let listed: string
  try {
    listed = git(repo, ['ls-tree', '-z', '--full-tree', commit, '--', lockFile])
  } catch (error) {
    const said = String((error as { stderr?: unknown }).stderr ?? '').trim()
    throw new BaseError(`--base: git couldn't read ${lockFile} at ${commit.slice(0, 12)}` +
      (said === '' ? '' : `: ${said}`))
  }
  if (listed === '') return { ref, commit, lock: undefined }
  const [mode, type, object] = listed.split('\t')[0].split(' ')
  if (type !== 'blob' || mode === '120000') {
    throw new BaseError(`--base: ${lockFile} at ${commit.slice(0, 12)} isn't a file`)
  }
  try {
    return { ref, commit, lock: git(repo, ['cat-file', 'blob', object]) }
  } catch (error) {
    const said = String((error as { stderr?: unknown }).stderr ?? '').trim()
    throw new BaseError(`--base: ${lockFile} is at ${commit.slice(0, 12)}, but git couldn't read ` +
      `it${said === '' ? '' : `: ${said}`}`)
  }
}

// The first file in a commit's tree that shows the protocol was already there: a wire.lock.json
// anywhere, or a core.json beside a capabilities folder. A base from before the lock has neither,
// which a shallow fetch can still show, as it holds the base's tree. Throws BaseError when git
// can't list it.
export function protocolIn(repo: string, commit: string): string | undefined {
  let listed: string
  try {
    listed = git(repo, ['ls-tree', '-r', '-z', '--name-only', '--full-tree', commit])
  } catch (error) {
    const said = String((error as { stderr?: unknown }).stderr ?? '').trim()
    throw new BaseError(`--base: git couldn't list ${commit.slice(0, 12)}` +
      (said === '' ? '' : `: ${said}`))
  }
  const paths = listed.split('\0').filter(path => path !== '')
  const named = (path: string, name: string) => path === name || path.endsWith(`/${name}`)
  const lock = paths.find(path => named(path, 'wire.lock.json'))
  if (lock !== undefined) return lock
  return paths.find(path => {
    if (!named(path, 'core.json')) return false
    const capabilities = `${path.slice(0, -'core.json'.length)}capabilities/`
    return paths.some(other => other.startsWith(capabilities))
  })
}

// The base a run compares with: the one it's given, or with none, origin/main where HEAD left it
// for a local run. CI has to give one, as a base the run picked for itself there could be the
// change's own lock, so in CI a run without one is an error rather than a quiet fallback.
export function chosenBase(repo: string, given: string | undefined,
  ci: boolean): string | undefined {
  if (given !== undefined) return given
  if (ci) {
    throw new BaseError('--base: CI has to name the commit whose wire.lock.json the specs are ' +
      'checked against, as check.sh does with BIFROST_PROTOCOL_BASE')
  }
  return defaultBase(repo)
}

// The base a plain local run compares with when it isn't given one: origin/main where HEAD left
// it, so a branch that's behind main isn't told it took away what main added since, or
// origin/main itself when git can't find where they meet. undefined when there's no origin/main.
export function defaultBase(repo: string): string | undefined {
  const main = commitOf(repo, 'origin/main')
  if (main === undefined) return undefined
  try {
    return git(repo, ['merge-base', 'HEAD', main]).trim()
  } catch {
    return main
  }
}
