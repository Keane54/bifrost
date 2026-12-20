// The probes of the runtime contract: each API or feature the module runtime has, with the one
// behaviour the spec defines that a probe checks, as the research for N26 first ran them in the
// jsc shell and a JSContext. runtime-contract.ts turns these and the table in module-runtime.ts
// into the fixture HeimdallTests' RuntimeContractTests runs in the real module host.
//
// Each check is the body of a JavaScript function, written as it runs in JavaScriptCore rather
// than as TypeScript, which can give true, false or a promise of either. A probe's APIs are the
// names its row needs, by their JavaScript names, and the row only runs its check once every one of
// them is there. The probe module gives each check these helpers: same(a, b) compares two values as
// JSON, throws(f, C) is true when f throws an instance of C, and parses(source) is true when
// source parses as a function body.

export interface Probe {
  // What the row checks, by the name the contract's output gives it.
  readonly name: string
  // The APIs the row needs, by their JavaScript names. A syntax row needs none.
  readonly apis: readonly string[]
  // The body of a function that's true when the API behaves as the spec says.
  readonly check: string
}

// ES2023 to ES2026 and the ECMA-402 parts TypeScript's es2023 and es2025 libs declare, all of which
// macOS 26.0's JavaScriptCore has.
export const builtIns: readonly Probe[] = [
  {
    name: 'Array.prototype.findLast, findLastIndex',
    apis: ['Array.prototype.findLast', 'Array.prototype.findLastIndex'],
    check:
      'const odd = x => x % 2\n' +
      'return [1, 2, 3, 4].findLast(odd) === 3 && [1, 2, 3, 4].findLastIndex(odd) === 2',
  },
  {
    name: 'TypedArray findLast, findLastIndex',
    apis: ['Int8Array.prototype.findLast', 'Int8Array.prototype.findLastIndex'],
    check:
      'const a = new Int8Array([1, 2, 3])\n' +
      'return a.findLast(x => x < 3) === 2 && a.findLastIndex(x => x > 5) === -1',
  },
  {
    name: 'Array.prototype.toSorted, toReversed, with, toSpliced',
    apis: [
      'Array.prototype.toSorted',
      'Array.prototype.toReversed',
      'Array.prototype.with',
      'Array.prototype.toSpliced',
    ],
    check:
      'const a = [3, 1, 2]\n' +
      'return same(a.toSorted(), [1, 2, 3]) && same(a.toReversed(), [2, 1, 3]) &&\n' +
      '  same(a.with(1, 9), [3, 9, 2]) &&\n' +
      "  same(a.toSpliced(1, 1, 'x', 'y'), [3, 'x', 'y', 2]) &&\n" +
      '  same(a, [3, 1, 2]) && throws(() => a.with(5, 0), RangeError)',
  },
  {
    name: 'TypedArray toSorted, toReversed, with',
    apis: [
      'Uint8Array.prototype.toSorted',
      'Uint8Array.prototype.toReversed',
      'Uint8Array.prototype.with',
    ],
    check:
      'const a = new Uint8Array([3, 1, 2])\n' +
      'return same(Array.from(a.toSorted()), [1, 2, 3]) &&\n' +
      '  same(Array.from(a.toReversed()), [2, 1, 3]) && a.with(0, 9)[0] === 9 && a[0] === 3',
  },
  {
    name: 'Symbols as WeakMap, WeakSet, WeakRef and FinalizationRegistry keys',
    apis: ['WeakRef', 'FinalizationRegistry'],
    check:
      "const s = Symbol('k')\n" +
      'const map = new WeakMap().set(s, 1)\n' +
      'const set = new WeakSet().add(s)\n' +
      'new FinalizationRegistry(() => {}).register(s, 1)\n' +
      'return map.get(s) === 1 && set.has(s) && new WeakRef(s).deref() === s &&\n' +
      "  throws(() => new WeakMap().set(Symbol.for('registered'), 1), TypeError)",
  },
  {
    name: 'ArrayBuffer resizable, maxByteLength, resize',
    apis: [
      'ArrayBuffer.prototype.resize',
      'ArrayBuffer.prototype.resizable',
      'ArrayBuffer.prototype.maxByteLength',
    ],
    check:
      'const b = new ArrayBuffer(2, { maxByteLength: 8 })\n' +
      'const v = new Uint8Array(b)\n' +
      'b.resize(6)\n' +
      'return b.resizable && b.maxByteLength === 8 && b.byteLength === 6 && v.length === 6 &&\n' +
      '  !new ArrayBuffer(2).resizable',
  },
  {
    name: 'ArrayBuffer transfer, transferToFixedLength, detached',
    apis: [
      'ArrayBuffer.prototype.transfer',
      'ArrayBuffer.prototype.transferToFixedLength',
      'ArrayBuffer.prototype.detached',
    ],
    check:
      'const b = new ArrayBuffer(4, { maxByteLength: 8 })\n' +
      'const c = b.transfer()\n' +
      'const d = c.transferToFixedLength(2)\n' +
      'return b.detached && b.byteLength === 0 && c.detached && c.resizable === true &&\n' +
      '  d.byteLength === 2 && d.resizable === false',
  },
  {
    name: 'Promise.withResolvers',
    apis: ['Promise.withResolvers'],
    check:
      'const r = Promise.withResolvers()\n' +
      "return r.promise instanceof Promise && typeof r.resolve === 'function' &&\n" +
      "  typeof r.reject === 'function'",
  },
  {
    name: 'Object.groupBy',
    apis: ['Object.groupBy'],
    check:
      "const g = Object.groupBy([1, 2, 3], x => (x % 2 ? 'odd' : 'even'))\n" +
      'return Object.getPrototypeOf(g) === null && same(g.odd, [1, 3]) && same(g.even, [2])',
  },
  {
    name: 'Map.groupBy',
    apis: ['Map.groupBy'],
    check:
      'const k = {}\n' +
      "const g = Map.groupBy([1, 2, 3], x => (x > 1 ? k : 'small'))\n" +
      "return g instanceof Map && same(g.get(k), [2, 3]) && same(g.get('small'), [1])",
  },
  {
    name: 'String.prototype.isWellFormed, toWellFormed',
    apis: ['String.prototype.isWellFormed', 'String.prototype.toWellFormed'],
    check: String.raw`return 'ab\uD800'.isWellFormed() === false && 'ab'.isWellFormed() &&
  'ab\uD800'.toWellFormed() === 'ab\uFFFD'`,
  },
  {
    name: 'Iterator, Iterator.from',
    apis: ['Iterator', 'Iterator.from'],
    check:
      'const it = Iterator.from({ next: () => ({ done: true }) })\n' +
      'return it instanceof Iterator && throws(() => new Iterator(), TypeError) &&\n' +
      "  Iterator.prototype[Symbol.toStringTag] === 'Iterator'",
  },
  {
    name: 'Iterator.prototype map, filter, take, drop, flatMap',
    apis: [
      'Iterator.prototype.map',
      'Iterator.prototype.filter',
      'Iterator.prototype.take',
      'Iterator.prototype.drop',
      'Iterator.prototype.flatMap',
    ],
    check:
      'const doubled = [1, 2, 3, 4, 5].values().map(x => x * 2)\n' +
      'return same(doubled.filter(x => x > 2).drop(1).take(2).toArray(), [6, 8]) &&\n' +
      '  same([1, 2].values().flatMap(x => [x, x]).toArray(), [1, 1, 2, 2])',
  },
  {
    name: 'Iterator.prototype reduce, toArray, forEach, some, every, find',
    apis: [
      'Iterator.prototype.reduce',
      'Iterator.prototype.toArray',
      'Iterator.prototype.forEach',
      'Iterator.prototype.some',
      'Iterator.prototype.every',
      'Iterator.prototype.find',
    ],
    check:
      'let n = 0\n' +
      ';[1, 2, 3].values().forEach(x => {\n' +
      '  n += x\n' +
      '})\n' +
      'return [1, 2, 3].values().reduce((a, b) => a + b) === 6 && n === 6 &&\n' +
      '  [1, 2].values().some(x => x === 2) && ![1, 2].values().every(x => x === 2) &&\n' +
      '  [1, 2, 3].values().find(x => x > 1) === 2',
  },
  {
    name: 'Set.prototype union, intersection, difference, symmetricDifference',
    apis: [
      'Set.prototype.union',
      'Set.prototype.intersection',
      'Set.prototype.difference',
      'Set.prototype.symmetricDifference',
    ],
    check:
      'const a = new Set([1, 2, 3])\n' +
      'const b = new Set([2, 3, 4])\n' +
      'return same([...a.union(b)], [1, 2, 3, 4]) && same([...a.intersection(b)], [2, 3]) &&\n' +
      '  same([...a.difference(b)], [1]) && same([...a.symmetricDifference(b)], [1, 4])',
  },
  {
    name: 'Set.prototype isSubsetOf, isSupersetOf, isDisjointFrom',
    apis: [
      'Set.prototype.isSubsetOf',
      'Set.prototype.isSupersetOf',
      'Set.prototype.isDisjointFrom',
    ],
    check:
      'const like = { size: 3, has: x => x < 4, keys: () => [1, 2, 3].values() }\n' +
      'return new Set([1, 2]).isSubsetOf(like) && new Set([1, 2, 3, 4]).isSupersetOf(like) &&\n' +
      '  new Set([7]).isDisjointFrom(like)',
  },
  {
    name: 'Promise.try',
    apis: ['Promise.try'],
    check:
      'const thrown = Promise.try(() => {\n' +
      '  throw 7\n' +
      "}).then(() => 'no', e => e)\n" +
      'return Promise.all([Promise.try((a, b) => a + b, 1, 2), thrown]).then(\n' +
      '  v => v[0] === 3 && v[1] === 7,\n' +
      ')',
  },
  {
    name: 'RegExp.escape',
    apis: ['RegExp.escape'],
    check: String.raw`return RegExp.escape('a.b*c') === '\\x61\\.b\\*c' &&
  new RegExp(RegExp.escape('1+1')).test('1+1')`,
  },
  {
    name: 'Float16Array',
    apis: ['Float16Array'],
    check:
      'const a = new Float16Array([1.5, 65520, 1.337])\n' +
      'return a.BYTES_PER_ELEMENT === 2 && a[0] === 1.5 && a[1] === Infinity &&\n' +
      '  a[2] === 1.3369140625',
  },
  {
    name: 'Math.f16round',
    apis: ['Math.f16round'],
    check:
      'return Math.f16round(1.337) === 1.3369140625 && Math.f16round(65520) === Infinity &&\n' +
      '  Object.is(Math.f16round(-0), -0)',
  },
  {
    name: 'DataView.prototype.getFloat16, setFloat16',
    apis: ['DataView.prototype.getFloat16', 'DataView.prototype.setFloat16'],
    check:
      'const d = new DataView(new ArrayBuffer(2))\n' +
      'd.setFloat16(0, 1.5)\n' +
      'return d.getUint16(0) === 0x3e00 && d.getFloat16(0) === 1.5',
  },
  {
    name: 'Array.fromAsync',
    apis: ['Array.fromAsync'],
    check:
      'async function* g() {\n' +
      '  yield 1\n' +
      '  yield Promise.resolve(2)\n' +
      '}\n' +
      'const mapped = Array.fromAsync([Promise.resolve(3), 4], x => x * 10)\n' +
      'return Promise.all([Array.fromAsync(g()), mapped]).then(\n' +
      '  v => same(v[0], [1, 2]) && same(v[1], [30, 40]),\n' +
      ')',
  },
  {
    name: 'Error.isError',
    apis: ['Error.isError'],
    check:
      "return Error.isError(new TypeError('x')) && Error.isError(new AggregateError([])) &&\n" +
      "  !Error.isError({ __proto__: Error.prototype }) && !Error.isError('Error')",
  },
  {
    name: 'Uint8Array.fromBase64, toBase64 with alphabet, omitPadding and lastChunkHandling',
    apis: ['Uint8Array.fromBase64', 'Uint8Array.prototype.toBase64'],
    check:
      "return new Uint8Array([72, 105, 251]).toBase64() === 'SGn7' &&\n" +
      "  new Uint8Array([72, 105]).toBase64() === 'SGk=' &&\n" +
      "  new Uint8Array([72, 105]).toBase64({ omitPadding: true }) === 'SGk' &&\n" +
      "  new Uint8Array([251, 255]).toBase64({ alphabet: 'base64url' }) === '-_8=' &&\n" +
      "  same(Array.from(Uint8Array.fromBase64('SGk=')), [72, 105]) &&\n" +
      "  throws(() => Uint8Array.fromBase64('SGk', { lastChunkHandling: 'strict' }), SyntaxError)",
  },
  {
    name: 'Uint8Array.fromHex, toHex',
    apis: ['Uint8Array.fromHex', 'Uint8Array.prototype.toHex'],
    check:
      "return new Uint8Array([0, 74, 255]).toHex() === '004aff' &&\n" +
      "  same(Array.from(Uint8Array.fromHex('004AfF')), [0, 74, 255]) &&\n" +
      "  throws(() => Uint8Array.fromHex('abc'), SyntaxError)",
  },
  {
    name: 'Uint8Array.prototype.setFromBase64, setFromHex',
    apis: ['Uint8Array.prototype.setFromBase64', 'Uint8Array.prototype.setFromHex'],
    check:
      'const t1 = new Uint8Array(4)\n' +
      "const r1 = t1.setFromBase64('SGk=')\n" +
      'const t2 = new Uint8Array(1)\n' +
      "const r2 = t2.setFromHex('aabb')\n" +
      'return r1.read === 4 && r1.written === 2 && t1[1] === 105 && r2.read === 2 &&\n' +
      '  r2.written === 1 && t2[0] === 0xaa',
  },
  {
    name: 'JSON.rawJSON, isRawJSON',
    apis: ['JSON.rawJSON', 'JSON.isRawJSON'],
    check:
      "const r = JSON.rawJSON('1e1000')\n" +
      'const text = JSON.stringify({ a: r, b: JSON.rawJSON(\'"x"\') })\n' +
      'return text === \'{"a":1e1000,"b":"x"}\' &&\n' +
      "  JSON.isRawJSON(r) && !JSON.isRawJSON({ rawJSON: '1' }) && Object.isFrozen(r) &&\n" +
      "  Object.getPrototypeOf(r) === null && throws(() => JSON.rawJSON('{}'), SyntaxError)",
  },
  {
    name: "JSON.parse reviver's source text",
    apis: [],
    check:
      'const sources = []\n' +
      'JSON.parse(\'{"a":1.0,"b":[12345678901234567890],"c":{}}\', (k, v, c) => {\n' +
      "  if (k === 'a' || k === '0') sources.push(c.source)\n" +
      "  if (k === 'c') sources.push('source' in c)\n" +
      '  return v\n' +
      '})\n' +
      "return same(sources, ['1.0', '12345678901234567890', false])",
  },
  {
    name: 'Intl.NumberFormat v3: formatRange, roundingIncrement, roundingMode and the rest',
    apis: [
      'Intl.NumberFormat.prototype.formatRange',
      'Intl.NumberFormat.prototype.formatRangeToParts',
    ],
    check:
      "const en = options => new Intl.NumberFormat('en', options)\n" +
      "const priority = { roundingPriority: 'lessPrecision', maximumSignificantDigits: 2 }\n" +
      "const strip = { minimumFractionDigits: 2, trailingZeroDisplay: 'stripIfInteger' }\n" +
      "return en({ maximumFractionDigits: 0, roundingIncrement: 5 }).format(12) === '10' &&\n" +
      "  en({ maximumFractionDigits: 0, roundingMode: 'floor' }).format(1.9) === '1' &&\n" +
      "  en(strip).format(3) === '3' && en({ useGrouping: 'min2' }).format(1000) === '1000' &&\n" +
      "  en({ signDisplay: 'negative' }).format(-0) === '0' &&\n" +
      String.raw`  /^1\D+5$/.test(en().formatRange(1, 5)) &&` +
      '\n' +
      '  en({ ...priority, maximumFractionDigits: 3 }).resolvedOptions().roundingPriority ===\n' +
      "    'lessPrecision'",
  },
  {
    name: 'Intl.DurationFormat',
    apis: ['Intl.DurationFormat', 'Intl.DurationFormat.prototype.formatToParts'],
    check:
      "const digital = new Intl.DurationFormat('en', { style: 'digital' })\n" +
      "return digital.format({ hours: 1, minutes: 2, seconds: 3 }) === '1:02:03'",
  },
]

