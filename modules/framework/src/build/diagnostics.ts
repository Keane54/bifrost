// Every BF code there is, once: what it means, whether it stops a build, the sentences the build
// prints it with, what the build prints under it, and what to do about it. The compiler, the input
// rule, the syntax guard and the publisher take their words from here, severity.ts what blocks,
// and `bifrost-module inspect` and the guides' table the rest, so a code can't mean one thing in
// a build and another where someone looks it up. It's data and loads nothing.
//
// A sentence has {names} in it for what it's about, which say() fills in. inspect goes the other
// way: a sentence somebody pastes is matched to the one it was made from.

export interface DiagnosticInfo {
  // What it's about, in a sentence.
  readonly about: string
  // Whether it stops the build: always, unless the build was given --allow-unchecked, or never, as
  // for a warning.
  readonly blocks: 'always' | 'unless-allowed' | 'never'
  readonly says: Readonly<Record<string, string>>
  // The lines a build prints under it, each only when it applies.
  readonly remedies?: Readonly<Record<string, string>>
  // What to do, for someone who's looked it up.
  readonly instead: string
}

const cantRunForm = "macOS 26.0 can't run {form} in module.js."

export const diagnostics = {
  'BF-CAP-001': {
    about:
      'An optional call or block, which an older Bifrost may not have, used without testing for ' +
      'it.',
    blocks: 'always',
    says: {
      unguarded:
        '{operation} requires {title} {introduced}. This module guarantees {title} {minimum}.',
      unnamed:
        'This only builds with {title} {introduced}. This module guarantees {title} {minimum}.',
    },
    remedies: {
      guard: 'Store {call} in a local constant and check it before calling it.',
      nonNull: 'Remove the non-null assertion (!).',
      cast: 'Remove the cast.',
      directive: 'Remove // @{directive}.',
    },
    instead:
      'Put the call in a constant, check the constant before you call it, and have a fallback ' +
      "for when it's missing. A block is checked before you draw it in the same way. If the " +
      'module makes no sense without it, bifrost-module fix raises the minimum instead, which ' +
      'leaves older Bifrosts out.',
  },
  'BF-CAP-002': {
    about: "Something in the manifest's requires that this version of the framework can't meet.",
    blocks: 'always',
    says: {
      unknown: "requires.{capability} isn't a capability.",
      tooNew:
        'requires.{capability} exceeds SDK support ({requested} requested, {supported} supported).',
    },
    instead:
      'Require a revision the framework supports, or update the framework to one that has it. ' +
      'bifrost-module inspect list capability has the names.',
  },
  'BF-CAP-003': {
    about: "A setting the capability checks can't do without, turned off in the tsconfig.",
    blocks: 'always',
    says: { setting: 'Capability checks require {setting}.' },
    remedies: { set: 'Set "{setting}": true in {file}.' },
    instead: "Turn it on, or take your own setting out, as the framework's tsconfig has it on.",
  },
  'BF-CAP-004': {
    about: "A file the type check couldn't look at, so nothing in it has been checked.",
    blocks: 'unless-allowed',
    says: { skipped: 'Capability checks skipped for this file.' },
    remedies: {
      noCheck: 'Remove // @ts-nocheck.',
      checkJs: 'Enable checkJs or add // @ts-check.',
      project: 'This file belongs to {project}. Configure {tsconfig} to check it directly.',
    },
    instead:
      "Have the file checked. --allow-unchecked builds without it, for JavaScript you don't want " +
      'checked, and a call in there can then fail on an older Bifrost with no warning.',
  },
  'BF-CAP-005': {
    about: 'Types for APIs that Bifrost may not have, brought in by a package or a setting.',
    blocks: 'never',
    says: {
      extends: "Use the SDK's module configuration in tsconfig.json.",
      setting: "Remove the {setting} override to use the SDK's module settings.",
      dependency: '{dependency} adds types for APIs Bifrost may not support.',
    },
    remedies: {
      extends: 'Set "extends": "{config}".',
      remove: 'Remove these overrides: {settings}.',
    },
    instead:
      "When it's your tsconfig, extend the framework's and take your own target, lib and " +
      "types out. When it's a package, there's nothing to change, but its types no longer tell " +
      "you what's there. The build refuses what it's sure is missing with BF-CAP-006. It can't " +
      'be sure of something a package with code of its own declares, so try that in Bifrost Dev.',
  },
  'BF-CAP-006': {
    about: "A use of an API the module runtime hasn't got, even if a declaration says it's there.",
    blocks: 'always',
    says: {
      never: "Bifrost modules can't use {api}.",
      later: '{api} requires macOS {macOS}. This module supports {minimum}.',
    },
    remedies: { network: 'Use a supported SDK call for the data you need.' },
    instead:
      'Do it another way, or import it by name from a package that exports it, written in plain ' +
      'JavaScript. bifrost-module inspect with its name says what there is instead, when there ' +
      'is something. If a package you import really does put it on globalThis, say so with a ' +
      "declare var of that name in a .d.ts file of the module's own, one with no imports or " +
      'exports.',
  },
  'BF-CAP-007': {
    about: "Something the module uses that needs a permission its manifest doesn't ask for.",
    blocks: 'never',
    says: { missing: "This module uses {used} but doesn't request {permission}." },
    instead:
      'Bifrost refuses it as it stands. If the module needs it, ask for the permission in ' +
      'bifrost-module.json, with a reason for the user to read, and otherwise take it out.',
  },
  'BF-CAP-008': {
    about: 'A lower-case JSX tag, such as a div, which Bifrost has no way to draw.',
    blocks: 'always',
    says: { tag: "Bifrost can't draw <{tag}>, as it isn't one of the SDK's blocks." },
    remedies: {
      blocks: "Use the SDK's blocks, such as Stack to lay things out and Text for words.",
    },
    instead:
      'React takes a lower-case tag for part of a web page, and TypeScript has types for those, ' +
      'so only Bifrost refuses it. bifrost-module inspect list block has every block. A ' +
      'component of your own needs a name that starts with a capital letter.',
  },
  'BF-CAP-009': {
    about: "A global Bifrost doesn't have, in a module that imports something that could set it.",
    blocks: 'never',
    says: {
      conditional: "Bifrost doesn't have {api}, so this only works if importing {imports} sets it.",
    },
    instead:
      "The build can't tell what an import such as import 'some-package' sets, so it doesn't " +
      'refuse the use. If the package really does set it, say so with a declare var of that ' +
      "name in a .d.ts file of the module's own, one with no imports or exports, and the warning " +
      "goes. If it doesn't, the use stops the module as it runs, so do it another way.",
  },
  'BF-INP-001': {
    about: "A file outside the module's folder and the packages it declares.",
    blocks: 'always',
    says: {
      bundle: "Can't bundle {input}. It's outside the module's dependencies.",
      types:
        "Can't show type errors for this file. It's outside the module and its declared " +
        'dependencies.',
      hidden:
        'Type diagnostics hidden. The check read a file outside the module and its declared ' +
        'dependencies.',
    },
    instead: "Move the file into the module's folder, or declare the package it belongs to.",
  },
  'BF-INP-002': {
    about: "A package that whatever imports it doesn't declare.",
    blocks: 'always',
    says: { undeclared: "{importer} doesn't declare {package} as a dependency." },
    instead:
      "When the importer is your module, add the package with pnpm add. When it's another " +
      'package, update that one or use something else.',
  },
  'BF-INP-003': {
    about: "A second copy of a package, reached some other way than the module's own.",
    blocks: 'always',
    says: { otherCopy: '{input} resolves to a different copy of {package}.' },
    instead:
      'Import the package by its name and take out whatever leads to the other copy, such as an ' +
      'alias, a link or a path into node_modules. Then run pnpm install.',
  },
  'BF-INP-004': {
    about: "A package that's only in devDependencies, imported by the module's code.",
    blocks: 'always',
    says: { development: "Can't bundle {file}. It's a development dependency." },
    instead:
      'Move it to dependencies if the module needs it to run. If you only want its types, use ' +
      'import type.',
  },
  'BF-INP-005': {
    about: "A build or test tool, imported by the module's code.",
    blocks: 'always',
    says: { tool: "Can't bundle {file}. It's a build or test tool." },
    instead: 'Take the import out. The testing and build exports are for tests and scripts.',
  },
  'BF-INP-006': {
    about: "A file in dist, which the build writes, imported by the module's code.",
    blocks: 'always',
    says: { outFolder: "Can't bundle {input}. It's in the output folder." },
    instead: 'Import the source it was built from.',
  },
  'BF-INP-007': {
    about: "One of Node's own modules, such as node:fs.",
    blocks: 'always',
    says: { builtin: "{importer} imports {name}. Bifrost modules can't use Node.js APIs." },
    instead:
      'Do it in plain JavaScript, or use a package that runs without Node. What a module reads ' +
      'comes from the calls on bifrost.',
  },
  'BF-INP-008': {
    about: 'A stylesheet.',
    blocks: 'always',
    says: { stylesheet: "Can't bundle {input}. Bifrost modules can't use stylesheets." },
    instead: 'Take the import out. Bifrost draws the blocks, and props such as tone style them.',
  },
  'BF-INP-009': {
    about: 'A worker.',
    blocks: 'always',
    says: { worker: "Can't bundle {input}. Bifrost modules don't support workers." },
    instead: "Do the work in the module's own code, a bit at a time with setTimeout if it's long.",
  },
  'BF-INP-010': {
    about: 'A file named in new URL(..., import.meta.url), which Vite would read into the bundle.',
    blocks: 'always',
    says: {
      assetUrl:
        "Bifrost modules don't support new URL(\u2026, import.meta.url). Remove it from code, " +
        'comments and strings.',
    },
    instead:
      'Take it out, comments and strings included, as Vite reads those too. If the module needs ' +
      "the file's data, import it as JSON.",
  },
  'BF-INP-011': {
    about: 'A file that was saved every time the build tried to read it.',
    blocks: 'always',
    says: {
      changing: '{file} kept changing while the build read it, so nothing was published.',
    },
    remedies: { settle: "Build again once nothing's saving the module's files." },
    instead:
      'The type check and the bundle each read the files, and a build only goes ahead when both ' +
      'read the same ones. Look for something that writes the file as you build, such as a ' +
      'formatter or a code generator on watch.',
  },
  'BF-SYN-001': {
    about: "A form macOS 26.0's JavaScript engine can't run, such as a decorator or import.meta.",
    blocks: 'always',
    says: { form: cantRunForm },
    instead:
      'Write it without that form. When a package has it, use a version built for older engines.',
  },
  'BF-SYN-002': {
    about: "A regular expression macOS 26.0's JavaScript engine can't run.",
    blocks: 'always',
    says: {
      flag: "macOS 26.0 can't run a regular expression with the {flag} flag in module.js.",
      pattern: "macOS 26.0 can't run this regular expression in module.js.",
    },
    instead: 'Write the pattern without the flag or the syntax it names.',
  },
  'BF-SYN-003': {
    about: "Newer syntax that macOS 26.0's JavaScript engine doesn't know.",
    blocks: 'always',
    says: { syntax: "macOS 26.0 can't run {node} syntax in module.js.", form: cantRunForm },
    instead: 'Write it in older syntax, or use a version of the package that is.',
  },
  'BF-SYN-004': {
    about: "A module.js that isn't a script Bifrost could run at all.",
    blocks: 'always',
    says: { parse: "module.js doesn't parse as a script: {reason}" },
    instead:
      'Look at the place it names, which is usually in a package that expects to be a module.',
  },
  'BF-SYN-005': {
    about: "A package that uses something modules don't have in Bifrost, such as process or URL.",
    blocks: 'never',
    says: { host: "{who} uses {name}, which modules don't have in Bifrost." },
    instead:
      'It only matters if that part of the package runs, so try what you use it for. A test ' +
      "can't tell you for certain, so look in Bifrost Dev as well.",
  },
  'BF-LIM-001': {
    about: 'A module.js over the 4 MiB Bifrost takes.',
    blocks: 'always',
    says: { codeBytes: 'module.js is {bytes} bytes. Bifrost allows up to 4 MiB.' },
    instead: 'Run bifrost-module analyze, which says which packages take the most room.',
  },
  'BF-PUB-001': {
    about: 'A dist that another build, or bifrost-module dev, is using.',
    blocks: 'always',
    says: {
      locked:
        "Couldn't update {folder}: another build or bifrost-module dev is using it (process " +
        '{pid}).',
    },
    remedies: {
      ask:
        "If it's bifrost-module dev, ask whoever is running it to stop it with Ctrl-C, then " +
        "build again. Don't end the process yourself.",
    },
    instead:
      'If another build is running, let it finish and build again. If dev is, it may still be ' +
      'building the last save, so try once more, then ask whoever is running it to stop it with ' +
      "Ctrl-C. Don't end the process yourself. Beside dev, a build goes through when dist " +
      'already holds the same build.',
  },
  'BF-PUB-002': {
    about: "A dist that couldn't be written.",
    blocks: 'always',
    says: { writeFailed: "Couldn't update {folder}: {reason}" },
    instead: "Check there's room on the disk and that you can write to the folder.",
  },
} as const satisfies Readonly<Record<`BF-${string}`, DiagnosticInfo>>

