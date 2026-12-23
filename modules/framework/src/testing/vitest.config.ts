// The Vitest config bifrost-module test runs a module's tests with, which the SDK ships so a module
// needs no config file of its own: vite.ts's base, the one the build uses, with the test settings
// on top. Vitest loads it with Node's own import rather than bundling it, and runs in the module's
// folder, so that's the root.
import { testConfig } from '../build/vite.ts'

export default testConfig(process.cwd())
