// scripts/module-host-check/old-clients.sh, which check.sh's old-clients step runs, and CI with
// it. It runs HeimdallTests' real-host suites with swift test outside the test sandbox, and passes
// only when every suite it lists says it passed, so a filter that misses one, or a suite that's
// skipped, fails the step rather than passing with nothing checked, and it says which suites
// failed and which didn't run. Its filter and its list have to name every suite that needs the
// real host, apart from the ones that only run when they're asked for, which the first test holds
// to the Swift. The others run the script itself in a folder
// of its own laid out like the repo, with a swift on the PATH that prints what the test gives it,
// so nothing is built and no host starts.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  chmodSync,
  copyFileSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'

import { afterAll, test } from 'vitest'

const repo = join(import.meta.dirname, '..', '..')
const scriptPath = 'scripts/module-host-check/old-clients.sh'
const script = readFileSync(join(repo, scriptPath), 'utf8')
const scratch = mkdtempSync(join(tmpdir(), 'bifrost-old-clients-'))
afterAll(() => rmSync(scratch, { recursive: true, force: true }))

// The filter the script hands swift test, and the suites it lists, by the names swift test
// prints.
const filter = /--filter '([^']+)'/.exec(script)?.[1] ?? ''
const listed = [...(/for suite in ([^;]+); do/.exec(script)?.[1] ?? '').matchAll(/"([^"]+)"/g)].map(
  match => match[1] ?? '',
)

// A Swift Testing suite as one file declares it: the name swift test prints, which is its display
// name, the type it's on, the line its @Suite is on, and whether it needs the real host.
interface SwiftSuite {
  file: string
  line: number
  name: string | undefined
  type: string
  realHost: boolean
}

// What marks a suite as needing the real host: its gate, on the suite or on any of its tests, or
// a call for the host.
const realHostUse = /RealModuleHost\.(?:path|require)\b/

// Where the parenthesis at open closes, skipping string literals, raw ones included, so a
// parenthesis in a suite's skip reason doesn't count.
function closing(text: string, open: number): number {
  let depth = 0
  for (let at = open; at < text.length; at += 1) {
    const char = text[at]
    if (char === '"' || (char === '#' && /^#+"/.test(text.slice(at)))) {
      const hashes = /^#*/.exec(text.slice(at))?.[0] ?? ''
      const quote = at + hashes.length
      if (hashes === '') {
        const literal = /^"(?:[^"\\\n]|\\.)*"/.exec(text.slice(quote))?.[0]
        if (literal === undefined) return -1
        at = quote + literal.length - 1
      } else {
        const close = text.indexOf(`"${hashes}`, quote + 1)
        if (close < 0) return -1
        at = close + hashes.length
      }
    } else if (char === '(') {
      depth += 1
    } else if (char === ')') {
      depth -= 1
      if (depth === 0) return at
    }
  }
  return -1
}

// The type after an @Suite: any space, attributes such as @MainActor and modifiers, then the
// keyword and the type's name.
const modifiers = 'final|public|package|internal|fileprivate|private|nonisolated'
const typeAfter = new RegExp(
  `^(?:\\s+|@\\w+(?:\\([^()]*\\))?|(?:${modifiers})\\b)*` +
    '(?:struct|class|enum|actor|extension)\\s+(\\w+)',
)

// Every @Suite in one Swift file. A suite runs from its @Suite to the next one or the end of the
// file, so anything that marks it as real-host counts wherever it is in there: on the suite, on a
// test or in a test's body, whether the type is a struct, a class or anything else, and with any
// attributes or modifiers between. Throws when what follows an @Suite isn't a type it can read, or
// when the file uses the real host before its first suite, so a form this doesn't know fails here
// rather than letting a real-host suite slip out of the script's list.
function suitesIn(file: string, text: string): SwiftSuite[] {
  const lineOf = (at: number) => text.slice(0, at).split('\n').length
  const starts = [...text.matchAll(/@Suite\b/g)]
    .map(match => match.index ?? 0)
    .filter(at => !text.slice(text.lastIndexOf('\n', at) + 1, at).includes('//'))
  const firstUse = realHostUse.exec(text)?.index
  if (firstUse !== undefined && (starts[0] === undefined || firstUse < starts[0])) {
    throw new Error(`${file}:${lineOf(firstUse)} uses the real host outside any suite`)
  }
  return starts.map((start, place) => {
    let at = start + '@Suite'.length
    let args = ''
    if (text[at] === '(') {
      const end = closing(text, at)
      if (end < 0) throw new Error(`${file}:${lineOf(start)}: can't read this @Suite's arguments`)
      args = text.slice(at + 1, end)
      at = end + 1
    }
    const declaration = typeAfter.exec(text.slice(at))
    if (declaration?.[1] === undefined) {
      throw new Error(`${file}:${lineOf(start)}: can't read the type this @Suite is on`)
    }
    const span = text.slice(start, starts[place + 1] ?? text.length)
    return {
      file,
      line: lineOf(start),
      name: /^\s*"((?:[^"\\]|\\.)*)"/.exec(args)?.[1],
      type: declaration[1],
      realHost: realHostUse.test(span),
    }
  })
}

