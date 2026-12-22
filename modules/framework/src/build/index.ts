// The build tools an author's module uses, through the bifrost-module command or its own tests:
// bundle makes the one script Bifrost's host runs, and buildModule checks the module's files the
// way Bifrost will and writes the folder Bifrost loads, module.js with its manifest beside it,
// naming it by its SHA-256, and the sample data when there is one. Only those two load
// module-build.ts, and Vite with it, when they run, so the readers and checks here, and anything
// that imports them to look at a module without building it, never load the bundler.

import type { BuildModuleOptions, Built, BundleOptions } from './module-build.ts'

export type { Validation } from './check.ts'
export { CheckError } from './check.ts'
export { BuildError, sha256 } from './files.ts'
export type {
  Manifest,
  ManifestRefusal,
  PermissionId,
  RequestedPermission,
  Requires,
} from './manifest.ts'
export {
  checkManifest,
  checkRequires,
  ManifestError,
  permissionIds,
  readManifest,
} from './manifest.ts'
export type { BuildModuleOptions, Built, BundleOptions } from './module-build.ts'
export { checkSampleData, readSampleData, SampleDataError } from './sample-data.ts'
export type { Version } from './version.ts'
export { checkTag, parseVersion } from './version.ts'

/**
 * Bundles a module into the one script Bifrost runs, for a test to give `runModule`:
 * `await bundle({ root })`, with `root` the module's folder. It doesn't type check it or write
 * anything, which `bifrost-module build` does. It rejects with a `BuildError`, whose message lists
 * what's wrong, when the module brings in something Bifrost can't run.
 */
// The code is one the host runs as it is: an IIFE for ES2026, built with Vite in
// library mode, with React's production build inside and nothing it would need to load later. A
// file outside the module's declared dependencies, or code macOS 26.0's JavaScriptCore can't run,
// is refused, and a refused bundle throws a BuildError with a finding for each thing it found,
// and those findings, as the formatter renders them, as its message.
// What the bundler says that doesn't stop it, such as a warning about the module's tsconfig, is
// printed to stderr in the formatter's layout.
export async function bundle(options: BundleOptions): Promise<string> {
  const { bundleChecked } = await import('./module-build.ts')
  const { code, findings } = await bundleChecked({ root: options.root, entry: options.entry })
  if (findings.length > 0) {
    const { formatText } = await import('../format.ts')
    process.stderr.write(`${formatText({ findings })}\n`)
  }
  return code
}

/**
 * Builds a module as `bifrost-module build` does, for a script of your own. It throws a
 * `CheckError` when the type check stops it, and a `BuildError` when the bundle has something
 * Bifrost can't run, and a build that's refused leaves the last one as it was.
 */
// It checks the manifest and the sample data, type checks the module, bundles the code, refusing
// what the bundle shouldn't hold or JavaScriptCore can't run, and only then publishes exactly
// module.js, bifrost-module.json with codeSha256, and sample-data.json when there's one, with the
// record Bifrost checks them against, so a build that's refused leaves the last one as it was and
// Bifrost never takes a build that's only part way in. A type error, a capability call the manifest
// doesn't guarantee or a file the check can't look at throws a CheckError with the diagnostics,
// unless allowUnchecked lets the last of those through, and a bundle it refuses throws a BuildError
// with the findings.
export async function buildModule(options: BuildModuleOptions): Promise<Built> {
  const { buildModuleWithInputs } = await import('./module-build.ts')
  const built = await buildModuleWithInputs(options)
  const { out, codeSha256, bytes, validation, diagnostics, findings } = built
  return { out, codeSha256, bytes, validation, diagnostics, findings }
}
