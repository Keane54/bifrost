# The capability specs

Everything a module can ask Bifrost for is a capability: its own storage, notifications, Bifrost's
data, module jobs, Discuss, Slack and links. Each one is described once, in a JSON spec in this
folder, and the generator here writes the Swift that Heimdall checks and answers calls with and the
TypeScript the module framework hands authors, so both sides read a call by the same rules. This is
a private package in the module workspace that's never published, and Bifrost never reads a spec
while it runs: the generated code is committed, and Swift's check is the only one that counts at
run time.

`docs/behaviour/modules.md` describes the calls as a module sees them, and "Specs and services"
there covers how Heimdall's side fits around the generated code.

## What's here

| Path | What it holds |
| --- | --- |
| `core.json` | What the router owns: the capabilities in order, which orders the calls and the permissions an approval lists, the order of the refusal codes, the core's own codes and messages, the host's four codes, and the cap on every call |
| `capabilities/<name>.json` | One capability's spec. `core.json` has to list it, and a spec it doesn't list is refused |
| `wire.lock.json` | The core's and each capability's revision, a fingerprint of everything a module could notice about it, the surface a change is compared on and the revision that brought each item |
| `generate.ts` and `src/` | The generator: the checker, the emitters, the lock and the plan that works out each revision |
| `test/` | The checker's, the emitters' and the lock's tests, over the fixture specs in `test/fixtures` and the copies of what they generate in `test/golden` |

## The two commands

Both run from the repo's root with Node 24.2 or later and nothing installed, as the generator only
uses `node:` modules, and git to read a base.

```sh
node modules/protocol/generate.ts           # check the specs, then write what's stale
node modules/protocol/generate.ts --check   # check, and write nothing
```

Both check `core.json` and every spec, work out each revision against the lock at a base commit
(see "Revisions and the lock") and print what the change does: for the core and each capability,
its old and new revision and each item it adds with the revision it comes in, or what it takes
away that's refused. Then the plain run makes every output, checks them as a set, and writes each
generated file that isn't what the specs make, the lock among them, through a temporary file
that's renamed into place once they're all written, and removes any file in a generated folder
that nothing makes any more. `--check` writes nothing and fails with each file that's stale, which
is the `capabilities` step of `scripts/check.sh`, so CI fails when someone edits a spec and forgets
to generate.

A spec with a problem fails both, with one line for each problem naming the file and the key path,
such as `capabilities/slack.json: calls["slack.history"].args.limit: ...`, so one run shows them
all. A change that takes something away from installed modules fails both too and writes nothing
at all, even without `--check`, so a red check can't be turned green by running the generator.

Both also take `--base <git ref>`, the commit whose `wire.lock.json` is the base. CI hands it the
PR's base commit, or the commit before the push, through `BIFROST_PROTOCOL_BASE`, and in CI the
step fails without it rather than pick a base of its own. Without it a local run uses `origin/main`
where your branch left it, and each run starts by saying which lock it took as the base, which is
the checkout's own when there's no `origin/main` or the base is from before the lock. A base git
can't find or can't read is an error, so fetch it first. A rerun of an old GitHub workflow keeps
the commit and the base it first ran with, so once main moves on, a PR needs a new push, or Update
branch, before it's checked against the new base.

The package's own tests run with the rest of the workspace in `pnpm --dir modules test`.

## What it writes

| File | What's in it |
| --- | --- |
| `Packages/Bifrost/Sources/Heimdall/Model/Capabilities/<Name>.generated.swift` | The capability's calls as an enum, with the wire names matched byte for byte, the parse of each call's args, its permission, target and bucket, and the `serve` that hands a call to a service; the `<Name>Calls` protocol its service and its samples both conform to; the answer types with their `wire` forms; the formats, matched over UTF-8 bytes rather than with `Regex`; and a reader for each sample answer with a `shape`, which sample-data.json keeps under `calls`. A spec whose sample answers are the file's values as they are also gets `<Name>Samples` |
| `Packages/Bifrost/Sources/Heimdall/Model/Capabilities/Capabilities.generated.swift` | What every spec adds to: `CallBucket`, every rate bucket a call can take from; `CallLimits` with every limit and its `standard` values; `CallRefusal`'s codes and messages in `refusalOrder`; `ModulePermission`'s ids, tiers and titles; the keys sample-data.json takes; `ModuleCall`, every call as its capability's, with the `serve` that hands it to that capability's service; and `CapabilityServices`, which holds a service for every capability |
| `Packages/Bifrost/Tests/HeimdallTests/Model/CapabilityExamples.generated.swift` | Every spec's examples, as data for `CapabilityExamplesTests` |
| `modules/framework/src/client/generated/<name>.ts` | The answer types and enums under the names authors import, the caps a module can read, and the call functions `bifrost` is built from |
| `modules/framework/src/client/generated/index.ts` | What every spec adds to on the module's side: `refusalCodes`, the host's codes then Heimdall's in `refusalOrder`, and `limits`, every spec's caps together, which `client/calls.ts` hands authors |
| `modules/framework/src/testing/generated/<name>.ts` | The harness's parse of each call, the permissions, the refusal texts and a check of each sample answer with a `shape`, plus the sample answers of a spec whose answers are the file's values, and the target of a permission the manifest names, which the build checks |
| `modules/framework/src/testing/generated/index.ts` | What every spec adds to on the harness's and the build's side: `parseCall`, `callPermissions`, `refusalTexts`, `permissionIds`, `callLimits` with every cap, and the keys sample-data.json takes |
| `modules/protocol/wire.lock.json` | The core's and each spec's revision, fingerprint, surface and the revision that brought each item |
| `docs/behaviour/modules.md`, between its markers | The Calls table, the codes Heimdall can refuse a call with and the caps calls have, made from each call's `table`, each refusal's message or `table` and the `caps` rows. The rest of the doc is its own and comes back exactly as it was |

