// The shapes of the capability specs as loadSpecs hands them over, once check.ts has passed every
// key. core.json holds what the router owns and each file in capabilities/ holds one capability,
// and a section a spec leaves out loads as an empty one, so the emitters never have to ask.

// Any JSON value, as an example's args and answer or a sample hold it. Inside an example a long
// string can be written as {"$repeat": s, "times": n}, which stands for s repeated n times.
export type Json = null | boolean | number | string | Json[] | { [key: string]: Json }

// The names a value can be without a spec defining them. "null" is only ever a call's answer.
export const primitives = ['bool', 'string', 'json', 'time'] as const
export type Primitive = (typeof primitives)[number]

// What a value is. A bare string is a primitive or the name of one of the spec's formats, enums
// or types, and an object is one of the forms below.
export type ValueForm =
  | string
  | FormatForm
  | TypeForm
  | IntForm
  | TextForm
  | CleanForm
  | KeptForm
  | ListForm
  | NullableForm
  | OneOfForm
  | MapForm

// A string that wholly matches the named format's pattern.
export interface FormatForm {
  format: string
}

// The bare name in an object, so an arg that's a primitive, an enum or a type can take a
// default.
export interface TypeForm {
  type: string
}

// A whole number in a range, given as [lowest, highest] or as the name of a range limit.
export interface IntForm {
  int: [number, number] | string
}

// Text a call sends, refused when it's outside min (1 when left out) to the limit's units, holds
// a hidden character other than the ones in lines, or piles more than four marks on a character.
export interface TextForm {
  text: string
  min?: number
  lines?: string
}

// Text that's cleaned rather than refused, and measured against its limit once it's clean.
export interface CleanForm {
  clean: string
  lines?: boolean
  notBlank?: boolean
}

// Text Bifrost hands out: cleaned, trimmed when trim is set, and cut at a whole character to kept
// units, with an ellipsis when ellipsis is set.
export interface KeptForm {
  kept: number
  trim?: boolean
  lines?: boolean
  ellipsis?: boolean
}

// An array, with at most most items (a number or a value limit's name), and unique naming the
// field of its type that no two items share.
export interface ListForm {
  list: ValueForm
  most?: number | string
  unique?: string
}

export interface NullableForm {
  nullable: ValueForm
}

// One of several types, told apart by their keys.
export interface OneOfForm {
  oneOf: string[]
}

// An object keyed by a format, or by two formats joined with a slash, such as "channel/ts".
export interface MapForm {
  map: { key: string; value: ValueForm }
}

// What an arg adds to an object form: optional lets it be left out (null isn't left out),
// default is its value when it is, and target names the permission whose chosen targets it must
// be one of. A default for an int can name a value limit. An arg that holds what a permission
// targets can only go without with a null target, and whyNoTarget then says why the call is safe,
// which the lock keeps and a person reviews.
export interface ArgOptions {
  optional?: boolean
  default?: Json
  target?: string | null
  whyNoTarget?: DocText
}

export type ObjectForm = Exclude<ValueForm, string>
export type Arg = string | (ObjectForm & ArgOptions)
export type Field = string | ObjectForm

// A limit keeps its CallLimits name. client puts it in the framework's limits, unit says the docs
// show it as a size, and doc goes above it in CallLimits, and in the framework's limits when it's
// there too, for a limit whose name doesn't say enough. A limit is something installed modules
// count on, so the lock refuses a change that lets it allow less, unless reviewOnly says it's
// about how Bifrost works or a default a user can change, which a person reviews instead.
export type Limit = ValueLimit | RangeLimit | SecondsLimit

export type ManifestMark = true | 'length'

interface LimitOptions {
  client?: boolean
  doc?: string[]
  reviewOnly?: true
  // A cap a manifest is held to, whose moves are listed for review (manifestCapsMoved). true is one
  // an older Bifrost takes a manifest over for a later one's, given an unmet requires, and length
  // is one it calls malformed whatever the manifest requires.
  manifest?: ManifestMark
}

export interface ValueLimit extends LimitOptions {
  value: number
  unit?: 'bytes'
}

export interface RangeLimit extends LimitOptions {
  range: [number, number]
  unit?: 'bytes'
}