// Every suite in HeimdallTests' Swift files.
function heimdallSuites(): SwiftSuite[] {
  const folder = join(repo, 'Packages', 'Bifrost', 'Tests', 'HeimdallTests')
  return readdirSync(folder, { recursive: true, encoding: 'utf8' })
    .filter(path => path.endsWith('.swift'))
    .flatMap(path => suitesIn(path, readFileSync(join(folder, path), 'utf8')))
}

// The real-host suites that only run when they're asked for, each behind a gate of its own, so the
// script leaves them out: it would report each as not run. A new one still needs its name here.
const onDemand = ['Build timing']

test('theScriptRunsEveryRealHostSuite', () => {
  const realHost = heimdallSuites().filter(suite => suite.realHost)
  // The script greps for the name swift test prints in quotes, which only a display name gets.
  for (const suite of realHost) {
    assert.ok(suite.name !== undefined, `${suite.file}:${suite.line} needs a display name`)
  }
  const names = realHost.map(suite => suite.name ?? '')
  for (const name of onDemand) assert.ok(names.includes(name), `${name} is no longer a suite`)
  assert.deepEqual(names.filter(name => !onDemand.includes(name)).sort(), [...listed].sort())
  assert.deepEqual(listed, [
    'Old clients in the real host',
    'Module runtime in the real host',
    'Same bundle in the real host',
    'Runtime contract in the real host',
  ])
  // swift test matches the filter against each test's id, which starts with the target and type.
  const picks = new RegExp(filter)
  for (const suite of realHost) {
    const id = `HeimdallTests.${suite.type}/test()`
    if (onDemand.includes(suite.name ?? '')) assert.doesNotMatch(id, picks)
    else assert.match(id, picks)
  }
})

// The reading finds a real-host suite however it's written, and fails on a form it can't read
// rather than passing it by.
test('aRealHostSuiteIsFoundHoweverItsWritten', () => {
  const gate = '.enabled(if: RealModuleHost.path != nil, "Needs a host (old-clients.sh)")'
  const found = (text: string) =>
    suitesIn('Example.swift', text).map(({ name, type, realHost }) => ({ name, type, realHost }))
  // A class with another attribute and modifiers between, gated on the suite.
  assert.deepEqual(found(`@Suite("One", ${gate})\n@MainActor\nfinal class One {}`), [
    { name: 'One', type: 'One', realHost: true },
  ])
  // A struct gated on one of its tests, with the attribute on the same line.
  assert.deepEqual(
    found(`@MainActor @Suite("Two") struct Two {\n  @Test(${gate}) func a() {}\n}`),
    [{ name: 'Two', type: 'Two', realHost: true }],
  )
  // One with no gate that asks for the host in a test, beside a sandboxed one before it.
  const both =
    '@Suite("Sandboxed")\nstruct A {}\n@Suite("Host") enum B {\n' +
    '  @Test func b() throws { _ = try RealModuleHost.require() }\n}'
  assert.deepEqual(found(both), [
    { name: 'Sandboxed', type: 'A', realHost: false },
    { name: 'Host', type: 'B', realHost: true },
  ])
  // A suite with no display name, and an @Suite in a comment, which isn't one.
  assert.deepEqual(found('// @Suite("Not one")\n@Suite struct Three {}'), [
    { name: undefined, type: 'Three', realHost: false },
  ])
  assert.throws(() => found('@Suite("Odd") let odd = 1'), {
    message: "Example.swift:1: can't read the type this @Suite is on",
  })
  assert.throws(() => found(`let host = RealModuleHost.path\n@Suite("Four") struct Four {}`), {
    message: 'Example.swift:1 uses the real host outside any suite',
  })
})

