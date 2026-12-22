// The globals the host adds for a module, beside what the language itself has. A module's
// tsconfig extends the framework's tsconfig.module.json, whose lib list is JavaScriptCore's
// built-ins on the oldest macOS Bifrost runs on and whose types are none, so these are the only
// others it can name, and fetch or document is a type error rather than a crash once the module
// runs in Bifrost. process isn't a global there either, and it's only here for
// process.env.NODE_ENV, which the build replaces. The names are Node's own, so the two merge in a
// program that has Node's types as well, and ModuleCompiler refuses every other use of process.
declare global {
  // A timer's id is a whole number, and the host caps the delay at 2^31 - 1 ms.
  function setTimeout<A extends unknown[]>(
    callback: (...args: A) => void,
    delay?: number,
    ...args: A
  ): number
  function clearTimeout(id: number | undefined): void
  function queueMicrotask(callback: () => void): void

  // Each method sends one log line to Bifrost, with the values joined by spaces and any that
  // isn't text or an error written as JSON.
  interface Console {
    log(...values: unknown[]): void
    info(...values: unknown[]): void
    warn(...values: unknown[]): void
    error(...values: unknown[]): void
    debug(...values: unknown[]): void
  }
  var console: Console

  namespace NodeJS {
    interface ProcessEnv {
      /** The build puts `'production'` in its place. Nothing else on `process` works. */
      NODE_ENV?: string
    }
    interface Process {
      env: ProcessEnv
    }
  }
  /** Only for `process.env.NODE_ENV`. A module has nothing else of Node's. */
  var process: NodeJS.Process
}

export {}
