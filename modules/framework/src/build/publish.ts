// How a build reaches the folder Bifrost Dev loads, so Bifrost only ever takes a whole build from
// it. Beside module.js, bifrost-module.json and sample-data.json the folder holds
// bifrost-publication.json, the record: a format number and the SHA-256 of each of the three
// files, null for a sample file the build hasn't got. The record goes in last, staged and renamed,
// and that rename is the commit, so a folder whose files match its record is one build, whatever
// order its files arrived in.
//
// A publication takes the folder's writer lock, so a second build waits for it, or uses the one the
// dev command holds for its whole session. While it waits it only reads: once the folder holds
// exactly its own build, finished, there's nothing left to do, so it's done without the lock and
// without writing a byte. With the lock, it removes what an interrupted one left in .staging, and
// writes nothing at all when the folder already holds the build and its record. Otherwise it
// writes .bifrost-publishing, the in-progress marker, before it touches anything else, stages each
// file whose bytes differ and the new record, renames them over their names in the order
// module.js, sample-data.json (or unlinks it), bifrost-module.json, leaves unchanged files alone
// and renames the record last. Only then does anything else in the folder go, and the marker with
// it. The folder itself is never removed, so a watch on it carries on.
//
// The marker is what keeps a part-written folder from reading as a legacy module, one an older SDK
// built with no record. A folder with a record that doesn't match its files already reads as
// unfinished, but a first publication into an empty folder, or into one an older SDK wrote, has no
// record to mismatch, and moving an old record aside would leave exactly that. So the marker goes
// in first, and Bifrost reads a folder that has it, and no record that matches, as unfinished. It
// stays in from then until the record is, across an interrupted publication and the one that
// recovers it, and Bifrost looks for it and then the record again once it has read a legacy
// folder's files, so a publication that starts meanwhile can't hand it some of each build. That
// order matters, as it looks at two moments: a publication that finishes between the two looks
// has taken its marker away by the second, but only once its record was in.

