// What the module runtime lacks: the one table the module compiler's diagnostics read, and the
// one a runtime test of the real host checks against. Modules run in the system JavaScriptCore of
// the user's Mac, in a plain JSContext with WebAssembly off, plus the few globals the host adds,
// so this lists only what the research for N26 established for that runtime, with a macOS
// version only where it's known.

// The oldest macOS Bifrost runs on, whose JavaScriptCore a module has to work with.
export const minimumMacOS = '26.0'

// A built-in by the name JavaScript code uses, with the first macOS whose JavaScriptCore has it on
// by default.
export interface LaterBuiltIn {
  readonly name: string
  readonly macOS: string
}

// Built-ins the minimum macOS doesn't have yet. They're in JavaScriptCore at 26.0 behind flags
// that are off, and on by default from the version given.
export const floorLimited: readonly LaterBuiltIn[] = Object.freeze([
  { name: 'Math.sumPrecise', macOS: '26.2' },
  { name: 'Map.prototype.getOrInsert', macOS: '26.2' },
  { name: 'Map.prototype.getOrInsertComputed', macOS: '26.2' },
  { name: 'WeakMap.prototype.getOrInsert', macOS: '26.2' },
  { name: 'WeakMap.prototype.getOrInsertComputed', macOS: '26.2' },
  { name: 'Iterator.concat', macOS: '26.4' },
])

// What a module can't use on any release of macOS 26. Shared memory is off in every JSContext,
// and Atomics.waitAsync is only installed for JavaScriptCore's default VM, not an API context.
// The host turns WebAssembly off. Explicit resource management, ShadowRealm and Temporal are
// behind flags that are off in every 26.x release, which a later macOS could turn on. Node's and
// the web's globals aren't there: a fresh JSContext has none of them, and the host adds only
// setTimeout, clearTimeout, queueMicrotask, console and its own __bifrost names. That console,
// which replaces JavaScriptCore's own, has log, info, warn, error and debug and nothing else, so
// the other methods a console usually has are missing too.
export const hostExcluded: readonly string[] = Object.freeze([
  'SharedArrayBuffer',
  'Atomics.waitAsync',
  'WebAssembly',
  'DisposableStack',
  'AsyncDisposableStack',
  'Symbol.dispose',
  'Symbol.asyncDispose',
  'ShadowRealm',
  'Temporal',
  'fetch',
  'process',
  'Buffer',
  'require',
  'module',
  'exports',
  'global',
  '__dirname',
  '__filename',
  'setInterval',
  'clearInterval',
  'setImmediate',
  'clearImmediate',
  'structuredClone',
  'atob',
  'btoa',
  'crypto',
  'performance',
  'navigator',
  'window',
  'document',
  'localStorage',
  'sessionStorage',
  'XMLHttpRequest',
  'WebSocket',
  'URL',
  'URLSearchParams',
  'TextEncoder',
  'TextDecoder',
  'AbortController',
  'AbortSignal',
  'Headers',
  'Request',
  'Response',
  'Blob',
  'FormData',
  'EventTarget',
  'Event',
  'console.assert',
  'console.clear',
  'console.count',
  'console.countReset',
  'console.dir',
  'console.dirxml',
  'console.group',
  'console.groupCollapsed',
  'console.groupEnd',
  'console.table',
  'console.time',
  'console.timeEnd',
  'console.timeLog',
  'console.timeStamp',
  'console.trace',
  'console.profile',
  'console.profileEnd',
])
