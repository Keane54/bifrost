// The globals the host adds for a module, beside what the language itself has. A module's
// tsconfig has lib ["es2022"] and types [], so these are the only others it can name, and fetch,
// document or process is a type error rather than a crash once the module runs in Bifrost.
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
}

export {}
