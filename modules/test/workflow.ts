// Reads a GitHub workflow as text for the workflow tests. The workflows are plain block YAML, with
// jobs two spaces in, their keys four and their steps six, so a few line readers are all the tests
// need: each job's text, a job's own keys, the lines under a key and each step's fields. Anything
// a test asks for that isn't there fails the test with what was missing.
import assert from 'node:assert/strict'

// The workflow's text above jobs:, such as its triggers and a workflow-level env, which every job
// gets.
export function workflowHead(text: string): string {
  const lines = text.split('\n')
  const jobs = lines.indexOf('jobs:')
  assert.ok(jobs >= 0, 'no jobs: line')
  return lines.slice(0, jobs).join('\n')
}

// Each job's text under jobs:, from its key to the next job's.
export function readJobs(text: string): Map<string, string> {
  const lines = text.split('\n')
  const jobs = new Map<string, string[]>()
  let current: string[] | undefined
  for (const line of lines.slice(lines.indexOf('jobs:') + 1)) {
    const key = /^ {2}([\w-]+):$/.exec(line)?.[1]
    if (key !== undefined) jobs.set(key, (current = []))
    else current?.push(line)
  }
  return new Map([...jobs].map(([key, body]) => [key, body.join('\n')]))
}

export function job(text: string, name: string): string {
  const body = readJobs(text).get(name)
  assert.ok(body !== undefined, `no ${name} job`)
  return body
}

// A job's own keys and what's on their line, such as needs or if, with comments left out.
export function jobKeys(body: string): Map<string, string> {
  const keys = new Map<string, string>()
  for (const line of body.split('\n')) {
    const pair = /^ {4}([\w-]+):(?: (.*))?$/.exec(line)
    if (pair?.[1] !== undefined) keys.set(pair[1], pair[2] ?? '')
  }
  return keys
}

// The lines nested under a key at the given indent, less blank lines and comments, with the
// indent and two more spaces taken off, so the key's own children start their lines.
export function under(text: string | readonly string[], key: string, indent: number): string[] {
  const lines = typeof text === 'string' ? text.split('\n') : text
  const pad = ' '.repeat(indent)
  const start = lines.indexOf(`${pad}${key}:`)
  assert.ok(start >= 0, `no ${key}: block`)
  const nested: string[] = []
  for (const line of lines.slice(start + 1)) {
    if (line.trim() === '' || line.trim().startsWith('#')) continue
    if (!line.startsWith(`${pad}  `)) break
    nested.push(line.slice(indent + 2))
  }
  return nested
}

export interface Step {
  name: string
  uses?: string
  if?: string
  with: string[]
  env: string[]
  // The shell the step runs, from run: on one line or a run: | block.
  run?: string
}

export function steps(body: string): Step[] {
  const lines = body.split('\n')
  const starts = lines.flatMap((line, index) => (line.startsWith('      - ') ? [index] : []))
  return starts.map((start, index) => {
    const own = lines.slice(start, starts[index + 1] ?? lines.length)
    const value = (key: string) =>
      own.map(line => new RegExp(`^ {6}(?:- | {2})${key}: (.*)$`).exec(line)?.[1]).find(Boolean)
    const nested = (key: string) => {
      const at = own.findIndex(line => new RegExp(`^ {6}(?:- | {2})${key}:`).test(line))
      if (at < 0) return []
      const under: string[] = []
      for (const line of own.slice(at + 1)) {
        if (line.trim() !== '' && !line.startsWith('          ')) break
        under.push(line.slice(10))
      }
      return under
    }
    const run = value('run')
    return {
      name: value('name') ?? '',
      uses: value('uses'),
      if: value('if'),
      with: nested('with').filter(line => line.trim() !== ''),
      env: nested('env').filter(line => line.trim() !== ''),
      run: run === '|' ? nested('run').join('\n').trimEnd() : run,
    }
  })
}

export function step(body: string, name: string): Step {
  const found = steps(body).filter(each => each.name === name)
  assert.equal(found.length, 1, `expected one step named ${name}`)
  return found[0] as Step
}

// Whether a job's text, or a workflow's head, can read a secret. It reads one through an
// expression, such as ${{ secrets.X }}, ${{ secrets['X'] }} or ${{ toJSON(secrets) }}, or passes
// them all on with secrets: inherit. GitHub expands an expression even in a shell comment inside
// run, so every expression counts wherever it sits, and its context names ignore case, so
// SECRETS.X counts too. Outside an expression, comments and names don't count, so a comment or a
// job called "(no secrets)" can use the word, but any other line that has it counts, which errs on
// the safe side.
export function namesSecrets(body: string): boolean {
  const expressions = body.match(/\$\{\{.*?\}\}/gs) ?? []
  const lines = body
    .split('\n')
    .map(line => line.trim())
    .filter(line => !line.startsWith('#') && !/^(?:- )?name: /.test(line))
  return [...expressions, ...lines].some(text => /\bsecrets\b/i.test(text))
}
