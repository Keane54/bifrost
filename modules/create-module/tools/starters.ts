// Copies the starters into template/starters/, which pnpm build runs and the package ships. Each is
// one of the framework's recipes, so its code is written once, and the published scaffold can't
// read the framework's folder, so it carries copies. The recipe's README loses its front matter and
// title, as what's left goes into the new module's own README.
import { cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

import { starters } from '../src/scaffold.ts'

const recipes = join(import.meta.dirname, '..', '..', 'framework', 'recipes')
const out = join(import.meta.dirname, '..', 'template', 'starters')

export function writeStarters(): void {
  rmSync(out, { recursive: true, force: true })
  for (const name of starters) {
    const [from, to] = [join(recipes, name), join(out, name)]
    mkdirSync(to, { recursive: true })
    for (const each of ['src', 'test', 'sample-data.json', 'bifrost-module.json']) {
      cpSync(join(from, each), join(to, each), { recursive: true })
    }
    const readme = readFileSync(join(from, 'README.md'), 'utf8')
    const about = /^---\n[\s\S]*?\n---\n\n# .+\n\n([\s\S]+)$/.exec(readme)?.[1]
    if (about === undefined) throw new Error(`${name}'s README.md has nothing under its title.`)
    writeFileSync(join(to, 'README.md'), about)
  }
}

if (import.meta.main) writeStarters()
