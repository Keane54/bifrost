// The build tools an author's module uses, through the bifrost-module command or its own tests:
// bundle makes the one script Bifrost's host runs, and buildModule checks the module's files the
// way Bifrost will and writes the folder Bifrost loads, module.js with its manifest beside it,
// naming it by its SHA-256, and the sample data when there is one. Only those two load
// module-build.ts, and esbuild with it, when they run, so the readers and checks here, and anything
// that imports them to look at a module without building it, never load the bundler.

import type { BuildModuleOptions, Built, BundleOptions } from './module-build.ts'

export type { Validation } from './check.ts'
export { CheckError } from './check.ts'
export { BuildError, sha256 } from './files.ts'
export type { Manifest, ManifestRefusal, PermissionId, Requires } from './manifest.ts'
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

// The module's code as one script the host runs as it is: an IIFE for ES2025, the newest edition
// esbuild 0.28.2 takes, with React's production build inside and nothing it would need to load
// later. esbuild's warnings and errors are printed as esbuild prints them, with where each one is,
// less the one about ES2026 (see report in module-build.ts), and a failed bundle throws.
export async function bundle(options: BundleOptions): Promise<string> {
  const { bundleWithInputs } = await import('./module-build.ts')
  return (await bundleWithInputs(options)).code
}

// Checks the manifest and the sample data, type checks the module, bundles the code, checks the
// out folder holds none of the files the code was bundled from, and only then publishes exactly
// module.js, bifrost-module.json with codeSha256, and sample-data.json when there's one, with the
// record Bifrost checks them against, so a build that's refused leaves the last one as it was and
// Bifrost never takes a build that's only part way in. A type error, a capability call
// the manifest doesn't guarantee or a file the check can't look at throws a CheckError with the
// diagnostics, unless allowUnchecked lets the last of those through.
export async function buildModule(options: BuildModuleOptions): Promise<Built> {
  const { buildModuleWithInputs } = await import('./module-build.ts')
  const { out, codeSha256, bytes, validation, diagnostics } = await buildModuleWithInputs(options)
  return { out, codeSha256, bytes, validation, diagnostics }
}
