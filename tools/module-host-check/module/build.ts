// Bundles the test module into dist/module.js and the demo module into dist-demo/module.js, each
// one script that the host runs as it is: an IIFE for ES2022 with React's production build inside,
// and nothing it would need to load later. Each gets its manifest beside it as
// bifrost-module.json, so dist/ and dist-demo/ are module folders Bifrost can load.
// Run: node build.ts
import { copyFileSync, statSync } from 'node:fs'
import { join } from 'node:path'

import { build } from 'esbuild'
import type { BuildOptions } from 'esbuild'

function optionsFor(entry: string, folder: string): BuildOptions {
  return {
    absWorkingDir: import.meta.dirname,
    entryPoints: [entry],
    outfile: join(import.meta.dirname, folder, 'module.js'),
    bundle: true,
    format: 'iife',
    target: 'es2022',
    jsx: 'automatic',
    minify: true,
    define: { 'process.env.NODE_ENV': '"production"' },
    logLevel: 'warning',
  }
}

// The tests bundle with these too, so they run the same script the host gets.
export const options = optionsFor('src/app.tsx', 'dist')

const modules = [
  { options, folder: 'dist', manifest: 'bifrost-module.json' },
  {
    options: optionsFor('src/demo.tsx', 'dist-demo'),
    folder: 'dist-demo',
    manifest: 'demo-module.json',
  },
]

// Node 24.2 and later say whether a script was run directly. On an older one this would quietly
// build nothing and leave an old dist/ in place, so it stops instead.
if (import.meta.main === undefined) {
  throw new Error('build.ts needs Node 24.2 or later, which sets import.meta.main.')
}
if (import.meta.main) {
  for (const module of modules) {
    await build(module.options)
    const folder = join(import.meta.dirname, module.folder)
    copyFileSync(join(import.meta.dirname, module.manifest), join(folder, 'bifrost-module.json'))
    console.log(`${module.folder}/module.js: ${statSync(join(folder, 'module.js')).size} bytes`)
  }
}