import { Buffer } from 'node:buffer'
import { spawnSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import {
  linkSync,
  lstatSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { join } from 'node:path'
import { remedy, say } from './diagnostics.ts'

import { sha256 } from './files.ts'

// The names a publication owns in its folder.
export const publicationNames = Object.freeze({
  code: 'module.js',
  manifest: 'bifrost-module.json',
  sample: 'sample-data.json',
  record: 'bifrost-publication.json',
  marker: '.bifrost-publishing',
  lock: '.bifrost-publish.lock',
  staging: '.staging',
})

// The record's format. Bifrost reads a record of a format it doesn't know as neither a finished
// publication nor a legacy module, so this only goes up when a reader of this one would misread it.
export const recordFormat = 1

// The bytes a publication puts in the folder, null for no sample data.
export interface PublicationFiles {
  readonly code: Buffer
  readonly manifest: Buffer
  readonly sample: Buffer | null
}

// Each point a publication passes, in order. marked and staged come only when something changed,
// and each file's own step only when its bytes did.
export type PublishStep =
  | 'locked'
  | 'recovered'
  | 'marked'
  | 'staged'
  | 'module.js'
  | 'sample-data.json'
  | 'bifrost-module.json'
  | 'committed'
  | 'cleaned'

export interface PublishOptions {
  // The folder as a message names it, the full path when it's left out.
  readonly folder?: string
  // How long to wait for another writer's lock before refusing, in milliseconds, 10 seconds when
  // it's left out.
  readonly lockWait?: number
  // The lock a long-lived writer already holds on the folder, from holdLock, which the publication
  // uses rather than taking one of its own and leaves held when it's done.
  readonly lock?: HeldLock
  // Called after each step, for the workspace's tests, which pause or stop a publication there.
  readonly afterStep?: (step: PublishStep) => void | Promise<void>
}

export interface Published {
  // The names whose bytes changed, in the order they went in, and none when the folder already
  // held the build.
  readonly changed: readonly string[]
}

// A publication that didn't happen or didn't finish, with a stable code and what an agent would
// act on in details.
export class PublishError extends Error {
  readonly code: string
  readonly details: Readonly<Record<string, unknown>>
  // What to do about it, a line each.
  readonly remedies: readonly string[]

  constructor(
    code: string,
    message: string,
    details: Readonly<Record<string, unknown>>,
    remedies: readonly string[] = [],
  ) {
    super(message)
    this.name = 'PublishError'
    this.code = code
    this.details = details
    this.remedies = remedies
  }
}

// The codes a publication refuses with.
export const publishCodes = Object.freeze({
  // Another live writer held the folder's lock for longer than the wait.
  locked: 'BF-PUB-001',
  // A write in the folder failed.
  writeFailed: 'BF-PUB-002',
})

// The record for the files, as the writer writes it, so the same build always gives the same bytes.
export function publicationRecord(files: PublicationFiles): string {
  const record = {
    format: recordFormat,
    files: {
      [publicationNames.code]: sha256(files.code),
      [publicationNames.manifest]: sha256(files.manifest),
      [publicationNames.sample]: files.sample === null ? null : sha256(files.sample),
    },
  }
  return `${JSON.stringify(record, null, 2)}\n`
}

// Publishes the files into out, making it if it's missing. A write that fails throws a
// PublishError and leaves the folder reading as unfinished, which the next publication recovers.
export async function publish(
  out: string,
  files: PublicationFiles,
  options: PublishOptions = {},
): Promise<Published> {
  const folder = options.folder ?? out
  const step = async (name: PublishStep) => {
    await options.afterStep?.(name)
  }
  const wait = options.lockWait ?? 10_000
  const held = options.lock
  const record = Buffer.from(publicationRecord(files))
  const wanted: [string, Buffer | null][] = [
    [publicationNames.code, files.code],
    [publicationNames.sample, files.sample],
    [publicationNames.manifest, files.manifest],
  ]
  const lock = await writing(folder, async () => {
    mkdirSync(out, { recursive: true })
    if (held === undefined) return takeLock(out, wait, folder, () => isIn(out, wanted, record))
    await held.confirm(wait, folder)
    // The lock stays with its holder once this publication's done.
    return { release: () => {} }
  })
  if (lock === null) return { changed: [] }
  try {
    await step('locked')
    const staging = join(out, publicationNames.staging)
    await writing(folder, () => rmSync(staging, { recursive: true, force: true }))
    await step('recovered')

    const changed = wanted.filter(([name, bytes]) => !holds(out, name, bytes)).map(([name]) => name)
    if (changed.length > 0 || !holds(out, publicationNames.record, record)) {
      // The marker stays in from here until the record's in, with no moment without it, so a
      // folder an interrupted publication left with part of a build never reads as a legacy
      // module while this one recovers it. A plain file or a folder with its name already marks
      // the folder and is left as it is, as nothing's ever written into the marker. Anything else
      // there, such as a link, which a module's repo can carry and a write would follow, is
      // replaced by a new empty file in one rename, which never follows it.
      const marker = join(out, publicationNames.marker)
      await writing(folder, () => {
        const found = lookAt(marker)
        if (found?.isFile() || found?.isDirectory()) return
        const fresh = `${marker}.${process.pid}.${randomUUID()}`
        writeFileSync(fresh, '', { flag: 'wx' })
        renameSync(fresh, marker)
      })
      await step('marked')
      await writing(folder, () => {
        mkdirSync(staging)
        for (const [name, bytes] of wanted) {
          if (bytes !== null && changed.includes(name)) writeFileSync(join(staging, name), bytes)
        }
        writeFileSync(join(staging, publicationNames.record), record)
      })
      await step('staged')
      for (const [name, bytes] of wanted) {
        if (!changed.includes(name)) continue
        await writing(folder, () => {
          if (bytes === null) rmSync(join(out, name), { force: true })
          else renameSync(join(staging, name), join(out, name))
        })
        await step(name as PublishStep)
      }
      const into = join(out, publicationNames.record)
      await writing(folder, () => renameSync(join(staging, publicationNames.record), into))
      await step('committed')
    }

    // Everything else in the folder goes once the record is in, as the build has always left only
    // what it published, and the marker and .staging go last. The lock's own files are left to it.
    const kept = new Set<string>([publicationNames.code, publicationNames.manifest])
    kept.add(publicationNames.record)
    if (files.sample !== null) kept.add(publicationNames.sample)
    await writing(folder, () => {
      for (const name of readdirSync(out)) {
        if (kept.has(name) || name.startsWith(publicationNames.lock)) continue
        if (name === publicationNames.marker || name === publicationNames.staging) continue
        rmSync(join(out, name), { recursive: true, force: true })
      }
      rmSync(join(out, publicationNames.marker), { recursive: true, force: true })
      rmSync(staging, { recursive: true, force: true })
    })
    await step('cleaned')
    return { changed }
  } finally {
    lock.release()
  }
}

// True when the folder's name is a plain file with exactly these bytes, or isn't there when bytes
// is null.
function holds(out: string, name: string, bytes: Buffer | null): boolean {
  const path = join(out, name)
  const found = lookAt(path)
  if (bytes === null) return found === null
  if (found === null || !found.isFile() || found.size !== bytes.length) return false
  return readFileSync(path).equals(bytes)
}

// Whether the folder holds exactly this build, finished, for a writer without the lock. It looks at
// the record first and for the marker last. The marker goes in before the holder changes any file
// and stays until its record is in, so a folder that's partly another build never passes. A file
// that goes while it's being read is one the holder is changing.
function isIn(
  out: string,
  wanted: readonly (readonly [string, Buffer | null])[],
  record: Buffer,
): boolean {
  try {
    return (
      holds(out, publicationNames.record, record) &&
      wanted.every(([name, bytes]) => holds(out, name, bytes)) &&
      lookAt(join(out, publicationNames.marker)) === null
    )
  } catch {
    return false
  }
}

function lookAt(path: string) {
  try {
    return lstatSync(path)
  } catch {
    return null
  }
}

// Runs a write in the folder, turning a failure of the file system into the approved refusal,
// "Couldn't update <folder>: <reason>", with Node's code for it in details.
async function writing<T>(folder: string, write: () => T | Promise<T>): Promise<T> {
  try {
    return await write()
  } catch (error) {
    if (error instanceof PublishError || !isSystemError(error)) throw error
    throw new PublishError(
      publishCodes.writeFailed,
      say(publishCodes.writeFailed, 'writeFailed', { folder, reason: error.message }),
      {
        folder,
        reason: error.code,
      },
    )
  }
}

function isSystemError(error: unknown): error is Error & { code: string } {
  return error instanceof Error && 'code' in error && typeof error.code === 'string'
}

// MARK: The writer lock

// Who holds a folder's lock: the writer's pid and when its process started, which tells it apart
// from a later process that's been given the same pid.
interface Holder {
  readonly pid: number
  readonly startedAt: string
}

// This process, as its lock names it.
const self: Holder = {
  pid: process.pid,
  startedAt: new Date(performance.timeOrigin).toISOString(),
}

interface Lock {
  release(): void
}

// A folder's lock that a writer keeps across publications, as the dev command does for its whole
// session, so it never waits on itself between edits, and a second writer beside it, such as a
// build, waits or refuses as it would for any other writer. A lock that names this process and
// its start time is this one, and counts as held. When it's gone, as when the folder was removed,
// the next publication takes it again, waiting for any writer that got there first.
export interface HeldLock {
  // Makes sure the folder's lock is this writer's, taking it again when it isn't.
  confirm(wait: number, folder: string): Promise<void>
  release(): void
}

// Takes the folder's lock and keeps it until release, making the folder if it's missing. Another
// live writer's lock is waited for, as a publication waits, and the wait running out refuses.
export async function holdLock(
  out: string,
  options: Pick<PublishOptions, 'folder' | 'lockWait'> = {},
): Promise<HeldLock> {
  const folder = options.folder ?? out
  const path = join(out, publicationNames.lock)
  let current = await writing(folder, () => {
    mkdirSync(out, { recursive: true })
    return takeLock(out, options.lockWait ?? 10_000, folder)
  })
  return {
    async confirm(wait, folder) {
      const found = readLock(path)
      if (found?.holder?.pid !== self.pid || found.holder.startedAt !== self.startedAt) {
        current = await takeLock(out, wait, folder)
      }
    },
    release: () => current.release(),
  }
}

// Takes the folder's lock, an exclusive file made with an atomic link, so it appears with its whole
// content or not at all. A lock whose process has gone is taken over, and one a live writer holds
// is waited for, polling, until wait runs out, when the publication refuses. It looks before it
// makes its own, so waiting writes nothing. Given done, it gives null as soon as that says there's
// nothing left to take the lock for.
async function takeLock(out: string, wait: number, folder: string): Promise<Lock>
async function takeLock(
  out: string,
  wait: number,
  folder: string,
  done: () => boolean,
): Promise<Lock | null>
async function takeLock(
  out: string,
  wait: number,
  folder: string,
  done = () => false,
): Promise<Lock | null> {
  const path = join(out, publicationNames.lock)
  const text = `${JSON.stringify(self)}\n`
  const until = Date.now() + wait
  for (;;) {
    const found = readLock(path)
    if (found === null) {
      const made = linked(path, text)
      if (made !== null) return made
      continue
    }
    if (found.holder === null || !isAlive(found.holder)) {
      takeOver(path, found.ino)
      continue
    }
    if (done()) return null
    if (Date.now() >= until) {
      const { pid } = found.holder
      throw new PublishError(
        publishCodes.locked,
        say(publishCodes.locked, 'locked', { folder, pid }),
        {
          folder,
          lock: publicationNames.lock,
          pid,
          startedAt: found.holder.startedAt,
        },
        [remedy(publishCodes.locked, 'ask', {})],
      )
    }
    await new Promise(resolve => setTimeout(resolve, 100))
  }
}

// Makes the lock with this process's text, or gives null when something already has its name. The
// text goes into a file of its own first, which the link then names, and which goes either way.
function linked(path: string, text: string): Lock | null {
  const temporary = `${path}.${process.pid}.${randomUUID()}`
  writeFileSync(temporary, text, { flag: 'wx' })
  try {
    linkSync(temporary, path)
    const { ino } = lstatSync(path)
    return { release: () => release(path, ino) }
  } catch (error) {
    if (isSystemError(error) && error.code === 'EEXIST') return null
    throw error
  } finally {
    rmSync(temporary, { force: true })
  }
}

// Lets the lock go, unless a writer that took this one for a dead writer's has its own there now.
function release(path: string, ino: number): void {
  if (lookAt(path)?.ino === ino) rmSync(path, { force: true })
}

// The lock as it's on disk now, with its holder or null when it isn't one this writer reads, or
// null when it's gone.
function readLock(path: string): { holder: Holder | null; ino: number } | null {
  try {
    const { ino } = lstatSync(path)
    const value: unknown = JSON.parse(readFileSync(path, 'utf8'))
    return { holder: isHolder(value) ? value : null, ino }
  } catch (error) {
    const found = lookAt(path)
    // A lock let go between the two looks is gone, and a file with its name by now is another
    // writer's, for the next look to read. A link to nothing says there's no file too, but no
    // writer's lock is one, so it's nobody's.
    const gone = isSystemError(error) && error.code === 'ENOENT'
    if (found === null || (gone && !found.isSymbolicLink())) return null
    return { holder: null, ino: found.ino }
  }
}

function isHolder(value: unknown): value is Holder {
  if (typeof value !== 'object' || value === null) return false
  const { pid, startedAt } = value as Record<string, unknown>
  if (!Number.isSafeInteger(pid) || (pid as number) <= 0 || typeof startedAt !== 'string') {
    return false
  }
  return !Number.isNaN(Date.parse(startedAt))
}

// Moves the lock it judged dead out of the way. Another writer can have taken it over and made its
// own in the time between, so what was moved has to be the same file, by its inode, and anything
// else is put back.
function takeOver(path: string, ino: number): void {
  const aside = `${path}.${process.pid}.${randomUUID()}`
  try {
    renameSync(path, aside)
  } catch (error) {
    if (isSystemError(error) && error.code === 'ENOENT') return
    throw error
  }
  try {
    if (lstatSync(aside).ino !== ino) linkSync(aside, path)
  } catch {
    // Someone has made a lock since, which stands. The moved one's writer finds it isn't its own
    // when it lets go, and the record keeps the folder from reading as one build either way.
  } finally {
    rmSync(aside, { force: true })
  }
}

// True while the holder's process runs: its pid is there, and, where ps can say, the process with
// that pid didn't start after the lock's time. ps gives a start to the second, from when the pid
// was exec'd, which for a version manager's shim is before Node's own start, so the holder itself
// never shows a later start than its lock, while a process that was given a dead writer's pid
// always started after it. Only a start more than the second ps cuts it to after the lock's time
// is another process. A pid that's gone is dead, and one this writer can't look into counts as
// alive, so a lock is only ever taken over when its writer has certainly gone. A lock whose time
// doesn't parse is one this writer can't read (isHolder), which is taken over.
function isAlive(holder: Holder): boolean {
  try {
    process.kill(holder.pid, 0)
  } catch (error) {
    if (isSystemError(error) && error.code === 'ESRCH') return false
  }
  if (holder.pid === self.pid) return holder.startedAt === self.startedAt
  const started = startTime(holder.pid)
  if (started === null) return true
  return started - Date.parse(holder.startedAt) < 1000
}

// When the process started, from ps, which gives it to the second, or null when ps can't say. ps
// gives it in UTC, so the hour the clocks go back can't make it an hour out.
function startTime(pid: number): number | null {
  const ps = spawnSync('ps', ['-o', 'lstart=', '-p', String(pid)], {
    encoding: 'utf8',
    env: { ...process.env, LC_ALL: 'C', TZ: 'UTC0' },
    timeout: 2000,
  })
  if (ps.status !== 0) return null
  const time = Date.parse(`${ps.stdout.trim()} GMT`)
  return Number.isNaN(time) ? null : time
}
