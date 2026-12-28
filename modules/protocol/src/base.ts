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
  return { ref, commit, lock: fileAt(repo, commit, lockFile, '--base') }
}

// The text of the file at path, from the repo's root, in the commit, or undefined when the commit
// has no such file. Any other trouble git has reading it is a BaseError starting with flag, the
// option that asked for it, as a file that can't be read mustn't pass for one that isn't there.
export function fileAt(
  repo: string,
  commit: string,
  path: string,
  flag: string,
): string | undefined {
  // ls-tree lists nothing and succeeds when the commit has no such file, and fails when git
  // can't read the commit's tree at all.
  let listed: string
  try {
    listed = git(repo, ['ls-tree', '-z', '--full-tree', commit, '--', path])
  } catch (error) {
    const said = String((error as { stderr?: unknown }).stderr ?? '').trim()
    throw new BaseError(
      `${flag}: git couldn't read ${path} at ${commit.slice(0, 12)}` +
        (said === '' ? '' : `: ${said}`),
    )
  }
  if (listed === '') return undefined
  const [mode, type, object] = listed.split('\t')[0].split(' ')
  if (type !== 'blob' || mode === '120000') {
    throw new BaseError(`${flag}: ${path} at ${commit.slice(0, 12)} isn't a file`)
  }
  try {
    return git(repo, ['cat-file', 'blob', object])
  } catch (error) {
    const said = String((error as { stderr?: unknown }).stderr ?? '').trim()
    throw new BaseError(
      `${flag}: ${path} is at ${commit.slice(0, 12)}, but git couldn't read ` +
        `it${said === '' ? '' : `: ${said}`}`,
    )
  }
}

// The files under a folder, a path from the repo's root, in the commit, each by its path in the
// folder with the id git has for its text, so a folder is compared without reading every file. None
// when the commit has no such folder. flag starts any error, as in fileAt.
export function filesAt(
  repo: string,
  commit: string,
  folder: string,
  flag: string,
): Map<string, string> {
  let listed: string
  try {
    listed = git(repo, ['ls-tree', '-r', '-z', '--full-tree', commit, '--', `${folder}/`])
  } catch (error) {
    const said = String((error as { stderr?: unknown }).stderr ?? '').trim()
    throw new BaseError(
      `${flag}: git couldn't list ${folder} at ${commit.slice(0, 12)}` +
        (said === '' ? '' : `: ${said}`),
    )
  }
  return new Map(
    listed
      .split('\0')
      .filter(line => line !== '')
      .map(line => {
        const [about, path] = line.split('\t')
        return [path.slice(folder.length + 1), about.split(' ')[2]]
      }),
  )
}

// The commit a release tag such as v1.8.0 names here, or undefined when there's no such tag, as a
// shallow clone or one that didn't fetch the tags has none.
export function tagCommit(repo: string, tag: string): string | undefined {
  return commitOf(repo, `refs/tags/${tag}`)
}

// The tags here, by name: every one, or only those in this branch's history. A shallow clone can't
// tell which those are, and halfway through a merge HEAD hasn't got what it brings in, so both
// count every one. A folder that's no git repo, such as a source archive, has none.
export function tags(repo: string, every: boolean): string[] {
  try {
    const all =
      every ||
      mergedFrom(repo) !== undefined ||
      git(repo, ['rev-parse', '--is-shallow-repository']).trim() === 'true'
    return git(repo, ['tag', '--list', ...(all ? [] : ['--merged', 'HEAD'])])
      .split('\n')
      .filter(tag => tag !== '')
  } catch {
    return []
  }
}

// Every file in a commit's tree, by path from the repo's root. Throws BaseError starting with
// flag when git can't list it.
function treePaths(repo: string, commit: string, flag: string): string[] {
  let listed: string
  try {
    listed = git(repo, ['ls-tree', '-r', '-z', '--name-only', '--full-tree', commit])
  } catch (error) {
    const said = String((error as { stderr?: unknown }).stderr ?? '').trim()
    throw new BaseError(
      `${flag}: git couldn't list ${commit.slice(0, 12)}` + (said === '' ? '' : `: ${said}`),
    )
  }
  return listed.split('\0').filter(path => path !== '')
}

