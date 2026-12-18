// The workspace's test and build tools that must never reach what a module installs or runs:
// Vitest, Vite, the coverage tools and their native parts, all dev dependencies of the workspace
// alone. Vite and Rolldown are on the list too, so a move of the published build tooling to either
// has to revisit it. test/packages.test.ts holds what npm gets to it, and host-check's bundle test
// each module.js.
export const testTool = /^(?:vitest|vite|@vitest\/.+|rolldown|@rolldown\/.+|lightningcss(?:-.+)?)$/

// The package an import names, so @vitest/expect/dist is @vitest/expect and vite/client is vite.
export const packageOf = (specifier: string) =>
  specifier
    .split('/')
    .slice(0, specifier.startsWith('@') ? 2 : 1)
    .join('/')

// The names in a list that are, or are inside, one of the tools.
export const toolsIn = (names: readonly string[]) =>
  names.filter(name => testTool.test(packageOf(name)))