// A time is either allowed, such as a job's run, where a shorter one allows less, or a wait,
// such as a cooldown or a refill, where a longer one does.
export interface SecondsLimit extends LimitOptions {
  seconds: number
  time: 'allowed' | 'wait'
}

// A rate bucket built from limits: burst tokens that come back perSecond each second, or one at a
// time every refillEvery.
export type Bucket = { burst: string; perSecond: string } | { burst: string; refillEvery: string }

// A code a call can be refused with, the message the author reads and the day the user approved
// it. swift names its Swift case where that isn't the code in camel case, as job-not-json's
// jobNotJSON, and a permission's swift does the same. table is what the docs' refusal table shows
// in place of the message, for a code whose message doesn't say when it comes.
export interface Refusal {
  approved: string
  message: string
  swift?: string
  table?: DocText
}

export interface Permission {
  tier: 'standard' | 'permissive'
  approved: string
  title: string
  target?: Target
  swift?: string
}

// What a permission is limited to: the channels the user picks, or the hosts the manifest names,
// at most most of them, and the refusal for a call outside them.
export interface Target {
  kind: 'channels' | 'hosts'
  format?: string
  most: number
  chosenBy: 'picker' | 'manifest'
  refusal?: string
}

// swift renames the generated Swift type where its own name is taken, while TypeScript keeps the
// spec's name. sample gives a field that came after its type the value it has in sample mode when a
// sample-data.json from before it leaves it out.
export interface TypeDef {
  fields: Record<string, Field>
  sample?: Record<string, Json>
  doc?: string[]
  swift?: string
}

// How a call is answered in sample mode. A custom sample is answered by hand-written code on both
// sides, and any other gives the sample's value as it is. at puts the value at that key of
// sample-data.json in place of under calls.
export interface Sample {
  shape?: ValueForm
  custom?: boolean
  at?: 'storage'
}

// client is the call's TypeScript signature, name(arg, arg, { arg, arg }), which names every arg
// once with any { } group last. permission is the one the call needs, or null for a call that
// needs none, which every call in a spec with no permissions has to say. Only in a spec with
// exactly one permission can a call leave it out, and it then needs that one. filterAnswer: false
// skips the secret filter, which only storage.get may do, and fit names the hand-written function
// that cuts a big answer to fit. table is the call's row in the docs' Calls table.
export interface Call {
  client: string
  args: Record<string, Arg>
  answer: ValueForm
  doc: string[]
  table: CallTable
  sample?: Sample
  bucket?: string
  permission?: string | null
  filterAnswer?: false
  fit?: string
}

// Text the docs show in a table cell, as a string or, when it's too long for a line of the spec,
// a list of lines the docs join with a space.
export type DocText = string | string[]

// What the docs' Calls table shows for a call that its args and answer can't say on their own:
// the Answer cell, and the Args cell where the generated list of keys isn't enough, as for
// storage.set's "(null removes)".
export interface CallTable {
  answer: DocText
  args?: DocText
}

// A row of the docs' Call caps table: the cap, and its value as text where {limitName} stands for
// the limit's value as the docs write it, such as "1 MiB" or "10 min".
export type CapRow = [string, DocText]

// What a block's prop can hold, as Heimdall's PropType has it: one of the plain kinds, text up to a
// value limit's units, on one line unless lines lets LF and tab in, one line whose units are in a
// range, a whole number in a range, one of some strings, or a list of options as long as the range
// allows.
export const plainProps = ['bool', 'icon', 'handler', 'cards', 'link', 'slackRef'] as const
export type PropForm =
  | (typeof plainProps)[number]
  | { text: string; lines?: true }
  | { line: [number, number]; end: string }
  | { int: [number, number]; end?: string }
  | { choice: string[] }
  | { options: [number, number] }

// A prop as the loader gives it. form is all the wire has of it, with each range's ends as numbers
// and end the name of the limit the upper one is, when the spec names one. The rest is for the
// module's side alone: what the prop is for, whether the renderer cuts the text to its limit, and
// what a handler is given, under the name its argument has. The lock keeps whether a text is cut
// and whether a handler is given anything, as a module relies on both.
export interface Prop {
  form: PropForm
  doc?: string[]
  cut?: true
  gives?: string
}

