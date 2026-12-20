// Eir, the module's remedies for what ModuleCompiler finds. Asked for one, such as raising the
// module's minimum of a capability, it works the change out from a fresh check, previews it
// through the compiler's simulate, says what it means for older hosts, and writes only when it's
// told to, and then only if nothing it rests on has changed: a plan's id is a digest of the
// inputs, the remedy, the change and the tools, worked out again on apply, so a stale plan is
// refused before anything's written and nothing has to be kept between runs. A write is
// compare-and-swap, the module is checked again afterwards, and a second apply finds nothing left
// to do. Eir only produces data, which the formatter renders and the bifrost-module command prints.
//
// Each remedy is a small module of its own behind one interface, and only the remedies agreed for
// the framework are here: raising a minimum, the module config for a tsconfig made before it, and
// hints that change nothing. Eir reaches the compiler only through compiler/index.ts and reads
// manifests through the build's own reader, so it never loads TypeScript itself or a bundler, and
// neither the compiler nor the build imports it; module-compiler.test.ts holds both.

// What an author asks Eir for: the module's minimum of a capability raised to a revision, as
// bifrost-module fix --require slack@3 asks, or its tsconfig moved onto the SDK's module config.
export type Request =
  | { readonly remedy: 'raise-minimum'; readonly capability: string; readonly revision: number }
  | { readonly remedy: 'extend-module-config' }
