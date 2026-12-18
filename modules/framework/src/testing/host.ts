// The host's side of a run, so the harness runs a module as Bifrost's module host does: the
// prelude the host runs before a module's code (ModuleEngine.swift), word for word, which adds the
// host's few globals, and the caps the host keeps on a module's calls (HostLimits in
// HostProtocol.swift). A test holds both to the Swift.
import { Buffer } from 'node:buffer'

// The prelude as the host runs it. It's a function that takes the host's native hooks, puts the
// globals on the module's global object and gives back the four the host calls into the module
// with: fire for a timer, event, signal and result.
// biome-ignore format: a template can't wrap, so its first line keeps a line of its own
export const prelude =
  `(function (startTimer, sendBatch, sendLog, sendCall, locale, timeZone, inventory) {
  'use strict';
  const timers = new Map();
  let nextTimer = 1;
  globalThis.setTimeout = function (callback, delay, ...args) {
    if (typeof callback !== 'function') throw new TypeError('setTimeout needs a function');
    const id = nextTimer++;
    timers.set(id, () => callback(...args));
    startTimer(id, Math.min(Math.max(Number(delay) || 0, 0), 2147483647));
    return id;
  };
  globalThis.clearTimeout = function (id) {
    timers.delete(id);
  };
  const text = (value) => {
    if (typeof value === 'string' || value instanceof Error) return String(value);
    try {
      const json = JSON.stringify(value);
      return json === undefined ? String(value) : json;
    } catch {
      return String(value);
    }
  };
  const log = (...values) => sendLog(values.map(text).join(' '));
  globalThis.console = { log, info: log, warn: log, error: log, debug: log };
  globalThis.queueMicrotask = function (callback) {
    if (typeof callback !== 'function') throw new TypeError('queueMicrotask needs one');
    Promise.resolve().then(callback).catch((error) => log('Uncaught', error));
  };
  globalThis.__bifrostSend = function (ops) {
    if (!Array.isArray(ops)) throw new TypeError('__bifrostSend needs an array');
    if (!sendBatch(JSON.stringify(ops))) throw new TypeError('__bifrostSend needs JSON');
  };
  const freeze = (value) => {
    if (typeof value === 'object' && value !== null) {
      for (const key of Object.keys(value)) freeze(value[key]);
      Object.freeze(value);
    }
    return value;
  };
  const environment = { locale, timeZone };
  if (typeof inventory === 'string') environment.inventory = freeze(JSON.parse(inventory));
  globalThis.__bifrostEnvironment = Object.freeze(environment);
  // Each waiting call keeps its promise's resolve and reject here until its result comes.
  const calls = new Map();
  const refusal = (code, message) => Object.assign(new Error(message), { code });
  const refusals = new Map([
    [-1, ['too-many-calls', 'A module can have 32 calls waiting at once']],
    [-2, ['call-too-large', "A call's args can't be over 32 KB as JSON"]],
    [-3, ['bad-call', 'A call needs a name of 1 to 64 characters and object args']],
  ]);
  globalThis.__bifrostCall = function (name, args) {
    let json;
    try {
      json = JSON.stringify(args === undefined ? {} : args);
    } catch {}
    const id =
      typeof name === 'string' && typeof json === 'string' ? sendCall(name, json) : -3;
    if (id < 0) return Promise.reject(refusal(...refusals.get(id)));
    return new Promise((resolve, reject) => calls.set(id, { resolve, reject }));
  };
  return {
    fire(id) {
      const run = timers.get(id);
      if (run) {
        timers.delete(id);
        run();
      }
    },
    event(handler, json, seq) {
      const onEvent = globalThis.__bifrostOnEvent;
      if (typeof onEvent === 'function') onEvent(handler, JSON.parse(json), seq);
    },
    signal(name, json) {
      const onSignal = globalThis.__bifrostOnSignal;
      if (typeof onSignal === 'function') onSignal(name, JSON.parse(json));
    },
    result(id, json) {
      const call = calls.get(id);
      if (call === undefined) return;
      calls.delete(id);
      const outcome = JSON.parse(json);
      const error = outcome.error;
      if (error === undefined) call.resolve(outcome.value);
      else call.reject(refusal(error.code, error.message));
    },
  };
})`

// The caps the host keeps on a module's calls.
export const hostLimits = Object.freeze({
  // The calls a module can have waiting on a result at once.
  callsInFlight: 32,
  // The most a call's args can take as JSON, in UTF-8 bytes, and the longest a call's name can be,
  // in UTF-16 units.
  callArgsBytes: 32_768,
  callNameCharacters: 64,
  // How deep arrays and objects can nest in a line. A call's args sit inside the line's own
  // braces, so they get one level less.
  nesting: 16,
})

// What the host's sendCall gives the prelude when it turns a call down itself, which the prelude
// turns into too-many-calls, call-too-large or bad-call.
export const hostRefusal = Object.freeze({ tooManyCalls: -1, tooLarge: -2, badCall: -3 })

// The args of a call the host would send on, or the refusal it gives the prelude instead, checked
// in the host's order: the name, the size of the module's JSON, the nesting and that it's an
// object, the size again as the call line carries it, and last the calls already waiting. The host
// measures the line with Swift's encoder, which writes a few numbers differently from
// JSON.stringify, so a call right at the size cap can come out a byte or two apart.
export function checkCall(
  name: string,
  json: string,
  waiting: number,
): { args: Record<string, unknown> } | { refusal: number } {
  if (name.length < 1 || name.length > hostLimits.callNameCharacters) {
    return { refusal: hostRefusal.badCall }
  }
  if (Buffer.byteLength(json, 'utf8') > hostLimits.callArgsBytes) {
    return { refusal: hostRefusal.tooLarge }
  }
  let args: unknown
  try {
    args = JSON.parse(json)
  } catch {
    return { refusal: hostRefusal.badCall }
  }
  if (typeof args !== 'object' || args === null || Array.isArray(args)) {
    return { refusal: hostRefusal.badCall }
  }
  if (nestingOf(args) > hostLimits.nesting - 1 || !isWellFormed(args)) {
    return { refusal: hostRefusal.badCall }
  }
  if (Buffer.byteLength(JSON.stringify(args), 'utf8') > hostLimits.callArgsBytes) {
    return { refusal: hostRefusal.tooLarge }
  }
  if (waiting >= hostLimits.callsInFlight) return { refusal: hostRefusal.tooManyCalls }
  return { args: args as Record<string, unknown> }
}

// How deep a JSON value's arrays and objects go, where a value that's neither is 0.
export function nestingOf(value: unknown): number {
  if (typeof value !== 'object' || value === null) return 0
  let deepest = 0
  for (const item of Object.values(value)) deepest = Math.max(deepest, nestingOf(item))
  return deepest + 1
}

// With the u flag a surrogate pair is one character, so only a lone surrogate matches.
const loneSurrogate = /[\uD800-\uDFFF]/u

// False when a string anywhere in the value holds a lone surrogate. JSON.stringify writes one as a
// \u escape that Swift's JSON decoder refuses, so the host turns down a line that has one.
export function isWellFormed(value: unknown): boolean {
  if (typeof value === 'string') return !loneSurrogate.test(value)
  if (typeof value !== 'object' || value === null) return true
  return Object.values(value).every(isWellFormed)
}