// A folder laid out as the script expects the repo, with the script, the release scripts' lib.sh
// it reads, a host to name and a swift that prints output and ends with exit, and what the
// script printed, its exit and the args swift got once it's run there.
function runScript(output: string, exit = 0) {
  const root = mkdtempSync(join(scratch, 'repo-'))
  const write = (path: string, text: string, mode = 0o644) => {
    mkdirSync(dirname(join(root, path)), { recursive: true })
    writeFileSync(join(root, path), text)
    chmodSync(join(root, path), mode)
  }
  write('Bifrost.xcodeproj/project.pbxproj', '')
  for (const path of [scriptPath, 'scripts/release/lib.sh']) {
    mkdirSync(dirname(join(root, path)), { recursive: true })
    copyFileSync(join(repo, path), join(root, path))
  }
  write('.build/module-host/bifrost-module-host', '#!/bin/sh\nexit 0\n', 0o755)
  write(
    'bin/swift',
    '#!/bin/sh\nprintf \'%s\\n\' "$@" > "$SWIFT_ARGS"\n' +
      'cat "$SWIFT_OUTPUT"\nexit "$SWIFT_EXIT"\n',
    0o755,
  )
  write('output.txt', `${output}\n`)
  const result = spawnSync('/bin/sh', [join(root, scriptPath)], {
    cwd: root,
    encoding: 'utf8',
    env: {
      PATH: `${join(root, 'bin')}:/usr/bin:/bin`,
      SWIFT_ARGS: join(root, 'args.txt'),
      SWIFT_OUTPUT: join(root, 'output.txt'),
      SWIFT_EXIT: String(exit),
    },
  })
  const args = readFileSync(join(root, 'args.txt'), 'utf8').trim().split('\n')
  return { status: result.status, stdout: result.stdout, stderr: result.stderr, args }
}

// What swift test prints for a suite that passed, less the mark it starts with.
const passed = (name: string) => `Suite "${name}" passed after 0.5 seconds.`

test('theStepPassesOnlyWhenEverySuitePassed', () => {
  const all = runScript(listed.map(passed).join('\n'))
  assert.equal(all.status, 0, all.stderr)
  assert.equal(all.stdout.trim().split('\n').at(-1), 'Every real-host suite passed.')
  assert.equal(all.args[all.args.indexOf('--filter') + 1], filter)
  // A suite with known issues, as the old clients' cut routes give, still passed.
  const known = listed.map(name => `${passed(name).slice(0, -1)} with 21 known issues.`)
  assert.equal(runScript(known.join('\n')).status, 0)

  // A suite that didn't run, whether the filter missed it or it was skipped, gets its own line. So
  // does one that ran and failed, and one that started and never finished, as when the process
  // crashed partway, each with swift's exit status after it.
  const exited = (code: number) =>
    `error: A test failed in the real host (swift test exited ${code}).\n`
  for (const name of listed) {
    const others = listed.filter(other => other !== name).map(passed)
    const skipped = `Suite "${name}" skipped: "Needs a built host"`
    for (const lines of [others, [...others, skipped]]) {
      const run = runScript(lines.join('\n'))
      assert.equal(run.status, 1, name)
      assert.equal(run.stderr, `error: Suite ${name} didn't run.\n`, name)
    }
    const started = `Suite "${name}" started.`
    const failedSuite = `Suite "${name}" failed after 0.4 seconds with 2 issues.`
    const ended = [
      [[...others, started, failedSuite], 1],
      [[...others, started], 134],
    ] as const
    for (const [lines, code] of ended) {
      const run = runScript(lines.join('\n'), code)
      assert.equal(run.status, 1, name)
      assert.equal(run.stderr, `error: Suite ${name} failed.\n${exited(code)}`, name)
    }
  }
  // A build that never got to the tests leaves every suite unrun, and each one says so.
  const unbuilt = runScript('error: compile command failed', 1)
  assert.equal(unbuilt.status, 1)
  assert.equal(
    unbuilt.stderr,
    `${listed.map(name => `error: Suite ${name} didn't run.\n`).join('')}${exited(1)}`,
  )
  // A test outside the listed suites, such as the old clients' fixture checks, fails it too.
  const outside = runScript(listed.map(passed).join('\n'), 1)
  assert.equal(outside.status, 1)
  assert.equal(outside.stderr, exited(1))
})
