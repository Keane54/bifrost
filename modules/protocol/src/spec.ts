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

// The bare name in an object, so an arg or field that's a primitive, an enum or a type can take
// a default or a since.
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
// default is its value when it is, target names the permission whose chosen targets it must be
// one of, and since is the version that added it. A default for an int can name a value limit.
export interface ArgOptions {
  optional?: boolean
  default?: Json
  target?: string
  since?: number
}

export type ObjectForm = Exclude<ValueForm, string>
export type Arg = string | (ObjectForm & ArgOptions)
export type Field = string | (ObjectForm & { since?: number })

// A limit keeps its CallLimits name. client puts it in the framework's limits, unit says the docs
// show it as a size, since is the version that added it, and doc goes above it in CallLimits, and
// in the framework's limits when it's there too, for a limit whose name doesn't say enough.
export type Limit = ValueLimit | RangeLimit | SecondsLimit

interface LimitOptions {
  client?: boolean
  since?: number
  doc?: string[]
}

export interface ValueLimit extends LimitOptions {
  value: number
  unit?: 'bytes'
}

export interface RangeLimit extends LimitOptions {
  range: [number, number]
  unit?: 'bytes'
}

export interface SecondsLimit extends LimitOptions {
  seconds: number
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
  since?: number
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
// spec's name.
export interface TypeDef {
  fields: Record<string, Field>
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
  since?: number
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

export interface Spec {
  capability: string
  version: number
  doc: string[]
  permissions: Record<string, Permission>
  formats: Record<string, string>
  enums: Record<string, string[]>
  limits: Record<string, Limit>
  buckets: Record<string, Bucket>
  refusals: Record<string, Refusal>
  types: Record<string, TypeDef>
  calls: Record<string, Call>
  samples: Record<string, { [key: string]: Json }>
  examples: Example[]
  // Only the docs read caps, so a spec with none can leave it out.
  caps?: CapRow[]
}

// version is the core's own in the wire lock, which goes up by one with any change to its codes,
// messages, limits or buckets, as a spec's does. capabilities orders the specs, and so the calls
// and the approval's permissions. refusalOrder is today's order of CallRefusal, with any code it
// leaves out following in capability order. hostRefusals are the host's own codes, which Heimdall
// never gives, and caps are the rows of the router's own call caps.
export interface Core {
  version: number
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
