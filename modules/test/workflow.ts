// Reads a GitHub workflow as text for the workflow tests. The workflows are plain block YAML, with
// jobs two spaces in, their keys four and their steps six, so a few line readers are all the tests
// need: each job's text, a job's own keys, the lines under a key and each step's fields. Anything
// a test asks for that isn't there fails the test with what was missing. Both workflow tests also
// hold every ZIP the workflows unpack to the same checks, which live here (checkedUnpacks), and
// run a step's script the way GitHub does (runStep).
import assert from 'node:assert/strict'
import type { SpawnSyncReturns } from 'node:child_process'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

// Runs a step's script as GitHub runs a step with no shell of its own: saved to a file and run
// with bash -e. bash -c isn't the same, as a -c shell whose stdin is a socket, which Node's pipes
// are, takes itself for one sshd started and reads ~/.bashrc first. With no HOME that's the
// user's own, and a macOS runner's calls brew, which fails without HOME, and puts more folders
// ahead of the test's on the PATH.
export function runStep(
  script: string,
  options: { cwd: string; env: Record<string, string> },
): SpawnSyncReturns<string> {
  const folder = mkdtempSync(join(tmpdir(), 'bifrost-step-'))
  try {
    const file = join(folder, 'step.sh')
    writeFileSync(file, script)
    return spawnSync('bash', ['-e', file], { ...options, encoding: 'utf8' })
  } finally {
    rmSync(folder, { recursive: true, force: true })
  }
}

// The workflow's text above jobs:, such as its triggers and a workflow-level env, which every job
// gets.
export function workflowHead(text: string): string {
  const lines = text.split('\n')
  const jobs = lines.indexOf('jobs:')
  assert.ok(jobs >= 0, 'no jobs: line')
  return lines.slice(0, jobs).join('\n')
}

