// Bundles the test module into dist/module.js, one script that the host runs as it is: an IIFE for
// ES2022 with React's production build inside, and nothing it would need to load later. It also
// copies bifrost-module.json beside it, so dist/ is a module folder Bifrost can load.
// Run: node build.ts
import { copyFileSync, statSync } from 'node:fs'
import { join } from 'node:path'

import { build } from 'esbuild'
import type { BuildOptions } from 'esbuild'

const dist = join(import.meta.dirname, 'dist')
const outfile = join(dist, 'module.js')

// The tests bundle with these too, so they run the same script the host gets.
export const options: BuildOptions = {
  absWorkingDir: import.meta.dirname,
  entryPoints: ['src/app.tsx'],
  outfile,
  bundle: true,
  format: 'iife',
  target: 'es2022',
  jsx: 'automatic',
  minify: true,
  define: { 'process.env.NODE_ENV': '"production"' },
  logLevel: 'warning',
}

// Node 24.2 and later say whether a script was run directly. On an older one this would quietly
// build nothing and leave an old dist/ in place, so it stops instead.
if (import.meta.main === undefined) {
  throw new Error('build.ts needs Node 24.2 or later, which sets import.meta.main.')
}
if (import.meta.main) {
  await build(options)
  copyFileSync(join(import.meta.dirname, 'bifrost-module.json'), join(dist, 'bifrost-module.json'))
  console.log(`dist/module.js: ${statSync(outfile).size} bytes`)
}