// The syntax a module can use, up to ES2026, which adds none of its own beyond the Annex B change.
// Each is parsed at run time, in eval or Function, so one that the engine refused would fail its
// own row rather than the whole probe. The redeclarable global eval var isn't here, as it needs a
// second script and the host runs only one.
export const syntax: readonly Probe[] = [
  {
    name: 'Hashbang comment',
    apis: [],
    check: String.raw`return eval('#!/usr/bin/env node\n40 + 2') === 42 &&
  !parses('1;\n#! not at start')`,
  },
  {
    name: 'Class fields, private methods, static blocks and #x in obj',
    apis: [],
    check:
      "const made = eval('(class { #a = 1; static b; static { this.c = 2 }' +\n" +
      "  ' m() { return #a in this && this.#a } })')\n" +
      'return made.c === 2 && new made().m() === 1 &&\n' +
      "  parses('class A { #x; static has(o) { return #x in o } }')",
  },
  {
    name: 'RegExp v flag: set operations, nested classes and \\q{}',
    apis: [],
    check: String.raw`const r = new RegExp('[\\p{L}--[a-z]]', 'v')
const literal = eval('/[[a-z]&&[aeiou]]/v')
return r.unicodeSets === true && r.test('A') && !r.test('a') && literal.test('e') &&
  !literal.test('b') && new RegExp('^[\\q{abc|d}]$', 'v').test('abc') &&
  throws(() => new RegExp('.', 'uv'), SyntaxError)`,
  },
  {
    name: 'RegExp v flag: properties of strings',
    apis: [],
    check: String.raw`const emoji = new RegExp('^\\p{RGI_Emoji}$', 'v')
return emoji.test('\u{1F468}\u200D\u{1F469}\u200D\u{1F467}') && !emoji.test('a')`,
  },
  {
    name: 'RegExp modifiers',
    apis: [],
    check: String.raw`return eval('/(?i:a)b/').test('Ab') && !eval('/(?i:a)b/').test('AB') &&
  new RegExp('(?-i:a)b', 'i').test('aB') && !new RegExp('(?-i:a)b', 'i').test('AB') &&
  new RegExp('(?m:^b)').test('a\nb')`,
  },
  {
    name: 'Duplicate named capture groups in alternatives',
    apis: [],
    check: String.raw`const r = eval('/(?<y>\\d{4})-\\d\\d|\\d\\d-(?<y>\\d{4})/')
return r.exec('12-2025').groups.y === '2025' && r.exec('2024-01').groups.y === '2024' &&
  throws(() => new RegExp('(?<a>x)(?<a>y)'), SyntaxError)`,
  },
  {
    name: 'Import attributes in import()',
    apis: [],
    check: `return parses("return import('./x.json', { with: { type: 'json' } })")`,
  },
  {
    name: 'Annex B: f() = 1 fails at run time in sloppy code, and early in strict code',
    apis: [],
    check:
      "const noEarly = parses('if (0) { f() = 1; f() += 1; for (f() in {}); }')\n" +
      'let atRunTime = false\n' +
      'try {\n' +
      "  eval('(function () { return 1 })() = 1')\n" +
      '} catch (error) {\n' +
      '  atRunTime = error instanceof ReferenceError\n' +
      '}\n' +
      'return noEarly && atRunTime && !parses("\'use strict\'; if (0) { f() = 1 }") &&\n' +
      "  !parses('if (0) { f() ??= 1 }')",
  },
]

