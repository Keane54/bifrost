// Bundles a test module from its source text into one script: an IIFE for ES2025 with React's
// production build inside and nothing it would need to load later. The source is TSX written in
// the test, and its imports resolve from this folder, so it can import the framework's own src.
// It's still esbuild's bundle, as the build's is Vite's (esbuild.ts says what's left of esbuild).
import { build } from 'esbuild'

import { esbuildTarget } from './esbuild.ts'

export async function bundle(source: string): Promise<string> {
  const result = await build({
    stdin: {
      contents: source,
      loader: 'tsx',
      resolveDir: import.meta.dirname,
      sourcefile: 'module.tsx',
    },
    write: false,
    bundle: true,
    format: 'iife',
    target: esbuildTarget,
    jsx: 'automatic',
    minify: true,
    define: { 'process.env.NODE_ENV': '"production"' },
    logLevel: 'silent',
  })
  const [output] = result.outputFiles
  if (output === undefined) throw new Error('esbuild gave no output')
  return output.text
}
