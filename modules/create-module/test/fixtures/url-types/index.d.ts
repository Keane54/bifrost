// Stands in for a package such as zod, whose declarations name URL, as v4/core/schemas.d.ts does,
// without bringing the type along, though a module can use the rest of it without ever meeting one.
export declare const URL_UNPARSEABLE = 2
export declare function parseURLObject(trimmed: string): URL | typeof URL_UNPARSEABLE
export declare function urlHostnameOk(url: URL, hostname: RegExp): boolean
export declare function text(value: unknown): string
// An implementation of something the runtime lacks, which a module can import by name.
export declare function structuredClone<T>(value: T): T
