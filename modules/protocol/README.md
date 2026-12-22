# The capability specs

Everything a module can ask Bifrost for is a capability: its own storage, notifications, Bifrost's
data, module jobs, Discuss, Slack, links and the blocks it draws with. Each one is described once,
in a JSON spec in this folder, and the generator here writes the Swift that Heimdall checks and
answers calls with and the TypeScript the module framework hands authors, so both sides read a call
by the same rules. This is a private package in the module workspace that's never published, and
Bifrost never reads a spec while it runs: the generated code is committed, and Swift's check is the
only one that counts at run time.

`docs/behaviour/modules.md` describes the calls as a module sees them, and "Specs and services"
there covers how Heimdall's side fits around the generated code.

## What's here

| Path | What it holds |
| --- | --- |
| `core.json` | What the router owns: the capabilities in order, which orders the calls and the permissions an approval lists, the order of the refusal codes, the core's own codes and messages, the host's four codes, and the cap on every call |
| `capabilities/<name>.json` | One capability's spec. `core.json` has to list it, and a spec it doesn't list is refused |
| `wire.lock.json` | The core's and each capability's revision, a fingerprint of everything a module could notice about it, the surface and policy a change is compared on and the revision that brought each item |
| `releases.json` | The release table: the framework 1 baseline and a row for each Bifrost release that bundles the module host, with the revisions it ships (see "The release table") |
| `released/<name>/<revision>.json` | What each of those revisions was: the core's or a capability's entry, value for value as the lock at the release's tag has it, which is what a change is refused against (see "What a release promised") |
| `generate.ts` and `src/` | The generator: the checker, the emitters, the lock and the plan that works out each revision |
| `test/` | The checker's, the emitters', the lock's and the release table's tests, over the fixture specs in `test/fixtures` and the copies of what they generate in `test/golden` |

## The two commands

Both run from the repo's root with Node 26.13 or later and nothing installed, as the generator only
uses `node:` modules, and git to read a base.

```sh
node modules/protocol/generate.ts           # check the specs, then write what's stale
node modules/protocol/generate.ts --check   # check, and write nothing
```

Both check `core.json` and every spec, work out each revision against the lock at a base commit
(see "Revisions and the lock") and print what the change does: for the core and each capability,
its old and new revision and each item it adds with the revision it comes in. Then the plain run
makes every output, checks them as a set, and writes each generated file that isn't what the specs
make, the lock among them, through a temporary file that's renamed into place once they're all
written, and removes any file in a generated folder that nothing makes any more. A rename swaps a
whole file in, so a run that fails partway leaves every file as it was or as it should be, and
says how many it wrote, which another run finishes. When the change adds a call or a capability it
ends with the files that still need changing by hand. `--check` writes nothing and fails with each
file that's stale, which is the `capabilities` step of `scripts/check.sh`, so CI fails when
someone edits a spec and forgets to generate.

A spec with a problem fails both, with one line for each problem naming the file and the key path,
such as `capabilities/slack.json: calls["slack.history"].args.limit: ...`, so one run shows them
all. A change that takes something away from installed modules fails both too and writes nothing
at all, even without `--check`, so a red check can't be turned green by running the generator. It
prints each thing it refuses once, on stderr, after the spec file to edit, such as
`capabilities/slack.json: the call slack.user is gone`.

Both also take `--base <git ref>`, the commit whose `wire.lock.json` is the base. CI hands it the
PR's base commit, or the commit before the push, through `BIFROST_PROTOCOL_BASE`, and in CI
(`CI=true`) both `check.sh` and the generator fail without it rather than pick a base of their own.
Without it a local run uses `origin/main` where your branch left it, and each run starts by saying
which lock it took as the base, which is the checkout's own when there's no `origin/main` or the
base is from before the lock. A base git can't find is an error, so fetch it first, and so is one
whose tree or lock git can't read. A rerun of an old GitHub workflow keeps the commit and the base
it first ran with, so once main moves on, a PR needs a new push, or Update branch, before it's
checked against the new base.

When GitHub's `GITHUB_STEP_SUMMARY` is set, both also add to the step summary, under a heading of
its own, anything refused, anything that needs review and a base without a lock, so they show with
the PR's evidence rather than only in a log. `check.sh` prints the "Needs review" lines after the
capabilities step too, which otherwise only lands in the step's log, and on GitHub as warnings.

Two more commands look after the release table, `--record-release <tag>` and `--check-release`,
which "The release table" covers.

The package's own tests run with the rest of the workspace in `pnpm --dir modules test`.

## What it writes

