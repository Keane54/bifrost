// What a scaffolded module pins, which is what the workspace builds, tests and lints the framework
// with, so a new module starts on exactly the versions that are known to work together, Vitest
// among them, which bifrost-module test runs with the config the framework ships. The published
// package can't read the workspace, so these are copies, and test/scaffold.test.ts holds each one
// to the workspace's own package.json files.

// The framework's package, which a module depends on at this package's own version.
export const FRAMEWORK = '@bifrost-modules/module-framework'

// Keyed by package name, except pnpm, which goes in the module's packageManager field.
export const versions = Object.freeze({
  react: '19.3.1',
  vite: '8.4.4',
  vitest: '5.1.2',
  typescript: '7.1.2',
  '@types/react': '19.3.4',
  '@biomejs/biome': '2.6.11',
  pnpm: '12.3.4',
})

// The SHA-512 of the pnpm package at that version, in hex as corepack and pnpm check it, so the
// pnpm a module's release workflow installs is exactly the one the workspace uses. It goes in
// packageManager after the version, as the workspace's own package.json files have it.
const pnpmSha512 =
  '961aa41fb077da3a04a441d9f8e15ebc0c96da8ef710b2eb67bf9ee7cb0610ea' +
  'bd48f1fd85f51cffe73846785fa0f87c56a3a872a1d893f8446741b5cce45457'
export const packageManager = `pnpm@${versions.pnpm}+sha512.${pnpmSha512}`

// The oldest Node the scaffold and a module's tools run on: 26.13, Node 26's first LTS release,
// which is the workspace's own floor too.
export const oldestNode = { major: 26, minor: 13 } as const

// True when a Node version such as 26.12.1 is older than oldestNode.
export function isTooOld(version: string): boolean {
  const [major = 0, minor = 0] = version.split('.').map(Number)
  return major < oldestNode.major || (major === oldestNode.major && minor < oldestNode.minor)
}
