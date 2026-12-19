// The type of bifrost as an editor and a plain tsc see it, where a call in the framework baseline
// is a plain function and one that came after it is optional. The module compiler checks a module
// with the built module-client.d.ts swapped, in memory, for declarations made from the module's
// own minimums (build/compiler/declarations.ts), where a call those guarantee is direct and any
// other is optional, so ModuleClient has to stay declared here and nowhere else.
import type { BifrostClient } from './calls.ts'

export interface ModuleClient extends BifrostClient {}
