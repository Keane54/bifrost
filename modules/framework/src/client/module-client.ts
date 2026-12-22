// The type of bifrost as an editor and a plain tsc see it, where a call in the framework baseline
// is a plain function and one that came after it is optional. The module compiler checks a module
// with the built module-client.d.ts swapped, in memory, for declarations made from the module's
// own minimums (build/compiler/declarations.ts), where a call those guarantee is direct and any
// other is optional, so ModuleClient has to stay declared here and nowhere else. GuaranteedUI is
// here for the same reason: it's every revision of ui the module is sure of, which its blocks are
// typed by (blocks/later.ts).
import type { BifrostClient } from './calls.ts'
import type { GuaranteedRevisions } from './requires.ts'

export interface ModuleClient extends BifrostClient {}

// 1 stands for the framework baseline, whatever its revision, as nothing it has is typed by one.
export type GuaranteedUI = GuaranteedRevisions extends { readonly ui: infer N extends number }
  ? N
  : 1
