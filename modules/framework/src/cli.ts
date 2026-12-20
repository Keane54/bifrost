#!/usr/bin/env node
// The bifrost-module command, run in a module's folder. build checks the module and writes dist,
// the folder Bifrost Dev loads, and release <tag> builds it and attaches it to the GitHub release
// for that tag, which the module's release workflow runs on a pushed tag. A refusal prints its
// text and exits 1, and anything else prints the usage and exits 2. Each command loads its own
// code only when it runs, so only building loads the bundler.
import { relative } from 'node:path'

const usage = 'Usage: bifrost-module build, or bifrost-module release <tag>'

async function main(args: readonly string[]): Promise<number> {
  const root = process.cwd()
  const [command, tag] = args
  if (command === 'build' && args.length === 1) {
    const { buildModule } = await import('./build/index.ts')
    const { out, bytes, codeSha256 } = await buildModule({ root })
    const folder = relative(root, out)
    console.log(`Built ${folder}: module.js is ${bytes} bytes, with codeSha256 ${codeSha256}.`)
    return 0
  }
  if (command === 'release' && tag !== undefined && args.length === 2) {
    const { attachRelease } = await import('./release/index.ts')
    await attachRelease(tag, { root })
    const files = 'bifrost-module.json and module.js'
    console.log(`Released ${tag} with ${files}, and GitHub's checksums match them.`)
    return 0
  }
  console.error(usage)
  return 2
}

try {
  process.exitCode = await main(process.argv.slice(2))
} catch (error) {
  // esbuild has already printed what stopped the bundle, with where each error is, so a failed
  // bundle adds nothing to it.
  const printed = typeof error === 'object' && error !== null && 'errors' in error
  if (!printed) console.error(error instanceof Error ? error.message : String(error))
  process.exitCode = 1
}
