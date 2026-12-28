// Every link from one Markdown file in the repo to another, or to a heading in one, goes somewhere,
// and so does every path to a doc that a page or a comment gives as code. Vitest runs this file as
// it is: pnpm exec vitest run test/links.test.ts, from modules/.
//
// The archive stays on the machine it was written on, so nothing here looks for a page of it.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { existsSync, readFileSync } from 'node:fs'
import { dirname, join, normalize } from 'node:path'

import { test } from 'vitest'

const repo = join(import.meta.dirname, '..', '..')
const tracked = (...patterns: string[]) =>
  execFileSync('git', ['-C', repo, 'ls-files', '-co', '--exclude-standard', ...patterns], {
    encoding: 'utf8',
  })
    .split('\n')
    .filter(path => path !== '' && existsSync(join(repo, path)))

// The page without its code blocks, which can hold anything.
const prose = (path: string) =>
  readFileSync(join(repo, path), 'utf8').replace(/^ *```[\s\S]*?^ *```$/gm, '')

// A heading's address, as GitHub makes it, or an id a page of HTML gives.
const anchors = (path: string) =>
  path.endsWith('.html')
    ? [...prose(path).matchAll(/\bid="([^"]+)"/g)].map(([, id]) => id)
    : [...prose(path).matchAll(/^#+ (.*)$/gm)].map(([, heading = '']) =>
        heading
          .toLowerCase()
          .replace(/[^\w\- ]/g, '')
          .replaceAll(' ', '-'),
      )

test('everyLinkBetweenTheDocsGoesSomewhere', () => {
  const broken: string[] = []
  let links = 0
  for (const page of tracked('*.md')) {
    for (const [, link = ''] of prose(page).matchAll(/\]\(([^)\s]+)\)/g)) {
      if (/^[a-z]+:/.test(link)) continue
      links += 1
      const [path = '', heading] = link.split('#')
      const target = path === '' ? page : normalize(join(dirname(page), path))
      const there = existsSync(join(repo, target))
      const missing = heading !== undefined && there && !anchors(target).includes(heading)
      if (!there || missing) broken.push(`${page}: ${link}`)
    }
  }
  // There are 96, so far fewer means that this no longer finds them.
  assert.ok(links > 80, `only ${links} links`)
  assert.deepEqual(broken, [])
})

test('everyDocNamedByItsPathIsThere', () => {
  const missing: string[] = []
  for (const page of tracked('*.md', 'docs/explainers/*.html', 'modules/**/*.ts')) {
    // What a bundled skill says is about whichever repo it's run in.
    if (page.startsWith('App/')) continue
    const text = readFileSync(join(repo, page), 'utf8')
    for (const [path] of text.matchAll(/\bdocs\/[\w/-]+\.(?:md|html)\b/g)) {
      if (path.startsWith('docs/archive/')) continue
      if (!existsSync(join(repo, path))) missing.push(`${page}: ${path}`)
    }
  }
  assert.deepEqual(missing, [])
})
