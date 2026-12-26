import BifrostModuleHostCore
import Foundation
import JavaScriptCore

// The module's JavaScript context, which lives on the main actor because JavaScriptCore runs a
// context's work on the thread that calls into it. The context starts when the code arrives: the
// host adds its few globals, runs the module, and from then on timers, events, signals and the
// results of the module's calls come back into the same context.
@MainActor
final class ModuleEngine {
    private var context: JSContext?
    // The prelude's four hooks: fire(id) runs a timer, event(handler, json, seq) hands an event
    // to the module, signal(name, json) hands it a signal and result(id, json) settles one of its
    // calls.
    private var hooks: JSValue?
    // The ids of the calls still waiting on a result, which is also how the host keeps a module to
    // callsInFlight of them at once.
    private var callsWaiting: Set<Int> = []
    private var lastCall = 0

    // What sendCall gives the prelude when the host turns a call down itself. The prelude rejects
    // the call with the matching code: too-many-calls, call-too-large or bad-call.
    private enum Refusal {
        static let tooManyCalls = -1
        static let tooLarge = -2
        static let badCall = -3
    }

    func handle(_ message: HostMessage) {
        switch message {
        case .code(let load): run(load)
        case .ping(let id): HostOutput.send(.pong(id))
        case .event(let handler, let value, let seq): deliver(value, to: handler, seq: seq)
        case .result(let id, let outcome): settle(id, outcome)
        case .signal(let name, let value): deliver(signal: name, value: value)
        }
    }

    private func run(_ load: CodeLoad) {
        // The host starts with an empty environment, so it has no time zone until the code brings
        // one. JavaScriptCore and ICU read TZ the first time they need local time and keep what
        // they found, so it goes in before the context starts.
        setenv("TZ", load.timeZone, 1)
        tzset()
        guard let context = JSContext() else { HostExitCode.engineFailed.end() }
        self.context = context
        context.exceptionHandler = { _, exception in
            HostOutput.log("Uncaught " + Self.describe(exception))
        }
        // The timers run on the main queue, which is the main actor's, so a timer can't fire in
        // the middle of other JavaScript. They go by the wall clock, which runs on while the Mac
        // sleeps, so one that came due meanwhile fires at the wake.
        let startTimer: @convention(block) (Int, Double) -> Void = { [weak self] id, delay in
            DispatchQueue.main.asyncAfter(wallDeadline: .now() + delay / 1000) { self?.fire(id) }
        }
        // The ops come as JSON text and go out re-encoded, so whatever the module passes, the
        // batch line is plain JSON in the protocol's shape.
        let sendBatch: @convention(block) (String) -> Bool = { json in
            guard let ops = try? JSONDecoder().decode([JSONValue].self, from: Data(json.utf8))
            else { return false }
            HostOutput.send(.batch(ops))
            return true
        }
        let sendLog: @convention(block) (String) -> Void = { text in
            HostOutput.log(text)
        }
        let sendCall: @convention(block) (String, String) -> Int = { [weak self] name, args in
            self?.call(name, args: args) ?? Refusal.badCall
        }
        // The inventory goes in as JSON text, which the prelude parses and freezes all the way
        // down, and a line without one leaves the argument out, so the module gets none.
        var arguments: [Any] = [
            startTimer, sendBatch, sendLog, sendCall, load.locale, load.timeZone,
        ]
        if let inventory = load.inventory, let json = try? JSONEncoder().encode(inventory) {
            arguments.append(String(decoding: json, as: UTF8.self))
        }
        hooks = context.evaluateScript(Self.prelude)?.call(withArguments: arguments)
        let url = URL(string: "bifrost-module:///module.js")
        context.evaluateScript(load.source, withSourceURL: url)
    }

    private func fire(_ id: Int) {
        hooks?.invokeMethod("fire", withArguments: [id])
    }

    // An event before the code has run has no module to go to, so it's dropped. Only a field edit
    // has a seq, and without one the module's third argument is undefined.
    private func deliver(_ value: JSONValue, to handler: Int, seq: Int?) {
        guard let hooks, let json = try? JSONEncoder().encode(value) else { return }
        var arguments: [Any] = [handler, String(decoding: json, as: UTF8.self)]
        if let seq { arguments.append(seq) }
        hooks.invokeMethod("event", withArguments: arguments)
    }

    // A signal before the code has run has no module to go to either, so it's dropped the same
    // way.
    private func deliver(signal name: String, value: JSONValue) {
        guard let hooks, let json = try? JSONEncoder().encode(value) else { return }
        hooks.invokeMethod("signal", withArguments: [name, String(decoding: json, as: UTF8.self)])
    }

    // Sends the module's call to the parent and gives its id, or a Refusal when the host turns it
    // down. The host checks the call before the line goes out, so a module can't make it send a
    // call the parent would take as the host going wrong.
    private func call(_ name: String, args: String) -> Int {
        guard (1...HostLimits.callNameCharacters).contains(name.utf16.count) else {
            return Refusal.badCall
        }
        // The module's own text is a cheap first guard. What counts is the args as the call line
        // will carry them, which is what Heimdall measures too.
        guard args.utf8.count <= HostLimits.callArgsBytes else { return Refusal.tooLarge }
        // The args sit inside the call line's own braces, so they get one level less than the
        // line's cap.
        guard JSONNesting.isWithin(args.utf8, depth: HostLimits.nesting - 1),
            let value = try? JSONDecoder().decode(JSONValue.self, from: Data(args.utf8)),
            case .object = value
        else { return Refusal.badCall }
        guard HostLimits.callArgsFit(value) else { return Refusal.tooLarge }
        guard callsWaiting.count < HostLimits.callsInFlight else { return Refusal.tooManyCalls }
        // Ids stay within the protocol's whole numbers from 1 to 2^31 - 1.
        lastCall = lastCall == Int(Int32.max) ? 1 : lastCall + 1
        callsWaiting.insert(lastCall)
        HostOutput.send(.call(id: lastCall, name: name, args: value))
        return lastCall
    }