// The line each of the console's methods sends when its row runs, which the Swift test looks for
// in the run's log.
export const consoleLine = (method: string) => `runtime-contract-console ${method}`

const consoleMethod = (method: string): Probe => {
  const name = `console.${method}`
  return {
    name,
    apis: [name],
    check: `return ${name}(${JSON.stringify(consoleLine(name))}) === undefined`,
  }
}

// The globals the host adds, each with what it does. The framework declares the first ones for a
// module's code, and its own code uses the __bifrost ones, which the host also adds. Sending a
// batch or a call would reach Heimdall, so those rows check the host's own refusals instead.
export const hostGlobals: readonly Probe[] = [
  {
    name: 'setTimeout',
    apis: ['setTimeout'],
    check:
      'return new Promise(resolve => {\n' +
      '  const id = setTimeout((a, b) => {\n' +
      "    resolve(typeof id === 'number' && a === 1 && b === 2)\n" +
      '  }, 0, 1, 2)\n' +
      '})',
  },
  {
    name: 'clearTimeout',
    apis: ['clearTimeout'],
    check:
      'return new Promise(resolve => {\n' +
      '  let fired = false\n' +
      '  clearTimeout(setTimeout(() => {\n' +
      '    fired = true\n' +
      '  }, 0))\n' +
      '  setTimeout(() => resolve(!fired), 50)\n' +
      '})',
  },
  {
    name: 'queueMicrotask',
    apis: ['queueMicrotask'],
    check:
      'return new Promise(resolve => {\n' +
      '  const order = []\n' +
      "  queueMicrotask(() => order.push('microtask'))\n" +
      "  order.push('script')\n" +
      "  setTimeout(() => resolve(order.join() === 'script,microtask'), 0)\n" +
      '})',
  },
  ...['log', 'info', 'warn', 'error', 'debug'].map(consoleMethod),
  {
    name: '__bifrostSend',
    apis: ['__bifrostSend'],
    check: "return throws(() => __bifrostSend('not a list of ops'), TypeError)",
  },
  {
    name: '__bifrostCall',
    apis: ['__bifrostCall'],
    check: "return __bifrostCall('', {}).then(() => false, error => error.code === 'bad-call')",
  },
  {
    name: '__bifrostEnvironment',
    apis: ['__bifrostEnvironment'],
    check:
      'const environment = __bifrostEnvironment\n' +
      "return Object.isFrozen(environment) && typeof environment.locale === 'string' &&\n" +
      '  new Intl.DateTimeFormat().resolvedOptions().timeZone === environment.timeZone',
  },
]