| File | What's in it |
| --- | --- |
| `Packages/Bifrost/Sources/Heimdall/Model/Capabilities/<Name>.generated.swift` | The capability's calls as an enum, with the wire names matched byte for byte, the parse of each call's args, its permission, target and bucket, and the `serve` that hands a call to a service; the `<Name>Calls` protocol its service and its samples both conform to; the answer types with their `wire` forms; the formats, matched over UTF-8 bytes rather than with `Regex`; and a reader for each sample answer with a `shape`, which sample-data.json keeps under `calls`. A spec whose sample answers are the file's values as they are also gets `<Name>Samples` |
| `Packages/Bifrost/Sources/Heimdall/Model/Capabilities/Capabilities.generated.swift` | What every spec adds to: `CallBucket`, every rate bucket a call can take from; `CallLimits` with every limit and its `standard` values; `CallRefusal`'s codes and messages in `refusalOrder`; `ModulePermission`'s ids, tiers and titles; the keys sample-data.json takes; `ModuleCall`, every call as its capability's, with the `serve` that checks the module is on and has the call's permission, hands it to that capability's service and drops the answer if either went while it waited; `CapabilityServices`, which holds a service for every capability with calls or permissions, with `all` to walk them in order; and `HostInventory.current`, what this build implements, with each capability at the lock's revision, each call's arg keys and each `client` limit, the value the catalogue holds as its inventory |
| `Packages/Bifrost/Sources/Heimdall/Model/Capabilities/Blocks.generated.swift` | `ui.json`'s blocks as `BlockKind` and `BlockSchema.of`, its icons, and its caps as `UILimits`, which `ModuleLimits.standard` takes |
| `Packages/Bifrost/Tests/HeimdallTests/Model/CapabilityExamples.generated.swift` | Every spec's examples, as data for `CapabilityExamplesTests` |
| `modules/framework/src/client/generated/<name>.ts` | The answer types and enums under the names authors import, the caps a module can read, and the call functions `bifrost` is built from. A call that came after the framework baseline is only there when the host's inventory lists it, and an option that came after its call and the baseline only through `withOptions` (see "The baseline and the client") |
| `modules/framework/src/client/generated/signals.ts` | `Signals`, what each signal hands a module by its name, from every spec that has any |
| `modules/framework/src/client/generated/catalogue.ts` and `catalogue.json` | The SDK's catalogue: each call by its path on `bifrost`, with its wire name, capability, the revision that brought it and each of its args, and its permission, each capability's title, revision, permissions and `client` limits, each with the values it has had, the host inventory, and the release table's baseline and rows (see "The SDK's catalogue") |
| `modules/framework/src/blocks/generated/rules.ts` and `blocks.ts` | `ui.json`'s icons and each block's rules, which the renderer's clean and the harness go by, and the props and the component an author draws each block with, with the spec's docs on them |
| `modules/framework/src/reference/generated/protocol.json` | The specs' half of the reference `bifrost-module inspect` reads, which `modules/framework/tools/reference.ts` joins with the SDK's own declarations: each call with its doc, args, answer and limits, and each permission, refusal, limit, type and signal, all with the revision that brought them. A call's `refusals` are the ones its spec ties to it, and `capabilityRefusals` the ones that could belong to any of its capability's calls |
| `modules/framework/src/client/generated/index.ts` | What every spec adds to on the module's side: `refusalCodes`, the host's codes then Heimdall's in `refusalOrder`, and `limits`, every spec's caps together, which `client/calls.ts` hands authors |
| `modules/framework/src/client/generated/baseline.ts` | What the SDK knows before it reads a host's inventory: `CapabilityName`, every capability a module can ask `bifrost.host` about, the inventory schema it reads, and what it assumes for a host that sends none: the framework baseline's calls in the inventory's shape, and `baselineLimits`, each `client` limit at the baseline, with `limitCapabilities` saying whose entry in the inventory gives it |
| `modules/framework/src/testing/generated/<name>.ts` | The harness's parse of each call, the permissions, the refusal texts and a check of each sample answer with a `shape`, plus the sample answers of a spec whose answers are the file's values, and the target of a permission the manifest names, which the build checks |
| `modules/framework/src/testing/generated/index.ts` | What every spec adds to on the harness's and the build's side: `parseCall`, `callPermissions`, `refusalTexts`, `permissionIds`, `callLimits` with every cap, the keys sample-data.json takes, and `hostInventory`, which is the catalogue's |
| `modules/protocol/wire.lock.json` | The core's and each spec's revision, fingerprint, surface, policy and the revision that brought each item |
| `modules/protocol/releases.json` | The release table as the generator lays it out, with a row only `--record-release` adds, along with its files in `modules/protocol/released` |
| `docs/behaviour/modules.md`, between its markers | The Calls table, the codes Heimdall can refuse a call with and the caps calls have, made from each call's `table`, each refusal's message or `table` and the `caps` rows, and the releases table, made from releases.json. The rest of the doc is its own and comes back exactly as it was |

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
| `title` | What the capability is called where an author reads about it, such as `Slack`, which the CLI's diagnostics use. Only the catalogue reads it, and a spec without one goes by its name there |
| `sdk` | Where `bifrost` hands a module the calls, `bifrost` and one more name, such as `bifrost.slack`, so `slack.history` is `bifrost.slack.history`. Without it they sit straight on `bifrost`, as `bifrost.sessions` does. Only the catalogue reads it, and no two calls can end up on one path |
| `doc` | What the capability is, as a list of lines, since the repo's 100 column rule applies to JSON and a JSON string can't wrap. Every call and type takes a `doc` the same way. In the client a call's, a type's and a `client` limit's go into a `/** */` comment, the only kind that reaches the package's declarations and so an author's editor, so a doc can't hold `*/` or a word that starts with `@`. A type without one says which call answers it, and an enum which fields hold it |
| `permissions` | Each permission's `tier` (`standard` or `permissive`), the `title` the user sees, the day the user `approved` it and, for a Permissive one, its `target`: the `channels` the user picks or the `hosts` the manifest names, at `most` so many, and the refusal for a call outside them |
| `formats` | Named patterns a string has to match whole, such as a Slack channel id |
| `enums` | Named lists of strings, such as a service's levels. One that can gain values is `{"values": [...], "open": true}`, such as a session's states: its TypeScript type takes any string beside the known ones, so a module has to handle one it doesn't know, and only an answer can hold it, never an arg. One a manifest names, such as the models `suggests` can, is `{"values": [...], "manifest": true}`: no call can hold it, Heimdall gets a Swift enum of its own and the build gets the list |
| `limits` | Each cap, under its `CallLimits` name: `{"value": n}`, `{"range": [a, b]}` or `{"seconds": n, "time": ...}`, where `time` is `"allowed"` for a time something may take, such as a job's run, or `"wait"` for one something has to wait, such as a cooldown or a refill, with `"client": true` to put it in the framework's `limits` and the host's inventory, `"unit": "bytes"` where the docs show it as a size (`unit` is optional, and a limit without it shows as a plain number), `"reviewOnly": true` for a limit that's about how Bifrost works or a default a user can change rather than something modules count on, and a `doc` that goes above it in `CallLimits`, and in the framework's `limits` when it's `client`, for a name that doesn't say enough. `"manifest": true` marks a cap a manifest is held to, whose raise is listed for review, and `"manifest": "length"` marks how long one of its texts can be, as an older Bifrost calls a longer one malformed whatever the manifest requires |
| `buckets` | The rate buckets the capability's calls take from: `{"burst": "<limit>", "perSecond": "<limit>"}`, or `refillEvery` for one that comes back one at a time |
| `refusals` | Each code the capability's own calls can be refused with, with the `message` an author reads, the day the user `approved` it and, for a code whose message doesn't say when it comes, the `table` text the docs show in its place |
| `types` | The objects its answers are made of, each with its `fields`, a map of names to values, and a `sample` with a value for each field that came later (see "Samples and examples") |
| `calls` | Each call by its wire name (below) |
| `samples` | Named sample-data.json contents the examples run on |
| `examples` | Calls in sample mode, each with the answer or the refusal it gives |
| `signals` | What each signal about the capability hands a module: `"null"`, `"string"`, `{"list": "string"}` or an object of keys, where one that isn't always there says `"optional": true` and one that's only ever true is `{"only": true}`. A module hears one by its name alone, so no two specs can have the same one |
| `signalDocs` | What each of those says, as a `doc` by the signal's name, which goes on the `Signals` type in the client. It's apart from `signals` because the lock keeps those whole, and rewording a doc is no change to the wire |
| `signalsWithout` | What a module does on a Bifrost that never sends it, as a `doc` by the signal's name, or by a key's as `update.slack`, for each one that came after the framework baseline. It goes on the `Signals` type after the revision it came in, and it isn't in the lock |
| `caps` | The rows in the docs' call caps table, a capability's in its spec and the router's own in `core.json`, each the cap's name and its value as text, where `{limitName}` stands for that limit as the docs write it, such as "1 MiB" or "10 min" |

`ui.json` is the one spec with these two keys and with no calls or permissions, so it has no
service. Both sides' rules for a block and the components an author draws with are generated from
it. What each kind of prop means stays written by hand, in `Heimdall/Model/Blocks.swift` and in
`src/blocks` in the framework, and so does the view Bifrost draws.