// The text with each step that's a YAML alias, such as "- *node", written out as the step marked
// "- &node", as GitHub reads it, so a job's text always has its steps in full.
function withAliases(text: string): string {
  const marked = new Map<string, string>()
  const items = text.split(/^(?= {6}- |.{0,5}\S)/m).map(item => {
    const id = /^ {6}- &([\w-]+)\n {8}/.exec(item)?.[1]
    if (id === undefined) return item
    const plain = item.replace(/- &[\w-]+\n {8}/, '- ')
    marked.set(id, plain.replace(/\n(?:\s*\n| *#.*\n)*$/, '\n'))
    return plain
  })
  return items
    .map(item =>
      item.replace(/^ {6}- \*([\w-]+)\n/, (_, id: string) => {
        const found = marked.get(id)
        assert.ok(found !== undefined, `no step is marked &${id}`)
        return found
      }),
    )
    .join('')
}

// Each job's text under jobs:, from its key to the next job's.
export function readJobs(text: string): Map<string, string> {
  const lines = withAliases(text).split('\n')
  const jobs = new Map<string, string[]>()
  let current: string[] | undefined
  for (const line of lines.slice(lines.indexOf('jobs:') + 1)) {
    const key = /^ {2}([\w-]+):$/.exec(line)?.[1]
    if (key !== undefined) {
      current = []
      jobs.set(key, current)
    } else {
      current?.push(line)
    }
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
  id?: string
  uses?: string
  if?: string
  // The step's own time limit and shell, when it sets them.
  timeoutMinutes?: string
  shell?: string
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
      id: value('id'),
      uses: value('uses'),
      if: value('if'),
      timeoutMinutes: value('timeout-minutes'),
      shell: value('shell'),
      with: nested('with').filter(line => line.trim() !== ''),
      env: nested('env').filter(line => line.trim() !== ''),
      run: run === '|' ? nested('run').join('\n').trimEnd() : run,
    }
  })
}

// A step by its id, which stays the same when the name people see is reworded.
export function step(body: string, id: string): Step {
  const found = steps(body).filter(each => each.id === id)
  assert.equal(found.length, 1, `expected one step with the id ${id}`)
  return found[0] as Step
}

// Whether a job's text, or a workflow's head, can read a secret. It reads one through an
// expression, such as ${{ secrets.X }}, ${{ secrets['X'] }} or ${{ toJSON(secrets) }}, or passes
// them all on with secrets: inherit. GitHub expands an expression even in a shell comment inside
// run, so every expression counts wherever it sits, and its context names ignore case, so
// SECRETS.X counts too. Outside an expression, comments and names don't count, so either can use
// the word, but any other line that has it counts, which errs on the safe side.
export function namesSecrets(body: string): boolean {
  const expressions = body.match(/\$\{\{.*?\}\}/gs) ?? []
  const lines = body
    .split('\n')
    .map(line => line.trim())
    .filter(line => !line.startsWith('#') && !/^(?:- )?name: /.test(line))
  return [...expressions, ...lines].some(text => /\bsecrets\b/i.test(text))
}

const escaped = (text: string) => text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
// A ZIP, a folder or a top folder as a step names it: in double quotes, or one plain word.
const argument = '("[^"]+"|[^\\s"|&;<>()$`\\\\]+)'
// A set that turns off stopping at a failure: +e on its own or among other options, such as +eu,
// +ex or -u +e, or +o errexit, and a shopt that names errexit, which can do the same.
const keepsGoing = [
  /\bset\b[^\n;&|]*\s(?:\+[a-zA-Z]*e|\+o\s+errexit\b)/,
  /\bshopt\b[^\n;&|]*\berrexit\b/,
]

// The ZIPs one step's shell unpacks, each "<zip> into <folder>", and why any of them isn't
// checked. ditto unpacks a ZIP only after check-zip.sh has checked that same ZIP earlier in the
// step (M3), and check-unpack.sh checks the folder for the same top folder on the very next line,
// so nothing else can use it first. Each check is a whole line that ends with the top folder, so
// nothing such as "|| true" can let it pass on a failure, and the step runs in the default shell
// or bash, which stop at the first failure, and never turns that off. shell is the one the step
// runs in, its own or a defaults: block's (checkedUnpacks).
export function unpacksIn(
  run: string,
  shell: string | undefined,
): { unpacks: string[]; problems: string[] } {
  const lines = run.split('\n').map(line => line.trim())
  const unpacks: string[] = []
  const problems: string[] = []
  lines.forEach((line, at) => {
    // Any ditto that unpacks, -xk and the like included.
    if (!/\bditto\b.*\s-[a-zA-Z]*x/.test(line)) return
    const parts = new RegExp(`^ditto -x -k ${argument} ${argument}$`).exec(line)
    if (parts === null) {
      problems.push(`an unpack that isn't "ditto -x -k <zip> <folder>": ${line}`)
      return
    }
    const [zip = '', folder = ''] = parts.slice(1)
    unpacks.push(`${zip} into ${folder}`)
    const zipCheck = new RegExp(`^scripts/release/check-zip\\.sh ${escaped(zip)} ${argument}$`)
    const top = lines
      .slice(0, at)
      .map(earlier => zipCheck.exec(earlier)?.[1])
      .find(found => found !== undefined)
    if (top === undefined) {
      problems.push(`${zip} is unpacked before check-zip.sh checks it`)
      return
    }
    const unpackCheck = `scripts/release/check-unpack.sh ${folder} ${top}`
    if (lines[at + 1] !== unpackCheck) {
      problems.push(`${folder} isn't checked with "${unpackCheck}" right after the unpack`)
    }
  })
  if (unpacks.length > 0 && shell !== undefined && shell !== 'bash') {
    problems.push(`the step runs in ${shell}, which may not stop at a failure`)
  }
  if (unpacks.length > 0 && keepsGoing.some(pattern => pattern.test(run))) {
    problems.push('the step turns off stopping at a failure')
  }
  return { unpacks, problems }
}

// The shell a defaults: block gives every step under it, from the lines of a workflow's head
// (indent 0) or of a job (indent 4), or undefined when there's none. A block that isn't plain
// block YAML, such as defaults: { run: { shell: sh } }, gives its own text, which is never "bash",
// so it counts as a shell that may not stop.
function defaultShell(text: string, indent: number): string | undefined {
  const pad = ' '.repeat(indent)
  const lines = text.split('\n').map(line => line.trimEnd())
  const head = lines.find(line => line.startsWith(`${pad}defaults:`))
  if (head === undefined) return undefined
  if (head !== `${pad}defaults:`) return head.trim()
  for (const line of under(lines, 'defaults', indent)) {
    const shell = /^\s*shell:\s*(.*)$/.exec(line)?.[1]
    if (shell !== undefined) return shell.trim()
    if (/\bshell\b/.test(line)) return line.trim()
  }
  return undefined
}

// Every unpack in a workflow, as the name of the job that does it, and why any of them doesn't
// count as checked (unpacksIn). A step with no shell of its own runs in its job's defaults:, then
// the workflow's, as GitHub runs it. A job that unpacks can't let itself or any of its steps carry
// on after a failure with continue-on-error, so its later checks can't be skipped past either.
export function checkedUnpacks(text: string): { unpacked: string[]; problems: string[] } {
  const workflowShell = defaultShell(workflowHead(text), 0)
  const unpacked: string[] = []
  const problems: string[] = []
  for (const [name, body] of readJobs(text)) {
    const jobShell = defaultShell(body, 4) ?? workflowShell
    const before = unpacked.length
    for (const each of steps(body)) {
      const found = unpacksIn(each.run ?? '', each.shell ?? jobShell)
      problems.push(...found.problems.map(problem => `${name} ${each.name}: ${problem}`))
      unpacked.push(...found.unpacks.map(() => name))
    }
    if (unpacked.length === before) continue
    for (const line of body.split('\n')) {
      const value = /^\s*(?:- )?continue-on-error:(.*)$/.exec(line)?.[1]?.trim()
      if (value !== undefined && value !== 'false') {
        problems.push(`${name}: continue-on-error: ${value} lets it carry on after a failure`)
      }
    }
  }
  return { unpacked, problems }
}
