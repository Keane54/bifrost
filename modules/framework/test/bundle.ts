// Bundles a test module into one script the way the host check's build does: an IIFE for ES2025
// with React's production build inside and nothing it would need to load later. The source is
// TSX written in the test, and its imports resolve from this folder, so it can import the
// framework's own src. The framework's bundle in the build tools takes over from this once there
// is one.
import { build } from 'esbuild'

import { bundleTarget } from '../src/build/module-build.ts'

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
    target: bundleTarget,
    jsx: 'automatic',
    minify: true,
    define: { 'process.env.NODE_ENV': '"production"' },
    logLevel: 'silent',
  })
  const [output] = result.outputFiles
  if (output === undefined) throw new Error('esbuild gave no output')
  return output.text
}
