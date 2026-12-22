// The bifrost-module commands, once: what each is called, what it takes and what it does. The
// parser, the usage and the help all read this table, so a flag can't be taken without being
// listed or listed without being taken, and a command is only in the help once it's here. It loads
// nothing, so asking for help loads neither the compiler nor the bundler nor Vitest.

export interface CommandOption {
  readonly name: `--${string}`
  // What its value is, for one that takes one.
  readonly value?: string
  readonly says: string
  // How it reads in the usage when it isn't simply optional: needed, or one of several. The options
  // of a group are written together, and the command takes exactly one of them.
  readonly needed?: true
  readonly group?: string
}

export interface CommandInfo {
  readonly name: Command['name']
  // What it takes besides its options, needed unless it's in square brackets.
  readonly argument?: string
  readonly says: string
  readonly options: readonly CommandOption[]
  readonly more?: string
}

const json: CommandOption = { name: '--json', says: 'Prints the result as JSON.' }
const allowUnchecked: CommandOption = {
  name: '--allow-unchecked',
  says: "Builds even when the type check can't look at some files.",
}

export const commands: readonly CommandInfo[] = [
  {
    name: 'build',
    says: 'Checks the module and builds dist, the folder Bifrost loads.',
    options: [allowUnchecked, json],
  },
  {
    name: 'dev',
    says: 'Builds the module, then again each time you save, until you press Ctrl-C.',
    options: [allowUnchecked, { ...json, says: 'Prints a line of JSON for each build.' }],
  },
  {
    name: 'test',
    argument: "[<Vitest's options>]",
    says: "Runs the module's tests with Vitest.",
    options: [],
    more: "Anything after test goes to Vitest, such as a file's name, -t <name> or --watch.",
  },
  {
    name: 'analyze',
    says: "Shows how big module.js is and what's in it. Writes nothing.",
    options: [json],
  },
  {
    name: 'fix',
    says: 'Raises the revision of a capability the module requires.',
    options: [
      {
        name: '--require',
        value: '<capability>@<revision>',
        says: 'The capability and the revision, such as slack@1.',
        needed: true,
      },
      { name: '--dry-run', says: 'Shows the change without making it.', group: 'how' },
      { name: '--apply', says: 'Makes the change in bifrost-module.json.', group: 'how' },
      {
        name: '--plan',
        value: '<planId>',
        says: "Applies only the change with this id, from a dry run's JSON.",
      },
      json,
    ],
  },
  {
    name: 'inspect',
    argument: '[<name>]',
    says: 'Looks up a call, a hook, a block or anything else the SDK has.',
    options: [
      { name: '--full', says: 'Shows everything about the one you named.' },
      { name: '--all', says: 'Shows every match for find, not only the first five.' },
      { name: '--check', says: "Checks the module's code too, for project." },
      json,
    ],
    more: [
      'Without a name it says what the SDK has. Instead of a name it also takes:',
      columns([
        ['find <words>', 'Searches by name or by what you want to do. So does search.'],
        ['list [<kind>]', 'Lists every entry of a kind, such as hook.'],
        ['guide [<name>]', 'Lists the guides, or prints one.'],
        ['recipe [<name> [<file>]]', 'Shows the recipes, one recipe or one of its files.'],
        ['project', 'Says what this module asks for and needs, and with --check what to fix.'],
      ]),
      "It works in any folder, and in a module's it also says what the module is missing.",
    ].join('\n\n'),
  },
  {
    name: 'release',
    argument: '<tag>',
    says: 'Builds the module and adds its files to a GitHub release.',
    options: [allowUnchecked],
  },
]

const written = ({ name, value }: CommandOption) =>
  value === undefined ? name : `${name} ${value}`

