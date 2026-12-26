// The map of the module system in docs/module-framework.md, held to the repo, so a folder that's
// new, moved or gone can't leave the map behind. It checks the names in the map only, never what it
// says about them.
import { spawnSync } from 'node:child_process'
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'

import { expect, test } from 'vitest'

const repo = join(import.meta.dirname, '..', '..')

const heading = '## The module system\n'
const text = readFileSync(join(repo, 'docs/module-framework.md'), 'utf8')
const map = text.slice(text.indexOf(heading)).slice(heading.length).split('\n## ')[0] ?? ''

// Every name in backticks that's a path, such as modules/protocol, and not a command.
const paths = [...map.matchAll(/`([^`\s]+\/[^`\s]*)`/g)].map(match => match[1] ?? '')

// The folders in modules/ that git keeps or would, so not node_modules or a coverage report.
function moduleFolders(): string[] {
  const listed = spawnSync(
    'git',
    ['ls-files', '--cached', '--others', '--exclude-standard', '--', 'modules'],
    { cwd: repo, encoding: 'utf8' },
  )
  expect(listed.status, listed.stderr).toBe(0)
  const folders = listed.stdout.split('\n').flatMap(file => {
    const [, folder, ...rest] = file.split('/')
    return folder !== undefined && rest.length > 0 ? [folder] : []
  })
  return [...new Set(folders)].sort()
}

test('theMapNamesEveryFolderInModules', () => {
  const named = paths.flatMap(path => /^modules\/([^/]+)$/.exec(path)?.[1] ?? [])
  expect([...new Set(named)].sort()).toEqual(moduleFolders())
})

// The framework's own folders and Heimdall's go by their short names, as the map says which part
// they're in. A name with a * stands for more than one, so only the folder it's in is looked up.
test('everyPathInTheMapIsThere', () => {
  const roots = ['', 'modules/framework', 'Packages/Bifrost/Sources']
  const missing = paths.filter(path => {
    const [known = ''] = path.split('*')
    const at = known === path ? path : known.slice(0, known.lastIndexOf('/') + 1)
    return !roots.some(root => existsSync(join(repo, root, at)))
  })
  expect(paths.length).toBeGreaterThan(0)
  expect(missing).toEqual([])
})
