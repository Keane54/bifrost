// Stands in for a dependency that also runs under Node, whose declarations bring in Node's types,
// and with them Node's globals, whatever the module's own types setting says.
/// <reference types="node" />
export declare function portable(): void