// A building block: what it's for, its props, the ones it can't do without, and what it can hold,
// nothing, only text, or any block but a Panel. It needs one of the props exactlyOne names and
// never two.
export const childRules = ['none', 'text', 'blocks'] as const
export interface Block {
  doc: string[]
  props: Record<string, Prop>
  required: string[]
  exactlyOne?: string[]
  children: (typeof childRules)[number]
}

// What a signal hands a module: nothing, a string, a list of strings, or an object of keys, where
// a key can be one that's only ever true and one that isn't always there says so.
export type SignalForm = 'null' | 'string' | { list: 'string' } | { [key: string]: SignalKey }
export type SignalKey =
  'string' | { list: 'string'; optional?: true } | { only: true; optional?: true }

// One call in sample mode with the named sample (or an empty one) and the spec's permissions,
// unless grants says otherwise, and what it gives: an answer or a refusal's code.
interface ExampleBase {
  name?: string
  call: string
  args: { [key: string]: Json }
  sample?: string
  grants?: string[]
}

export type Example = (ExampleBase & { answer: Json }) | (ExampleBase & { refused: string })

// A spec has no version and nothing in it says when it came: wire.lock.json holds each
// capability's revision and the revision that brought each of its items, which the generator works
// out against the base.
export interface Spec {
  capability: string
  // What the capability is called where an author reads about it, such as Slack, as diagnostics
  // name it. Only the catalogue reads it, so it's no part of the wire, and a spec without one goes
  // by its capability's name there.
  title?: string
  // Where bifrost hands a module the capability's calls, such as bifrost.slack, so slack.history
  // is bifrost.slack.history. Without it they sit straight on bifrost, as bifrost.sessions does.
  // Only the catalogue reads it, so it's no part of the wire.
  sdk?: string
  doc: string[]
  permissions: Record<string, Permission>
  formats: Record<string, string>
  enums: Record<string, string[]>
  // The enums that can gain values, which the spec writes as {"values": [...], "open": true}. A
  // module is told to expect one it doesn't know, so only what Bifrost answers can hold one.
  openEnums: string[]
  // The enums a manifest's keys take, which the spec writes as {"values": [...], "manifest": true},
  // such as the models suggests can name. No call sends or answers one, so the build's checks and
  // Heimdall's manifest reader have it and a module's client doesn't.
  manifestEnums: string[]
  limits: Record<string, Limit>
  buckets: Record<string, Bucket>
  refusals: Record<string, Refusal>
  types: Record<string, TypeDef>
  calls: Record<string, Call>
  samples: Record<string, { [key: string]: Json }>
  examples: Example[]
  // The building blocks and the icons they can name, which only ui.json has.
  blocks: Record<string, Block>
  icons: string[]
  // The signals Bifrost sends about this capability. A module hears one by its name alone, so no
  // two specs can have the same one.
  signals: Record<string, SignalForm>
  // What each signal says, for the module's author. It's apart from signals as the lock keeps those
  // whole, and rewording a doc is no change to the wire.
  signalDocs: Record<string, string[]>
  // What a module does on a Bifrost that never sends it, for each signal that came after the
  // framework baseline, and each key that did as signal.key, such as update.slack.
  signalsWithout: Record<string, string[]>
  // Only the docs read caps, so a spec with none can leave it out.
  caps?: CapRow[]
}

// capabilities orders the specs, and so the calls and the approval's permissions. refusalOrder is
// today's order of CallRefusal, with any code it leaves out following in capability order.
// hostRefusals are the host's own codes, which Heimdall never gives, and caps are the rows of the
// router's own call caps. The core's revision is in wire.lock.json too.
export interface Core {
  capabilities: string[]
  refusalOrder: string[]
  refusals: Record<string, Refusal>
  hostRefusals: string[]
  limits: Record<string, Limit>
  buckets: Record<string, Bucket>
  caps?: CapRow[]
}

// core.json and its specs, in the order core.json lists them.
export interface Specs {
  core: Core
  specs: Spec[]
}
