// Tests the syntax guard on code written out as the bundler would leave it, so no bundle is
// needed: what JavaScriptCore 26.0 parses passes, each form it can't run is refused with its own
// name at its own place, regular expressions go through Node's RegExp, a node type the list
// doesn't know is refused, and a place in module.js maps back through a source map. The whole
// corpus, bundled from a module's source and from a dependency, is syntax-corpus.test.ts's. Vitest
// runs this file as it is: pnpm exec vitest run framework/test/syntax.test.ts, from modules/.
import assert from 'node:assert/strict'
import { parseSync } from 'vite'
import { test } from 'vitest'

import type { Parse, SourceMap } from '../src/build/syntax.ts'
import { cantRun, checkSyntax, syntaxCodes, syntaxFinding, whereIs } from '../src/build/syntax.ts'

const check = (code: string) => checkSyntax(code, parseSync)

// What the guard says about the code, as code, the node or form, and where, in a line each.
const verdicts = (code: string): Record<string, unknown>[] =>
  check(code).map(each => ({ code: each.code, offset: each.offset, ...each.fields }))

// Code with every node type on the list, from ES5 to ES2025, as a minifier would leave it.
const everyEdition = [
  '#!/usr/bin/env node',
  '(function(){',
  'var a=1;let b=2;const c=3;;debugger;',
  'l:for(var i=0;i<1;i++){if(i)continue l;else break l}',
  'switch(a){case 1:break;default:}',
  'try{throw 1}catch(e){}finally{}try{}catch{}',
  'while(0);do;while(0);for(var k in{});for(const v of[]);',
  'function f(x,...r){return new.target}async function g(){await 0;for await(const v of[]);}',
  'function*h(){yield*[1]}async function*j(){yield 1}',
  'var o={a,[b]:1,m(){},get p(){return 1},set p(v){},...c};var{q,...s}=o;var[t,,...u]=[1,2];',
  'class K extends Object{#p=1;static s=2;static{}get #g(){return 1}m(){return super.m?.()}',
  'has(z){return #p in z}}var C=class{};',
  'var w=`a\u0024{1}b`;var tg=String.raw`\\unicode`;var n=10n**2n;a**=2;a||=1;a&&=1;a??=1;',
  'var y=a?.b??(a,b);var z=x=>x;var re=/(?<y>\\d)(?<=a)b/dgimsuy;var rv=/[\\p{L}--[a-z]]/v;',
  'var md=/(?i:a)b/;var dn=/(?<y>a)|(?<y>b)/;delete o.a;typeof a;void 0;++a;a--;!a;',
  'a=a+b,a=a>>>b;new K;f(...[1]);a=a?b:c||this;function d(p=1){}with(o){};(z)',
  '})();',
].join('\n')

test('codeOfEveryEditionTheListNamesPasses', () => {
  assert.deepEqual(verdicts(everyEdition), [])
})

// Each form 26.0 can't run is refused with the approved sentence naming it, at its own place.
test.each([
  { form: 'decorators', code: 'var e=@(function(c){return c})class{};', at: 6 },
  { form: 'decorators', code: 'var e=class{@d m(){}};', at: 12 },
  { form: 'auto-accessors', code: 'var e=class{accessor x=1};', at: 12 },
  { form: "'using' declarations", code: '(function(){{using r=s}})();', at: 13 },
  { form: "'await using' declarations", code: '(async function(){{await using r=s}})();', at: 19 },
  { form: "'using' declarations", code: '(function(){for(using r of[]);})();', at: 16 },
  { form: 'import.defer()', code: 'import.defer("./a.js");', at: 0 },
  { form: 'import.source()', code: 'import.source("./a.js");', at: 0 },
  { form: 'import()', code: 'import(globalThis.x??"./a.js").then(m=>m);', at: 0 },
  { form: 'import.meta', code: 'console.log(typeof import.meta.url);', at: 19 },
])('$form are refused with their own sentence', ({ form, code, at }) => {
  const refused = check(code)
  assert.equal(refused.length, 1, JSON.stringify(refused))
  const [one] = refused
  assert.equal(one?.code, syntaxCodes.form)
  assert.equal(one?.message, `macOS 26.0 can't run ${form} in module.js.`)
  assert.equal(one?.message, cantRun(form))
  assert.equal(one?.fields.form, form)
  assert.equal(one?.offset, at)
})

test('theApprovedUsingSentenceReadsWordForWord', () => {
  assert.equal(
    cantRun("'using' declarations"),
    "macOS 26.0 can't run 'using' declarations in module.js.",
  )
})

// A regular expression goes through Node's RegExp, which catches the corpus's invalid property
// that every parser we carry passes and 26.0's jsc refuses. The Unicode 16 and 17 scripts pass
// here, as Node knows them, though whether 26.0's ICU does is unverified (syntax.ts says so).
test('aRegularExpressionNodeRefusesIsRefused', () => {
  const [bad] = verdicts('var r=/\\p{Script=Notreal}/u;')
  assert.equal(bad?.code, syntaxCodes.regexp)
  assert.equal(bad?.offset, 6)
  assert.equal(bad?.pattern, '\\p{Script=Notreal}')
  assert.equal(bad?.flags, 'u')
  assert.match(String(bad?.reason), /property name/i)
  for (const fine of ['/\\p{Script=Garay}/u', '/\\p{Script=Sidetic}/u', '/a{/', '/]/']) {
    assert.deepEqual(verdicts(`var r=${fine};`), [], fine)
  }
  assert.deepEqual(
    verdicts('var r=/(?<a>x)(?<a>y)/;').map(each => each.code),
    [syntaxCodes.regexp],
  )
})

