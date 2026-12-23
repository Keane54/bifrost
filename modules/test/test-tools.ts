// The workspace's test and build tools that must never reach what a module installs or runs:
// Vitest, Vite, the coverage tools and their native parts, and esbuild, as the framework bundles
// with Vite. test/packages.test.ts holds what npm gets to it, and host-check's bundle test each
// module.js.
export const testTool =
  /^(?:vitest|vite|@vitest\/.+|rolldown|@rolldown\/.+|esbuild|@esbuild\/.+|lightningcss(?:-.+)?)$/

// The one exception: the framework builds a module with Vite, so Vite is the framework's published
// peer, which a module installs at its own pin, and only the framework's Vite layer, build/vite.js
// and its types, imports it, the code only when a build runs. Rolldown comes with Vite and is never
// named, and nothing else gets past.
export const frameworkPeerTools: readonly string[] = ['vite']
export const viteLayer: readonly string[] = ['build/vite.d.ts', 'build/vite.js']

// The package an import names, so @vitest/expect/dist is @vitest/expect and vite/client is vite.
export const packageOf = (specifier: string) =>
  specifier
    .split('/')
    .slice(0, specifier.startsWith('@') ? 2 : 1)
    .join('/')

// The names in a list that are, or are inside, one of the tools.
export const toolsIn = (names: readonly string[]) =>
  names.filter(name => testTool.test(packageOf(name)))