type Registry = typeof diagnostics
export type DiagnosticCode = keyof Registry

// The {names} in a sentence, which whoever says it has to give.
type Slots<Text> = Text extends `${string}{${infer Name}}${infer Rest}` ? Name | Slots<Rest> : never
type Values<Text> = Readonly<Record<Slots<Text>, string | number>>

const fill = (text: string, values: Readonly<Record<string, string | number>>) =>
  text.replace(/\{(\w+)\}/g, (_, name: string) => String(values[name]))

// One of a code's sentences, with what it's about filled in.
export function say<Code extends DiagnosticCode, Which extends keyof Registry[Code]['says']>(
  code: Code,
  which: Which,
  values: Values<Registry[Code]['says'][Which]>,
): string {
  return fill(diagnostics[code].says[which as never], values)
}

type Remedied = {
  [Code in DiagnosticCode]: Registry[Code] extends { remedies: object } ? Code : never
}[DiagnosticCode]
type Remedies<Code extends Remedied> = Registry[Code]['remedies']

// One of the lines a build prints under a code.
export function remedy<Code extends Remedied, Which extends keyof Remedies<Code>>(
  code: Code,
  which: Which,
  values: Values<Remedies<Code>[Which]>,
): string {
  return fill(diagnostics[code].remedies[which as never], values)
}

