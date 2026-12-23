// The syntax corpus: one entry per syntax form, ES2015 to ES2026, the sloppy-mode and Annex B forms
// a CommonJS dependency can bring, and the proposals and withdrawn syntax a dependency could ship,
// each with what the build does with it from a dependency and from the module's own source. Each
// form is a dependency's index.js exporting run(), and the same text is the module's own
// src/form.ts unless it's CommonJS. syntax-corpus.test.ts builds every one through the build path.
//
// A verdict is pass, a BF code with the guard's name for the form (BF-SYN-001:decorators), or
// Rolldown's own code for a bundle it refused (PARSE_ERROR). The verdicts follow the corpus run
// against this Mac's jsc with macOS 26.0's flags: everything that passes parsed and ran there, and
// everything the guard refuses jsc refused, apart from the unknown regexp property, which only
// Node's RegExp catches here.

export interface Form {
  readonly id: string
  readonly edition: string
  // The form as ES module text, or as CommonJS, which only a dependency can be.
  readonly esm?: readonly string[]
  readonly cjs?: readonly string[]
  // Files beside it, as a dependency's or in the module's src.
  readonly files?: Readonly<Record<string, string>>
  // The module's own tsconfig for the source variant.
  readonly tsconfig?: Readonly<Record<string, unknown>>
  // What the build does with it from a dependency, and from the module's own source when that's
  // different.
  readonly dependency: string
  readonly source?: string
}

const lazy = { 'lazy.js': 'export const v = 7\n' }
const data = { 'data.json': '{ "a": 1 }\n' }
const run = (body: string) => [`export function run() { ${body} }`]
const cjs = (body: string) => [`module.exports.run = function () { ${body} }`]

