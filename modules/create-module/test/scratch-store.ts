// Seeds a store and a cache of a test's own from the machine's, so an offline install can be given
// exactly what it needs and nothing else. pnpm can only fill a store from a registry, so this
// copies what a lockfile names out of the real one, which it only reads. That leans on how pnpm 12
// lays them out, so moving the pnpm pin may mean changing it here.
import { execFileSync } from 'node:child_process'
import { copyFileSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { basename, dirname, join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'

// The store keeps an index of packages by their integrity, each naming its files by their SHA-512.
// The environment is the one the lockfile's own install ran with, so it's the same store.
export function seedStore(lockfile: string, storeDir: string, env: NodeJS.ProcessEnv): void {
  const at = { cwd: dirname(lockfile), env, encoding: 'utf8' } as const
  const real = execFileSync('pnpm', ['store', 'path'], at).trim()
  const store = join(storeDir, basename(real))
  mkdirSync(store, { recursive: true })
  const from = new DatabaseSync(join(real, 'index.db'), { readOnly: true })
  const to = new DatabaseSync(join(store, 'index.db'))
  try {
    for (const table of ['package_index', 'package_index_alias']) {
      const made = from.prepare('SELECT sql FROM sqlite_master WHERE name = ?').get(table)
      to.exec(String(made?.sql))
    }
    // A key is the integrity, a tab and the package, and a newline is the character after a tab.
    const packages = from.prepare('SELECT * FROM package_index WHERE key > ? AND key < ?')
    const add = to.prepare('INSERT OR IGNORE INTO package_index VALUES (?, ?)')
    for (const [, integrity] of readFileSync(lockfile, 'utf8').matchAll(/integrity: ([^,}]+)/g)) {
      for (const { key, data } of packages.all(`${integrity}\t`, `${integrity}\n`)) {
        add.run(key as string, data as Uint8Array)
        copyFiles(Buffer.from(data as Uint8Array).toString('latin1'), real, store)
      }
    }
  } finally {
    from.close()
    to.close()
  }
}

function copyFiles(entry: string, real: string, store: string): void {
  for (const [digest] of entry.matchAll(/[0-9a-f]{128}/g)) {
    const name = join('files', digest.slice(0, 2), digest.slice(2))
    for (const file of [name, `${name}-exec`]) {
      if (!existsSync(join(real, file))) continue
      mkdirSync(dirname(join(store, file)), { recursive: true })
      copyFileSync(join(real, file), join(store, file))
    }
  }
}

// pnpm adds a line to this file for each lockfile it's checked against the release-age policy.
const verified = 'lockfile-verified.jsonl'

export function seedVerdict(lockfile: string, cacheDir: string): void {
  const lines = readFileSync(join(realCache(), verified), 'utf8').split('\n')
  const own = lines.filter(line => line.includes(JSON.stringify(lockfile)))
  if (own.length === 0) throw new Error(`pnpm has no record of checking ${lockfile}.`)
  mkdirSync(cacheDir, { recursive: true })
  writeFileSync(join(cacheDir, verified), `${own.join('\n')}\n`)
}

// Where pnpm keeps its cache when nothing sets it, as pnpm config has no answer for that.
function realCache(): string {
  const { XDG_CACHE_HOME } = process.env
  if (XDG_CACHE_HOME) return join(XDG_CACHE_HOME, 'pnpm')
  const caches = process.platform === 'darwin' ? ['Library', 'Caches'] : ['.cache']
  return join(homedir(), ...caches, 'pnpm')
}