// What BF-CAP-001 says to do about a block, a prop, a choice or an icon. They're apart from its own
// remedies because inspect lists those, and the SDK only has ifSupported once one of these can be
// reported.
const drawing = {
  block:
    'Check {block} before you draw it, as in {block} ? <{block} /> : null. Inside a callback, ' +
    'check it there or put it in a constant first.',
  prop:
    'Write {...ifSupported({block}, { {prop} })} on the {block} instead, which gives nothing on ' +
    'an older Bifrost.',
  value:
    'Keep one every Bifrost has on the {block}, and after it write ' +
    '{...ifSupported({block}, { {prop} })}.',
  held:
    'Ask for it on the {block} that draws it, with {...ifSupported({block}, { {prop} })}, and ' +
    "hold it until then with `as const` rather than the block's own type.",
  icon:
    'Use an icon every Bifrost has, or ask for this one on the block that draws it, as in ' +
    '{...ifSupported(Button, { icon })}, and hold it until then with `as const` rather than as ' +
    'an IconName.',
  something:
    'Check the block before you draw it, or ask for the prop with ifSupported. If it picks one ' +
    'of two blocks, pick between two elements instead, as in wide ? <Card /> : <Toolbar />.',
  panel: "Pick another icon, as a module can't ask about a panel's.",
} as const

export const drawingRemedy = (
  which: keyof typeof drawing,
  values: { readonly block?: string; readonly prop?: string } = {},
): string => fill(drawing[which], { ...values })

export const isDiagnosticCode = (code: unknown): code is DiagnosticCode =>
  typeof code === 'string' && Object.hasOwn(diagnostics, code)