const named = (path: string, name: string) => path === name || path.endsWith(`/${name}`)

// Whether the core.json at core sits beside a capabilities folder, as the protocol's does.
const besideCapabilities = (paths: string[], core: string) => {
  const capabilities = `${core.slice(0, -'core.json'.length)}capabilities/`
  return paths.some(other => other.startsWith(capabilities))
}

// The first file in a commit's tree that shows the protocol was already there: a wire.lock.json
// anywhere, or a core.json beside a capabilities folder. A base from before the lock has neither,
// which a shallow fetch can still show, as it holds the base's tree. Throws BaseError when git
// can't list it.
export function protocolIn(repo: string, commit: string): string | undefined {
  const paths = treePaths(repo, commit, '--base')
  const lock = paths.find(path => named(path, 'wire.lock.json'))
  if (lock !== undefined) return lock
  return paths.find(path => named(path, 'core.json') && besideCapabilities(paths, path))
}

// Where a commit's tree keeps the protocol's wire.lock.json, for a release tagged before the
// protocol folder moved. locks is every wire.lock.json in the tree, and folders the ones in a
// protocol folder, beside a core.json and a capabilities folder, leaving out any inside another
// such folder, as the protocol's own test fixtures are. So one folder is the protocol's, none
// means there's no protocol lock to read, and two or more can't be told apart. Throws BaseError
// starting with flag when git can't list the tree.
export function protocolLocks(
  repo: string,
  commit: string,
  flag: string,
): { locks: string[]; folders: string[] } {
  const paths = treePaths(repo, commit, flag)
  const locks = paths.filter(path => named(path, 'wire.lock.json'))
  const folderOf = (lock: string) => lock.slice(0, -'wire.lock.json'.length)
  const candidates = locks.filter(lock => {
    const core = `${folderOf(lock)}core.json`
    return paths.includes(core) && besideCapabilities(paths, core)
  })
  const folders = candidates.filter(
    lock => !candidates.some(other => other !== lock && folderOf(lock).startsWith(folderOf(other))),
  )
  return { locks, folders }
}

// The base a run compares with: the one it's given, or with none, origin/main where HEAD left it
// for a local run. CI has to give one, as a base the run picked for itself there could be the
// change's own lock, so in CI a run without one is an error rather than a quiet fallback.
export function chosenBase(
  repo: string,
  given: string | undefined,
  ci: boolean,
): string | undefined {
  if (given !== undefined) return given
  if (ci) {
    throw new BaseError(
      '--base: CI has to name the commit whose wire.lock.json the specs are ' +
        'checked against, as check.sh does with BIFROST_PROTOCOL_BASE',
    )
  }
  return defaultBase(repo)
}

// The base a plain local run compares with when it isn't given one: origin/main where HEAD left
// it, so a branch that's behind main isn't told it took away what main added since, or
// origin/main itself when git can't find where they meet. undefined when there's no origin/main.
// Halfway through merging main in, HEAD is still the branch's own commit, so it's the commit of
// main being merged, or the branch's additions would take revisions main has used.
export function defaultBase(repo: string): string | undefined {
  const main = commitOf(repo, 'origin/main')
  if (main === undefined) return undefined
  const merging = mergedFrom(repo)
  if (merging !== undefined) return merging
  try {
    return git(repo, ['merge-base', 'HEAD', main]).trim()
  } catch {
    return main
  }
}

// The commit of origin/main a merge that isn't committed yet brings in, or undefined when there's
// no merge or it brings in something else, such as another branch.
export function mergedFrom(repo: string): string | undefined {
  const merging = commitOf(repo, 'MERGE_HEAD')
  if (merging === undefined) return undefined
  try {
    git(repo, ['merge-base', '--is-ancestor', merging, 'origin/main'])
    return merging
  } catch {
    return undefined
  }
}