    // A result for an id that isn't waiting, one the host never sent or has settled already, is
    // ignored, so a call can't be settled twice.
    private func settle(_ id: Int, _ outcome: CallOutcome) {
        let json: JSONValue =
            switch outcome {
            case .value(let value): .object(["value": value])
            case .refused(let code, let message):
                .object(["error": .object(["code": .string(code), "message": .string(message)])])
            }
        guard let hooks, callsWaiting.contains(id), let text = try? JSONEncoder().encode(json)
        else { return }
        callsWaiting.remove(id)
        hooks.invokeMethod("result", withArguments: [id, String(decoding: text, as: UTF8.self)])
    }

    private static func describe(_ exception: JSValue?) -> String {
        guard let exception, let text = exception.toString() else { return "exception" }
        guard let line = exception.objectForKeyedSubscript("line"), line.isNumber else {
            return text
        }
        return "\(text) (line \(line.toInt32()))"
    }

    // The globals the host adds, and nothing else: setTimeout, clearTimeout, queueMicrotask, a
    // console that sends log lines, __bifrostSend for the batches, __bifrostCall for calls to
    // Bifrost and a frozen __bifrostEnvironment with the locale, the time zone and, when the code
    // line has one, the inventory, frozen all the way down so the module can't change what the SDK
    // reads. The built-ins that take a locale use the user's by default. The module sets
    // __bifrostOnEvent itself, and the host calls it with the handler, value and seq of each
    // event, and __bifrostOnSignal, which the host calls with each signal's name and value. The
    // native functions come in as arguments, so the module can't reach them directly.
    private static let prelude = """
        (function (startTimer, sendBatch, sendLog, sendCall, locale, timeZone, inventory) {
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
          // JavaScriptCore's own default is US English in here, so each built-in that takes a
          // locale gets the user's when the module gives it none, or a list the standard reads as
          // empty. One the module does give goes on as it is. A Proxy leaves everything else about
          // the built-in alone, and its handler has no prototype, so nothing a module puts on
          // Object.prototype becomes a trap. A plain number or sort goes to a formatter made on its
          // first use and kept, as JavaScriptCore keeps its own, since one for each call is many
          // times slower. The getters that give its function are read here, before the module's
          // code runs, so one it puts in their place doesn't change what a plain call gives.
          const { apply, construct } = Reflect;
          const { getCanonicalLocales } = Intl;
          const givesNone = (locales) => {
            if (locales === undefined) return true;
            if (typeof locales === 'string') return false;
            try {
              return getCanonicalLocales(locales).length === 0;
            } catch {
              // The built-in turns it down itself.
              return false;
            }
          };
          const localise = (owner, name, { at = 0, kind, once } = {}) => {
            const value = new Proxy(owner[name], {
              __proto__: null,
              apply(target, self, args) {
                if (givesNone(args[at])) {
                  const plain = typeof self === kind && args[at + 1] === undefined;
                  if (plain) return once(self, args[0]);
                  args[at] = locale;
                }
                return apply(target, self, args);
              },
              construct(target, args, made) {
                if (givesNone(args[at])) args[at] = locale;
                return construct(target, args, made);
              },
            });
            Object.defineProperty(owner, name, { value });
            return value;
          };
          const localiseAll = () => {
            const { NumberFormat, Collator } = Intl;
            const get = (Made, name) => Object.getOwnPropertyDescriptor(Made.prototype, name).get;
            const formatOf = get(NumberFormat, 'format');
            const compareOf = get(Collator, 'compare');
            let format;
            let compare;
            const numbers = (value) =>
              (format ??= apply(formatOf, new NumberFormat(locale), []))(value);
            const strings = (a, b) =>
              (compare ??= apply(compareOf, new Collator(locale), []))(a, b);
            for (const name of Object.getOwnPropertyNames(Intl)) {
              if (typeof Intl[name].supportedLocalesOf !== 'function') continue;
              const value = localise(Intl, name);
              Object.defineProperty(value.prototype, 'constructor', { value });
            }
            for (const name of ['toLocaleString', 'toLocaleDateString', 'toLocaleTimeString']) {
              localise(Date.prototype, name);
            }
            localise(Number.prototype, 'toLocaleString', { kind: 'number', once: numbers });
            localise(BigInt.prototype, 'toLocaleString');
            localise(Array.prototype, 'toLocaleString');
            localise(Object.getPrototypeOf(Uint8Array.prototype), 'toLocaleString');
            const sort = { at: 1, kind: 'string', once: strings };
            localise(String.prototype, 'localeCompare', sort);
            localise(String.prototype, 'toLocaleLowerCase');
            localise(String.prototype, 'toLocaleUpperCase');
          };
          // With a locale JavaScriptCore doesn't take, its own default stays and the module starts.
          let known = false;
          try {
            known = Intl.DateTimeFormat.supportedLocalesOf(locale).length > 0;
          } catch {}
          if (known) localiseAll();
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
        })
        """
}