export const forms: readonly Form[] = [
  {
    id: 'let-const',
    edition: '2015',
    esm: run('let a = 1; const b = a; return b'),
    dependency: 'pass',
  },
  {
    id: 'arrow',
    edition: '2015',
    esm: run('const f = x => x * 2; return f(2)'),
    dependency: 'pass',
  },
  {
    id: 'class',
    edition: '2015',
    esm: run(
      'class A { m() { return 1 } } class B extends A { m() { return super.m() } } return 1',
    ),
    dependency: 'pass',
  },
  {
    id: 'template',
    edition: '2015',
    esm: run('const n = globalThis.Number(1); return `a\u0024{n}b`'),
    dependency: 'pass',
  },
  {
    id: 'tagged',
    edition: '2015',
    esm: run('const t = (s, ...v) => s.raw.join("|") + v; return t`x\u0024{1}`'),
    dependency: 'pass',
  },
  {
    id: 'destructure',
    edition: '2015',
    esm: run(
      'const { a, b = 2 } = { a: 1 }; const [c, ...d] = [1, 2]; return a + b + c + d.length',
    ),
    dependency: 'pass',
  },
  {
    id: 'generator',
    edition: '2015',
    esm: run('function* g() { yield 1; yield* [2] } return [...g()].join()'),
    dependency: 'pass',
  },
  {
    id: 'for-of',
    edition: '2015',
    esm: run('let s = 0; for (const x of [1, 2]) s += x; return s'),
    dependency: 'pass',
  },
  {
    id: 'object-literal',
    edition: '2015',
    esm: run(
      'const k = "x"; const o = { [k]: 1, m() { return 2 }, get g() { return 3 } }; return o.g',
    ),
    dependency: 'pass',
  },
  {
    id: 'new-target',
    edition: '2015',
    esm: run('function F() { this.t = new.target === F } return new F().t'),
    dependency: 'pass',
  },
  {
    id: 'literals-2015',
    edition: '2015',
    esm: run('return 0b11 + 0o7 + "\\u{1F600}".length'),
    dependency: 'pass',
  },
  {
    id: 'regexp-uy',
    edition: '2015',
    esm: run('return /a/y.sticky && /\\u{61}/u.test("a")'),
    dependency: 'pass',
  },
  {
    id: 'exponent',
    edition: '2016',
    esm: run('let x = globalThis.Number(2) ** 3; x **= 2; return x'),
    dependency: 'pass',
  },
  {
    id: 'async',
    edition: '2017',
    esm: run('async function f(a, b,) { return await a } return f(1, 2,)'),
    dependency: 'pass',
  },
  {
    id: 'object-rest',
    edition: '2018',
    esm: run('const { a, ...r } = { a: 1, b: 2 }; return { ...r }.b + a'),
    dependency: 'pass',
  },
  {
    id: 'async-iteration',
    edition: '2018',
    esm: [
      'async function* g() { yield 1 }',
      ...run('return (async () => { for await (const x of g()) return x })()'),
    ],
    dependency: 'pass',
  },
  {
    id: 'regexp-2018',
    edition: '2018',
    esm: run(
      'return /(?<=a)b/.test("ab") && /(?<y>\\d+)/.exec("x1").groups.y && /a.b/s.test("a\\nb")',
    ),
    dependency: 'pass',
  },
  {
    id: 'template-revision',
    edition: '2018',
    esm: run('return String.raw`\\unicode`.length'),
    dependency: 'pass',
  },
  {
    id: 'optional-catch',
    edition: '2019',
    esm: run('try { throw 1 } catch { return 2 }'),
    dependency: 'pass',
  },
  {
    id: 'json-superset',
    edition: '2019',
    esm: run('return "a<U+2028>b".length'),
    dependency: 'pass',
  },
  { id: 'bigint', edition: '2020', esm: run('return String(10n ** 2n)'), dependency: 'pass' },
  {
    id: 'optional-chaining',
    edition: '2020',
    esm: run('const o = globalThis.__o; return o?.a?.[0]?.() ?? "none"'),
    dependency: 'pass',
  },
  {
    id: 'dynamic-import',
    edition: '2020',
    esm: run('return import("./lazy.js").then(m => m.v)'),
    files: lazy,
    dependency: 'pass',
  },
  {
    id: 'dynamic-import-variable',
    edition: '2020',
    esm: run('const name = globalThis.__name ?? "./lazy.js"; return import(name).then(m => m.v)'),
    files: lazy,
    dependency: 'BF-SYN-001:import()',
  },
  {
    id: 'import-meta',
    edition: '2020',
    esm: run('return typeof import.meta.url'),
    dependency: 'BF-SYN-001:import.meta',
  },
  {
    id: 'export-star-as',
    edition: '2020',
    esm: ['import { ns } from "./re.js"', ...run('return ns.v')],
    files: { ...lazy, 're.js': 'export * as ns from "./lazy.js"\n' },
    dependency: 'pass',
  },
  {
    id: 'logical-assignment',
    edition: '2021',
    esm: run('const o = { a: 0, c: null }; o.a ||= 2; o.c ??= 4; return o.a'),
    dependency: 'pass',
  },
  {
    id: 'numeric-separator',
    edition: '2021',
    esm: run('return 1_000_000 + globalThis.Number(1)'),
    dependency: 'pass',
  },
  {
    id: 'class-fields',
    edition: '2022',
    esm: run('class A { x = 1; static y = 2 } return new A().x + A.y'),
    dependency: 'pass',
  },
  {
    id: 'private',
    edition: '2022',
    esm: run(
      'class A { #x = 1; #m() { return this.#x } t() { return this.#m() } } return new A().t()',
    ),
    dependency: 'pass',
  },
  {
    id: 'static-block',
    edition: '2022',
    esm: run('class A { static v; static { A.v = 3 } } return A.v'),
    dependency: 'pass',
  },
  {
    id: 'private-in',
    edition: '2022',
    esm: run('class A { #x; static has(o) { return #x in o } } return A.has(new A())'),
    dependency: 'pass',
  },
  {
    id: 'top-level-await',
    edition: '2022',
    esm: ['const v = await Promise.resolve(3)', ...run('return v')],
    dependency: 'INVALID_TLA_FORMAT',
  },
  {
    id: 'regexp-d',
    edition: '2022',
    esm: run('return /a/d.exec("ba").indices[0][0]'),
    dependency: 'pass',
  },
  {
    id: 'namespace-names',
    edition: '2022',
    esm: ['import { "a b" as x } from "./re.js"', ...run('return x')],
    files: { 're.js': 'const v = 5\nexport { v as "a b" }\n' },
    dependency: 'pass',
  },
  {
    id: 'hashbang',
    edition: '2023',
    esm: ['#!/usr/bin/env node', ...run('return 1')],
    dependency: 'pass',
    source: 'skip',
  },
  {
    id: 'regexp-v',
    edition: '2024',
    esm: run('return /[\\p{L}--[a-z]]/v.test("A") && /[\\q{abc}]/v.test("abc")'),
    dependency: 'pass',
  },
  {
    id: 'regexp-modifiers',
    edition: '2025',
    esm: run('return /(?i:a)b/.test("Ab")'),
    dependency: 'pass',
  },
  {
    id: 'duplicate-named-groups',
    edition: '2025',
    esm: run('return /(?<y>\\d)-x|x-(?<y>\\d)/.exec("x-2").groups.y'),
    dependency: 'pass',
  },
  {
    id: 'import-attributes',
    edition: '2025',
    esm: ['import d from "./data.json" with { type: "json" }', ...run('return d.a')],
    files: data,
    dependency: 'pass',
  },
  {
    id: 'dynamic-import-attributes',
    edition: '2025',
    esm: run('return import("./data.json", { with: { type: "json" } }).then(m => m.default.a)'),
    files: data,
    dependency: 'pass',
  },
  {
    id: 'annex-b-call-assign',
    edition: '2026',
    cjs: cjs('if (0) { f() = 1 } return "parsed"'),
    dependency: 'PARSE_ERROR',
  },
  {
    id: 'with',
    edition: 'sloppy',
    cjs: cjs('var o = { a: 1 }; with (o) { return a }'),
    dependency: 'PARSE_ERROR',
  },
  { id: 'legacy-octal', edition: 'sloppy', cjs: cjs('return 010'), dependency: 'PARSE_ERROR' },
  { id: 'octal-escape', edition: 'sloppy', cjs: cjs('return "\\101"'), dependency: 'PARSE_ERROR' },
  {
    id: 'html-comment',
    edition: 'annex-b',
    cjs: ['<!-- a comment', ...cjs('return 1'), '--> also a comment'],
    dependency: 'PARSE_ERROR',
  },
  {
    id: 'block-function',
    edition: 'annex-b',
    cjs: cjs('if (true) function f() { return 4 } return f()'),
    dependency: 'PARSE_ERROR',
  },
  {
    id: 'let-identifier',
    edition: 'sloppy',
    cjs: ['var let = 3', ...cjs('return let')],
    dependency: 'PARSE_ERROR',
  },
  {
    id: 'annex-b-regexp',
    edition: 'annex-b',
    cjs: cjs('return /a{/.test("a{") && /]/.test("]")'),
    dependency: 'pass',
  },
  {
    id: 'duplicate-params',
    edition: 'sloppy',
    cjs: ['module.exports.run = function (a, a) { return a }'],
    dependency: 'PARSE_ERROR',
  },
  {
    id: 'labelled-function',
    edition: 'annex-b',
    cjs: cjs('l: function g() { return 6 } return g()'),
    dependency: 'PARSE_ERROR',
  },
  {
    id: 'decorators-class',
    edition: 'proposal',
    esm: ['function dec(c) { c.tagged = 1; return c }', ...run('@dec class A {} return A.tagged')],
    dependency: 'BF-SYN-001:decorators',
  },
  {
    id: 'decorators-method',
    edition: 'proposal',
    esm: [
      'function dec(v, ctx) { return v }',
      ...run('class A { @dec x = 1; @dec m() { return 2 } } return 1'),
    ],
    dependency: 'BF-SYN-001:decorators',
  },
  {
    id: 'decorators-accessor',
    edition: 'proposal',
    esm: [
      'function dec(v, ctx) { return v }',
      ...run('class A { @dec accessor x = 1 } return new A().x'),
    ],
    dependency: 'BF-SYN-001:auto-accessors,decorators',
  },
  {
    id: 'decorators-export',
    edition: 'proposal',
    esm: [
      'function dec(c) { return c }',
      '@dec export class A { v() { return 5 } }',
      ...run('return 1'),
    ],
    dependency: 'BF-SYN-001:decorators',
  },
  {
    id: 'auto-accessor',
    edition: 'proposal',
    esm: run('class A { accessor x = 1 } return new A().x'),
    dependency: 'BF-SYN-001:auto-accessors',
  },
  {
    id: 'decorators-legacy',
    edition: 'proposal',
    esm: [
      'function dec(t, k, d) { return d }',
      ...run('class A { @dec m() { return 2 } } return new A().m()'),
    ],
    tsconfig: { compilerOptions: { experimentalDecorators: true } },
    dependency: 'BF-SYN-001:decorators',
    source: 'pass',
  },
  {
    id: 'using',
    edition: 'proposal',
    esm: run('{ using r = { [Symbol.dispose]() {} } } return 1'),
    dependency: "BF-SYN-001:'using' declarations",
  },
  {
    id: 'await-using',
    edition: 'proposal',
    esm: [
      'export async function run() { { await using r = { async [Symbol.asyncDispose]() {} } } }',
    ],
    dependency: "BF-SYN-001:'await using' declarations",
  },
  {
    id: 'for-using',
    edition: 'proposal',
    esm: run('for (using r of []) {} return 1'),
    dependency: "BF-SYN-001:'using' declarations",
  },
  {
    id: 'for-await-using',
    edition: 'proposal',
    esm: ['export async function run() { for (await using r of []) {} return 1 }'],
    dependency: "BF-SYN-001:'await using' declarations",
  },
  {
    id: 'import-defer',
    edition: 'proposal',
    esm: ['import defer * as ns from "./lazy.js"', ...run('return ns.v')],
    files: lazy,
    dependency: 'BF-SYN-001:import defer',
  },
  {
    id: 'import-defer-dynamic',
    edition: 'proposal',
    esm: run('return import.defer("./lazy.js").then(m => m.v)'),
    files: lazy,
    dependency: 'BF-SYN-001:import.defer()',
  },
  {
    id: 'import-source',
    edition: 'proposal',
    esm: ['import source s from "./lazy.js"', ...run('return typeof s')],
    files: lazy,
    dependency: 'NON_EXTERNAL_SOURCE_PHASE_IMPORT',
  },
  {
    id: 'import-source-dynamic',
    edition: 'proposal',
    esm: run('return import.source("./lazy.js").then(m => typeof m)'),
    files: lazy,
    dependency: 'BF-SYN-001:import.source()',
  },
  {
    id: 'import-assert',
    edition: 'withdrawn',
    esm: ['import d from "./data.json" assert { type: "json" }', ...run('return d.a')],
    files: data,
    dependency: 'pass',
  },
  {
    id: 'pipeline',
    edition: 'proposal',
    esm: run('return 1 |> % + 1'),
    dependency: 'PARSE_ERROR',
    source: 'PLUGIN_ERROR',
  },
  {
    id: 'do-expression',
    edition: 'proposal',
    esm: run('return do { 1 }'),
    dependency: 'PARSE_ERROR',
    source: 'PLUGIN_ERROR',
  },
  {
    id: 'throw-expression',
    edition: 'proposal',
    esm: ['export function run(a = globalThis.__a ?? throw new Error("x")) { return a }'],
    dependency: 'PARSE_ERROR',
    source: 'PLUGIN_ERROR',
  },
  {
    id: 'records',
    edition: 'withdrawn',
    esm: run('return #{ a: 1 }.a'),
    dependency: 'PARSE_ERROR',
    source: 'PLUGIN_ERROR',
  },
  {
    id: 'export-default-from',
    edition: 'proposal',
    esm: ['export v from "./lazy.js"', ...run('return 1')],
    files: lazy,
    dependency: 'PARSE_ERROR',
    source: 'PLUGIN_ERROR',
  },
  {
    id: 'regexp-x',
    edition: 'proposal',
    esm: run('return /a b/x.test("ab")'),
    dependency: 'PARSE_ERROR',
    source: 'PLUGIN_ERROR',
  },
  {
    id: 'regexp-unicode-16',
    edition: 'unicode',
    esm: run('return /\\p{Script=Garay}/u.test("a")'),
    dependency: 'pass',
  },
  {
    id: 'regexp-unicode-17',
    edition: 'unicode',
    esm: run('return /\\p{Script=Sidetic}/u.test("a")'),
    dependency: 'pass',
  },
  {
    id: 'regexp-bad-property',
    edition: 'invalid',
    esm: run('return /\\p{Script=Notreal}/u.test("a")'),
    dependency: 'BF-SYN-002',
  },
]
