// Stands in for a dependency whose declarations ask for a newer library than the module runtime
// has. A lib reference is global, so it widens the whole program, the module's own code included.
/// <reference lib="es2026" />
export declare function newest(): void