// Anything the list doesn't name is refused, so a form a later parser adds is too, and so is code
// that doesn't parse as a classic script, as module syntax and top-level await don't.
test('aNodeTypeTheListDoesntNameIsRefused', () => {
  const refused = verdicts('var j=<div/>;')
  assert.ok(refused.length > 0)
  const codes: unknown[] = [syntaxCodes.node, syntaxCodes.parse]
  for (const each of refused) assert.ok(codes.includes(each.code))
  for (const code of ['export const a=1;', 'await 0;', 'import a from "a";', 'new.target;']) {
    // The parser's error, and the module declaration's own node where the parser kept one.
    const found = verdicts(code)
    const parse = found.find(each => each.code === syntaxCodes.parse)
    assert.equal(typeof parse?.reason, 'string', code)
    for (const each of found) assert.ok(codes.includes(each.code))
  }
})

// Every refusal says what's wrong in words, whichever it is, as the JSON's message and the text
// both come from it.
test.each([
  {
    code: 'var r=/\\p{Script=Notreal}/u;',
    reads: "macOS 26.0 can't run this regular expression in module.js.",
  },
  {
    code: 'var r=/a/x;',
    program: { type: 'Literal', start: 6, regex: { pattern: 'a', flags: 'x' } },
    reads: "macOS 26.0 can't run a regular expression with the x flag in module.js.",
  },
  {
    code: 'match(a){}',
    program: { type: 'MatchExpression', start: 0 },
    reads: "macOS 26.0 can't run MatchExpression syntax in module.js.",
  },
  {
    code: 'later a=1;',
    program: { type: 'VariableDeclaration', kind: 'later', start: 0 },
    reads: "macOS 26.0 can't run 'later' declarations in module.js.",
  },
  { code: 'export const a=1;', reads: /^module\.js doesn't parse as a script: .+/ },
])('$code is refused in words', ({ code, program, reads }) => {
  // The parser refuses an unknown flag and syntax it hasn't heard of itself, so those go through a
  // parser that lets them by, as a later one would.
  const later: Parse = (name, text, options) =>
    program === undefined ? parseSync(name, text, options) : { errors: [], program }
  const messages = checkSyntax(code, later).map(each => each.message)
  const found = messages.some(each =>
    typeof reads === 'string' ? each === reads : reads.test(each),
  )
  assert.ok(found, JSON.stringify(messages))
  assert.ok(
    messages.every(each => each.trim() !== ''),
    JSON.stringify(messages),
  )
})

// Offsets count UTF-16 code units, as JavaScript strings and source maps do, so a refusal after an
// emoji is still at its own place.
test('anOffsetCountsUtf16Units', () => {
  const code = 'var s="\u{1F600}\u00e9";var e=@d class{};'
  const [one] = check(code)
  assert.equal(code.slice(one?.offset ?? -1, (one?.offset ?? 0) + 2), '@d')
})

// The walk keeps its own stack, so a chain as long as minified code can make, and a statement list
// longer than spreading into a call allows, both pass rather than overflow.
test('deepAndLongCodePassesWithoutOverflowing', () => {
  const deep = `var a=${Array.from({ length: 20_000 }, (_, at) => `a${at}`).join('+')};`
  assert.deepEqual(check(deep), [])
  const long = Array.from({ length: 200_000 }, () => 'a;').join('')
  assert.deepEqual(check(long), [])
})

// A place in module.js maps back through the source map to the file and place the mapping at or
// before it names, and to module.js itself where no mapping names a source.
test('aPlaceMapsBackThroughTheSourceMap', () => {
  // Line 0: column 0 from source 0 at line 3 column 4, column 10 from source 1 at line 0 column 2,
  // column 15 with no source. Line 1: column 4 from source 1 at line 5 column 0, all from 0.
  const map: SourceMap = {
    sources: ['/m/src/a.ts', '/m/node_modules/dep/index.js'],
    mappings: 'AAGI,UCHF,K;IAKF',
  }
  const code = `${'x'.repeat(30)}\n${'y'.repeat(30)}`
  assert.deepEqual(whereIs(code, map, 3), { file: '/m/src/a.ts', line: 4, column: 5 })
  assert.deepEqual(whereIs(code, map, 12), {
    file: '/m/node_modules/dep/index.js',
    line: 1,
    column: 3,
  })
  assert.deepEqual(whereIs(code, map, 25), { file: 'module.js', line: 1, column: 26 })
  assert.deepEqual(whereIs(code, map, 31 + 6), {
    file: '/m/node_modules/dep/index.js',
    line: 6,
    column: 1,
  })
  assert.deepEqual(whereIs(code, null, 31 + 2), { file: 'module.js', line: 2, column: 3 })
  assert.throws(() => whereIs(code, { sources: [], mappings: 'A!' }, 1), /has "!" in a mapping/)
})

// A refusal becomes a finding at the place it maps to, with the package whose file it is.
test('aRefusalBecomesAFindingWithItsPackage', () => {
  const [refusal] = check('var e=@d class{};')
  assert.ok(refusal !== undefined)
  const place = { file: 'node_modules/syn-dep/index.js', line: 2, column: 25 }
  assert.deepEqual(syntaxFinding(refusal, place, { name: 'syn-dep', version: '1.0.0' }), {
    code: 'BF-SYN-001',
    file: 'node_modules/syn-dep/index.js',
    line: 2,
    column: 25,
    message: "macOS 26.0 can't run decorators in module.js.",
    node: 'Decorator',
    form: 'decorators',
    package: 'syn-dep',
    version: '1.0.0',
  })
})