// One line that says how to run the command, or which commands there are when none's given.
export function usageFor(command?: CommandInfo): string {
  if (command === undefined) {
    const names = commands.map(each => each.name)
    const listed = `${names.slice(0, -1).join(', ')} or ${names.at(-1)}`
    return (
      `Usage: bifrost-module <command>, which is ${listed}. ` +
      'Run bifrost-module help for what each one does.'
    )
  }
  const { name, argument, options } = command
  const groups = Map.groupBy(options, option => option.group ?? option.name)
  const parts = [...groups.values()].map(group => {
    const text = group.map(written).join('|')
    return group.some(each => each.needed || each.group !== undefined) ? text : `[${text}]`
  })
  return ['Usage: bifrost-module', name, argument, ...parts].filter(Boolean).join(' ')
}

// Two columns, the first as wide as its longest entry.
function columns(rows: readonly (readonly [string, string])[]): string {
  const width = Math.max(...rows.map(([left]) => left.length))
  return rows.map(([left, right]) => `  ${left.padEnd(width)}   ${right}`).join('\n')
}

// The help for one command, or the list of them all when none's given.
export function helpFor(command?: CommandInfo): string {
  if (command === undefined) {
    return [
      'Usage: bifrost-module <command>',
      "Run it in a module's folder.",
      columns(commands.map(each => [each.name, each.says])),
      "Run bifrost-module help <command> for a command's options.",
    ].join('\n\n')
  }
  const { says, options, more } = command
  const listed =
    options.length === 0 ? [] : [columns(options.map(each => [written(each), each.says]))]
  return [usageFor(command), says, ...listed, ...(more === undefined ? [] : [more])].join('\n\n')
}

// What inspect was asked for.
export type Inspect =
  | { readonly form: 'overview' }
  | { readonly form: 'entry'; readonly name: string; readonly full: boolean }
  | { readonly form: 'find'; readonly words: readonly string[]; readonly all: boolean }
  | { readonly form: 'list'; readonly kind: string | undefined }
  | { readonly form: 'guide'; readonly guide: string | undefined }
  | {
      readonly form: 'recipe'
      readonly recipe: string | undefined
      readonly file: string | undefined
    }
  | { readonly form: 'project'; readonly check: boolean }

export type Command =
  | {
      readonly name: 'build' | 'release' | 'dev'
      readonly tag: string
      readonly json: boolean
      readonly allowUnchecked: boolean
    }
  | { readonly name: 'test'; readonly json: false; readonly args: readonly string[] }
  | { readonly name: 'analyze'; readonly json: boolean }
  | { readonly name: 'inspect'; readonly json: boolean; readonly asked: Inspect }
  | {
      readonly name: 'fix'
      readonly json: boolean
      readonly capability: string
      readonly revision: number
      readonly apply: boolean
      readonly plan: string | undefined
    }

// The command the args name, or undefined when they don't start with one.
export const commandNamed = (name: string | undefined): CommandInfo | undefined =>
  commands.find(each => each.name === name)

// What the args ask the help for: every command, one of them, or undefined when they don't ask, or
// ask about a command there isn't. test hands --help to Vitest, whose options its own help lists.
export function helpAsked(args: readonly string[]): { readonly command?: CommandInfo } | undefined {
  const [first, second] = args
  const asks = (arg: string | undefined) => arg === '--help' || arg === '-h'
  if (args.length === 1 && (first === 'help' || asks(first))) return {}
  if (args.length !== 2) return undefined
  const command = first === 'help' ? commandNamed(second) : asks(second) && commandNamed(first)
  return command && (first === 'help' || command.name !== 'test') ? { command } : undefined
}

// The command the args ask for, or undefined for a usage it doesn't take: only the options its
// entry in the table lists, each once at most, a value for each that takes one, and its argument
// when it has one.
export function parse(args: readonly string[]): Command | undefined {
  const command = commandNamed(args[0])
  if (command === undefined) return undefined
  const rest = args.slice(1)
  if (command.name === 'test') return parseTest(rest)
  const flags = new Map<string, string>()
  const given: string[] = []
  for (let index = 0; index < rest.length; index += 1) {
    const arg = rest[index] ?? ''
    if (!arg.startsWith('--')) {
      given.push(arg)
      continue
    }
    const option = command.options.find(each => each.name === arg)
    if (option === undefined || flags.has(arg)) return undefined
    if (option.value !== undefined) index += 1
    const value = option.value === undefined ? '' : rest[index]
    if (value === undefined) return undefined
    flags.set(arg, value)
  }
  if (command.name === 'inspect') return inspectOf(given, flags)
  if (given.length !== (command.argument === undefined ? 0 : 1)) return undefined
  const { name } = command
  if (name === 'fix') return fixOf(flags)
  if (name === 'analyze') return { name, json: flags.has('--json') }
  return {
    name,
    tag: given[0] ?? '',
    json: flags.has('--json'),
    allowUnchecked: flags.has('--allow-unchecked'),
  }
}

