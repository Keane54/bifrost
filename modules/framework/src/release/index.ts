// Attaches a module's build to its GitHub release, which the module's release workflow runs on a
// pushed tag. Bifrost installs a release from exactly two files, bifrost-module.json and
// module.js, and won't take files that change on a tag it's seen, so this only ever adds what a
// release hasn't got, and then checks GitHub's checksum of each against the file it built. A file
// that's there already stays as it is when its checksum says it's the one this build made, so a run
// that stopped part of the way, or the same tag run again, can finish. gh runs with its arguments
// as a list and no shell, in the module's folder, so it finds the repo there.
//
// What goes up is the bytes the build published, kept in memory, never the files in dist, as
// another build can replace those while this one waits on GitHub. They go up as copies in a
// private folder of their own, under the names Bifrost installs from, which goes once gh is done,
// or when a signal ends the release meanwhile, and the out folder's lock is never held while gh
// runs.
import { execFile } from 'node:child_process'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

import type { Built } from '../build/index.ts'
import { readManifest, sha256 } from '../build/index.ts'
import { checkTag, parseVersion } from '../build/version.ts'

/** Which module to release, and how. Everything but `root` can be left out. */
export interface ReleaseOptions {
  /** The module's folder. */
  root: string
  /** The gh to run, gh on the PATH when it's left out. */
  gh?: string
  /**
   * How long one gh call can take before it's stopped, in milliseconds: 30 seconds to read a
   * release and 2 minutes to create one or upload to it, when they're left out.
   */
  timeouts?: { read?: number; write?: number }
  /** Builds all the same when there are files the type check can't look at (BF-CAP-004). */
  allowUnchecked?: boolean
}

/** A release that didn't go up, or went up wrong, with the reason as its message. */
export class ReleaseError extends Error {
  constructor(message: string) {
    super(message)
    this.name = 'ReleaseError'
  }
}

// The files of a release, in the order they go up and are checked.
const FILES = ['bifrost-module.json', 'module.js'] as const

interface Asset {
  name: string
  digest?: string | null
}

interface Release {
  assets: Asset[]
}

/**
 * Builds a module and adds its files to the tag's GitHub release, as `bifrost-module release` does.
 * It publishes, so it's for the module's release workflow. It throws a `ReleaseError` when the tag
 * isn't the manifest's version or the release already has a different file.
 */
// It checks the manifest and that the tag is its version before anything else, so a wrong tag
// builds nothing, then builds the module into dist and checks the tag again against the manifest
// that build published, as the file can change while it builds. Then it creates the release with
// the two files the build published, or uploads whichever of them one that's there hasn't got, and
// reads it back to check each checksum. Gives the build it released.
export async function attachRelease(tag: string, options: ReleaseOptions): Promise<Built> {
  const root = resolve(options.root)
  const gh = options.gh ?? 'gh'
  const limits = {
    read: options.timeouts?.read ?? 30_000,
    write: options.timeouts?.write ?? 120_000,
  }
  matchTag(tag, readManifest(root).version)
  const { buildModuleWithInputs } = await import('../build/module-build.ts')
  const { published, ...built } = await buildModuleWithInputs({
    root,
    allowUnchecked: options.allowUnchecked === true,
  })
  const content = { 'bifrost-module.json': published.manifest, 'module.js': published.code }
  const { version } = JSON.parse(published.manifest.toString('utf8')) as { version: string }
  matchTag(tag, version)
  const matches = (file: (typeof FILES)[number], { digest }: Asset): boolean => {
    if (typeof digest !== 'string' || !digest.startsWith('sha256:')) {
      throw new ReleaseError(
        `GitHub hasn't given ${file} a checksum, and Bifrost won't install a release without one.`,
      )
    }
    return digest === `sha256:${sha256(content[file])}`
  }
  const { out, codeSha256, bytes, validation, diagnostics, findings } = built
  const released = { out, codeSha256, bytes, validation, diagnostics, findings }

  const existing = await readRelease(gh, root, tag, limits.read)
  const lacking = FILES.filter(file => {
    const there = existing?.assets.find(asset => asset.name === file)
    if (there === undefined) return true
    if (matches(file, there)) return false
    throw new ReleaseError(
      `The release ${tag} already has a different ${file}. Bifrost won't use files that change ` +
        "on a tag it's seen, so make a new version instead.",
    )
  })
  if (lacking.length === 0) return released
  const copies = mkdtempSync(join(tmpdir(), 'bifrost-release-'))
  // A signal that ends the release while gh runs, a Ctrl-C or a cancelled CI job, skips the
  // finally, so a handler takes the copies away too. It's only there while they are, and once
  // it's gone it ends the process as the signal would have, unless something else listens for it.
  const removeCopies = () => rmSync(copies, { recursive: true, force: true })
  const onSignal = (signal: NodeJS.Signals) => {
    stopListening()
    removeCopies()
    if (process.listenerCount(signal) === 0) process.kill(process.pid, signal)
  }
  const stopListening = () => {
    process.off('SIGINT', onSignal)
    process.off('SIGTERM', onSignal)
  }
  process.on('SIGINT', onSignal)
  process.on('SIGTERM', onSignal)
  try {
    const paths = lacking.map(file => {
      const path = join(copies, file)
      writeFileSync(path, content[file], { flag: 'wx', mode: 0o600 })
      return path
    })
    if (existing === null) {
      const prerelease = (parseVersion(version)?.prerelease.length ?? 0) > 0
      const flags = ['--verify-tag', '--generate-notes', ...(prerelease ? ['--prerelease'] : [])]
      const create = ['release', 'create', tag, ...paths, ...flags]
      await run(gh, create, root, `create the release ${tag}`, limits.write)
    } else {
      const upload = ['release', 'upload', tag, ...paths]
      await run(gh, upload, root, `upload to the release ${tag}`, limits.write)
    }
  } finally {
    stopListening()
    removeCopies()
  }

  const after = await readRelease(gh, root, tag, limits.read)
  for (const file of FILES) {
    const there = after?.assets.find(asset => asset.name === file)
    if (matches(file, there ?? { name: file })) continue
    throw new ReleaseError(
      `GitHub's checksum for ${file} doesn't match the file that was built, so check the ` +
        'release before anyone installs it.',
    )
  }
  return released
}