// What each API the minimum macOS lacks does once a later macOS has it, by the table's name, so a
// Mac new enough to have one checks it behaves as well as that it's there.
export const later: Readonly<Record<string, string>> = {
  'Math.sumPrecise':
    'return Math.sumPrecise([1e20, 0.1, -1e20]) === 0.1 &&\n' +
    '  Object.is(Math.sumPrecise([]), -0) &&\n' +
    "  throws(() => Math.sumPrecise([1, '2']), TypeError)",
  'Map.prototype.getOrInsert':
    'const m = new Map()\n' +
    "return m.getOrInsert('k', 1) === 1 && m.getOrInsert('k', 2) === 1 && m.size === 1",
  'Map.prototype.getOrInsertComputed':
    'const m = new Map()\n' +
    'let calls = 0\n' +
    'const f = k => {\n' +
    '  calls += 1\n' +
    "  return k + '!'\n" +
    '}\n' +
    "return m.getOrInsertComputed('j', f) === 'j!' && m.getOrInsertComputed('j', f) === 'j!' &&\n" +
    '  calls === 1',
  'WeakMap.prototype.getOrInsert':
    'const w = new WeakMap()\n' +
    'const k = {}\n' +
    'return w.getOrInsert(k, 1) === 1 && w.getOrInsert(k, 2) === 1 &&\n' +
    '  throws(() => w.getOrInsert(1, 1), TypeError)',
  'WeakMap.prototype.getOrInsertComputed':
    'const w = new WeakMap()\n' +
    'const k = {}\n' +
    'return w.getOrInsertComputed(k, () => 5) === 5 && w.getOrInsertComputed(k, () => 6) === 5',
  'Iterator.concat':
    "const joined = Iterator.concat([1, 2], new Set([3]), 'ab'.split('')).toArray()\n" +
    "return same(joined, [1, 2, 3, 'a', 'b']) && throws(() => Iterator.concat(1), TypeError)",
}