| Key | What it holds |
| --- | --- |
| `blocks` | Each building block's `doc`, its `props`, the ones that are `required`, the two or more it needs `exactlyOne` of, and the `children` it takes: `none`, `text` or `blocks`. A prop is `"bool"`, `"icon"`, `"handler"`, `"cards"`, `"link"` or `"slackRef"`, or one of `{"text": "<limit>"}`, with `"lines": true` to let new lines in, `{"line": [a, "<limit>"]}`, `{"int": [a, b]}`, where the highest can be a limit's name too, `{"choice": [...]}` and `{"options": [a, b]}` |

Any prop can have a `doc`, and a bare name turns into an object to hold it, as in
`{"bool": true, "doc": [...]}`. A text or a line that's only there for the user to read says
`"cut": true`, so the renderer cuts it to its limit rather than have the module paused. A handler
that's given the text or the value names it, as in `{"handler": "value"}`. An empty line in a `doc`
starts a new paragraph. A `doc` and the name in a handler aren't in the lock, and an end that's a
limit's name is there as its number, so changing one is no change to anything a module relies on.
Whether a text is `cut` and whether a handler is given a value at all are in there, and neither can
change once a release has the prop.

| Key | What it holds |
| --- | --- |
| `icons` | The icons a block or a panel can name |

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
| `{"list": T, "most": 20, "unique": "id"}` | An array, with at most `most` items (a number or a limit's name) and no two sharing the `unique` field. A list a call takes has to say `most`. One in an answer can only say it when the call has a `fit` that cuts the list, as nothing else holds Bifrost to it, so put it in the sample's shape otherwise |
| `{"nullable": T}` | T or `null` |
| `{"oneOf": ["A", "B"]}` | One of several types, told apart by their keys |
| `{"map": {"key": "channel/ts", "value": T}}` | An object keyed by a format, or by two joined with a slash |
| `{"type": "<name>"}` | The bare name in an object, so an arg can give it a `default` |

An arg can also say `optional`, a `default` it takes when it's left out, and `target`, the
permission whose chosen targets it has to be one of. `null` is never the same as leaving an arg
out, so a `null` the call doesn't take is `bad-input`, on both sides.

The router checks the one arg with a `target` against what the user chose, so the checker won't let
a call forget it. Where any permission of the spec has a target with a `format`, an arg of that
format has to say `"target": "<that permission>"`, and it can't be `optional`, as nothing would
check a call that leaves it out. The call has to need that same permission too, as the router keeps
the user's choices when they turn a permission off, and only a call that needs it then stops. That
goes for a call that needs no permission, or one with no target, as much as any other. An arg that
only holds the format somewhere inside, in a list, a `nullable`, a map's key or a type's field,
can't have a target, so take the value as an arg of its own. A permission some call needs can't have
a target without a `format` either. If an arg really is safe without the check, such as a second
channel in one call whose service checks it itself, say so and say why:

```json
"place": { "format": "channel", "target": null,
           "whyNoTarget": "SlackService holds it to the chosen channels itself." }
```

The reason can be a list of lines, like a `doc`. It goes into the lock under the call's policy and
the run lists it under "Needs review", and changing its words later takes a revision and a review of
its own. The line names the permission it skips, and says so when the call doesn't need that
permission either. It's only for an arg that never had a target: one that already had one keeps it
(see "What earns a revision"). The checker goes by the format's name, and won't take a second format
with the same pattern, in that spec or any other. It still can't tell when a call takes a channel as
plain text, in a `json` value or in a format whose pattern is written another way, which is why an
id a user chooses always gets the one format, and `SlackService` checks the channel again whatever
the router did.

A format says what a value looks like and nothing about what a module may do with it, as a release
fixes a pattern for good and a policy has to be able to change. Slack's `channel` is the example: it
takes any capital letter first, and that only a public channel whose id starts with C can be read is
`SlackEligibility.swift`'s to say. With the C on the wire, a public channel under another letter
would've taken a new permission that every user has to allow again, as a call can't take a second
format under the same target and a target's format can't change. If Slack's ids ever outgrow the 31
characters, the way out is a rule in `src/compare.ts` that lets a format widen when only Bifrost
hands its values out, as a compiled module holds no copy of the pattern.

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

An answer's field that comes after its type needs a value in the type's `sample`, such as `"sample":
{ "pins": 0 }`, as an author's sample-data.json from before it won't have it, and both sides then
read the file as if it did. The generator refuses a later field without one, whatever the framework
baseline is, as an author's file stays as old as it was. It's only for sample files, so changing it
takes no revision. The harness can also play an older Bifrost: each `check<Name>Sample(key, value,
revision)` and `<name>SampleAnswers` leave out the fields that came after the revision they're
given.

The file can be ahead of Bifrost too. An answer's reader in the Swift leaves out a field it doesn't
know, `SampleData` does the same with a call, and the Event log names what wasn't used once each
time the module starts, so one file works on every Bifrost. Anything that's missing or the wrong
shape is still refused, and so is a key at the top of the file. The generated TypeScript takes only
the keys it knows, as that's what the author's build checks the file with, and `fault` hears the
name of each key that's wrong or missing so the build can say which it was.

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
call and each of its args, refusal code, enum value, type field, limit, permission, block, prop, a
prop's choice, icon, signal and signal's key, and the core's codes, limits and buckets. A
capability's fingerprint covers its surface, which is what its calls take and give, with the kind
and unit of each limit they name, and its policy: each permission's tier and target, each call's
bucket, secret filter and fit, with the reason for any arg that skips its target, each of its own
limits with its kind, unit, `time` and `reviewOnly`, and its buckets. The core's covers its own
refusal codes, the host's codes, its limits and its buckets, which hold the cap every module's calls
run under.

Wording isn't what a module relies on, so docs, titles, refusal messages, the core's included,
examples, `client`, `sdk` and `swift` names, the `caps` rows and a call's `sample`, which only
sample mode reads, all stay out of the fingerprints. Rewording one never takes a revision, though
`--check` still fails until the generated files match it. Nor does an order nothing reads: the wire
sends an arg by its name and an enum value, a code or a permission one at a time, Swift holds an
enum's values and the hidden characters a text allows as sets, a reader tells a oneOf's types
apart by their keys, and the order of the specs and their permissions is only the order an
approval lists them in. So the order of the specs, calls, args, types, fields, enum values, codes,
the host's codes, permissions and a oneOf's types never takes a revision either. A map's key keeps
its order, as it's the formats joined in that order.

Nobody types a revision. The generator works each one out from the base's lock and the specs, so
it's the same arithmetic every time: anything whose fingerprint is the base's keeps the base's
revision, anything else goes up by exactly one from the base however many edits the branch makes,
and a new capability starts at 1. Each item the base has keeps the revision the base gave it, and
a new one comes in at the new revision, which is where the docs' "since" notes come from too. So
running the generator again changes nothing, taking the whole change back gives the base's lock
back byte for byte, and a branch that's behind is planned against where it left main.

The lock's own form is its `lockVersion`, 3 today, and the generator reads no other, as no base and
no tag has one. A later form has to go on reading this one once a release has shipped it, as data
and without running anything from an old commit, and an entry nobody has changed has to keep its
revision.

### What earns a revision

A revision says something a module or its user could notice has changed: a new call, arg, field,
enum value, refusal code, limit or permission, an arg or cap that takes more, or a change of policy.
Some changes would break a module that's already installed. Once a release has shipped what one
takes away the generator refuses it, whatever else changes, and until then it lists it under "Needs
review" as `unreleased:`, as only a Bifrost Dev build ever had it (see "What a release promised").
They are a call, arg, answer field, type, format, enum value, permission or refusal code that goes;
an arg that has to be there now; an arg that takes less than it did, such as a smaller range or text
cap; an arg that had a `target` and has none now, whether the key went, it's `null` with a reason or
the arg changed shape, or whose target names another permission, as either would let a module past
what the user chose; a changed pattern or default; an answer of another shape, down to the kind and
value of a limit it names; a new value in an enum an answer can give, directly or through a type, a
list or a map, as an installed module may handle each value it knew and nothing else, though an open
one can gain one and can't be closed again; a new value in an enum an arg takes, as an older Bifrost
turns down a call that sends it, so what's new comes as an optional arg of its own, which a module
can ask for; a limit marked `client`, which a module can read, that loses the mark or, where an arg
names it, goes down, as a module fits what it sends to the value it reads; a permission's target
that allows fewer than it did, as saved grants can already hold as many as the old limit allowed, so
a lower one needs a migration for saved grants first, which is a change of its own, and so does any
other change to a target, such as how it's chosen, or a permission that gains or loses one, as each
changes what a saved grant means; a limit only the policy holds that's gone, which a rename is too,
as nothing maps the old name to the new, or that allows less, unless it's `reviewOnly`, read the way
it means it, so a lower value such as a smaller `storageBytes`, a range narrower at either end such
as `dailyCapRange` going from 1 to 500 to 1 to 400, which would also stop a saved manifest or
setting outside it from loading, a shorter `"allowed"` time such as `jobWait`, or a longer `"wait"`
such as `discussCooldown`, and one whose kind, unit or `time` changes, or that becomes `reviewOnly`;
or a rate that lets a call be made less often, as a module paced to the old one would be refused
more, whether a bucket gets a smaller burst or a slower refill, such as `notifyBurst` going from 10
to 9 or `notifyRefill` from 6s to 7s, or a call moves to a bucket that allows fewer, to one where it
had none of its own, or to one another call already takes from, so the two share it. A bucket's
limits are compared by value, and a refill of another kind counts as fewer. In `core.json` that's a
code of the core's or the host's that goes, or a limit or bucket that goes or allows less, such as a
lower `callsPerSecond`. A spec that goes is refused too.

`ui.json` is held to the same idea, so whatever a module drew still draws: a block, prop, choice or
icon can't go, a prop can't take less, change type or become one the block can't do without, and a
block can't hold something else. Two things that aren't on the wire are held to it as well, as a
module relies on both: whether a handler is given a value, which an older Bifrost wouldn't start to
do, and whether a text that's too long is cut to fit.

`ui` can gain a block, a prop, a choice, an icon or children after a release, as a module's build
says which revision each one needs. "How `ui` grows" below has what that takes, and the few changes
a build could never see, which stay refused.

A change to a policy that was already there takes the next revision like any other, but it can
change what a user allowed or what a call does without changing what a module sends or reads, so
both commands list it under "Needs review" for a person to look at: an enum that's open now, a
permission's tier, a call's secret filter or fit, or a `reviewOnly` limit no arg, answer, type or
bucket names, such as the default daily cap on jobs or when storage writes to disk. An arg that
skips a permission's target is listed there with its reason, in a new call or a new capability
too. A change of unit on a limit an arg, answer or type names is listed there too: each form
measures in its own way, whatever the unit says, so no module can tell, but the unit is what the
docs say the limit counts. Such a limit can't change its kind on its own, as the checker holds each
form to a value or a range limit, so it only changes with the forms that name it, which are compared
like any other. A rate or limit that only allows more, such as a bigger burst, a call moved to a
more generous bucket of its own or a wider range, needs no review, apart from these, each of which
gets a line:

- An arg, or a field of a type only args have, that takes more than it did, or an arg that can be
  left out now, as an older Bifrost refuses what's new and a module can't ask. An arg that only
  takes more through a limit marked `client` isn't listed, as a module can read that one.
- An arg that could be left out and has a default now, as leaving it out can mean something else.
- A call a release has shipped that an author has to write another way: another name or place on
  `bifrost`, args in another order, or an arg that moved into the `{ }` group. Modules that are
  installed don't notice, but an author's code does when they update the framework. What it was
  comes from the base's own specs, as the lock doesn't hold it.
- A cap a manifest is held to that went up: a limit marked `manifest`, or the target of a permission
  whose manifest names it, such as the hosts `open-links` can have. For one of the core's, the line
  says some capability has to take a new revision too, as the next section explains.
- A minimum a manifest is held to that went down, such as `manifestPanels` from 1 to 0, or a length
  that went up, as every older Bifrost calls a manifest past the old one malformed.
- A new value in an enum a manifest names, such as a model, as a module that names it needs the new
  revision in its `requires`.
- A new key on a signal that was already there, as every module that listens for it hears that too.

### How a signal can grow

Whatever a module heard it still hears, so a signal or one of its keys can't go, a signal can't get
another value, a key that was always there can't become optional, and one that wasn't can't become
always there, as an older Bifrost still leaves it out. A new signal, or a new key, can come at any
time and takes the next revision of its capability. A module that's never heard of it does nothing
with it, whichever SDK built it, which `client.test.ts` and `old-client.test.ts` hold the client
and two compiled modules to.

What a new one can't be is something a module relies on. An older Bifrost never sends it, and any
Bifrost can drop one when a module's queue is full, so a signal is a hint and a call is the promise.
The spec says in `signalsWithout` what a module does without it, and the generator stops until it
does. If there's nothing true to say there, it needs a call as well, one that turns the signal on or
gives the state it's about, which an author then guards or requires like any other call.

A few things the generator can't see are for whoever writes the spec:

- A signal goes in the spec of the capability it's about, and a key on a signal has to be about the
  same thing. Everything that listens for an `update` hears it, whatever it says. The Slack hooks
  leave one alone that names no channels and doesn't say `chosen` or `connection`, but a module's
  own listener may well ask again for it, for as long as the module's installed.
- Sending a signal more often costs the same way, so anything frequent gets a signal of its own and
  a call that turns it on.
- A list of known values has no form yet. When it gets one it has to be open, as an answer's can be.

### How `ui` grows

Add it to `ui.json` and run the generator. Something new takes the next revision of `ui`, and the
lock's history says when each thing came, so you never write a revision yourself, apart from `ui` in
the baseline in `releases.json`, which has to match until the first release. `ModuleCompiler`
holds a module to the revision of `ui` its manifest guarantees, so one that draws something later
without testing for it gets BF-CAP-001 with the revision that brought it, as a call does.
`modules/test/later-blocks.test.ts` takes a made-up block all the way, from the spec to a module
built with the packed SDK.

What Bifrost draws for it is still yours to write, and the run ends with the files:

- A block needs a view in `UI/Blocks` and its case in `BlockView`, which won't compile until it has
  one. One that needs a permission goes in the framework's `client/access.ts` as well.
- A prop, a choice or what a block can hold now needs that block's view to read it. Nothing on the
  Swift side minds when it doesn't, so `modules/framework/test/drawn-props.test.ts` reads the views
  for each name. It can't tell whether what they draw is any good, so look at it in Bifrost Dev.
- An icon needs a drawing in `Icons.swift`.
- The guide to older Bifrosts says in two lines that nothing is later yet. Once something is,
  `tables.ts` puts in how to ask for it, from `modules/framework/tools/later-blocks.md`.

Nothing can be later until a release with the module host is out and has its row, as the baseline
goes up with `ui` until then and the generator refuses one that hasn't. Every release with the host
has the notice for a paused module, so a user whose Bifrost doesn't have what a module draws always
hears why.

Whatever came after the framework baseline is typed by the revision that brought it, so a block is
`undefined` until a module's minimum has it, and a prop, a choice, an icon or what a block holds is
one it asks for with `ifSupported`, which the SDK only has once there's something to ask about. The
harness refuses what the Bifrost it plays hasn't got.

What a module's build could never see stays refused for good, whatever else `ui` gains, and the
message says what to do instead:

- A number, a line or a list of options that takes a wider range, or a text with another cap, as a
  number is a number whatever its range. It wants a prop of its own. A range that ends at a cap
  marked `client` can go up with it, as a module reads the cap from `limits`.
- A required prop that can be left out, or an `exactlyOne` with another way out or none, as there's
  nothing to ask about a prop that isn't given. It stays as it was, or it's another block.

### A manifest and an older Bifrost

An older Bifrost holds a manifest to what it knew. A key, icon or model it doesn't know, or more
panels, permissions, hosts, `requires` entries or daily jobs than it has room for, reads as a later
Bifrost's when the manifest also has something in `requires` that it can't meet, and then the user
hears that the module is incompatible. With everything in `requires` met it's taken for a mistake,
and the user hears that the module is broken. So a new manifest key, icon or model, or anything over
a cap that went up, always comes with a revision in `requires` that the older Bifrost hasn't got.
There's no key an older one just ignores. What only describes a module has a home already: its
description and home page come from its GitHub release, and what built it can go in `module.js`,
which Bifrost doesn't read into.

`requires` names capabilities, never `core`, so a change that raises one of the core's three
(`manifestPanels`, `manifestPermissions` and `manifestRequires`) has to go out in a Bifrost that
gives some capability a new revision too, or there's nothing for such a module to require. Only the
most can go up this way. A lower minimum, a longer id, name or reason, or a `requires` revision
over 9999 is malformed to every Bifrost from before it, whatever the manifest requires.

What a manifest could hold when a release went out, it always can. The lengths of an id, a name, a
panel's id and a reason are in `core.json`, and the models `suggests` can name are `JobModel` in
`jobs.json`, so once a release has them, shortening a length or taking a model away is refused, and
a new model takes a revision of `jobs` for a module that names it to require. The app's own list of
models, `ModelChoice`, can still change as it likes: `JobModel.choice` in `Permissions.swift` says
what each name runs as, so when Bifrost retires a model it doesn't compile until someone picks what
the old name gets instead.

The base is the lock at a base commit, the one `--base` names, or `origin/main` where your branch
left it, or the main you're merging in while a merge has stopped on a conflict, rather than the
checkout's own, which a change could rewrite to match itself. The checkout's lock is just another
output then, which the plain run writes and `--check` checks, so a history edited by hand there only
makes it stale. A lock reads only when its history gives every item its entry has a revision from 1
to its entry's, and nothing else. The one gap it can't see is the revision at which a
block that held nothing began to hold something, as the entry doesn't say it once held nothing, so
there it's only the base that shows it.

### What a release promised

The base says which revision a change gets. What can't be taken away comes from what releases
shipped, whatever the base has, so a contract that has only ever been on main can still be put
right, and one that shipped stays safe even when main's own lock was changed by mistake.

`released/<name>/<revision>.json` holds each revision a release shipped, one file for `core` or a
capability at each revision, with the entry exactly as that release's lock has it:

```json
{
  "generatedBy": "...",
  "lockVersion": 3,
  "name": "slack",
  "entry": { "revision": 1, "...": "..." }
}
```

Every run compares the specs with all of them, not only the newest, and names the release that
shipped what's gone:

```text
capabilities/slack.json: the call slack.user is gone (2.0.0 shipped slack 1)
```

So say main raises `slack.history`'s limit from 50 to 60 and thinks better of it before the next
release. Going back to 50 is listed for review, as no release had 60, while 40 is refused, as 2.0.0
shipped 50. The revision still only goes up from the base, and it skips any number a release has
used for something else. An item's "since" is the revision a release first shipped it at, once one
has.

`--record-release` writes the files with the row, and nothing else ever does. These are the checks,
and where each runs:

| What has to hold | Where it's checked |
| --- | --- |
| Each revision a row names has its file, no file is there without a row, and each one's fingerprint is what its contents give | Every run, with nothing but the checkout |
| Every row and file the base has is still there, byte for byte | Every run with a base, so CI's and a local `--check` |
| Each row and file says what the lock at its release's tag says | Every run, for the tags that are here. A new row needs its tag here |
| No release is missing its row | Every run that takes something away from the base, opens an enum, loosens `ui` where a build can't see it, or changes the table, for the tags that are here, and `--check-release` for all of them |
| The specs keep everything any release tag's lock has, with or without a row | `--check-release` |

A record that's missing or altered stops the run rather than leaving a promise out. In a shallow
clone, any of those changes needs the newest row's tag, or any release's while there's no row, and
stops when it isn't there, saying to fetch the tags.

There's a gap between a release's tag and the PR that records it. CI closes it: its base step asks
GitHub which release tags there are and fetches any the table hasn't got. A PR that takes something
away meanwhile, opens an enum or loosens `ui` where a build can't see it waits for the record, the
push to main is checked the same way, and `--check-release` checks every tag before the next release
starts. Those are all the changes a release refuses, so nothing else has to wait. The one thing a
local run can't see is a tag nobody has fetched, so there it can say a change is unreleased when it
isn't, and CI, the push run and `--check-release` are what catch that.

### The seed and the one bootstrap

The lock was seeded on 16 December 2026 from the `version` and `since` the specs carried until
then: the core and every capability at 1, apart from jobs at 2, whose revision 2 brought the
`dailyCapInAll` and `dailyCapInAllRange` limits and the `bifrost-job-cap-reached` refusal, checked
against the commit that took jobs to 2 and the Swift that gives the cap and the refusal. Every
other item came in at 1. It was made in two steps from the specs without their markers, locking
them first without those three items and then planning the full specs against that, and doing it
again gives the same bytes. On 17 December 2026, before the lock reached main, the seed was
rewritten in place three times: when each limit's policy started keeping its kind, unit, `time`
and `reviewOnly`, when `discussSessions` stopped being `reviewOnly`, as Bifrost uses the ids it
remembers to hide Discuss sessions from modules, and when the surface started keeping the kind and
unit of each limit it names and the fingerprints stopped taking in orders nothing reads, which
moved the core's fingerprint too. Each time the fingerprints changed while every revision and
every item's history stayed as they were.

On 22 December 2026, with the lock still not on main, the reviewed lock moved on to the one step 2
ended with. It's lock version 3, and it adds `ui` at 1, takes `bifrost-data` to 2, which opened two
of its enums, and takes the core to 2, which gave it the most panels, permissions and `requires`
entries a manifest can have, while every other revision stayed as it was. Later that day, still
before it reached main, it took the core to 3, which gave it the lengths a manifest is held to and
the `manifest` mark on each of its caps, `jobs` to 3, which gave it the models a manifest can name,
and `slack` to 2, where a channel's and a user's id can run to 31 characters rather than 13. Then
`slack` went to 3, where a channel's id can start with any capital letter, as which channels a
module may read isn't the wire's to say. The framework 1 baseline moved with them. Last, the
`update` signal went from `ui.json` to `slack.json`, as it's about Slack and a release would have
fixed it where it was. That took no revision, and its history says it was always Slack's, as no
release had shipped it anywhere. After that `ui`'s entry started keeping whether a handler is given
a value and whether a text is cut to fit, which moved its fingerprint and nothing else, as a change
to either would have gone by without a word. Then `slack` went to 4 for `channel-not-readable`, a
chosen channel that's gone or isn't public any more, and the baseline with it. A module built for
`slack` 3 takes that code as it takes `call-failed`. This is the lock's SHA-256, which
`shasum -a 256 modules/protocol/wire.lock.json` gives at the commit that brings the lock in:

`7887afd39f1c3dc19b2e285479a7176d1c0d8e236f829dd964aa5fd5723339da`

A change to the lock before then needs a new digest here and in `src/run.ts`, once it's been
reviewed. These are the entries of the seed as 17 December left it, by revision and by the
fingerprint the lock gives them in its form today:

| Entry | Revision | Fingerprint |
| --- | --- | --- |
| core | 1 | `bbd0c6ee225fa40a1bbeb50ee3efd2d9b27352681abd72397667f376eea5280d` |
| storage | 1 | `118ac4e0025f036cae10d97506d141c469dd426c10922036e94c3479a163285b` |
| notify | 1 | `69d7b2c14a51e6a142649b4a2429d3e4ebd655ad4ad3709dbe75bf039a4a45d3` |
| bifrost-data | 1 | `bc80815e8d7d972bce0063ca48f1b503ec344cb05266d5fa30718e582ccdfe7d` |
| jobs | 2 | `1d09014b82db9535912127fcefef8586544d3e6973d4fb3782fc85d2720f4654` |
| discuss | 1 | `7d956e961fbcdef8793d7f6606258649a038d115fc1cce644b7f2de6c7227920` |
| slack | 1 | `b1f99028cbd76f0f3fbc8c6d89c7b4f8d7335431e7b41123971e3665971c290a` |
| links | 1 | `a4619a1f8fd2c6fdb994a0ca748e163148cdbd3d49d7f0c1396248340148db74` |

A test holds the lock to this table for good: an entry whose fingerprint is still the seed's still
has the seed's revision, any other has moved past it, and the three jobs items keep revision 2.

main had no lock before that, so the commit that brings it in is the one bootstrap: its base has no
`modules/protocol/wire.lock.json`, and that run takes the checkout's lock as its base and says so,
in the step summary too. It only does that when the base's tree has no protocol at all, no
`wire.lock.json` anywhere and no `core.json` beside a `capabilities` folder, which main had none of
before the lock and has always had since, and when the checkout's lock has the seed's SHA-256 above
(`seedSha256` in `src/run.ts`, which the test holds to this README), so the seed is the base and a
narrowing against it still shows. The digest alone can't show a base is from before the lock, which
is why the tree has to as well, and the tree is there even in CI's shallow fetch. Nothing else falls
back to it: a base that still has a lock somewhere, or the specs without one, is an error, whether
the change moved the protocol folder or the base lost the lock. The one way round it is a main that
lost the whole protocol folder, which a change would need to get past this check to do. A base that
has a lock is always the base, a missing lock counts only when git shows the base commit has no such
file, and a base, tree or lock git can't read is an error, so a shallow or failed fetch fails the
step rather than turning into a bootstrap. A local run with no `origin/main` uses the checkout's
lock too, but CI can't, as it has to name its base.

A change that moves this folder runs the generator with `--base-lock <path>`, the lock's path from
the repo's root as the base has it, in check.sh's capabilities step for that change, so the specs
are still checked against the history the base holds. The rows and the files in `released/` move
with it and are compared with the base's where the base had them, and the flag comes out again once
the move is on main.

### A worked example

Say slack is at 1 on main and you add `slack.search(query)`. You write it into `slack.json` with
its doc, `table` and examples and give `SlackService` the method, then run the generator, which
starts with:

```text
Checked the specs against wire.lock.json at origin/main where this branch left it (3f9c2a7b1d04).
slack 1 -> 2
  + the call slack.search (since slack 2)
  + slack.search's arg query (since slack 2)
Unchanged: core at 1, storage at 1, notify at 1, bifrost-data at 1, jobs at 2, discuss at 1, ...
```

and writes the lock with slack at 2, the catalogue with `bifrost.slack.search` at 2 and the docs'
Calls row ending "(since slack 2)". Running it again, or giving search an optional arg on the same
branch, still makes slack 2, and taking it all out again gives 1 back.

Had you also cut `slack.history`'s limit from 50 to 30, which 2.0.0 shipped, the run would write
nothing and say:

```text
capabilities/slack.json: slack.history's arg limit takes less than it did (2.0.0 shipped slack 1)
capabilities/slack.json: the limit slackHistory went down from 1–50 to 1–30 (2.0.0 shipped slack 1)
Nothing was written. A release shipped these, so put them back, or add what's new beside them.
```

so you keep the range, and where a call really has to work another way, add a new call beside it.

Now say another branch lands its own slack 2, `slack.reactions`, first. Bring your branch up to
date with main and run the generator again, so it plans against the new main: reactions keeps 2
and search moves to 3. If main went in without a conflict, or with Update branch, the plain command
does it, as your branch's last commit then has main in it.

If the merge stops on a conflict, which it usually does in `wire.lock.json`, don't pick either
revision by hand. Settle the specs first, keeping both changes, then take main's side of the lock
and of any generated file that conflicts, and run the generator:

```sh
git checkout --theirs modules/protocol/wire.lock.json
node modules/protocol/generate.ts
```

It sees the merge that's stopped and plans against the main you're merging in, so it should say
`slack 2 -> 3` and name "the main being merged in". It only does that for a commit `origin/main`
has, so a merge of anything else needs `--base` with the main it's going to. Commit the merge with
what it wrote, run `node modules/protocol/generate.ts --check` and push, so CI checks the result
against the new base. When you rebase onto `origin/main` instead, the plain command is right during
a conflict too, though main's side is then `--ours`.

When a call has to change in a way the rules refuse, add its replacement beside it and keep the old
one working through an adapter in the service, so installed modules get the same answers, defaults
and refusals. Don't clamp a value quietly to fit a new limit, don't reuse the name of a call or code
that's gone, and don't raise the framework number for one call, as that would turn away every
installed module, not just the ones that use it.

## The release table

`releases.json` records what each Bifrost release with the module host ships, so the CLI and the
docs can name a real release rather than guess one. It holds the framework 1 baseline, the
revisions every supported host has, and a row for each release, oldest first:

```json
{
  "baselines": { "1": { "storage": 1, "notify": 1, "jobs": 2, "...": 1 } },
  "releases": [
    { "bifrost": "1.8.0", "core": 1, "capabilities": { "storage": 1, "notify": 1, "...": 1 } }
  ]
}
```

Nobody types a row. Once a release is out, a small PR runs

```sh
node modules/protocol/generate.ts --record-release v1.8.0
```

which reads that tag's `wire.lock.json` with git, puts its core's and capabilities' revisions in the
table in release order, writes a file in `released/` for each revision no release had shipped yet,
and then everything made from them, so fetch the tags first. A release that was missed gets its row
the same way later, before or between the others, and no other row or the baseline changes with it.
The command refuses a tag that already has its row, a table with a row no tag here backs or one its
tag's lock disagrees with, and a tag with no lock it can read. A tag whose tree has no
`wire.lock.json` came before the lock, when no Release build bundled the host, so v1.7.0 and every
tag before it needs no row. When the protocol folder has moved since a release, its tag still has
the lock where the folder was then, and the command reads it there: in the one folder of the tag's
tree with a `wire.lock.json` beside a `core.json` and a `capabilities` folder, leaving out the test
fixtures inside it.

The baseline is set by hand and reviewed, like the lock's seed, as it's what the first release with
the module host really ships (user decision, 2026-12-17). Until that release has a row it can move,
down as well as up, as long as no release that's out is missing its row, and today it's the lock's
revisions. A new block, prop, choice or icon takes it up with `ui` until then, as there's no release
for it to be later than. Once there's a row it has to match the first row and never changes again,
so the npm SDK that ships with that release already carries the right baseline. A missed release
that comes before the row the baseline froze with has to match it too, as the baseline can't move,
so a mismatch there is refused for someone to look into.

Both commands check the table with the specs, and refuse it, writing nothing and saying what to do
about each problem, when

- a row the base has is gone or changed, using the same base as the lock, so a branch can't rewrite
  what main recorded;
- the rows aren't in release order, comparing versions by number, so 1.10.0 comes after 1.9.0;
- a row or the baseline has a capability above the lock's revision, or one the lock doesn't have,
  or a core above the lock's;
- the baseline doesn't match the first row, or it changed after the base had a row;
- no release is out and the baseline is below something `ui` has to draw with;
- a row's tag is here and its lock says something else, or has no lock at all. CI's checkout is
  shallow, so its base step also fetches the tag of each row the table names, which holds every
  row to its tag before it can reach main, and stops on a row whose tag isn't there. It fetches the
  tag of each release since the first row that has none too, or the newest while there's no row.

What the files in `released/` have to be is in "What a release promised".

The Release workflow's check job runs `node modules/protocol/generate.ts --check-release` with the
full history. It holds every row to its tag, and every release tag whose tree has the protocol's
`wire.lock.json`, wherever the folder was then, has to have its row, so the first, a middle or the
newest release with the module host can't go unrecorded, and it gives the command that adds each
one. It holds every file in `released/` to its tag as well, and the checkout's own contract to every
tag's lock, so a release can't take away what an earlier one shipped. Releases with the host start
at the first such tag, so a later tag with no lock, or with a lock it can't place, fails it too, for
someone to look into rather than passing as a release from before the host. While no tag has the
lock, the release about to start is the first with the module host, which can start before it has a
tag, so it also checks the baseline is what that release ships. A shallow clone fails it, as it
can't see every tag. A dry run of the workflow passes `--dry-run`, which shows the same refusals as
warnings and carries on, as it rehearses the build rather than releasing.

The app never names a release (user decision, 2026-12-17). A build only knows the releases before
it, which never have more than it does, so a refusal there could never name one that helps:
`HostInventory.current` carries no rows, and every refusal keeps the general text, with the detail
in the Event log. The table goes into the catalogue and the docs instead, for the module CLI and
for people. Wherever they name a minimum release, it's the first row that meets every requirement
together, which the release check's complete history proves, and where no row does, as for
anything newer than the last release the SDK knows, they keep the general text rather than guess
one.

## The SDK's catalogue

`modules/framework/src/client/generated/catalogue.ts` lists each call `bifrost` hands a module by
its path, such as `bifrost.slack.history`, which is its spec's `sdk` and its client name, with its
wire name, its capability, the revision that brought it, each of its args in the order the client
takes them, with the revision that brought it, whether it can be left out and whether it goes in
the `{ }` group, and the permission it needs. Then it lists each capability's title, its spec's
or its name when the spec has none, and its revision and permissions, each with the revision that
brought it, so one with no calls, such as links, still says what it lets a module ask for. Last
comes the inventory, what a build made from these specs hands every module on its code line: each
capability's revision with each call's wire name and the arg keys Bifrost takes for it, sorted,
and then the release table's baseline and rows. The revisions come from the lock, so the
catalogue is the history a module author's tools read: the SDK, the host's inventory and the
CLI's diagnostics.
`catalogue.json` beside it holds the same for tools that don't read TypeScript, and the
framework's `catalogue.test.ts` checks every path against the `bifrost` that `client/calls.ts`
puts together by hand, so `bifrost.sessions` sends `sessions.list` and `bifrost.job` sends
`llm.job` with the args the catalogue lists. It also holds the catalogue, its JSON copy and the
harness's `hostInventory` to `wire.lock.json`, each call and arg at the revision the lock says
brought it, and Heimdall's `HostInventoryTests` holds `HostInventory.current` to the catalogue's
inventory, the lock and the router's generated calls.

The module compiler reads the catalogue through the framework's `build/compiler/sdk.ts`, which
puts each path's call on `bifrost` or the object the path names and takes the framework baseline,
each permission with the revision that brought it, and the release rows as they are, so a call
the specs add needs nothing changed there. It checks a module against `ModuleClient`, the type
`client/module-client.ts` gives `bifrost`, whose built declarations it replaces in memory with
ones made for the module's minimums.

## The baseline and the client

The framework baseline is what every Bifrost a module can run on has, by each capability's
revision. The generator makes the client against releases.json's frozen framework 1 baseline, so
a revision that rises in the lock after the first release with the module host doesn't move the
SDK's baseline above what that release's hosts have. Only a table with no baseline at all, as a
test's own can be, falls back to the lock's revisions. Today the baseline equals the lock, so
nothing is above it and every call on `bifrost` is direct. A call whose capability brought it
after the baseline is emitted behind a presence check: each `<name>Calls(call, support)` spreads
it in only when `support.has(wire)` says the host lists
it, so the key isn't there at all otherwise and TypeScript types the member as optional. The
framework's `client/support.ts` reads the inventory from `__bifrostEnvironment` once, assumes
`baseline.ts` when there's none or its schema is one it doesn't know, and gives `bifrost.host`
its `revision()`. The client reads `baseline.ts` and never the catalogue, so a module's bundle
carries nothing meant for tooling. The emitter tests make the goldens against a baseline with the
fixture's notes at 1, so `client-notes.ts.golden` shows a call above it, and the framework's
`test/fixtures/generated` holds copies of that file and `client-baseline.ts.golden`, which its
client tests and types check run.

A field that came after its type is optional in the client while it's above the baseline, with the
revision that brought it in a comment, so a module has to ask whether it's there. A whole new type
has no such fields, as whatever answers with it has all of it, and neither does a type an arg takes,
which can't gain a field.

An arg that came after its call is a later option, which a host that has the call may not take.
The generator hands such a call out through `withOptions` from the framework's
`client/options.ts`, so `bifrost.slack.history.withOptions('cursor')` gives the same function
back, typed to take cursor, when `support.hasArg(wire, 'cursor')` says the host takes it, and
`undefined` otherwise, without making a call. Each such call gets four types, all type aliases,
so a spec type with one of their names fails to compile rather than merging into it:
`<Name>Later`, every later option with the revision that brought it, `<Name>Options`, every
option it takes, `<Name>Call<P>`, the call taking the later options in P, which `Gated` types as
`never` only for the later options the baseline doesn't have yet, and `<Name><P>`, an
intersection of that call and its `withOptions`, where `<Name>` is the capability and the client
name in Pascal case, such as `SlackHistory`. It's an intersection rather than an interface because
TypeScript compares two instances of one interface by P alone, and the call `withOptions` hands
back wouldn't then fit where bifrost's own is asked for.

`<Name>Later` only grows, whatever the baseline, so once a later framework's baseline has an
option, the call takes it directly and `withOptions` still names it, and a module's guard for it
keeps compiling. `support.hasArg` also answers true for an arg the baseline lists for the call,
so that guard always gets the call back. A later option has to be in the call's `{ }` group, and
the generator refuses one by position with the two lines `capabilities/<name>.json: <wire>` and
`Move "<arg>" into the options object. Later arguments must support withOptions().` A call with
no later options, which is every real call today, is emitted as it was, so the real client doesn't
change until a spec gains one.

The emitter tests prove it on `test/later.ts`, the good fixture one step on, where slack.history
takes cursor from slack 2 and since from slack 3, slack's messages have reactions from slack 2, and
board.cards takes limit from board 2, against a baseline with slack and board at 1. Golden copies of
that step's slack and board clients and catalogue are named `later-*.golden`, and its slack client
and baseline made against baselines with slack at 2 and at 3 are `later-at2-*` and `later-at3-*`.
The framework's `test/fixtures/generated` holds copies of them for its client tests and type tests,
which the `framework:types` and `framework:types-exact` projects check with
`exactOptionalPropertyTypes` off and on, and `baselines.test.ts` type-checks one author's unchanged
code against the slack clients at all three baselines.

On the host side, `not-available-yet` is only ever sent by a build with no call services, which no
build with a host is, so a module sees it from a hook and not from Bifrost. The docs' row for it
says only the first part, as that's the part an author acts on.

## What a new call costs

Say a capability needs a new call. You write it into the spec with its doc, its `table` and at
least two examples, add its method to the capability's service with a test, and, when its sample
answer is custom, answer it in `<Name>Samples.swift` and `testing/samples/<name>.ts`. Then one run
of the generator writes the parse, the protocol method the service has to implement, the answer
types, the client function, the harness's parse and checks, the examples, the docs' Calls table,
the catalogue and the lock, and the compiler won't build until both the service and the sample
answer the call.

Heimdall needs nothing else for a call with no target, or with a Slack channel as its target: the
router reads every call through the generated `ModuleCall`, asks the run's `CallPolicy` about it
and hands it to the capability's service in `CapabilityServices`, so it knows no call by name, and
the compiler asks for the new method on the capability's fake in the router test too. A target of
any other permission is refused until Bifrost knows where the targets the user chose for it live,
as `hasTarget` in `HeimdallCore.swift` and `CallPolicy.sample` answer false for every permission
but slack-read, so both need telling. On the framework's side `parseCall`, `callPermissions`,
`refusalTexts`, `refusalCodes` and `limits` come from the generated index files, so the call only
needs its place in `sampleAnswers` in `testing/sample.ts`, and in `bifrost` in `client/calls.ts`
where that capability's calls are listed one by one, which the catalogue's test holds to the path
the catalogue gives it. Any type or enum the spec gains needs exporting from `client/calls.ts` and
`client/index.ts`, so an author can name what a call gave them, and a framework test fails for one
that isn't. The harness checks a call's target with
`channelOf` in `testing/call-args.ts`, which is written by hand, so a new call that reads a channel,
or names any other target, needs it there too.

A sample answer has to be read on both sides as well: `parse` in `SampleData.swift` reads it for
Use sample data, and `build/sample-data.ts` has a check for each call, so the framework doesn't
compile until a new one has its own.

A brand new capability needs a spec, its place in `core.json`'s list (and any new refusal code in
`refusalOrder`), a service that the core makes and adds to its lifecycle, and a sample, generated
or hand-written. `CapabilityServices` gets a field for it from the spec, so the compiler won't
build until the core's `services` and `CapabilityServices.samples` hand it its service and its
sample. What the service needs from the rest of the app comes through a closure on
`HeimdallLinks`, which never gets a default, as one with a default compiles without the shell ever
filling it in, and the real app would answer with nothing. A service with a sign-in of its own has a
"not connected" code of its own too, and that has to go in the list in
`modules/framework/src/client/refusals.ts`, or a hook goes on showing what it read after the user
disconnects.

You needn't remember all that, as a run that adds a call or a capability ends with the files it
still needs changing by hand. It can't tell which you've already done, so it names them each time
until the change is on main.
