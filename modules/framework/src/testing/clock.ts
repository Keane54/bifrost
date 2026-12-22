// A run's clock: the module's timers and what its Date says, which advance moves on together, so a
// test can see what an hour does without waiting for one. The rest of the time it's the real clock
// and Node's own timers, as the host's are.

// Node's own, taken as this file loads, so a test runner's fake ones never stand in for them.
const node = { setTimeout, clearTimeout, setImmediate, now: Date.now }
const elapsed = performance.now.bind(performance)

// How long the module gets to go quiet, in ms of real time, before settle and advance give up.
const patience = 5_000

// A test runner's fake timers would hold up a wait and never move the module's Date. Vitest's and
// Jest's both put the clock that drives them on each function.
export function refuseFakeTimers() {
  if (!Object.hasOwn(setTimeout, 'clock')) return
  throw new Error(
    "Fake timers don't reach a module's clock, so call vi.useRealTimers() and move its timers " +
      'and its Date together with run.advance(ms).',
  )
}

// Waits this long in real time, or for whatever the event loop already has waiting.
export const pause = (delay: number) =>
  new Promise<void>(resolve => void node.setTimeout(resolve, delay))
export const turn = () => new Promise<void>(resolve => void node.setImmediate(resolve))

// Throws once a wait that started at from has gone on for too long.
export function losePatience(from: number, what: string) {
  if (elapsed() - from <= patience) return
  throw new Error(`The module was still busy after 5 seconds, so ${what} stopped waiting`)
}
export const startWaiting = elapsed

interface Timer {
  readonly due: number
  node?: NodeJS.Timeout
}

export class RunClock {
  private readonly timers = new Map<number, Timer>()
  // How far the module's time is ahead of the real one, and the time it's at while advance has it.
  private ahead = 0
  private held: number | null = null
  private readonly fire: (id: number) => void

  // fire runs one of the module's timers by its id.
  constructor(fire: (id: number) => void) {
    this.fire = fire
  }

  readonly now = (): number => this.held ?? node.now() + this.ahead

  // Starts a timer, as the host's startTimer does.
  readonly start = (id: number, delay: number) => {
    const timer = { due: this.now() + delay }
    this.timers.set(id, timer)
    if (this.held === null) this.arm(id, timer)
  }

  // Moves the module's time on by ms, running each timer that comes due at the time it's due, and
  // the ones those start. quiet waits for whatever a timer set off to finish.
  async advance(ms: number, quiet: () => Promise<void>) {
    if (!Number.isFinite(ms) || ms < 0) {
      throw new Error(`advance takes a number of milliseconds from 0 up, not ${ms}`)
    }
    if (this.held !== null) throw new Error('advance is still running, so await it first')
    const from = elapsed()
    this.held = this.now()
    const end = this.held + ms
    for (const timer of this.timers.values()) node.clearTimeout(timer.node)
    try {
      for (;;) {
        await quiet()
        losePatience(from, 'advance')
        const next = this.next()
        if (next === null || next.due > end) break
        this.held = Math.max(this.held, next.due)
        this.timers.delete(next.id)
        this.fire(next.id)
      }
      this.held = end
    } finally {
      this.ahead = this.held - node.now()
      this.held = null
      for (const [id, timer] of this.timers) this.arm(id, timer)
    }
  }

  // The timer that's due first, and of two due together the one that was started first.
  private next(): { id: number; due: number } | null {
    let first: { id: number; due: number } | null = null
    for (const [id, { due }] of this.timers)
      if (first === null || due < first.due) first = { id, due }
    return first
  }

  // Node's own timer for one of the module's, which never keeps the test process running.
  private arm(id: number, timer: Timer) {
    const run = () => {
      this.timers.delete(id)
      this.fire(id)
    }
    // Whichever of the module's and Node's declarations of setTimeout a program lists first, this
    // is Node's.
    const start = node.setTimeout as (callback: () => void, delay: number) => NodeJS.Timeout
    timer.node = start(run, Math.max(timer.due - this.now(), 0)).unref()
  }
}

// Puts the run's clock behind the module's Date, before any of its code runs. Everything else about
// Date is left as it was. A format from Intl that's given no date still reads the real clock.
export const datePrelude = `(function (now) {
  'use strict';
  const Real = Date;
  const time = () => Math.floor(now());
  Object.defineProperty(Real, 'now', {
    value: { now() { return time(); } }.now, writable: true, enumerable: false, configurable: true,
  });
  const Clocked = new Proxy(Real, {
    __proto__: null,
    apply: () => new Real(time()).toString(),
    construct: (target, args, made) =>
      Reflect.construct(target, args.length === 0 ? [time()] : args, made),
  });
  Object.defineProperty(Real.prototype, 'constructor', { value: Clocked });
  Object.defineProperty(globalThis, 'Date', { value: Clocked });
})`
