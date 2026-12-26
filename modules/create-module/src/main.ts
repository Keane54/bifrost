#!/usr/bin/env node
// The command pnpm create @bifrost-modules/module runs, which makes a new module in a folder of
// its own. The module pins the framework at this package's own version, so a scaffold always gets
// the framework it was released with. --framework is left out of the usage on purpose: it's for
// trying a packed framework that isn't released yet, as the tests and Bifrost's own work do. A
// refusal prints its text and exits 1, and anything else prints the usage and exits 2.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { parseArgs } from 'node:util'

import { outerRepo, scaffold, starters } from './scaffold.ts'
import { isTooOld } from './versions.ts'

const usage =
  `Usage: pnpm create @bifrost-modules/module <folder> [--starter ${starters.join('|')}] ` +
  '[--id <id>] [--name <name>]'

// Every copy in the repo is 0.0.0, and the Release workflow writes the real version in before it
// packs one, so 0.0.0 means this copy has no framework release to pin.
const unreleased = '0.0.0'

function ownVersion(): string {
  const path = join(import.meta.dirname, '..', 'package.json')
  const { version } = JSON.parse(readFileSync(path, 'utf8')) as { version: string }
  return version
}

// The arguments as parseArgs reads them, or null for ones it can't read, such as an unknown flag.
function parse(args: string[]) {
  try {
    return parseArgs({
      args,
      allowPositionals: true,
      options: {
        id: { type: 'string' },
        name: { type: 'string' },
        starter: { type: 'string' },
        framework: { type: 'string' },
      },
    })
  } catch {
    return null
  }
}

async function main(args: string[]): Promise<number> {
  if (isTooOld(process.versions.node)) {
    console.error(`create-module needs Node 26.13 or later, and this is ${process.versions.node}.`)
    return 1
  }
  const parsed = parse(args)
  if (parsed === null) {
    console.error(usage)
    return 2
  }
  const [folder, ...extra] = parsed.positionals
  if (folder === undefined || extra.length > 0) {
    console.error(usage)
    return 2
  }
  const version = ownVersion()
  const framework = parsed.values.framework ?? (version === unreleased ? null : version)
  if (framework === null) {
    console.error(
      "This copy of create-module isn't a release, so pass --framework with a packed framework " +
        'to try it.',
    )
    return 1
  }
  const { id, name, starter } = parsed.values
  const made = await scaffold({ folder, framework, id, name, starter })
  console.log(
    `Made ${made.name} in ${folder}. Next, cd into it and run pnpm install, pnpm test and pnpm ` +
      'build, then load its dist folder in Bifrost with Developer mode on.',
  )
  console.log(
    'After that, pnpm dev builds it again each time you save, and pnpm exec bifrost-module ' +
      'inspect guide lists the guides.',
  )
  // The release workflow installs with --frozen-lockfile, so the lockfile has to go up too.
  console.log(
    'Once pnpm install has run, commit pnpm-lock.yaml too, as the release workflow installs ' +
      'from it.',
  )
  // GitHub says nothing about a workflow further down, so a version tag would just do nothing.
  const outer = outerRepo(made.folder)
  if (outer !== null) {
    console.log(
      `This folder is inside the Git repo at ${outer}, and GitHub only runs the workflows at the ` +
        'top of a repo. So give the module a repo of its own before you release it.',
    )
  }
  return 0
}

try {
  process.exitCode = await main(process.argv.slice(2))
} catch (error) {
  // The scaffold turns what the disk says into its own text, so anything else is unexpected,
  // and its message is still more use than a stack.
  console.error(error instanceof Error ? error.message : String(error))
  process.exitCode = 1
}