// Refuses a tag that isn't the manifest's version, before anything goes up.
function matchTag(tag: string, version: string): void {
  if (checkTag(tag, version)) return
  throw new ReleaseError(
    `The tag ${tag} doesn't match the manifest's version, ${version}, so nothing was ` +
      `released. Tag the commit v${version}, or change the version and tag again.`,
  )
}

// The release for the tag as GitHub's API gives it, or null when there isn't one, which gh says
// with an HTTP 404. gh fills in {owner} and {repo} from the repo it runs in.
async function readRelease(
  gh: string,
  root: string,
  tag: string,
  timeout: number,
): Promise<Release | null> {
  const path = `repos/{owner}/{repo}/releases/tags/${encodeURIComponent(tag)}`
  const what = `read the release ${tag}`
  const answer = await run(gh, ['api', path], root, what, timeout, true)
  if (answer === null) return null
  let release: unknown
  try {
    release = JSON.parse(answer)
  } catch {
    throw new ReleaseError(`gh couldn't ${what}: its answer wasn't JSON`)
  }
  const assets = (release as { assets?: unknown } | null)?.assets
  if (!Array.isArray(assets)) {
    throw new ReleaseError(`gh couldn't ${what}: the release GitHub gave back had no list of files`)
  }
  return { assets }
}

// What gh printed, or null for an HTTP 404 when notFound says that's an answer. Anything else it
// can't do is refused with the first line of what it said.
function run(
  gh: string,
  args: string[],
  root: string,
  what: string,
  timeout: number,
  notFound = false,
): Promise<string | null> {
  return new Promise((done, fail) => {
    // SIGKILL rather than execFile's SIGTERM, so a gh that ignores SIGTERM can't outlive its limit.
    const options = {
      cwd: root,
      encoding: 'utf8',
      maxBuffer: 16 * 1_048_576,
      timeout,
      killSignal: 'SIGKILL',
    } as const
    execFile(gh, args, options, (error, stdout, stderr) => {
      if (error === null) return done(stdout)
      if ((error as NodeJS.ErrnoException).code === 'ENOENT') {
        const text = "gh isn't installed here, or isn't on the PATH, so nothing was released."
        return fail(new ReleaseError(text))
      }
      if (error.killed) {
        return fail(
          new ReleaseError(
            `gh couldn't ${what}: it took longer than ${howLong(timeout)}, so it was stopped. ` +
              'Check the release on GitHub before you try again.',
          ),
        )
      }
      if (notFound && /\bHTTP 404\b/.test(stderr)) return done(null)
      const said = stderr.split('\n').find(line => line.trim() !== '') ?? error.message
      fail(new ReleaseError(`gh couldn't ${what}: ${said.trim()}`))
    })
  })
}

// A time limit in words, such as 30 seconds or 2 minutes.
function howLong(milliseconds: number): string {
  const seconds = Math.max(1, Math.round(milliseconds / 1_000))
  const [count, unit] = seconds % 60 === 0 ? [seconds / 60, 'minute'] : [seconds, 'second']
  return `${count} ${unit}${count === 1 ? '' : 's'}`
}