Each generated file starts with a line naming the spec and the command that made it, apart from
modules.md, where only the tables between the markers are the generator's. Never edit a generated
file or table by hand: change the spec and generate again. Every output line is plain ASCII, with
anything else written as an escape, a docs table's rows included, and every line is 100 columns or
less apart from those rows, as Markdown can't wrap one. The generated Swift has no `Any` and no
force unwrap and builds with `-warnings-as-errors`.

What a spec can't say stays hand-written beside it: the primitives the generated parse calls
(`Heimdall/Model/CallArgs.swift` and the framework's `call-text.ts` and `text.ts`), the seam between
the router and the services (`CapabilitySeam.swift`, which also gives `CallRefusal` its `code` and
`outcome`), the order permissions sort in and the tiers' badges (`Permissions.swift`), the cuts
that make a big answer fit the host's line (`CapabilityFit.swift`), each service and each custom
sample answer.

## The spec format

A spec is one JSON object, and the checker refuses any key it doesn't know, at every level, so a
typo fails rather than being ignored. `slack.json` uses most of what's below, and `storage.json`
is the smallest that still has a bit of everything.

| Key | What it holds |
| --- | --- |
| `capability` | The spec's name, the same as its file name |
| `doc` | What the capability is, as a list of lines, since the repo's 100 column rule applies to JSON and a JSON string can't wrap. Every call and type takes a `doc` the same way |
| `permissions` | Each permission's `tier` (`standard` or `permissive`), the `title` the user sees, the day the user `approved` it and, for a Permissive one, its `target`: the `channels` the user picks or the `hosts` the manifest names, at `most` so many, and the refusal for a call outside them |
| `formats` | Named patterns a string has to match whole, such as a Slack channel id |
| `enums` | Named lists of strings, such as a session's states |
| `limits` | Each cap, under its `CallLimits` name: `{"value": n}`, `{"range": [a, b]}` or `{"seconds": n}`, with `"client": true` to put it in the framework's `limits`, `"unit": "bytes"` where the docs show it as a size, and a `doc` that goes above it in `CallLimits`, and in the framework's `limits` when it's `client`, for a name that doesn't say enough |
| `buckets` | The rate buckets the capability's calls take from: `{"burst": "<limit>", "perSecond": "<limit>"}`, or `refillEvery` for one that comes back one at a time |
| `refusals` | Each code the capability's own calls can be refused with, with the `message` an author reads, the day the user `approved` it and, for a code whose message doesn't say when it comes, the `table` text the docs show in its place |
| `types` | The objects its answers are made of, each a map of field names to values |
| `calls` | Each call by its wire name (below) |
| `samples` | Named sample-data.json contents the examples run on |
| `examples` | Calls in sample mode, each with the answer or the refusal it gives |
| `caps` | The rows in the docs' call caps table, a capability's in its spec and the router's own in `core.json`, each the cap's name and its value as text, where `{limitName}` stands for that limit as the docs write it, such as "1 MiB" or "10 min" |

A call takes `client`, its signature in the framework as `name(arg, arg, { arg, arg })`, its `args`,
its `answer` (a value, or `"null"` for a call that answers `null`), a `doc`, its `table` (the Answer
cell of the docs' Calls table and, where the list of keys isn't enough, its Args cell), and these
when it needs them: `permission` (the one it needs, or `null` for none), `bucket`, `sample`, `fit`
(the hand-written cut its answer goes through) and `"filterAnswer": false`, which only `storage.get`
may say, to skip the secret filter. In a spec with no permissions every call says
`"permission": null`, so a spec that loses its permissions by mistake can't publish open calls, a
spec with one lets a call leave it out to need that one, and a spec with several has each call name
its own.

Only the Swift reads `fit`, where the generated serve hands a big answer to its cut in
`CapabilityFit.swift`. The framework's harness makes the same cuts by hand, in `testing/fit.ts` for
the session list and `testing/samples/slack.ts` for a Slack page, each pinned to the Swift by a
test, so a new `fit` needs its TypeScript cut and that test written too, or the harness hands an
author the whole answer.

Values, in args, answers and fields, are one of these:

| Form | Means |
| --- | --- |
| `"bool"`, `"string"`, `"json"`, `"time"` | A boolean, any string, any JSON value, or whole milliseconds since 1970 |
| A format's, enum's or type's name | A string that wholly matches the format, a string from the enum's list, or an object with exactly the type's fields |
| `{"int": [0, 100]}` or `{"int": "<range limit>"}` | A whole number in the range |
| `{"text": "<limit>", "min": 0, "lines": "\n"}` | Text a call sends, refused rather than cleaned when it's outside `min` (1 when it's left out) to the limit's units, holds a hidden character other than those `lines` allows, or has more than four combining marks on one character |
| `{"clean": "<limit>", "lines": true, "notBlank": true}` | Text that's cleaned of hidden characters and then measured, which only a job's prompt and input are |
| `{"kept": 80, "trim": true, "lines": true, "ellipsis": true}` | Text Bifrost hands out: cleaned, trimmed when it says `trim`, and cut at a whole character to that many units, with an ellipsis when it says `ellipsis` |
| `{"list": T, "most": 20, "unique": "id"}` | An array, with at most `most` items (a number or a limit's name) and no two sharing the `unique` field. A list a call takes has to say `most` |
| `{"nullable": T}` | T or `null` |
| `{"oneOf": ["A", "B"]}` | One of several types, told apart by their keys |
| `{"map": {"key": "channel/ts", "value": T}}` | An object keyed by a format, or by two joined with a slash |
| `{"type": "<name>"}` | The bare name in an object, so an arg can give it a `default` |

An arg can also say `optional`, a `default` it takes when it's left out, and `target`, the
permission whose chosen targets it has to be one of. `null` is never the same as leaving an arg
out, so a `null` the call doesn't take is `bad-input`, on both sides.

A pattern is a run of ASCII characters and classes of ASCII ranges, each with an optional count,
`{n}`, `{n,m}` or the name of a range limit, as in `"[a-z0-9._-]{storageKey}"`. Nothing else is
taken: no `.`, `|`, `\d`, `*`, `+`, `?`, anchors or groups. A pattern also has to match only one
way, so an atom whose count can vary is never followed by one that takes the same character, which
lets Swift match the bytes in one pass with no backtracking and still agree with JavaScript.

A spec has no version, and nothing in it says when something came: the lock holds both, and the
checker refuses `version` or `since` anywhere in a spec or in `core.json` and says so. `swift` on a
type, a permission or a refusal names its Swift type or case where the spec's name would clash or
doesn't camel-case to today's, such as `llm-jobs` as `jobs`.

Every name is unique across all the specs and `core.json`, and a reference only reaches into its
own spec and `core.json`'s limits and refusals. The raw text of a spec is ASCII, with anything else
written as a `\u` escape, and no doc, title or message in it holds an em dash or a hidden
character.

### Samples and examples

A call's `sample` gives the `shape` its answer takes in sample-data.json, `"custom": true` when
hand-written code answers it (`<Name>Samples.swift` in Swift and `testing/samples/<name>.ts` in the
framework), and `"at": "storage"` for storage, whose sample sits at the file's top level rather
than under `calls`. Without `custom`, the file's value is the answer as it is, and both sides
generate it. sample-data.json holds a call's answer under `calls` when its sample has a `shape`, or
when it's custom and one of the spec's `samples` gives it a value, as `llm.job`'s do, and those
call names and the `at` keys are the only keys Bifrost takes in the file. A custom sample none gives
a value, such as notify's, which only logs, reads nothing from the file.

An example runs one call in sample mode, with the sample it names, or an empty one, and the spec's
permissions unless `grants` says otherwise, and gives either an `answer` or the code it's
`refused` with. It can take a `name`, which the tests show when it fails. A long string in an
example can be written as `{"$repeat": "k", "times": 65}`. Every call needs at least one example
that answers and one that's refused, so `links`, which has no calls, has no examples either. An
example can name a call that doesn't exist only to show it's `unknown-call`.

`CapabilityExamplesTests` replays every example through a real `HeimdallRouter` made as a sample
run's is, with `CallPolicy.sample` and `CapabilityServices.samples`, and the framework's
`capability-examples.test.ts` replays them through `runModule` and `sampleAnswers`, each on fresh
state. Both check that every call has an answer and a refusal, and the framework's test that it ran
as many examples as the Swift lists, so the same call gives the same answer, or the same refusal in
the same order of checks, in Bifrost and in an author's tests.

## Revisions and the lock

A module that's already installed has to keep working, so `wire.lock.json` holds, for `core.json`
and for each capability, its revision, a SHA-256 of everything about it a module could notice, the
surface a change is compared on, and the revision that brought each item a module can notice: each
call and each of its args, refusal code, enum value, type field, limit and permission, and the
core's codes, limits and buckets. Docs, examples, `client` and `swift` names stay out of a
capability's fingerprint. The core's covers its own refusal codes and their messages, the host's
codes, its limits and its buckets, which hold the cap every module's calls run under, while the
order of the specs and of the codes and the `caps` rows stay out of it, as the specs' own entries
and the docs cover those.

Nobody types a revision. The generator works each one out from the base's lock and the specs, so
it's the same arithmetic every time: anything whose fingerprint is the base's keeps the base's
revision, anything else goes up by exactly one from the base however many edits the branch makes,
and a new capability starts at 1. Each item the base has keeps the revision the base gave it, and
a new one comes in at the new revision, which is where the docs' "since" notes come from too. So
running the generator again changes nothing, taking the whole change back gives the base's lock
back byte for byte, and a branch that's behind is planned against where it left main.

Some changes would break a module, and the generator refuses them whatever else changes: a call,
arg, answer field, type, format, enum value, permission or refusal code that goes; an arg that has
to be there now; an arg that takes less than it did, such as a smaller range or text cap; a changed
pattern or default; or an answer of another shape, down to the value of a limit it names. In
`core.json` that's a code of the core's or the host's that goes, or a limit or bucket that goes or
allows less, such as a lower `callsPerSecond`. A spec that goes is refused too.

The base is the lock at a base commit, the one `--base` names or `origin/main` where your branch
left it, rather than the checkout's own, which a change could rewrite to match itself. The
checkout's lock is just another output then, which the plain run writes and `--check` checks, so
a history edited by hand there only makes it stale. A lock reads only when its history gives every
item its surface has a revision from 1 to its entry's, and nothing else.

The lock was seeded on 16 December 2026 from the `version` and `since` the specs carried until
then: the core and every capability at 1, apart from jobs at 2, whose revision 2 brought the
`dailyCapInAll` and `dailyCapInAllRange` limits and the `bifrost-job-cap-reached` refusal. main had
no lock before that, so only the commit that brings it in has a base without one, and that run,
like one with no `origin/main`, takes the checkout's lock as its base.

## What a new call costs

Say a capability needs a new call. You write it into the spec with its doc, its `table` and at
least two examples, add its method to the capability's service with a test, and, when its sample
answer is custom, answer it in `<Name>Samples.swift` and `testing/samples/<name>.ts`. Then one run
of the generator writes the parse, the protocol method the service has to implement, the answer
types, the client function, the harness's parse and checks, the examples, the docs' Calls table
and the lock, and the compiler won't build until both the service and the sample answer the call.

Heimdall needs nothing else for a call with no target, or with a Slack channel as its target: the
router reads every call through the generated `ModuleCall`, asks the run's `CallPolicy` about it
and hands it to the capability's service in `CapabilityServices`, so it knows no call by name, and
the compiler asks for the new method on the capability's fake in the router test too. A target of
any other permission is refused until Bifrost knows where the targets the user chose for it live,
as `hasTarget` in `HeimdallCore.swift` and `CallPolicy.sample` answer false for every permission
but slack-read, so both need telling. On the framework's side `parseCall`, `callPermissions`,
`refusalTexts`, `refusalCodes` and `limits` come from the generated index files, so the call only
needs its place in `sampleAnswers` in `testing/sample.ts`, and in `bifrost` in `client/calls.ts`
where that capability's calls are listed one by one. The harness checks a call's target with
`channelOf` in `testing/call-args.ts`, which is written by hand, so a new call that reads a channel,
or names any other target, needs it there too.

A brand new capability needs a spec, its place in `core.json`'s list (and any new refusal code in
`refusalOrder`), a service that the core makes and adds to its lifecycle, and a sample, generated
or hand-written. `CapabilityServices` gets a field for it from the spec, so the compiler won't
build until the core's `services` and `CapabilityServices.samples` hand it its service and its
sample.