// test with whatever Vitest takes after it, apart from the options that would swap the SDK's
// config or the module's folder for another, and --json, which the command keeps for its own JSON.
// Vitest's parser reads each of those by its long name and by its one-letter alias with one dash or
// two (-r and --r for --root, -c and --c for --config, -p and --p for --project), with no- in
// front, a value after = or a field after a dot, and a one-letter alias in a cluster (-wr), so
// every one of those is refused, and so is any shorter start of a long name (--roo), in case a
// later parser takes unique prefixes. What comes after a -- is Vitest's alone.
const keptFromVitest = ['config', 'configLoader', 'config-loader', 'root', 'dir', 'project', 'json']

function parseTest(args: readonly string[]): Command | undefined {
  const end = args.indexOf('--')
  const options = end === -1 ? args : args.slice(0, end)
  const swaps = (arg: string) => {
    if (!arg.startsWith('--')) return /^-[A-Za-z]*[crp]/.test(arg)
    const name = arg.slice(2).replace(/^no-/, '').split(/[=.]/)[0] ?? ''
    return name !== '' && keptFromVitest.some(each => each.startsWith(name))
  }
  return options.some(swaps) ? undefined : { name: 'test', json: false, args }
}

// inspect takes a name, or project, or find, list, guide or recipe with what goes after it, or
// nothing. search is find, as are words with none of those in front, since that's what people type.
// --full only goes with a name, --all only with a search and --check only with project.
function inspectOf(
  given: readonly string[],
  flags: ReadonlyMap<string, string>,
): Command | undefined {
  const [first, ...rest] = given.map(each => each.trim()).filter(each => each !== '')
  const full = flags.has('--full')
  const all = flags.has('--all')
  const check = flags.has('--check')
  const asked = ((): Inspect | undefined => {
    if (first === 'find' || first === 'search')
      return rest.length > 0 ? { form: 'find', words: rest, all } : undefined
    if (first === 'list') return rest.length < 2 ? { form: 'list', kind: rest[0] } : undefined
    if (first === 'guide') return rest.length < 2 ? { form: 'guide', guide: rest[0] } : undefined
    if (first === 'recipe') {
      return rest.length < 3 ? { form: 'recipe', recipe: rest[0], file: rest[1] } : undefined
    }
    if (first === 'project' && rest.length === 0) return { form: 'project', check }
    if (first === undefined) return { form: 'overview' }
    if (rest.length > 0) return { form: 'find', words: [first, ...rest], all }
    return { form: 'entry', name: first, full }
  })()
  if (asked === undefined) return undefined
  if ((full && asked.form !== 'entry') || (all && asked.form !== 'find')) return undefined
  if (check && asked.form !== 'project') return undefined
  return { name: 'inspect', json: flags.has('--json'), asked }
}

// fix needs --require as <capability>@<revision> and one of --dry-run or --apply, and takes --plan
// only with --apply and only as a plan's id.
function fixOf(flags: ReadonlyMap<string, string>): Command | undefined {
  const required = /^([^@]+)@([0-9]+)$/.exec(flags.get('--require') ?? '')
  const plan = flags.get('--plan')
  const apply = flags.has('--apply')
  if (required === null || apply === flags.has('--dry-run')) return undefined
  if (plan !== undefined && (!apply || !/^[0-9a-f]{64}$/.test(plan))) return undefined
  const [, capability = '', revision = ''] = required
  return {
    name: 'fix',
    json: flags.has('--json'),
    capability,
    revision: Number(revision),
    apply,
    plan,
  }
}
