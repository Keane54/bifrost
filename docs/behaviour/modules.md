# Modules: behaviour

A module is an add-on panel that someone writes in JavaScript: a manifest, `bifrost-module.json`,
and one bundled script, `module.js`, that draws one or more panels with Bifrost's own building
blocks. Bifrost runs each module in a process of its own, the module host, which is sandboxed so
the module can't read your files, reach the network or start a program, and it draws the module's
panels itself, so they look and behave like any other panel. Heimdall is the part of Bifrost that
sits between a module and everything else: it starts and watches the host, checks everything the
module sends before any of it reaches the screen, and passes your clicks and typing back.

A module gets onto Bifrost in one of two ways. You can install it from a GitHub release or a
folder, and Bifrost keeps its own checked copy of the two files and offers each update as it comes.
Or, while you're writing one, you can load it from its folder in Developer mode, and Bifrost runs it
straight from there, reloads it whenever you rebuild and can feed it sample data. Both work in
Bifrost Dev once its module host is built, and in the Release app, which carries its own. This page
covers where a module can run, the manifest, installing, updating and going back, Developer mode and
the author's tools, how a module's panels run and what they say when something goes wrong, what a
module can ask Bifrost for and the permissions that guard it, reading Slack, opening links, and the
caps Heimdall keeps. The explainer page `docs/explainers/heimdall.html` shows how the pieces
fit together, Settings > Modules has its own section in `docs/behaviour/settings.md`, and the files
Bifrost keeps for modules are in `docs/behaviour/stores.md`. For writing a module, from the
scaffold to a release, see `docs/writing-modules.md`.

The code is in `Heimdall`. `Model` holds the rules: the manifest and its version, the permissions,
the calls, with the code generated from each capability's spec in `Model/Capabilities`, the shadow
tree, the block schemas, the caps, the notices, GitHub repos and releases, sample data, the link
rule (`LinkRule` and `LinkHost`) and, in `Model/Slack`, Slack's ids, messages, sign-in and budget.
`Services` holds the runtime, the call router, the core that keeps each module's grants and
records, a service for each capability in `Services/Capabilities`, the stores and the folder reads,
the code host that reads GitHub (`GitHubReleases`), the installer and `InstalledModules`, which
installs, checks, updates and goes back, and in `Services/Slack` the Slack connection
(`SlackAccount`), the keychain item that holds its tokens (`SystemKeychain`) and the reader that
reads channels for the modules (`SlackReader`). The specs themselves are in `modules/protocol`
("Specs and services" below).
`UI` holds the hub, Heimdall's panel, the mirror tree, the frame clock and the building block views.
The host itself is the `bifrost-module-host` product (`BifrostModuleHost`), and the protocol, the
sandbox profile, the self-test and the exit codes it shares with Heimdall are in
`BifrostModuleHostCore`. `CleanSpawn` and `ProcessChannel` in `BifrostFoundation` start the host and
talk to it (`docs/behaviour/process.md`), and `FolderWatcher` there watches a dev module's folder.
The check app in `tools/module-host-check` runs the real host the way Heimdall does, since the test
sandbox can't run one. Its test modules, in `modules/host-check`, are the ones the hands-on tests
use, and they're built with the module framework in `modules/framework`, as an author's module is.

## Where a module can run

A module only runs in a build that has a module host, and every start checks that again.

- Bifrost Dev finds its host through the `BifrostModuleHost` key of `Config/Debug-Info.plist`,
  which names `.build/module-host/bifrost-module-host`. `scripts/build-module-host.sh` builds it
  there and signs it ad hoc with the hardened runtime, and it only counts while that's an absolute
  path to a file Bifrost Dev can run and not a link (`ModuleHostPath`). Bifrost Dev looks once, as
  it starts, so a host built while it runs needs a restart, and until then Settings > Modules says
  "This build has no module host. Run scripts/build-module-host.sh, then open Bifrost Dev again."
- The Release app carries its own host in `Contents/Helpers/bifrost-module-host`, which the release
  build puts there and the sign job signs with the rest of the app (`docs/release.md`). It never
  reads the key, so nothing outside the signed app can point it at another host, and `Contents` and
  `Helpers` have to be real folders rather than links. A Release app whose host has gone missing
  says "This copy of Bifrost is missing its module host, so download Bifrost again to use modules."
  in Settings > Modules.
- A build with no host it can run never opens or creates `Modules/`, never checks for updates and
  never talks to GitHub or Slack for a module.
- Only one copy of Bifrost at a time runs modules on a support folder, so two can't undo each
  other's permissions. A second copy gives way to the first and ends. One that finds no other copy
  of the app, or that can't take the lock on `Modules/.lock` at all, is like a build with no host
  until it's opened again, and Settings > Modules and any module's panel in the layout say why
  (`Modules/.lock` in `docs/behaviour/stores.md`).
- An installed module runs whenever there's a host, with Developer mode on or off (user decision,
  2026-12-07).
- A module loaded from a folder, a dev module, also needs Developer mode, which is a switch in
  Settings > Modules, stored as `developerMode` in settings.json and off by default.

Both kinds share one list, with the installed modules first in the order they were installed and
then the dev modules while Developer mode is on. An id belongs to one module at a time, as Heimdall
keeps grants, storage and jobs by id alone. So an install refuses an id that a dev module has, even
while Developer mode is off and the dev module isn't running, and a Load refuses an id that's
installed or still being installed.

## The manifest

Every module, however it arrives, is the same two files held to the same rules (`ModuleFolder` and
`ModuleManifest`). The folder or the download is untrusted, so Bifrost reads both files with a cap,
never follows a link to either of them and never runs anything from them: `module.js` only ever
goes to the sandboxed host.

The manifest holds these keys and no others:

- `framework`: the whole number 1. A higher number is newer than this Bifrost can run, and a lower
  one, a missing one or one that isn't a whole number counts as older.
- `id`: 2 to 40 lower-case letters, digits and hyphens, starting with a letter, and not `bifrost`
  or `heimdall`.
- `name`: 1 to 40 characters on one line, with no hidden characters, not blank, and not Bifrost or
  Heimdall in any case, so a notification or a heading can't pass for one of Bifrost's own. Both
  checks first take out every character that draws as nothing (white space, line breaks, format
  characters such as joiners, the blank braille pattern and the Hangul fillers), so "Bifrost" with
  one of them added is still refused, and a name, title or reason made only of them is blank. A name
  also can't read as one of the side bar's own buttons (`BuiltInNames`, such as Overview, Event log,
  Daily update or Settings), checked the same way, as a module's panel button would then have a
  tooltip that's exactly the built-in one. Nor can one that goes on from such a name with a space
  and then a dash, as "Daily update - not sent" would read as that button's dot tooltip, while
  "Settings-sync" is fine. The framework's build refuses the same names. A module that took one of
  these names before the rule came in keeps running until an update or a Reload brings a new
  manifest, which refuses it (user decision, 2026-12-09).
- `version`: `MAJOR.MINOR.PATCH`, each part a whole number up to 999999 with no leading zero, then
  optionally a `-` and dot-separated identifiers of letters, digits and hyphens, 40 characters in
  all and no `+` build part. An identifier can't be empty, and one made only of digits can't start
  with a zero. Versions compare the way semantic versions do, so `1.10.0` is newer than `1.9.0` and
  `1.0.0-beta` comes before `1.0.0`.
- `panels`: one to eight panels, each with an `id` of 1 to 30 lower-case letters, digits and
  hyphens, which no other panel of the module has, a `title` of 1 to 40 characters with no hidden
  characters that isn't blank, and optionally an `icon`. The icon is one of `check`, `x`, `copy`,
  `plus`, `info`, `list`, `eye`, `activity`, `gauge`, `puzzle`, `message-square` and
  `chevron-right` (`ModuleIcons.names`), and a panel with none shows the puzzle piece.

No character in a name, a title or a reason can carry more than four combining marks, as a pile of
them hangs far enough below its line to paint over the next one, and real text doesn't stack that
many.

Four more keys are optional:

- `permissions`: a list of up to 32 things the module asks for, each as `{"id": …, "reason": …}`,
  with an id (see "Permissions"), the author's reason in 1 to 200 characters on one line with no
  hidden characters, not only spaces and no quote mark (`"`, `“`, `”`, `«` or `»`), as the approval
  shows it in quotes, and each id at most once. Leaving the list out asks for nothing.
  `"optional": true` says the module works without that one, and it's the only value the key takes.
  Such a permission gets a switch in the approval, and one this Bifrost doesn't know stops nothing
  (see "What a module requires"). 32 is well past the 9 there are, so a module can ask for ones a
  later Bifrost adds. `llm-jobs-auto` needs `llm-jobs` in the same list, and one that isn't
  optional needs an `llm-jobs` that isn't either. `open-links` alone can add `hosts`, a list of 1
  to 10 host patterns, each once, that "Links" describes, and leaving it out means every link asks.
- `suggests`: what the module would like for its module jobs, `{"model": …, "dailyCap": …}`, with
  either key left out. The model is `opus`, `sonnet` or `haiku`, and the cap a whole number from 1
  to 500. The approval shows both on `llm-jobs`, and Settings > Modules can override them.
- `requires`: the lowest revision of each capability the module can't do without, such as
  `{"slack": 3}`. It's an object with 1 to 32 entries, each named like an id (2 to 40 lower-case
  letters, digits and hyphens, starting with a letter) with a whole number from 1 to 9999, so `{}`
  is refused rather than read as nothing, and a module that runs on every Bifrost of its framework
  leaves the key out. 32 is well past every capability there is. A name this Bifrost doesn't know
  isn't a mistake in the file, as a newer module can need a capability an older Bifrost has never
  heard of. Too many entries is said before any one entry is checked, and of two bad entries the
  first in sorted order is named, with its key shown as an unknown key's is.
- `codeSha256`: the SHA-256 of `module.js` as 64 lower-case hex characters. When it's there,
  `module.js` has to hash to it. An install needs it, so every start can check Bifrost's copy, and a
  dev module can leave it out.

Any other key, at the top, in a panel, in a permission or in `suggests`, is refused with its path,
such as `panels[1].width`, so a misspelt key is named instead of being quietly ignored. Bifrost
writes the path itself, the author's key keeps only ASCII letters, digits, `-`, `.` and `_` with
anything else shown as `?`, an empty key shows as `""`, and the whole path is cut at 60 characters.
Of two unknown keys at one level the first in sorted order is named, and a top-level key is named
before one inside a panel, so the answer never changes from one read to the next.

A module can come from a later Bifrost than this one, so a key, an icon or a model this Bifrost
doesn't know is only a mistake once everything else has been looked at, and so are more panels,
permissions, hosts or `requires` entries, or a higher daily cap, than the most given above. The
whole manifest is read first, and anything malformed in it is refused by name. If the only odd
things are ones a later Bifrost could have added, and the module asks for something this build
doesn't have, the module is incompatible rather than broken (see "What a module requires"), and
otherwise the first odd thing is named as the table below says.

The framework goes first, so a module built for another version hears that rather than something
about a key it doesn't know yet. Then come the keys at every level, then the values in the order
above, with the version and the code hash last. The file has to be one JSON object that nests no
more than 16 levels deep and is no bigger than 1 MiB, as no manifest comes close to that.

`module.js` has to be a plain file of at most 4 MiB that isn't empty and is UTF-8 text. A FIFO or
anything else that isn't a plain file is refused as unreadable without waiting on it, and a file
over the cap is refused before it's read in. Neither file can be a link, not even one to a file in
the same folder or to one that's gone, as Bifrost opens both without following links, though the
folder itself can sit behind one, as a `~/dev` often does. Both come from one open folder, so they
can't come from two places if the folder moves halfway through.

These are the refusals of the two files (`LoadRefusal` and `ManifestRefusal`). Settings shows them
under Load from folder… or Install from folder…, and the install dialog shows them for a release:

| Refused | Text |
| --- | --- |
| No manifest | That folder has no bifrost-module.json. |
| No code | That folder has no module.js. |
| Manifest isn't JSON, too deep or too big | bifrost-module.json isn't valid JSON. |
| Bad id, or `bifrost` or `heimdall` | bifrost-module.json needs an id of 2 to 40 lower-case letters, digits and hyphens, starting with a letter. |
| Bad, blank or reserved name | bifrost-module.json needs a name of 1 to 40 characters, with no hidden characters. |
| A name that reads as one of the side bar's buttons | bifrost-module.json can't use the name of one of Bifrost's own panels: \<name\> |
| Bad panels | bifrost-module.json needs one to eight panels, each with its own id of 1 to 30 lower-case letters, digits and hyphens, and a title of 1 to 40 characters. |
| A panel icon Bifrost doesn't have | bifrost-module.json gives a panel an icon Bifrost doesn't have. |
| No version, or a bad one | bifrost-module.json needs a version like 1.2.0. |
| Bad permissions, a repeated one or more than 32, a reason with a quote mark, or an `optional` that isn't `true` | bifrost-module.json needs up to 32 permissions, each declared once, with a known id, a reason of 1-200 characters, and optional only ever true. llm-jobs-auto needs llm-jobs too, and can't need it when llm-jobs is optional. |
| A permission this version doesn't know that isn't optional, in a folder you load in Developer mode | This module asks for a permission this version of Bifrost doesn't support: \<id\> |
| Bad suggestion | bifrost-module.json suggests only supports opus, sonnet or haiku models, with a daily cap from 1-500. |
| `hosts` on anything but `open-links`, or a list that isn't 1 to 10 good patterns, each once | bifrost-module.json can only list hosts on open-links, with 1 to 10 domain names such as example.com or *.example.com. |
| `requires` that isn't an object with at least one entry | Invalid requires in bifrost-module.json. Expected a non-empty object, e.g. {"slack": 1}. |
| `requires` with more than 32 entries | requires supports up to 32 capabilities. |
| A `requires` entry whose name isn't like an id | \<path\>: Invalid capability name. Use 2&ndash;40 lowercase letters, digits or hyphens, starting with a letter. |
| A `requires` entry whose revision isn't a whole number from 1 to 9999 | \<path\> must be an integer from 1 to 9999. |
| A code hash that isn't 64 lower-case hex | bifrost-module.json needs codeSha256 to be 64 lower-case hex characters. |
| A key Bifrost doesn't know | bifrost-module.json has a key Bifrost doesn't know: \<path\> |
| Newer framework | This module needs a newer version of Bifrost. |
| Older framework | This module was built for an older version of Bifrost. |
| module.js over 4 MiB | module.js is bigger than 4 MB. |
| module.js isn't UTF-8 | module.js isn't UTF-8 text. |
| module.js is empty | module.js is empty. |
| `module.js` doesn't hash to `codeSha256` | module.js doesn't match the codeSha256 in bifrost-module.json. |
| Either file is a link | bifrost-module.json and module.js have to be plain files in the folder, not links. |
| The folder or a file can't be read | Bifrost couldn't read that folder. |

### What a module requires

Each build of Bifrost knows which capability revisions it implements, its host inventory, and a
module's `requires` is held to it before any of the module's code runs. The inventory gives each
capability's revision, the calls it answers and its limits, such as how long a job's prompt can be,
so a module reads a cap from the Bifrost it's on instead of the one its SDK was built with.
The check is made at an install, a Load, a Reload, an update, a Go back and every start, for
installed and dev modules alike. Whether this build has a capability is a fact about the build
alone, separate from the permissions you've allowed and from whether Slack is connected, which every
call still answers for itself. A permission this build doesn't know counts the same way when the
module can't do without it, whatever `requires` says. An optional one it doesn't know stops nothing:
the module installs and runs, there's nothing to ask you about it, and the Event log says once that
"\<id\>: \<permission\> is optional and isn't available in this version." In Developer mode an
unknown permission is most likely a typo, so a Load or a Reload names it instead, unless the
module's `requires` isn't met either. A pair of files that's broken says so first, as does an
install or update with no `codeSha256` or a release whose tag isn't its manifest's version, and only
a good pair is held to the inventory.

| When | It says | What stays |
| --- | --- | --- |
| Install or Load | Incompatible with this version of Bifrost. | Nothing is asked or written |
| Update | \<new version\> is incompatible. Keeping \<installed version\>. | The installed version with its folder, record, permissions and data. The row keeps the refusal while that version is the one on offer, so the checks don't offer it again until Bifrost starts again |
| Reload of a dev module | Incompatible with this version of Bifrost. on its row | The version that was loaded, which keeps running |
| Go back | Previous version incompatible with Bifrost. | The version that runs |
| A start, such as after going back to an older Bifrost | Incompatible with this version of Bifrost. in its panels and on its row, with no button | The module's record, so it runs again on a Bifrost that has what it needs. No host starts |

A module that needs a capability this build doesn't have at all gets the same text as one that needs
a later revision, as a capability's name doesn't belong in the message. None of them names a release
or tells you to update, as a build only knows the releases before it, which never have more than it
does. The Event log says "\<id\> \<version\> is incompatible with this version of Bifrost." each
time, with why under it: every unmet requirement in name order as capability@revision with what this
build has of it, such as "finder 1.5.0 incompatible. Requires github@1 (unavailable), slack@3
(available: 2)." or "notes 2.0.0 incompatible. Asks for calendar-read (unavailable)." It names 32 of
each at most and then says how many more there are. The stores never check `requires` when they
open, so a record a later Bifrost saved stays through a downgrade. A version that starts closes the
line about a start, and one about an update stays until the update can be taken or isn't on offer
any more.

### Going back to an older Bifrost

A module a later Bifrost installed or loaded can be in a form this one can't read at all, such as
one with a new kind of source. Bifrost keeps it exactly as it was, with its files, its storage and
what you allowed, and never runs any of it. Its row in Settings > Modules says "This version of
Bifrost can't use this module. It's been kept as it was." with only Remove, its panels say what an
incompatible module's do when that much can be read, and nothing else can take its id meanwhile.
What you answered about a permission this Bifrost doesn't know stays too, so back on the later one
the module is just as you left it. `docs/behaviour/stores.md` has the rules.

### Releases with the module host

Each Bifrost release that bundles the module host gets a row in `modules/protocol/releases.json`
once it's out, with the revision of the core and of each capability it ships, read from that
release's `wire.lock.json` by `node modules/protocol/generate.ts --record-release <tag>`, so nobody
types one. Releases up to v1.7.0 came before the lock, when modules only ran in Bifrost Dev builds,
so they have no row. The framework 1 baseline is what every supported host has, which is what the
first release with the module host really ships, so it has to match that release's row and never
changes after it. The Release workflow won't start a release while any release that bundles the
host has no row, or while a release after the first of them has no lock to read one from.

<!-- generated:releases -->

| Bifrost | core | storage | notify | bifrost-data | jobs | discuss | slack | links | ui |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Framework 1 baseline | - | 1 | 1 | 2 | 3 | 1 | 4 | 1 | 1 |
| 2.0.0 | 3 | 1 | 1 | 2 | 3 | 1 | 4 | 1 | 1 |
| 2.0.1 | 3 | 1 | 1 | 2 | 3 | 1 | 4 | 1 | 1 |
| 2.1.0 | 3 | 1 | 1 | 2 | 3 | 1 | 4 | 1 | 1 |

<!-- /generated:releases -->

## Installing a module

Settings > Modules has Install from GitHub… and Install from folder… in any build with a host.
An install always asks in Heimdall's panel, even for a module that asks for no permissions, so you
see its name, version and source before anything of it runs (user decision, 2026-12-07), and
nothing is written until you say Install.

### From a folder

Install from folder… opens the system's folder picker as a sheet, with "Choose the folder that
holds bifrost-module.json and module.js. Bifrost installs its own copy of both." and Install as its
button. Bifrost reads both files as "The manifest" describes, needs `codeSha256` in the manifest,
and keeps the folder's path as the module's source, so Check for updates can read the folder again
later (user decision, 2026-12-07). The module only ever runs from Bifrost's copy, never from your
folder.

### From a GitHub release

Install from GitHub… opens a dialog that asks for the repository. It takes `owner/name`,
`github.com/owner/name` or `https://github.com/owner/name`, with white space around it, a trailing
slash, a `.git` or both, and anything else is refused with "That isn't a GitHub repository. Use
owner/name or a github.com link." before anything is asked of GitHub. Typed or pasted text loses
its hidden characters as it goes in. Install reads the repo's latest release and gets its two files
ready, with "Looking for the latest release…" and then "Downloading…" under the field. A refusal
keeps the dialog open with the reason and gives the field the focus back, and once the files are
ready and checked the dialog closes and Heimdall's panel asks. Esc and Cancel close the dialog even
while it's working, as nothing's installed before that answer, and a click on the backdrop closes
it unless it's working.

A release has to follow three rules (user decision, 2026-12-07), and the release workflow that
`pnpm create @bifrost-modules/module` gives a new module follows them for its author
(`modules/framework/guides/releasing.md`):

- Its tag names the manifest's version, as `v1.2.0` or `1.2.0` and nothing else, so Bifrost can see
  an update from the tag alone, without downloading anything.
- `bifrost-module.json` and `module.js` are attached to it under exactly those names, and GitHub
  has a checksum for each, which it gives every file uploaded since June 2025. Bifrost holds each
  download to its checksum, and to its cap by the bytes that arrive, whatever size GitHub claims.
  Any other file on the release is ignored.
- The manifest gives `codeSha256`.

Before it downloads anything, Install also reads the repo's numeric id, which GitHub keeps with the
repo through a rename or a move to another owner, so a repo made later under the same name has
another one. Bifrost records the id, and the commit the tag points at, peeling an annotated tag
through at most two levels, so it can tell later if the repo has been swapped or the tag moved. The
release's notes, cleaned of hidden characters and cut to 4,000 units at a whole character, are what
an update's approval shows.

Bifrost reads GitHub through its API (`GitHubReleases`, `GitHubWeb` and `GitHubCLI`):

- First over plain HTTPS to `api.github.com`, with no login, no cookie and the API version
  `2022-11-28`. A read of GitHub's JSON has 30 s, and a download of one of the two files has 2
  minutes, its redirects included, as a 4 MiB `module.js` would need a steady connection to arrive
  in 30 s. A download may follow GitHub's redirects, up to three, only over HTTPS and only to
  `api.github.com`, `github.com`, `objects.githubusercontent.com` and
  `release-assets.githubusercontent.com`. Every other read refuses a redirect.
- A 404 on the latest release asks for the repo itself: a repo that's there means it has no
  release yet, and one that isn't is private or missing. A private or missing repo, and GitHub's
  rate limit (403 or 429), are tried again through `gh api` when there's a `gh`. `gh auth status`
  can fail for a login that works, so it only decides what you hear when `gh api` fails too: signed
  out, that's the first refusal, unless `gh` got a 404 of its own. `gh` always gets `--hostname
  github.com`, so a `GH_HOST` in your environment can't send the read anywhere else, and it runs in
  the support folder as every `gh` call of Bifrost's does. Its reads get the same limits, 30 s for
  JSON and 2 minutes for a file, and `gh auth status` gets 30 s.

| Refused | Text |
| --- | --- |
| Not a repo | That isn't a GitHub repository. Use owner/name or a github.com link. |
| Private or missing, with no `gh` login | Bifrost couldn't find that repository. If it's private, sign in to gh in Terminal and try again. |
| `gh` can't see it either | Bifrost couldn't find that repository, and your gh login can't see it either. |
| No release | That repository has no releases yet. |
| A file missing from the release | The latest release needs both bifrost-module.json and module.js attached. |
| No checksum for a file | GitHub has no checksums for the latest release's files, so Bifrost can't check them. Upload them to the release again. |
| A download that doesn't match its checksum | A downloaded file doesn't match its checksum, so Bifrost didn't use it. |
| A tag that isn't a version | The latest release's tag, \<tag\>, isn't a version like v1.2.0. |
| A file over its cap | A file in the latest release is bigger than Bifrost allows. |
| Rate limited | GitHub is limiting requests from this Mac, so try again later. |
| No connection, or out of time | Bifrost couldn't reach GitHub. Check your connection and try again. |
| Anything else, such as an answer that doesn't parse or a refused redirect | GitHub sent an answer Bifrost couldn't read, so try again later. |

A tag in a refusal shows only its ASCII letters, digits, `-`, `.` and `_`, the rest as `?`, cut at
40 characters.

### The approval and the install

Heimdall's panel asks "Install \<name\>?", with the module's id and source under the heading, the
tier badge, and "Version 1.2.0 from github.com/owner/name." followed by "It asks for these
permissions, and you can remove any of them later in Settings > Modules." with each permission, its
reason and the list of what a module can never do, or "It asks for no permissions." alone. A folder
install names its folder, with your home folder as `~`. Nothing is marked New, as it's all new. The
buttons are Don't install and Install, and neither is the default, so Return answers nothing.

Once you say Install, Bifrost checks the id is still free, copies the two files into a version
folder of their own under `Modules/installed/<id>/`, and saves the record in
`Modules/installed.json`, which pins the SHA-256 of both files, the version, the tag and its commit
(`docs/behaviour/stores.md`). The files are written into a staging folder first, synced, read back
and hashed, and only then renamed into place. The module counts as installed, starts if a panel of
it is open and gets what you allowed only once the record is on disk, and the Event log says
"\<id\>: Installed 1.2.0 from github.com/owner/name." If Bifrost dies at any point, the module is
either installed on one complete version or not installed at all, and the next start clears
whatever was left over.

Anything Heimdall still keeps for the id, left from a Remove that didn't finish, is forgotten
before the question, so a new install asks for everything and starts with empty storage. The
exception is storage when `installed.json` or `dev-modules.json` was damaged and opened empty
(`docs/behaviour/stores.md`), as what's kept could be this very module's. One
install, update or going back of a module runs at a time, and a second one is called off with
nothing to say.

| Refused | Text |
| --- | --- |
| The manifest gives no `codeSha256` | bifrost-module.json needs codeSha256, the SHA-256 of module.js, before it can be installed. |
| The tag names another version than the manifest | The release tag \<tag\> doesn't match the module's version, \<version\>. |
| An installed module has the id, or comes from the same repo, whatever its case | A module with the id \<id\> is already installed. |
| A dev module has the id, even with Developer mode off | A module with the id \<id\> is already loaded. |
| `dev-modules.json` can't be read, so Bifrost can't tell which ids it has, which is refused before anything's asked | Bifrost can't read its list of loaded modules, so it can't add a new one. |
| You said Don't install, or closed Heimdall's panel | This module wasn't installed, as you didn't allow it. |
| The files couldn't be written or didn't read back, the record didn't save, or `installed.json` is one Bifrost never saves over, such as a later version's, which is refused before anything's asked | Bifrost couldn't save this module's files. |

A repo that's already installed is refused before anything is asked of GitHub, and every id and
repo check runs again once the release has been read and once more as the install goes in. Any
refusal of the two files or of the release can come up too, as the tables above give them.

### An installed module's files

Every start of an installed module reads both files from its version folder again and checks both
hashes against the record. If either has changed, or the version folder or a file in it has gone,
its panels say "This module's files changed on disk after you installed it, so Bifrost won't run
them. Remove it and install it again." with no button, as no Reload could put that right. A folder
that can't be opened for some other reason, such as too many open files, says "This module couldn't
start." with Reload, as that can pass. Bifrost never watches an installed module's files.

## Updates

Bifrost checks every installed module for an update a minute after Bifrost's window first
shows, once `installed.json` has opened, then every 24 hours while it runs, and whenever you press
Check for updates in Settings > Modules (user decision, 2026-12-07). Nothing about the checks is
saved, so a module has no update state at all until the first check after a start. Check for
updates pressed while a round of checks runs gets one more round once that one ends, as the
running round may have started before a module you've just installed, and it's off until that
round has ended too.

A check downloads nothing. For a GitHub module it reads the latest release, the repo's numeric id
and, when the tag is one you approved before, the commit the tag points at now. A folder install's
check reads both files from its source folder again, and if that folder has gone, can't be read or
no longer holds both files, the check finds nothing on offer and says nothing, on the row or in the
Event log, as Bifrost runs its own copy and the folder picker said so. Any offer goes, and Update
pressed then ends without asking. A manifest that's there but wrong still says why. The row reads
"Checking for updates…" while a check runs and "Up to date." once one finds nothing newer, and a
newer version puts "Update to 1.3.0…" on the row and Update in the module's title bar, before
Refresh. A source the check couldn't read says why on the row, and the Event log says "Bifrost
couldn't look for updates of your modules." with the reason, once for each reason in a round of
checks however many modules met it. If the reason only means the check didn't get through,
because GitHub couldn't be reached, was limiting requests or sent an answer Bifrost couldn't read, a
version already on offer stays beside it, with Update to… or Review… on the row and Update in the
title bar. Any other reason, such as a repo that's gone or a release with no checksums, takes the
offer away until a check finds it again.

Three changes to a release are refused outright, and the module stays on its version:

- A repo whose id isn't the one the module was installed from, such as one made again under the
  same name after the first was deleted, renamed or moved away: "This repo isn't the one you
  installed from, as GitHub now gives it a different id, so Bifrost won't update from it." The id
  is read after the release and before the tag, so nothing else of that repo is read.
- A tag you approved that now points at another commit: "The tag \<tag\> now points to a different
  commit, so Bifrost won't use it." Nothing is downloaded or staged.
- The release of the installed version, or of the one before it, with files whose checksums aren't
  the ones Bifrost keeps: "The files of \<tag\> have changed since you installed it, so Bifrost
  won't use them."

A module installed before Bifrost kept the repo's id has none in its record, and gets the one its
next check reads once the release passes every check, which trusts the repo as it is then, as the
install did (user decision, 2026-12-09). An id that couldn't be read only means the check didn't get
through, so an offer stays, as below.

Update to… on the row, or Update in the title bar, reads the release and the repo's id again and
holds them to the record as a check does, downloads both files and checks them as an install does,
and then asks in Heimdall's panel every time (user decision, 2026-12-07). The approval reads "Update
\<name\> to 1.3.0?" and "You're on 1.2.0. Here's what the release says is new:", then the notes as
plain text in a small box that scrolls and clips, so a markdown link shows as its own characters, or
"This release has no notes." for none, as a folder install always has. Under the notes it says "It
asks for nothing new.", or "\<name\> now asks for more. The new permissions are marked." with the
new ones first, marked New, and the list of what a module can never do. The buttons are Not now and
Update. A release can rename the module, so the heading names it as you installed it, and one that
does says "This version renames it to \<new name\>." above the intro.

After Update the tag has to point where it did before the question, so a tag moved in the meantime
puts nothing in. Then the new version's folder is written and the record saves it as current, with
the old version kept as the one before, which drops the version before that and its folder. A
running module restarts on the new files, its panels that the new manifest no longer names close,
and the Event log says "\<id\>: Updated from 1.2.0 to 1.3.0."

Not now leaves the module on its version. When that version asks for permissions you haven't
allowed, the row then reads "1.3.0 asks for 1 more permission. 1.2.0 will remain active until you
approve." (or "asks for 2 more permissions") in the warning colour, with Review… in place of Update
to…, and Review… asks again. Update stays in the title bar meanwhile. An update that didn't
go ahead says why on the row, with a close button, whether you pressed it there or in the title
bar. If the reason only means this try didn't get through, because GitHub couldn't be reached, was
limiting requests or sent an answer Bifrost couldn't read (reading the tag again after your answer
included), or the files or the record couldn't be saved, the offer stays, with Update to… or
Review… on the row and Update in the title bar, so you can try again. A reason that says the
release itself is wrong takes the offer away until a check finds it again, as pressing Update
would only meet the same reason: a manifest with no codeSha256, a tag that doesn't match the
version, missing files or checksums, a download that doesn't match its checksum, or a repo that's
gone.

| Refused | Text |
| --- | --- |
| The version on offer isn't newer | \<new\> isn't newer than \<installed\>, so there's nothing to update. |
| GitHub gives the repo another id than the one the module was installed from | This repo isn't the one you installed from, as GitHub now gives it a different id, so Bifrost won't update from it. |
| An approved tag moved | The tag \<tag\> now points to a different commit, so Bifrost won't use it. |
| A kept version's release has new files | The files of \<tag\> have changed since you installed it, so Bifrost won't use them. |
| The repo or folder now holds a module with another id | This version has a different id, \<id\>, so it can't update this module. |
| Another install, update or Go back of the same module is still running | Bifrost is already working on this module, try again when it's done. |

Any refusal of the two files, of the release or of the save can come up too.

### Going back

While the version before is older than the installed one, the row offers "Go back to 1.2.0". Bifrost
reads that version's folder and checks both hashes against the record first, and files that changed
refuse it with "The older copy of this module is corrupted, so Bifrost can't go back to it." and
leave everything as it was, so the module keeps running and its row stays as it is. It asks the way
a Reload does: not at all when the older manifest asks for nothing you haven't allowed, as you've
run it before, and otherwise for the ones that are new to you, marked New. The two versions swap
places in the record and both folders stay, so the row then offers the version you left as an update
and Update goes forward again. A running module restarts on the older files, and the Event log says
"\<id\>: Went back to 1.2.0." A Go back that's refused says why on the row, with a close button, and
so does one pressed while another install, update or Go back of the module is still running, with
"Bifrost is already working on this module, try again when it's done." Update to… and Review… say
the same on the row, and an install says it under the Install buttons. Not now and a closed dialog
still show nothing.

The record keeps the newest 100 tags you approved, by the versions they name, so a long-lived
module's record stays small.

## Developer mode

Turning Developer mode on lists the modules loaded from a folder, starts any of them with a panel
open, checks that each module's folder is still there and starts watching their folders. Turning it
off stops every dev module, ends its jobs and closes its panels, but Bifrost keeps the list of
folders, so they come back when you turn it on again (user decision, 2026-11-30). Installed modules
run on and keep their panels (user decision, 2026-12-07).

Turning it off also answers every Load waiting in Heimdall's panel No, along with a dev module's
Reload or switched-on permission, takes what its start asked off it to be asked again another time,
and takes a dev module's Discuss request off it, while an install's or an update's approval stays. A
dev module's permission you switch back on in Settings while it's off asks nothing. A Load or a
Reload that was still reading its folder puts no approval up afterwards. You didn't deny anything,
so a Reload whose approval it answers or holds back keeps the module as it was without saying its
permissions were denied.

The settings open in the background as Bifrost starts, so a dev module's panel in a saved layout can
exist before Bifrost knows whether Developer mode is on. Until it does, the panel shows nothing at
all, so it never says for a moment that its module isn't there, and once it knows, the module starts
or the panel says why it can't. Developer mode being off at that point leaves the panel open with
its "isn't installed or loaded" notice. An installed module's panel waits the same way for
`installed.json` to open, then starts whatever Developer mode is. If Bifrost stops first, the hub
counts Developer mode as off.

## Loading a module from a folder

"Load from folder…" in Settings > Modules, while Developer mode is on, asks for a folder that holds
`bifrost-module.json` and `module.js` and checks both files as "The manifest" describes. Load
records the SHA-256 of the code it read, and every later start checks the file against it. The
manifest doesn't need `codeSha256` for a Load, but when it gives one, `module.js` has to match it.

A folder the module SDK built also holds `bifrost-publication.json`, the publication record, which
gives the SHA-256 of `module.js`, `bifrost-module.json` and `sample-data.json` (or says there's no
sample data). The SDK writes it last, and while it's writing a build it keeps a marker,
`.bifrost-publishing`, in the folder, so Bifrost reads every folder in one of four ways, each read
going through one open folder (`DevFolder.read`):

- A record that matches all three files is a whole build, and Bifrost checks, shows for approval
  and runs exactly the bytes it read.
- No record and no marker is a module an older SDK built, or one made by hand, read as Bifrost
  always has.
- The marker, or a record that doesn't match the files, is a build that's still being written.
- A record that's cut short, isn't JSON, hasn't the record's shape, is over 16 KiB or 8 levels deep,
  or has a `format` other than 1 is one Bifrost can't use, and it never falls back to reading the
  folder as an older SDK's. A later SDK can add a key or another file to a record of format 1, which
  Bifrost ignores, holding the three files it knows to their hashes as ever.

A Load of a folder that's still being written is refused with "Bifrost couldn't read that folder."
One with a record it can't use is refused with "This build needs a newer Bifrost." when the record's
`format` is a later one, and "Bifrost can't read this build's record. Build the module again." when
it's anything else.

A folder Bifrost won't load leaves the list as it was, and Settings shows the reason under the
button: one of the refusals in "The manifest", or one of these.

| Refused | Text |
| --- | --- |
| Another listed module has the id, or an installed one does | A module with the id \<id\> is already loaded. |
| You answered Don't allow when Load asked | This module didn't load, as its permissions were denied. |
| The folder has gone | Bifrost couldn't find this module's folder. |
| `installed.json` can't be saved, such as a later version's, so Bifrost can't tell which ids are installed | Bifrost can't read its list of installed modules, so it can't load a new one. |
| `dev-modules.json` can't be read, so Bifrost can't tell which ids it has | Bifrost can't read its list of loaded modules, so it can't add a new one. |

A module that asks for no permissions starts at once. One that asks for at least one shows the
approval in Heimdall's panel first (see "Permissions and the approval"), and the module only joins
the list if you allow it.

Modules join the list in the order they're loaded, and the list lives in `Modules/dev-modules.json`
in the support folder (`docs/behaviour/stores.md`).

## Reload and Remove

Reload reads a dev module's folder again and records the new code's hash, and if a panel of the
module is open, the module starts afresh with what's there now. A folder that isn't a whole build is
refused as a Load of it is (see "Loading a module from a folder") and the module carries on as it
was. While the last build is still running, the row's text for a later `format` is "This build needs
a newer Bifrost, so the last one is still running."

Bifrost keeps the bytes of the build each dev module last loaded or reloaded, bound to that module's
manifest and the approval you gave it, and a start runs them while the folder holds a build that's
still being written, a newer build it hasn't reloaded yet, or one it can't use or refuses, whose
refusal stays on the row, so opening a panel part way through a build runs the last one that worked.
A folder an older SDK built is read at every start as it always was, so a rebuild there that hasn't
been reloaded shows "This module's code has changed since it was loaded." The kept build goes with
Remove and when Developer mode goes off, and after a relaunch, with nothing kept, a start takes only
a whole build of the module's own code or an older SDK's folder. When the new manifest asks for
permissions you haven't answered yet, the approval shows first with the new ones marked, and "Don't
allow" there keeps the module as it was and says "This version asked for permissions you denied, so
the module wasn't reloaded." A manifest that now suggests a higher daily cap or another model for
its jobs asks for `llm-jobs` again in the same way, and the module's jobs keep the cap and model you
allowed until you allow the new ones. A Reload that Bifrost refuses keeps the module as it was: one
that's running carries on and Settings shows the problem on its row, and one that isn't shows the
problem in its panels as well. A folder that now holds a module with another id puts that module in
the old one's place in the list, and the old module's panels close, and so does a panel whose id the
new manifest no longer names. An installed module has no Reload on its row, and the Reload of a
notice in its panels starts it again from its installed files.

Remove takes the module off the list, stops it and closes its panels, and Bifrost forgets
everything it kept for the module: its jobs end, what you allowed and its job settings go, its
storage and its job folder are deleted, and an approval or a Discuss request that was waiting for it
closes. A folder that can't be deleted stays, and the Event log says so. Loading the same folder
again asks again and starts the counter from 0. For an installed module the record is saved without
it first, and only once the file no longer names it does Bifrost forget the module, answer a waiting
update No and delete its version folders, so a Remove whose save fails keeps the module just as it
was. Installing it again asks for everything. A quit waits for the last save of both lists, along
with Bifrost's other stores.

## Reloading as you build

While Developer mode is on, Bifrost watches each dev module's folder for a change to
`bifrost-module.json`, `module.js` or `bifrost-publication.json`, and to `sample-data.json` while
the module uses sample data. kqueue watches the folder, each of those files and the folder's
parent, so a build's renames, a write in place and the folder being removed and made again all show
straight away. FSEvents watches the same folders too, but only as a hint, as on a busy Mac it has
run minutes late or lost events altogether. While at least one dev module is loaded, one timer
looks at every dev module's folder once a second, so a change neither of them reports is still
found within about a second, and nothing polls while Developer mode is off or no dev module is
loaded. Every look compares the files' details (inode, size and times) with the last look's, so
several of these telling of a change don't repeat it. A look in the middle of a rename can still
report that file twice, which reloads nothing twice. Each watched folder holds six
descriptors for kqueue (its parent, itself and its four files) and one for each folder above it,
which FSEvents keeps open to notice the path itself changing. That's well within launchd's soft
limit of 256 open files, which Bifrost doesn't raise, for a handful of dev modules.

300 ms after the last change Bifrost reloads the module exactly as Reload does, approvals included,
and the Event log says "\<id\>: Reloaded after its files changed." A burst of writes from one build
reloads once, and a change that lands while a reload runs brings one more reload after it, so the
module always ends up on the newest files. A build that changes nothing the module uses, the same
code and manifest and, while it uses sample data, the same sample data, only has its hashes
recorded, and nothing restarts. A folder that's part way through a build isn't reloaded and shows
nothing on the row, as the record's rename at the end of the build brings the reload. One with a
record Bifrost can't use isn't reloaded either, but no later rename is coming, so its row says why
until the folder holds a whole build again. Bifrost's own log (Console, or `log stream` with the
category `modules`) says each time a dev module's folder starts reading that way and when it's whole
again, so a build that never finishes can be found while the Event log stays quiet. Only those names
directly in the folder count, so other files and subfolders change nothing. The watch follows the
list, so a Load, a Remove or Developer mode going off changes what's watched, and an installed
module is never watched.

## Use sample data

A dev module's row has "Use sample data" at the top of its open part, with the hint "Answers this
module's calls from sample-data.json in its folder, so it never reaches your real data." so an
author can see the module with data of their choosing. The switch is saved with the module in
`dev-modules.json` and survives a Reload, and switching it either way asks nothing and starts an
open module afresh. While it's on:

- The calls that read your data answer from `sample-data.json` in the module's folder:
  `sessions.list`, `usage.get`, `serviceStatus.get` and `llm.job`, which gets the file's text or
  JSON answer. A call the file has no answer for gets `no-sample-data`. A whole build's sample data
  is the one its record names, read with the code, so a run never mixes two builds, and an older
  SDK's folder has its file read again at every start.
- Storage starts from the file's `storage` and lives in memory for that run, with the real caps, so
  nothing reaches the disk.
- `notify` and `discuss.request` only write to the Event log, "Sample data: a notification,
  \<title\>" and "Sample data: a Discuss request, \<title\>" with the module's id in front, and a
  second Discuss request within 5 seconds gets `discuss-too-soon`. The DiscussButton is off.
- A permission the manifest asks for counts as allowed whatever you allowed, since nothing real can
  be reached, and a call the manifest doesn't ask for is refused `not-allowed` as usual. A Reload
  still asks for new permissions, as they count again once the switch is off.
- The title bar shows "Sample data" in place of "Dev".

The file looks like this, with every key optional apart from `version`:

```json
{"version": 1,
 "storage": {"count": 3},
 "calls": {"sessions.list": [{"branch": null, "folder": "/tmp/x", "name": "One", "state": "idle"}],
           "usage.get": null,
           "serviceStatus.get": [],
           "llm.job": {"text": "A sample answer.", "json": {"items": [1, 2]}}}}
```

Each answer needs every key the real call gives (see "Calls"), storage keys are ones `storage.set`
takes and the values fit its cap, and the file is at most 1 MiB, nests no more than 16 deep and
can't be a link. A call this version doesn't know, or a field it doesn't know in an answer, is most
likely from a later Bifrost, so it's left out and the module runs on the rest. Each start then
writes one line to the Event log, such as "notes: sample-data.json has answers this version doesn't
use: calendar.upcoming, pins in sessions.list.", which names the first eight and says "and 2 more"
for the rest. Only a key it doesn't know at the top of the file stops the module. The framework's
`bifrost-module build` is the one that catches a typo, as it refuses any call or field its SDK
doesn't know, and it copies the file into the folder it builds. The demo module's
`demo-sample-data.json` in `modules/host-check` has an answer for every call, and its build puts it
in `dist-demo` as `sample-data.json`. A file Bifrost won't use stops the module with "This module's
sample data couldn't be read, so it didn't start." and Reload, and the row says why:

| Refused | Text |
| --- | --- |
| No file, a link or not a plain file | This module's folder has no sample-data.json. |
| Not JSON, too deep or too big | sample-data.json isn't valid JSON. |
| A key Bifrost doesn't know at the top of the file | sample-data.json has a key Bifrost doesn't know: \<key\> |
| A version other than 1, or an answer or storage of the wrong shape | sample-data.json has an answer that isn't the shape the real call gives: \<key\> |

## A module's panels

A module draws each panel its manifest names as a `Panel` node under the root of its tree, and the
panel `module:<module id>:<panel id>` shows that node's blocks in one scrolling column, in Bifrost's
font and colours at the Interface scale. Open in Settings > Modules opens every panel of the module,
and each panel also has its own side bar button with its icon (`docs/behaviour/windows.md`). In the
Fixed layout a module's panel opens as a tab in the middle.

- A module's panel takes its title from the manifest and shows its tier ("Standard") as a badge
  after it. A dev module adds a "Dev" badge, or "Sample data" while it uses sample data. A panel of
  a module that's on neither list is called "Module" and has no badge, as nothing says what it was
  (`docs/behaviour/windows.md`).
- The title bar has a Refresh button for the module. It makes the module read its data again, as
  it hears a `refresh` signal while it runs, and it lets the module's waiting jobs start. While
  jobs are waiting it reads "Refresh · 2 waiting" in the strong text colour. While an update waits,
  Update comes before it, in the strong style, and runs the update (see "Updates"). A bar too narrow
  for both puts Update in the Panel menu first, then Refresh (`docs/behaviour/menu.md`).
- The module starts with its first open panel and stops when its last one closes. It keeps running
  while any of its panels is open, whether that panel shows, sits in a minimised frame or waits in
  a back tab of a stack, but it only sends its screen to Bifrost while at least one of them shows,
  and none counts as showing while Bifrost's window is closed, minimised or hidden with the app.
  A window that's only covered still counts, so switching apps doesn't redraw every panel. A
  panel that shows again draws the module as it is now, from Heimdall's own copy of its tree, and
  a panel that's closed and opened again starts the module from nothing.
- Changes wait for the next frame to reach the screen. If frames stop coming while a module keeps
  sending, as they can for a covered window, at most 2 MiB of them wait, counted by the lines
  they came in, which is about 20 MB once they're read. Past that Heimdall drops them and the
  panels draw the module again from its own copy of the tree on the next frame, so Bifrost's
  memory doesn't grow while nothing is drawn.
- Each start of a dev module reads `module.js` again and only runs it when it still matches the
  hash Load or Reload recorded, so code that's been rebuilt since never runs unseen. An installed
  module's start checks both files against its record ("An installed module's files"). The host
  gets the code once, with your locale and time zone, as it has neither of its own, and with the
  host inventory, what this build implements and the limits it holds modules to. Your locale and
  time zone become the defaults for the module's dates, numbers and sorting: the host gives your
  locale to each built-in that takes one when the module leaves it out or gives an empty list, and
  one the module passes goes on as it is. A locale JavaScriptCore can't use leaves its own default,
  US English, and never stops a module starting. The module finds all three on a frozen
  `__bifrostEnvironment` before its first line runs, the inventory frozen all the way down, so its
  own SDK knows which calls to hand out. When your time zone or region changes, each running module
  starts afresh with the new one. The inventory is the same for every module and every run,
  sample mode included, and says nothing about you: Heimdall still checks every call itself.
- A new host has 5 s to say hello, with protocol 3, the one whose code line carries the
  inventory, so a host built before it never runs a module that would miss it. Its hello carries
  the result of its sandbox self-test's six probes. If any descriptor besides its three pipes was
  open, or a read of `/etc/passwd`, a TCP connect, a process start, a new file in `/private/tmp`
  or a lookup of a Mach service (`com.apple.cfprefsd.daemon`) got through, the module never runs.
  Only the sandbox's own refusal counts, so a probe that fails some other way, such as a file
  that's missing or a service the Mac doesn't know, counts against the host too, and a hello
  without all six fails as well. Anyone may make a file in `/private/tmp`, so for the new file only
  the sandbox's EPERM counts, and any other failure, EACCES from the folder's own modes among them,
  shows as `write=error` in the log.
- The panel's host never takes the keyboard focus itself, and a block that does, such as a text
  field, sits in Bifrost's control zone like any other panel's field (`docs/behaviour/keys.md`).

### Signals

A module hears four signals on the signal line, which came with protocol 2. Each is
`{"name": …, "type": "signal", "value": …}`, and the host hands it to `__bifrostOnSignal`:

- `refresh`, with no value, when you press Refresh.
- `panels`, the ids of its open panels in the manifest's order, such as `["main","detail"]`,
  straight after the code line and again whenever the set changes, so a module can skip work for a
  panel nobody has open. A minimised panel, or one in a back tab, counts as open. A list that a
  full outbox turns away isn't lost, as the newest one goes ahead of the next line.
- `focus`, the id of its panel that has the keyboard focus, such as `"main"`, whenever a frame of
  it is focused, its tab comes to the front of a stack or of the Fixed layout's middle, or the
  window becomes key with it focused, and at the start of a run, straight after `panels`, when one
  of its panels is focused already. The same panel twice sends once, a module that shows a notice
  hears nothing, and while the window isn't key a change waits until it is, so a module in the
  background never thinks it has your attention.
- `update`, `{"slack": ["C…"]}`, to a module that holds `slack-read`, with the channels it reads
  whose messages have changed or whose pending read has ended, and with `"chosen": true` or
  `"connection": true` when what it can read has changed (see "The update signal").

### Buttons, events and text fields

A click or a choice goes back to the module as an event for the handler the module gave the block:
a Button's `onPress` with no value, a Segmented or Select's `onChange` with the option's value, a
TextField's `onChange` with its text and `onSubmit` with its text on Return. Events go in the order
they happened, and only while the module runs with no notice. One that can't go, because 64 lines
are already waiting for the host or the line would be over the host's cap, is dropped rather than
end the host.

A Button shows the words inside it and its icon, and its `label` only names it for accessibility.
One with no words inside and no icon this version can draw would be blank, so it shows its `label`
instead. Text that draws as nothing, such as a space or a zero-width joiner, counts as no words, as
it does in a module's name, and an icon name this version doesn't know counts as no icon. One with
no label either stays blank.

New options for a Select wait while its menu is open and go in once it has closed, so a click picks
the option you read. A Toolbar's blocks sit in one row, and in a panel too narrow for them all the
rest go on to a next row. A Loading's icon stands still under a notice, as it does with Reduce
motion on, since nothing is loading any more.

A text field owns its text while it has the focus, so a slow round trip through the module can't
lose a key press or put two in the wrong order (`FieldValueRule`).

- Each edit goes to the module with the next number in the field's sequence, its seq, and the
  module sends back the last seq it saw as `valueSeq` along with any `value` it sets.
- A value from the module goes straight in when the field isn't focused. While it's focused, the
  value goes in only when its `valueSeq` is at least the seq of the last edit typed, and an older
  value is dropped. A missing `valueSeq` counts as 0.
- While an input method is composing, such as when you type Japanese, nothing goes either way. The
  edit waits until the composition ends, and so does a value from the module, which then gets its
  check again.
- The field never holds more than its `maxLength`, 2,000 unless the module says otherwise and never
  more than 10,000. An edit that would take it past, such as a long paste, is cut down to what
  fits, and the text around it stays.
- Undo and Redo in the Edit menu work on the field's own history, and the module hears about the
  text they put back like any other edit.
- A value that goes in while you type leaves the caret as far from the end of the text as it was, so
  you can go on typing in the middle.
- What you typed stays when the panel is hidden, minimised or behind another tab and comes back, or
  when a List drops the field's row and makes it again, for as long as the module's run lasts. A
  field with no `value` shows your text again, and one with a `value` shows that unless its
  `valueSeq` says it's from before your last edit.

### Notices

When a module isn't running as it should, its panels say so across the top, with a button when one
would help. Whatever the module last drew stays underneath, dimmed and with its clicks and typing
off, and a field that had the focus gives it up. A module that never got going has nothing to show
there.

| Notice | When | Button |
| --- | --- | --- |
| This module was paused because it sent more changes than Bifrost allows. | Heimdall refused a batch of changes for any reason but something it doesn't know, so it stopped the host | Resume |
| This module was stopped because it kept sending more changes than Bifrost allows. Close its panel and open it again to restart it. | A second pause within 2 minutes of a Resume | None |
| This module was paused because it uses something this version of Bifrost doesn't have. | The batch had a block, a prop, or a choice or an icon Heimdall doesn't know, as a module made for a later Bifrost could send | Resume |
| This module was stopped because it kept using something this version of Bifrost doesn't have. Close its panel and open it again to restart it. | The same again within 2 minutes of a Resume | None |
| This module stopped unexpectedly. | The host crashed, ended by itself or broke the protocol, or the module has run for 10 seconds without drawing anything in this panel | Reload |
| This module was stopped because it used too much memory. | The host's footprint went over 256 MB | Reload |
| This module stopped responding, so Bifrost stopped it. | Five pings in a row got no answer | Reload |
| This module was stopped because it used too much processor time. | The host kept three quarters of a processor core or more busy for a whole minute | Reload |
| This module's code has changed since it was loaded. | A dev module's `module.js` doesn't match the hash Load or Reload recorded | Reload |
| This module's files changed on disk after you installed it, so Bifrost won't run them. Remove it and install it again. | An installed module's files don't match its record, or its version folder or a file in it has gone | None |
| This module's sample data couldn't be read, so it didn't start. | A dev module in sample mode has a `sample-data.json` Bifrost won't use | Reload |
| This module couldn't start. | The folder couldn't be read, the host didn't start or gave no hello in time, its hello was wrong, its JavaScript engine didn't start, or the code was too big to send | Reload |
| Bifrost couldn't start this module safely, so it didn't run it. | The host's sandbox didn't turn on, or its self-test found a way out | Reload |
| This module isn't installed or loaded. Add it again from Settings > Modules. | A panel restored from a saved layout whose module is on neither list, or a dev module's panel with Developer mode off | None |
| The reason in Settings > Modules, such as "Modules are in use by another copy of Bifrost. Quit that copy, then reopen this one." | A panel in a saved layout, in a copy of Bifrost that runs no modules ("Where a module can run", above) | None |
| Bifrost couldn't find this module's folder. | A start or a Reload found a dev module's folder gone | Reload |
| Incompatible with this version of Bifrost. | The module needs something this Bifrost doesn't have, such as after you've gone back to an older one (see "What a module requires") | None |

A stopped module only starts afresh once its last panel has closed. So with more than one of its
panels open, minimised ones included, the two notices of a stopped module end in "Close all panels
of this module, then open one again." instead.

A pause always means a fresh host, because a module whose batch was refused no longer agrees with
Heimdall's copy of its tree, so every later batch would be refused too. Resume starts that fresh
host, and the module draws itself again from the start. A notice stays until Resume or Reload, or
until every panel of the module closes. The one for a panel with nothing in it is only in that
panel, doesn't stop the module, and goes once the module draws something there.

### The log

Each line a module logs reaches the Event log with the module's id in front, such as
`ideas: ...`, cut to 4 KiB and cleaned of anything that could change how the line reads. A module
can log 100 lines at once and then 20 a second, and the lines over that are counted, with "Dropped
3 log lines because the module sent them too fast." (or "Dropped 1 log line because the module
sent it too fast.") going in at most once a second and once more when the module stops. When a
host ends badly, the last 8 KiB of what it wrote to stderr goes to the log as well.

When a module stops, the log has what its notice says with the module's name in it, and under that
why, with a short code for whoever wrote the module. The next run that ends well closes it.

| Why | What's under it |
| --- | --- |
| Heimdall refused a batch | Paused because Bifrost refused a change it sent: \<code\>. |
| The host broke the protocol, or refused a line from Bifrost | Stopped because of a protocol error: \<code\>. |
| The host never got going | Couldn't start: \<detail\>. |
| The host crashed | Stopped unexpectedly with exit code \<n\>. (or "with signal \<n\>.") |
| The host used too much memory | Stopped because it used \<n\> MB of memory. |
| The host stopped answering | Stopped because the module was not responding. |
| The host used too much processor time | Stopped because it kept a processor core busy for a minute. |
| A module job failed | A module job failed: \<detail\>. |

A refusal's code names what was wrong and where, such as `unknown-block Foo`, `unknown-prop onClick
on 12` or `bad-prop gap on 12`, with any name from the module cleaned of hidden characters and cut
short, to about 64 characters. Two codes come from limits on the whole screen rather than one
change: `too-much-text` when the strings in the module's tree add up to more than 400,000 units, and
`screen-backlog` when a second backlog overflow comes within 5 seconds of the first. A crash, a
memory kill and a hang have no code to add, so they show only their notice, and a crash's stderr
goes to the log as above.

Installs and updates write their own lines, with the module's id in front like the rest: "Installed
\<version\> from \<source\>.", "Updated from \<old\> to \<new\>." and "Went back to \<version\>." A
dev module adds "Reloaded after its files changed." and, in sample mode, its "Sample data:" lines. A
module's Slack reads and links write lines of their own, at most one a minute for each kind and
target ("Slack" and "Links"). The one line with no id is "Couldn't check for updates: \<reason\>",
as a round of checks writes it once for every module that met the reason.

Bifrost kills every module host as it quits, once its last saves are done (2 s at most), so no
module process outlives it, and the update checks stop with it.

## Permissions and the approval

Storage and a module's own panels need no permission. Everything else a module can ask Bifrost for
sits behind one, which the manifest asks for with a reason and you allow or don't. Most are
Standard, while the two that reach past Bifrost, reading Slack and opening links in your browser,
are Permissive, and each of those has a target you pick or see: the channels you choose for
`slack-read`, and the hosts `open-links` names. The title bar, the approval and Settings show a
module's tier as a badge, "Standard" or "Permissive", which is the highest tier it asks for, or
Standard when it asks for nothing.

| Permission | What it lets the module do |
| --- | --- |
| `notify` | Show notifications |
| `read-sessions` | See your session list: names, states, folders and branches |
| `read-usage` | See your plan usage |
| `read-service-status` | See the service status Bifrost checks |
| `llm-jobs` | Send text to an AI model for short jobs. It can't use the web, files or tools. |
| `llm-jobs-auto` | Run module jobs without waiting for you to press Refresh |
| `discuss` | Suggest sessions for you to start |
| `slack-read` | Read messages in the public Slack channels you choose (Permissive) |
| `open-links` | Open links in your browser (Permissive) |

A grant only counts while the manifest asks for it, you allowed it and you haven't turned it off,
and `llm-jobs-auto` also needs `llm-jobs`. Allow gives everything the manifest asks for apart from
what you turned off, and a permission you turned off stays off through Reloads and updates. A grant
the manifest drops goes, so a later version that wants it back asks again, and the parts of Bifrost
that served it hear so the same as when you turn it off. A permission the module works without has
an "Optional" badge in the approval and in Settings, and is allowed, turned off and refused like any
other. The hosts you allowed with `open-links` are kept with the grant, so a manifest that later
names a host you haven't allowed asks for `open-links` again, as a raised job cap asks for
`llm-jobs` again, and a host the manifest drops stops counting.

Each optional permission also has a switch in the approval, a check box beside its title that says
On or Off (user decision, 2026-12-21). It starts on, or off when you'd turned the permission off
before. Allow gives what's on and remembers what's off as turned off, just as the switch in Settings
would, so it isn't asked about again and you can turn it on there. `llm-jobs-auto` goes off with
`llm-jobs`, as it does nothing without it. A permission that isn't optional has no switch, as the
module can't do without it, and neither has the approval that a switch in Settings brings up.
Turning off one the module already had, in an update's approval say, takes it away as Settings does.

The approval is the first thing in Heimdall's panel, which opens by itself (`HeimdallPanels` and
`ApprovalView`). For a Load it reads "Allow \<name\>?" with the module's id and source under it, the
tier badge, the permissions it asks for each with the author's reason in quotes, and under
`llm-jobs` the cap and model its jobs would run with, such as "Up to 20 jobs a day, with Haiku."
(with the standard cap and "the default model" for what the manifest leaves out), then the list
headed "What a module can never do": access secrets or the clipboard, access the network or local
files directly, start, read, type into or change a session, change Bifrost's settings, skills, hooks
or repo trust, and give itself additional permissions. "Directly" is there because Bifrost can read
Slack or open a link for a module you've allowed that, and the module's own code still can't. The
buttons are Allow and Don't allow. An install and an update have their own heading and buttons
("Installing a module" and "Updates"), and a start's buttons are Not now and Allow. The intro line
depends on why it shows:

| When | Intro | Marked "New" |
| --- | --- | --- |
| Load | It asks for these permissions. You can remove any of them later in Settings > Modules. | Nothing, as it's all new |
| Install | Version \<version\> from \<source\>. It asks for these permissions, and you can remove any of them later in Settings > Modules. (or "It asks for no permissions.") | Nothing, as it's all new |
| Reload, or going back, that asks for more | \<name\> now asks for more. The new permissions are marked. | The new ones, listed first |
| Update | You're on \<current\>. Here's what the release says is new: (then the notes, and "It asks for nothing new." or the line above) | The new ones, listed first |
| You turn a permission back on in Settings | The marked permission was turned back on and requires approval. | That permission |
| A start, when Bifrost now knows a permission it asked for | Newly available in this version of Bifrost. Not now leaves the permissions off. Can be changed in Settings > Modules. With one permission it says "the permission off". | Nothing, as the list is only what's unanswered |
| A start with no answer on record that Bifrost can trust, whether you allowed or turned off anything | No saved permissions for \<name\>. (then as above from "Not now") | Nothing, for the same reason |

Two permissions get a line of Bifrost's own under the author's reason (user decisions, 2026-12-09
and 2026-12-10). Under `slack-read`, when an Allow would give it to a module with no channels chosen
yet in the connected workspace, or in any while Slack isn't connected, the line says what comes
after: "You'll choose the channels next." while Slack's connected, or "Connect Slack in Settings >
Modules, then choose the channels." Under `open-links` it says which links open straight away, such
as "Links to example.com and *.example.org open straight away, and any other link asks you first.",
then a line for each wildcard, such as "*.example.org includes any subdomain of example.org.", then
"Links that look like they hold a token or key won't open, but the check can miss some, so only
allow sites you trust.", or only "Every link asks you first." when the manifest names no host. An
Allow that gives `slack-read` to such a module puts the channel picker up straight after it (see
"The channel picker").

One approval shows at a time and the rest queue in order. When you press something that asks while
Heimdall's panel already shows something, the panel comes to the front, from the side bar or from
under another one, so you can see why nothing else came up. That goes for a load, an install, a
switch and Choose channels…, which then wait their turn, and for a link or a DiscussButton, which
do nothing while the panel's busy. What a module, a start or a dev module's new build asks by itself
never brings it forward. Closing Heimdall's panel answers every approval No, apart from what a start
asked and you never saw, and cancels a Discuss request, but loading a layout leaves the panel open
(`WindowLayout.load`). Turning
a permission off in Settings > Modules works at once, and turning it back on shows an approval, so
the switch only reads On once you've allowed it. Turning `llm-jobs` back on gives the cap and model
that approval shows, so a higher cap or another model you'd picked before goes, as it does with any
Allow that gives `llm-jobs` afresh, and a lower cap stays. A Reload or an update can bring another
version of the module while that approval waits. If the new version doesn't ask for the permission,
your Allow gives nothing, and if it has another cap, model or list of sites, the approval comes up
once more with those.

Bifrost deletes the module's stamp before it saves anything you take away (`module-grants` in
`docs/behaviour/stores.md`), and with the stamp gone the module has nothing allowed after a restart,
so a full disk that refuses the save doesn't bring the permission back. The row then says "Off.
Bifrost couldn't save this yet and is trying again.", and if Bifrost quits before it can save, the
module's next start asks you for all it had, the one you turned off included, as the file still has
the older answers. If not even the stamp could be
deleted, or the disk couldn't be made to keep that it was, it says "Off for now, but Bifrost
couldn't save it, so it may be on again after a restart. Bifrost is still trying." A Slack channel
you untick, a daily cap you lower or a model you change says the same of the change, as `slack-read`
or `llm-jobs` itself can still be on. The Event log says when it couldn't be saved, and again once
it has been. When nothing can be saved for as long as Bifrost runs, as it couldn't read
`heimdall.json`, the row says "Bifrost can't save this change. It applies until Bifrost quits, and
then the module asks again." and the Event log says the same. If the stamp couldn't be deleted then
either, both leave out that Bifrost is still trying.

### What a module's start asks

A module can want something you've never answered without a Load, an install or an update to ask you
about it. You might have updated Bifrost, which now knows an optional permission it didn't when you
installed the module, or Bifrost might hold no answer it can trust. It keeps a stamp for each module
beside `heimdall.json` that says its answers are the last ones you gave (`module-grants` in
`docs/behaviour/stores.md`), and a module with no stamp has nothing allowed and none of the channels
or hosts you'd picked. That's every module the first time you open a Bifrost that keeps stamps after
one that didn't.

So when a module starts, Bifrost asks once for whatever you've neither allowed nor turned off. The
module doesn't wait for you. It runs straight away, and its calls for those permissions are refused
with `not-allowed` until you answer. The approval lists only what's unanswered, never what you
turned off, and its buttons are Not now and Allow:

- Allow gives what's on and starts the module afresh, so it finds out.
- Not now, or closing the panel while the question shows, turns them all off. You aren't asked
  again, and Settings > Modules turns any of them on.
- Closing the panel while the question waits behind another, quitting, Remove, or a Reload, an
  update or a Go back that asks for itself takes it away unanswered, so a later start asks again if
  there's still something to ask.
- An Allow in one of those answers for the start too, even when the start asked while it was already
  up, so nothing's left asking for what you've just allowed.

A higher job cap or a new link host isn't asked about at a start, as only a new version of the
module brings one and that asks for itself. A module on sample data isn't asked about until it uses
real data.

## Calls

A module makes a call with `__bifrostCall(name, args)`, which the client library wraps as
`bifrost.sessions()`, `useModuleJob()` and so on, and gets a value back or an error with a stable
`code`. A module can't say who it is: Heimdall takes the module from the run that received the
call, never from the args. Heimdall checks every call in this order and refuses at the first
failure (`HeimdallRouter`): the call cap, that the module is still on, that Bifrost knows the call,
that you allowed its permission, the args and their caps, that you chose the Slack channel the call
reads, and the set or notification cap. The host checks the line size and how many calls wait
before any of that.

<!-- generated:calls -->

| Call | Needs | Args (only these keys) | Answer |
| --- | --- | --- | --- |
| `storage.get` | nothing | `key` | The value, or `null` |
| `storage.set` | nothing | `key`, `value` (`null` removes) | `null` |
| `notify` | `notify` | `title`, optional `body` | `null`, also when Notifications are off in Settings |
| `sessions.list` | `read-sessions` | none | Rows of `branch`, `folder`, `name`, `state` |
| `usage.get` | `read-usage` | none | `fiveHour`, `sevenDay`, `source`, `updatedAt`, or `null` |
| `serviceStatus.get` | `read-service-status` | none | A row for each service, with its incidents |
| `llm.job` | `llm-jobs` | `prompt`, optional `input`, optional `json` | `{text}`, or `{json}` for a JSON job |
| `discuss.request` | `discuss` | `title`, optional `cards` | `null` at once |
| `slack.channels` | `slack-read` | none | `[{id, name}]`, the chosen channels Slack still has, in the order you chose them |
| `slack.history` | `slack-read`, the channel chosen | `channel`, optional `limit` | `{messages, fetchedAt, pending}`, newest first |
| `slack.thread` | `slack-read`, the channel chosen | `channel`, `ts` | `{messages, fetchedAt, pending}`, the parent then its replies |
| `slack.user` | `slack-read` | `id` | `{id, name}`, or `null` |

<!-- /generated:calls -->

- The session list has at most 200 rows, newest activity first, and never a session Discuss
  started. `state` is `working`, `needs-you`, `error`, `idle` or `parked`, and `branch` can be
  `null`. The folder, the name and the branch go through the same cleaning as any text.
- Usage reads the account's values while they're fresh and the session's otherwise, as the Usage
  HUD does, with each window as `usedPercent` and `resetsAt`, and `source` says which. A window
  whose percent isn't a number is left out.
- Service status gives each service's `id`, `name`, `level`, `since`, `checkedAt` and its incidents
  (`impact`, `name`, `startedAt`, `status`), from a check of the last minute, which the call waits
  for when there isn't one. That can take about 10 seconds. A service that didn't answer has the
  level `unknown`, where the panel says "No data". Times are whole milliseconds since 1970.
- A notification shows as "\<module name\>: \<title\>", and a click on it opens the module's
  first panel. With Notifications off in Settings nothing shows, but the call still answers `null`.
- The Slack calls are in "Slack" below. Every id in their args has to be in Slack's own form, or
  the call is `bad-input`: a channel is a capital letter and 8 to 30 of `A-Z0-9`, a user `U` or `W`
  and 8 to 30, and a `ts` 10 digits, a dot and 6 digits. A direct or a group message's id has that
  form too, but nobody can choose one, so it's `channel-not-chosen` like any channel you didn't
  tick, and never gets as far as the reader. `limit` is a whole number from 1 to 50, and 30 when
  it's left out.
- An optional arg can be left out, but `null` doesn't count as leaving it out, so a notification's
  `body`, a job's `input` or `json`, a Discuss request's `cards` or Slack's `limit` sent as `null`
  is `bad-input`. Only `storage.set` takes `null`, as its `value`, to remove the key.
- One run's storage calls are handled one at a time, in the order the module made them. So the last
  of several quick saves is the one that stays, and a `storage.get` sees every set and remove the
  module made before it, whether or not it waited for them. A module can only count on that for
  storage. Every other call runs beside the rest, so a slow job or Slack read never holds up a save,
  a save never holds up a notification, and two of them sent together can be handled in either
  order, such as two notifications, two jobs or two Discuss requests. A module that needs one to
  come after another waits for the first one's answer. Only the handling waits its turn, so a module
  that's slow to read its answers still has every save it's sent stored, and the answers go out
  behind them in the same order. When the module stops, the storage calls still waiting their turn
  are dropped with every other call that hasn't been handled yet.
- The answer to every call but `storage.get` goes through the secret filter on the way out, so a
  token in a session name, a job's answer or anywhere else reaches the module as `***`. Every text
  and key in it is cleaned of hidden characters first, all but tab and LF, so a module that shows
  a session's name, a folder, a branch or a job's answer never pauses on one. Text you type into
  a module's own field isn't filtered, as a field exists to hand its text to the module (user
  decision, 2026-12-01). That was checked again once modules could open links, and the links are
  checked on the way out instead (user decision, 2026-12-09, and "Links").
- A title, a label, a card's text or a notification's body with a character that carries more
  than four combining marks is refused with `bad-input`, as the manifest's texts are.

A call Heimdall turns down gets one of these codes (`CallRefusal`), which an author can rely on:

<!-- generated:refusals -->

| Code | Message |
| --- | --- |
| `module-off` | This module has been turned off or removed. |
| `not-allowed` | This module doesn't have the permission this call needs. |
| `unknown-call` | Bifrost doesn't know this call. |
| `bad-input` | This call's args aren't in the shape it needs. |
| `too-fast` | This module is making calls too quickly, so wait a moment and try again. |
| `storage-full` | This module's storage can't go over 1 MB. |
| `call-failed` | Bifrost couldn't finish this call, so try again later. |
| `job-cap-reached` | This module has used all its module jobs for today. |
| `bifrost-job-cap-reached` | Daily module job cap reached. (since jobs 2) |
| `job-cancelled` | This module job was cancelled before it finished. |
| `job-timed-out` | This module job took longer than 2 minutes, so Bifrost stopped it. |
| `job-failed` | This module job didn't give an answer. |
| `job-not-json` | This module job's answer wasn't one JSON value. |
| `discuss-open` | Bifrost is already showing a request, so wait until it's closed. |
| `discuss-too-soon` | Wait a moment before you ask again. |
| `not-available-yet` | If Bifrost lacks the call, the hook reports this error without sending a request. |
| `no-sample-data` | sample-data.json has no answer for this call. |
| `slack-not-connected` | Slack isn't connected, so ask the user to connect it in Settings > Modules. |
| `channel-not-chosen` | The user hasn't chosen this channel for this module. |
| `channel-not-readable` | This channel is no longer accessible. (since slack 4) |

<!-- /generated:refusals -->

Slack's own failures reach the module as `call-failed`, apart from a channel that's gone or isn't
public, with the method and Slack's error code in the Event log only. The host's own refusals,
`too-many-calls`, `call-too-large`, `bad-call` and `bad-answer`, stay as they were, and Heimdall
never hears of them.

### Specs and services

Each capability a module can call, its own storage, notifications, Bifrost's data, module jobs,
Discuss, Slack and links, is described once, in a JSON spec of its own in
`modules/protocol/capabilities`, and `modules/protocol/core.json` holds what the router owns: the
order of the capabilities, the order of the refusal codes, the core's own codes and the call cap. A
spec gives each call its wire name, the permission it needs, its args and their caps, its answer,
how sample data answers it and examples of what it gives, along with the capability's limits and
refusal codes. The generator, `node modules/protocol/generate.ts`, writes Heimdall's parse of each
call, its answer types and the protocol its service implements into `Heimdall/Model/Capabilities`,
the framework's call functions, its types, the SDK's catalogue of every call by its path on
`bifrost` and the harness's checks into `modules/framework/src/client/generated` and
`src/testing/generated`, and this doc's Calls, refusal and call caps tables, between their markers,
which is why they only change with a spec. So Heimdall and an author's tests read a call's args by
the same rules, though Bifrost never reads a spec while it runs and Swift's check is still the only
one that counts. `modules/protocol/README.md` covers the format, the commands and what a new call
takes.

The specs also make sure a module that's already installed keeps working.
`modules/protocol/wire.lock.json` keeps, for `core.json` and each capability, a revision, a
fingerprint of everything about it a module could notice, down to the core's refusal codes and the
cap on every call, and the revision that brought each call, arg, code and the like, which is where
this doc's "since" notes come from. Nobody types a revision: the generator works each one out
against the lock as the base commit has it, so anything a module could notice that changed goes up
by one from the base however many edits made it, and a change can't rewrite the lock to suit itself.
Once a release has shipped something, it refuses a change to it that would break a module whatever
else changes, such as a call, an arg, a code or a cap that goes, a cap that allows less, read the
way it means it, so a lower value, a narrower range, a shorter time allowed or a longer wait, a rate
that lets a call be made less often, any change to a permission's target but a higher limit, as
saved grants would need a migration, or a new value in an enum an answer gives, unless the spec says
the enum is open. The protocol README lists every rule. What the releases shipped is in
`modules/protocol/released/`, a file for each revision of the core and of each capability, and the
same change to something no release has shipped only comes up for review, marked as unreleased. A
cap whose spec marks it `reviewOnly`, as a default the user can change or something about how
Bifrost works, such as when storage writes to disk, only gets a review, like any other change of
policy, such as a permission's tier. Wording such as a refusal's message stays out of it, and so
does the order of anything a module reads by name or as a set, such as an enum's values.
`scripts/check.sh` runs it with `--check`, which also fails when a generated file is stale, and CI
hands it the PR's base commit, or the commit before the push. Every example in a spec runs through
Heimdall's router as a sample run (`CapabilityExamplesTests`) and through the framework's harness
(`capability-examples.test.ts`), so both give the same answer, or the same refusal, for the same
call. Those two agree because the same generator made both sides,
so three modules built with older SDKs are kept compiled in HeimdallTests' `Fixtures/OldClients` as
well: a development client built from the v1.7.0 source, the unreleased Slack and links client from
eb0222a9, and one built with the packages 2.0.0 published.
`scripts/module-host-check/old-clients.sh`, which `scripts/check.sh` runs, starts each one in the
real module host with the router answering over the samples and checks what the old client saw, so a
change that breaks a module built with an older SDK fails there even when the specs and the
generated code still agree. Each fixture's README says which commit it came from, how it was built
and the digest a test holds it to, and
[release.md](../release.md#keep-a-module-from-the-first-release) has the steps to keep one. The same
script runs `Fixtures/SameBundle` too, a module built from today's client against a test baseline of
v1.7.0's surface, so Slack sits above it. That one bundle runs on a Bifrost without Slack, where it
falls back without a Slack call, on one with Slack, where its read reaches the sample service, and
on one where `slack-read` isn't allowed, where the read comes back `not-allowed`. Its build is
committed as well, and a modules test fails until it's rebuilt whenever the client or the generator
changes it.

Each capability has a service of its own in `Services/Capabilities` that does its work:
`StorageService`, `NotifyService`, `BifrostDataService`, `JobsService`, `DiscussService`,
`SlackService` and `LinksService`. `HeimdallCore` makes one of each for every module's real runs and
keeps the grants, the records, the desk and `heimdall.json` itself. A service gets the module a call
came from as a `CallingModule` and reads its grants only through that, in the same main-actor turn
as whatever it does, so a switch you turn off while a call waits stops the call. The core tells
every service once, in `core.json`'s order, when a module's run ends, when one of its permissions
goes off, whether by a switch in Settings, one in an approval or a version that no longer asks for
it (Slack disconnecting or signing Bifrost out counts for each module that held `slack-read`), when
it's removed and when Bifrost quits. That's how a run's end cancels the module's jobs and hands the
Slack reader its stop, how a Remove closes and deletes its storage, and how a quit ends every job
and waits for each storage to write its newest values.

The router knows no call by name. It asks the run's `CallPolicy`, which the core makes for a real
run and the hub for a sample run, whether the module's on, whether you allowed the permission a
call needs and chose the target it reads, such as a Slack channel, and which of Bifrost's secrets
to mask in the answer. The generated `ModuleCall` reads the call and hands it to its capability's
service in a `CapabilityServices`, which holds the core's services for a real run and samples for
a sample run, so nothing a sample run calls can reach a real service. `CallLimits`,
`CallRefusal`'s codes and messages, `ModulePermission`'s ids, tiers and titles, the keys
sample-data.json takes and the host inventory, `HostInventory.current`, are generated from the
specs too, the inventory with each capability at the revision `wire.lock.json` gives it and its
spec's limits. What Heimdall sends a module unasked, such as a refresh or a change to Slack's
channels, is made by `ModuleSignal` alone, and a test holds each one's name and value to the spec
that has it.

### Storage

Each module has a small store of its own, which survives a Reload, an update and a restart and goes
when the module's removed, or when you clear it after the module loses Slack (see "Clearing what a
module stored"). Keys are 1 to 64 characters of `a-z`, `0-9`, `.`, `_` and `-`, the encoded values
add up to at most 1 MiB, and a change waits a second for each 64 KiB the values take, from one
second up to 16, before it reaches the disk, so a burst of sets writes once with the newest values
and a module that keeps setting a big value can't have its file rewritten every second. The wait
goes by the size the write takes, so values that grow while it runs make it wait longer. The file is
compact JSON, so the cap counts exactly the bytes on disk (`docs/behaviour/stores.md`). A set that
would go over the cap is refused with `storage-full` and changes nothing.

### Module jobs

`llm.job` runs a short job on the Claude Code CLI that Bifrost already found, with the model you
pick for the module. A job can't use tools, the web or any file, and nothing it does is saved: the
job runs in print mode with `--safe-mode`, no saved session, no slash commands, no tools, no MCP
servers, no settings files, no CLAUDE.md, no git details, no hooks, memory or skill shell commands,
every file read denied (`Read(//**)`), and a permission mode that turns down anything it would ask
about (`SealedAgent`, which Explain and the writer of the Daily update use too). `@path` mentions in
the text are switched off as well, which needs Claude Code 2.1.299 or later, so a job checks the
version first and doesn't start on an older one or on one it can't read. The text goes in on stdin:
"This is a Bifrost module job.", the prompt, the input in an `<input>` block when there is one, and
for a JSON job "Answer with only one JSON value and no other text." The prompt and the input are
cleaned and go through the secret filter first, as they leave the Mac, and the answer is filtered on
the way back.
A JSON job whose answer isn't one JSON value, with or without a fenced block around it, is
`job-not-json`.

- **When it starts.** A job needs `llm-jobs`, room under the module's daily cap, counting its own
  waiting jobs as well as those that have started, and then room under the daily cap for all
  modules, counting only the jobs that have started, so one module's waiting jobs can't hold the
  others' room. It then waits for Refresh in the title bar, unless the module has `llm-jobs-auto`,
  and then for a place: one job for each module at a time and two in all. A free place goes to the
  module that started a job least recently, so two busy modules can't keep a third waiting.
  Permissions and both caps are read again while a job waits, so turning `llm-jobs` off ends it, a
  cap that's been reached by the time its turn comes ends it uncounted, and turning
  `llm-jobs-auto` on or off frees it or sends it back to wait for Refresh.
- **Caps.** The daily cap is 50 jobs unless the manifest suggests 1 to 500 and you allow it, or you
  set one in Settings > Modules, and a job counts once it starts, on the local day. If the date goes
  back a day, as on a flight west after midnight, the count goes on. Every module's
  jobs together also have a daily cap, 200 unless you set one from 1 to 1,000 in Settings > Modules
  (user decision, 2026-12-16). It's counted in `heimdall.json` apart from the modules' records, so
  removing a module doesn't give its jobs back for the day. A job past the module's own cap gets
  `job-cap-reached`, and one past the cap for all modules gets `bifrost-job-cap-reached`, "Daily
  module job cap reached.", so a module can tell the two apart, and the module's own cap is checked
  first. A job waits at most 10 minutes for its turn and runs at most 2 minutes, with at most 1 MiB
  of output. The prompt takes up to 8,000 units and the input up to 24,000, and the host's 32 KiB
  cap on a call's args still comes first. Jobs run at utility priority.
- **Where it runs.** Each module has a job folder in a folder of its own in the per-user temporary
  folder, named after the support folder so Bifrost Dev and Bifrost never share one. It's emptied
  before and after every run, and all of them are emptied when Bifrost starts and when a module is
  removed.
- **When it stops.** A job ends when its module's last panel closes (user decision, 2026-12-01),
  when the module's removed, when Developer mode goes off for a dev module and when Bifrost quits,
  and the CLI process goes with it, so none is left behind. A job that fails writes "A module job
  failed." to the Event log, with the first line of what went wrong under it, masked and cut short,
  for example "the job stopped with code 1." or "the job's answer couldn't be read.". That line
  stays in memory. The module only gets `job-failed`, or `job-timed-out` when the time ran out. With
  no Claude Code on the Mac a job doesn't start and doesn't count, and the Event log says "A module
  job didn't start." once for each module. A Claude Code that's too old for jobs gives "A
  module job didn't start." with, for example, "Module jobs need Claude Code 2.1.299 or later, and
  this Mac has 2.1.298. Update Claude Code."
- **What it started with.** The CLI says at the start of its output which tools, servers and plugins
  it has. If that's anything but the CLI's own plugins, or it doesn't say, the answer is thrown away
  and the job fails: the Event log has "A module job failed." with "It didn't run with everything
  turned off, so Bifrost threw its answer away." and what was found, and the module gets
  `job-failed`.
- **Managed hooks.** An administrator's managed hooks and plugins still run for a job, as safe
  mode keeps them by design, and they can see its masked prompt. A managed plugin isn't one of the
  CLI's own, so where the CLI lists it, no job gets an answer through, as with Explain. The CLI
  leads a process group of its own and Bifrost ends the whole group with the job, and once more
  after the CLI ends, so nothing a hook or plugin starts in it outlives the job. A process that
  leaves the group with `setsid` or `setpgid` can still outlive it, and so can one a hook starts
  through launchd, as `open` does, which was never in the group (`docs/behaviour/process.md`). A CLI
  that doesn't start in a group of its own is killed at once and the job fails, with "Couldn't start
  the module job in its own process group." in the Event log.
- A job's model is the one you picked in Settings, then the manifest's suggestion as you last
  allowed it, then the Claude Code CLI's own default.

### Discuss

`discuss.request` and the `DiscussButton` block both ask Heimdall to show a request in its panel:
a title and up to eight cards, each with a label and a text the module wrote. The call answers
`null` at once, as the module only suggests, and doesn't hear what you do with it.

- The panel shows "\<name\> suggests a session", the module's title and cards in a dashed box
  under the line "From the module. These aren't sent with your prompt, so copy what you need.",
  each card with a Copy button that reads Copied once pressed, then your prompt, which always
  starts empty and is the only thing sent to the session, and the folder.
- Start session stays off until there's a prompt and a folder. Choose… picks the folder, and one
  that holds module data (`Modules/`, which holds every installed module's files, the module job
  folders and anything inside them) is refused with "Bifrost can't start a session in this folder
  because it contains module data. Choose another folder." So is each dev module's own folder, each
  folder a module was installed from, and anything inside them, whatever Developer mode is, as the
  author wrote them and a `CLAUDE.md`, settings or a hook there would steer the session. The check
  goes by the device and inode of each folder, so a link or a path through `..` can't get round it.
- The session starts with the default model and no permission mode, named "\<module name\>: " and
  the start of your prompt, and its chat opens as a New session's does. Bifrost remembers the ids
  of the sessions started this way, the newest 1,000 of them, which is 500 starts as each records
  two, the short id and the row id, and keeps them out of the module's session list.
- A start that ends with "Claude Code didn't give the new session an ID. Try again in a moment."
  (`startGaveNoId`) may still have brought a session up, as the CLI ended well but its id couldn't
  be read, so the request closes rather than inviting a second start. The first new session with its
  name in its folder is taken for it and kept out of the module's session list like the others.
- One request is open across all modules, and a second one is refused with `discuss-open`. After
  you cancel, that module waits 5 seconds (`discuss-too-soon`), and each cancel in a row doubles
  the wait, to 10 seconds, 20 and so on up to 5 minutes, so a module can't keep putting the same
  request back in front of you. Starting a session from one of its requests takes it back to 5
  seconds. A press of a DiscussButton skips the wait, as it's you asking.
- Turning off `discuss`, removing the module or turning off Developer mode for a dev module takes
  its request off the panel without counting as a cancel.

The `DiscussButton` block takes `title` (1 to 80 characters on one line), `cards`, `label` and
`disabled`. It draws as a dialog button with a message icon that the module can't change and the
label, or "Discuss" when it gives none. A press builds the request from the block's own `title`
and `cards` and hands it straight to Heimdall, so the module never hears of it and can't fake one.
The button is off while the module shows a notice, after `discuss` is turned off, in sample mode
and while the module sets `disabled`.

### Heimdall's panel

Heimdall's panel (`heimdall` in the layout) holds one item at a time, an approval, a channel picker,
a Discuss request, a link's confirm, the notice of a link it didn't open or the offer to clear what
a module stored, and says "Nothing's waiting for you here." when you open it with nothing queued. It
opens by itself when something needs you and closes again once the last item has been answered.
Everything a module wrote in it is clipped to its own frame, so combining marks can't paint over the
lines around it, and the module's id and source, as "\<id\> · \<source\>", sit under each heading,
so a module can't pass itself off as another or as Bifrost. The source is a dev module's folder, a
folder install's folder or `github.com/owner/name`, with your home folder as `~`. Its frame has a
purple top line and a purple border whenever it's the active tab, and a purple glow instead of the
cyan one only while it's on top (`docs/behaviour/windows.md`). The buttons of an approval, a picker,
a link confirm and an offer to clear only count once the item has shown for half a second, so the
second click of a double-click on Allow can't answer what comes up under it, and closing the panel
answers every approval No and every offer to clear Keep, and cancels its pickers, link confirms and
a Discuss request.

## Slack

A module that holds `slack-read` can read the public Slack channels you chose for it, and nothing
else in Slack. Bifrost does the reading itself, through one Slack connection that belongs to
Heimdall, so a module never holds a token, never names a channel you didn't choose and gets
Slack's text through the secret filter like any other answer. Slack is only there in a build with
the module host.

### Connecting

Slack connects from the Slack group at the top of Settings > Modules (`docs/behaviour/settings.md`).
Connect Slack starts a sign-in with PKCE and no client secret (`SlackAccount` and `SlackSignIn`):
Bifrost opens Slack's authorize page in your browser, asking for three user scopes and nothing
else, `channels:history`, `channels:read` and `users:read`, then waits up to 10 minutes for Slack to
send the browser back to its own URL scheme, `bifrost://slack-auth` for the Release app or
`bifrost-dev://slack-auth` for Bifrost Dev, as each build's Info.plist claims its own. A state
value ties the callback to the sign-in that asked for it, so a link some web page opens, a second
callback or one after the wait is ignored, and the Event log says "Slack: a sign-in link Bifrost
didn't start was ignored." at most once a minute. Bifrost swaps the code for tokens with the
verifier only it knows. A grant with any scope beyond those three, or with a bot token, has every
token revoked straight away and nothing kept. Then `auth.test` gives the workspace's address, the
tokens go into the keychain, and only then does `slack.json` name the workspace
(`docs/behaviour/stores.md`). The window comes forward and the Event log says "Slack: connected to
\<workspace\>."

Bifrost never reads or sends a direct message. Its scopes don't cover them, every channel id has to
be a `C` id before any request goes out, and the reader asks `conversations.list` for public
channels only and takes one only on Slack's word that it's public (`SlackEligibility`):
`is_private` and `is_mpim` both there and false, `is_im` and `is_group` not true, and `is_channel`
not false. The scopes are the real barrier. When a list has channels left out only because Slack
didn't send `is_private` or `is_mpim`, the Event log says "Slack: left \<n\> channels out of the
list, as Slack didn't say if they're public." with no names. Bifrost never holds a client secret
either.

The sign-in goes through Bifrost's own Slack app, which anyone can connect with one Allow, or
through an app you've made for your workspace, once you've given its client ID under "Use your own
Slack app". Your own app reads at Slack's usual limits rather than the ones Slack gives an app
that isn't on its Marketplace yet. A connection belongs to the app that made it, which refreshes it
and sets how fast the reader may ask, so changing the app disconnects Slack first.

### Tokens and signing out

Nothing reads the keychain until a token is needed, so a Bifrost that's connected with no Slack
module running never touches it. The first read keeps the pair in memory. When the access token
has 5 minutes or less left, one refresh runs however many reads ask at once, and its new pair is
saved to the keychain before a token goes out. While the pair is in memory the secret filter masks
both tokens, so neither can reach a module in any answer.

Slack can sign Bifrost out. A refresh Slack refuses for good, as it does a revoked or expired
refresh token, forgets the sign-in, writes "Slack: the sign-in has expired, so Slack needs
connecting again." to the Event log, and Settings says "Slack has signed Bifrost out, so connect
again to keep reading channels." in the warning colour, after a restart as well, until you connect
again. A refresh whose new pair the keychain refuses to save signs Slack out at once in the same
way, with both pairs revoked first, as nothing could reach the new one after a quit and it would
still be live at Slack. Its line is "Slack: the keychain wouldn't save the new sign-in, so Slack
needs connecting again." A keychain item for another workspace, or one that won't read, has its
tokens revoked and signs out too.

A keychain that's only locked, as it can be while the screen is, signs nothing out. Slack spends a
refresh token as it gives the new pair, so Bifrost makes sure the keychain opens before it
refreshes. Until it does, the old access token goes on for the minutes it has left, and after that
a read waits as it does for Slack. If the keychain locks in the moment between that check and the
save, the new pair stays in memory, and the next token anyone asks for saves it first.

Disconnect has the reader drop every message it holds, then revokes the refresh token and then the
access token at Slack, so neither can be used or renewed, deletes both from the keychain and
forgets the workspace, whatever Slack answered, and the Event log says "Slack: disconnected." The
revokes can take up to a minute on a slow network, so the buttons of the Slack group are off until
it's done, and slack.json says that it's under way. If you quit meanwhile, the next start isn't
connected and finishes what was left. When the pair isn't in memory and the keychain won't hand it
over, Disconnect stops and Slack stays connected, as forgetting the workspace would leave a live
refresh token nothing could reach. Settings then says "Couldn't disconnect, the keychain didn't
open. Try again." under the button, and the Event log "Slack: couldn't disconnect, the keychain
didn't open."

From the moment a Disconnect or a sign-out starts, every Slack call gets `slack-not-connected`,
and once the reader has dropped what it held, every running module that reads Slack hears an update
(see "The update signal"). A read, a user lookup or the picker's list that was asked for before it
is refused too, whenever its answer comes, even once Slack is connected again.

### Which workspace

The channels you choose belong to the workspace you chose them in. A channel's id means nothing
outside its workspace, so connecting to another one never hands a module anything there:

- Connected to the same workspace again, after a Disconnect, a sign-out or a restart, a module has
  its channels back without a new answer.
- Connected to another one, it reads nothing until you choose channels there, not even a channel
  with the same id. Its row in Settings > Modules says "No channels chosen in this workspace. Those
  from another workspace are kept." Turning `slack-read` off and on there leaves the other
  workspace's channels as they were.
- With Slack not connected, the row says "Reconnect the workspace to use the chosen channels.", and
  a call for one of them gets `slack-not-connected`. A channel you never chose in any workspace is
  still `channel-not-chosen`.

Bifrost knows the workspace by the team's id Slack gave it with the sign-in, which stays the same
when the workspace is renamed. Channels saved before Bifrost kept the workspace don't count, as
nothing says whose they were (`docs/behaviour/stores.md`).

### The channel picker

The channel picker lives in Heimdall's panel, as choosing a target is part of allowing a permission
(user decision, 2026-12-09). It opens by itself after an Allow that gives `slack-read` to a module
with no channels chosen yet in the connected workspace, and from "Choose channels…" on the module's
`slack-read` row in Settings > Modules while that's on. A module can never open it.

It reads "Choose channels for \<name\>", with the module's id and source under it, then "\<name\>
can read messages in the public channels you tick, and nothing else in Slack." With Bifrost's own
app it adds "Until Bifrost is on the Slack Marketplace, Slack lets it read one channel a minute, so
a few channels work best." Under that come the workspace the list is from, as "Workspace:
\<name\>", a Search channels field, "\<n\> of 20 chosen" and Slack's public channels that aren't
archived, each on one line with `#` in front, with the module's own channels ticked, then Cancel and
Save.

- The list loads as the picker shows, with "Loading your channels…", 999 channels at a time and up
  to 10 pages, so in a workspace with more than about 10,000 some are missing from it, and it's
  kept for 10 minutes. One that hasn't come within 30 s, or that Slack failed, says "Bifrost
  couldn't load your channels from Slack, so try again in a minute." with Try again.
- The workspace's name comes with the list, from the sign-in the list was asked for with, so it's
  never one workspace's name over another's channels. It's the name Slack gave at that sign-in, so a
  workspace that's been renamed since shows its new one the next time you connect. With no name it
  shows the workspace's id.
- With Slack not connected it says "Connect Slack in Settings > Modules first." with Open Settings,
  and the list loads by itself once Slack connects.
- Your ticks belong to the workspace the list came from. A list from another one starts them again
  from what the module reads there, and a Save keeps them under the workspace you ticked them in,
  even if Slack has connected to another since.
- A channel the module reads, or that you've ticked, that Slack's list doesn't have any more stays
  at the top under its id, so a Save never drops it without you seeing and you can untick it.
  Nothing past the twentieth can be ticked.
- Save needs the list, so you've seen what you're saving. Cancel, or closing the panel, keeps the
  channels as they were.

Heimdall keeps only the ids of the channels you chose and of their workspace, in `heimdall.json`,
and the names Settings shows stay in memory. A Save that changes them tells the module, and a
channel it loses is let go of in the reader, so the module can't look up the people who wrote there
any more.

### Reading

The reader (`SlackReader`) reads Slack when a running module asks, within Slack's limits, and holds
what it read in memory only. Slack's limits are per method, per workspace and per app, so every
Bifrost connected through Bifrost's own app in a workspace shares one budget, and Slack's
`Retry-After` is what really governs it. The budget only keeps Bifrost from asking early
(`SlackBudget`):

| Method | Bifrost's app | Your own app |
| --- | --- | --- |
| `conversations.history` and `conversations.replies` | 1 a minute each, 15 messages a call | 1 every 1.2 s, 100 messages a call |
| `conversations.list` | 1 every 3 s | 1 every 3 s |
| `conversations.info` | 1 every 1.2 s | 1 every 1.2 s |
| `users.info` | 1 every 0.6 s | 1 every 0.6 s |

Each method has its own queue, and one fetch runs from each at a time. A 429 holds that method back
for Slack's `Retry-After`, from 1 s to 15 minutes, or a minute when it gives none, the fetch goes
back to the front of its queue, and the Event log says "Slack: \<method\> is waiting \<n\> s, as
Slack asked Bifrost to slow down." at most once a minute for each method. That wait belongs to the
workspace it came from, so another one you connect to doesn't sit through it, and it still holds if
you go back within the time. The spacing in the table stays the same across a change of workspace.
A 429 on the refresh of a token that a read needed first holds the read's method back the same way.

- A channel read in the last minute, or the last 10 s with your own app, is answered from memory
  with no call. Otherwise the ask queues one fetch for it, or joins the one already queued, and
  waits up to 10 s for it when the queue can start it now. When it can't, the answer comes at once
  from memory with `pending: true`, and an update follows when the fetch ends.
- A fetch reads the newest page and merges it with what's held. When that page's oldest message is
  newer than the newest one held, up to three older pages fill the gap, and a read of several
  pages counts as fresh from its last page. A gap they don't fill, or one whose page fails, stays
  open, and the next read goes on with it.
- When a channel holds fewer messages than a module asked for and Slack has more, up to three older
  pages bring them in the background. The page the module got already isn't `pending` for that, as
  plenty of modules show nothing until a page is there, and an update comes with each page that
  brings something. A newest page that's due goes ahead of one that still waits.
- A channel keeps its newest 200 messages. A message is its `ts`, its author's id (or `null`), its
  text in Slack's own markup, cleaned of hidden characters and cut to 4,000 units with "…", its
  `threadTs` (or `null` outside a thread), how many replies it has and whether it was edited.
  Joins, leaves and changes of topic, purpose, name or pins aren't anyone's messages, so they're
  left out.
- `slack.history` gives up to `limit` of the channel's newest messages, newest first. A page can
  hold fewer than asked, as the answer is cut to fit the host's line, keeping the newest.
- A thread is read only for a parent the reader holds in that channel with at least one reply, and
  any other `ts` is `bad-input`. It's read from the parent on to its end, and the page is the
  parent, then the replies oldest first, cut to fit as a channel's is. The first four pages are the
  read an ask waits for, or gets `pending` for, and any after those come in the background, with an
  update for each. A thread that long is only read whole once: later reads start at its newest
  replies, going back half a page, so an edit or a deletion further back doesn't show until the
  reader lets go of the thread. The reader holds at most 50 threads.
- A user is looked up only when a message the asking module has read names them, as its author or
  in a mention, so a module can't make Bifrost spend the workspace's budget on whoever it names.
  A name is the display name, else the real name, else the user name, kept for an hour, for 500
  users at most. A lookup that doesn't land within 10 s, or one for someone the module hasn't seen,
  answers `null`, and a name that lands after that sends an update for the module's channels that
  name the user.
- `slack.channels` names the chosen channels from the picker's list or `conversations.info`, each
  kept for an hour, and leaves out any that isn't a public channel any more or whose lookup Slack
  refuses. When the names haven't all come within 30 s it answers `too-fast`, as that's Bifrost
  waiting its turn rather than Slack failing, and the lookups go on, so the next ask has them.
- A fetch that finds no network goes back to the front of its queue and is tried again after 2, 5
  and 10 s, and only fails after that. The picker's list isn't, as its own Try again is there.
- A fetch Slack fails is the answer to every ask until the channel is due again, as a fresh read
  is, so a module that asks again on every update can't make Bifrost read a failing Slack any
  faster than a working one. The module gets `call-failed`, and the Event log says "Bifrost couldn't
  read Slack." with the code, at most once a minute for each method and code.
- When Slack refuses a channel it gave Bifrost before, as when it's been made private or deleted,
  what the reader held for it goes at once: its messages, its threads, its name and who wrote there.
  A refusal is any code but the ones for Slack being down, slow or busy, or for a sign-in or a page
  cursor that's run out, so a code Bifrost doesn't know counts as one. `thread_not_found` only takes
  its own thread, whichever page of it Slack was asked for.
- The same goes when `conversations.info` says a channel isn't public or that Slack doesn't have it,
  and then a read of it is refused with no request to Slack for as long as that answer is kept, an
  hour at most, or until the picker's list has the channel as public again. A list that was
  already on its way when Slack said so doesn't count. The Event log says why the channel went
  quiet, once until Slack says it's public again.
- When Slack has said `channel_not_found`, or that a channel isn't public, that one channel also
  leaves the picker's list Bifrost is keeping for that workspace, with no request and no change to
  the rest or to how long it's kept. It's back once Slack lets Bifrost read it, or a list asked for
  after that has it. Slack being down or slow, a sign-in or a missing permission, or a code Bifrost
  doesn't know isn't Slack saying no, so the list stays as it was. A picker that's already open
  shows the change the next time it loads.
- A channel that's gone or isn't public any more is `channel-not-readable` to a module that has it
  ticked, for its messages and its threads, rather than `call-failed`, so the framework's hooks take
  the old page off the screen instead of keeping it beside a retry that can't work. It comes when
  Slack says `channel_not_found` or a lookup didn't show the channel's public, and it doesn't say
  which. `slack.channels` leaves the same channel out, so a module learns nothing it couldn't tell
  already. Anything else Slack refuses a channel for, a code Bifrost doesn't know among them, is
  still `call-failed`.
- A module can have at most 20 fetches waiting.

What the reader holds goes when Bifrost quits, at a Disconnect or a sign-out, 30 minutes after the
last ask for it, and a minute after the last running module that asked about it has stopped. A
module that stops, as when its last panel closes, takes its waiting fetches with it unless another
module asked for them too, and a fetch it was the last asker of keeps nothing it reads, so Bifrost
only reads a channel while a module that uses it is open. A module that loses a channel lets go of
it the same way.

A call that was checked just before its run stopped, or just before you took its channel away in the
picker, never reaches Slack, whether the call or the change gets to the reader first. The Slack
service counts every stop and every lost channel it hands the reader, each call carries the count
from the moment it was checked, and the reader refuses a call once it has heard of more,
`module-off` for a stopped run and `channel-not-chosen` for a lost channel, even when you've ticked
it again since. A read of one channel only counts that channel's losses, and the channel list and a
user lookup only count stops.

### The update signal

Bifrost tells each running module that holds `slack-read` when what it can read has changed, with
an `update` signal that names the channels it reads among those that changed, such as
`{"slack": ["C0123ABCD"]}`. It comes:

- when the reader has seen the messages of a channel, or of one of its threads, change;
- when a read the module was answered `pending` for has ended, whether it changed anything or
  failed, so no page stays pending for good;
- when a user's name lands after the lookup that asked for it had given up;
- with `"chosen": true`, when you change the module's channels in the picker, naming the new set
  and then what it lost, and when you turn `slack-read` off or back on, naming all of them;
- with `"connection": true` and the channels the module has in that workspace, right after Slack
  connects and once a Disconnect or a sign-out has dropped what the reader held.

It never names a channel of another workspace. A module with no channels there, or none anywhere,
still hears that Slack connected or went, with an empty list, as what its calls get has changed, and
`useSlack` asks again for its channel then whether the update names it or not.

The flags are there because the framework's hooks take no notice of a read's own updates after
`call-failed`, and only an update that says what the module can read has changed wakes them. Apart
from that they wait for you to press Refresh, though `useSlack` also asks again after a minute, and
after twice as long each time Slack fails it again, up to 16 minutes
(`modules/framework/guides/slack.md`). A module in sample mode never hears an update, and one that a
full outbox turns away isn't sent again, so an update can be lost. The framework asks again by
itself while a page is pending. Anything else its hooks hold, such as a page of a channel you've
just unticked, stays on screen until they next ask: at a Refresh, a reload or the next change. The
module can't read anything new from that channel meanwhile, as Bifrost has already taken it away.

### The Event log

Each Slack read a module makes writes a line with the module's id in front, at most one a minute
for each module, part and target, so a module that reads a channel every few seconds can't flood
the log (user decision, 2026-12-09). A line names what was read and never holds any of it:
"\<id\>: read Slack channel \<channel\>.", "\<id\>: listed its Slack channels.", "\<id\>: read a
Slack thread in \<channel\>." and "\<id\>: looked up Slack users." A thread's `ts` and a user's id
are whatever the module asks for, so those two get one line a minute for each module whatever they
name, and a thread's line names the channel of the first one in that minute (user decision,
2026-12-10).

Slack's connection writes these, and none of them, or of the reader's, holds a token, a code, a
verifier, a state or anything Slack wrote:

| When | Line |
| --- | --- |
| Slack connects | Slack: connected to \<workspace\>. |
| Disconnect | Slack: disconnected. |
| Slack refused a refresh | Slack: the sign-in has expired, so Slack needs connecting again. |
| The keychain wouldn't save a refresh | Slack: the keychain wouldn't save the new sign-in, so Slack needs connecting again. |
| The keychain stopped a Disconnect | Slack: couldn't disconnect, the keychain didn't open. |
| A callback Bifrost didn't start, once a minute at most | Slack: a sign-in link Bifrost didn't start was ignored. |
| Slack failed a call, once a minute for each method and code | Bifrost couldn't read Slack., or Bifrost couldn't sign in to Slack. for the sign-in, with "Slack's answer was \<code\>." or "Bifrost couldn't reach Slack." under it |
| A lookup says a chosen channel isn't public, or that Slack doesn't have it | Slack: stopped reading a channel, as it's gone or isn't public any more. |
| A lookup of a chosen channel leaves out `is_private` or `is_mpim` | Slack: stopped reading a channel, as Slack didn't say if it's public. |
| Slack asked Bifrost to wait, once a minute for each method | Slack: \<method\> is waiting \<n\> s, as Slack asked Bifrost to slow down. |
| The Release app's sign-in went to the login keychain, once a launch | Slack: the keychain wouldn't keep Bifrost's sign-in in its own item, so it's in your login keychain instead. |

### Clearing what a module stored

A module that reads Slack may have kept some of what it read in its own storage, so when it loses
Slack, Heimdall offers to clear that storage (user decision, 2026-12-16). The offer comes when you
turn the module's `slack-read` off, when an update or a Reload brings a manifest that no longer asks
for it, and when Slack disconnects or signs Bifrost out, for each module that held `slack-read` and
has stored something, and a module with nothing stored gets none.
Turning `open-links` off offers nothing, as it hands a module nothing it could keep. A dev module in
sample mode gets the offer too, as its real storage can still hold what an earlier run read.

The offer shows in Heimdall's panel as "Clear \<name\>'s stored data?", with the module's id and
source under it, then "\<name\> may have saved messages from Slack. Clearing deletes everything it
stored, settings included." and the buttons Keep and Clear data. Keep leaves everything as it is,
and so does closing the panel. Clear data stops the module first if it's running, so it can't write
back what it still holds in memory, then deletes its storage folder and everything in it, writes
"\<id\>: stored data cleared." to the Event log and starts the module again if it was running, as
Reload does, so it comes back as a fresh start. If the folder can't be deleted, the Event log says
that instead, and the module starts again with what it had. It never touches another module's
storage.

A module has one offer at a time, and one only goes up while the module is still listed and still
without `slack-read` or Slack. Turning `slack-read` back on takes it away, and so does a later
manifest that asks for it again once you allow it, while connecting Slack again doesn't, and a
module that's removed takes its offer with it. Only values the module could
get back count as stored, so a storage file Bifrost can't read, or one a later Bifrost wrote, gets
no offer, as the module opens it empty.

A dev module isn't listed while Developer mode is off, so Slack disconnecting or signing Bifrost
out then offers it nothing, and no offer comes once Developer mode is back on. Its data stays until
it loses `slack-read` or Slack again with Developer mode on, or you remove it. Turning Developer
mode off also takes a dev module's offer away and keeps its data.

### Sample data

In sample mode the Slack calls answer from `sample-data.json`, and Slack doesn't need to be
connected: `slack.channels` from its list of up to 20 channels, which count as the ones chosen,
`slack.history` from each channel's messages keyed by its id, `slack.thread` from each thread's
parent and replies keyed `C…/ts`, and `slack.user` from names keyed by user id, with `null` for a
user the file doesn't name. Each message has exactly the keys a real one has, `fetchedAt` is
`null`, and no Event log line is written.

## Links

A module shows a link as a `SourceLink` block, and only Heimdall opens one, on your own click. The
block takes a `label` (required, one line), `disabled`, and exactly one of two targets:

- `slack`, `{channel, ts, thread?}`, a Slack message, which needs only `slack-read`, as Heimdall
  builds the link itself from the workspace's address, so a module can't add anything to it:
  `<workspace>archives/<channel>/p<ts without its dot>`, with `?thread_ts=<thread>&cid=<channel>`
  after it for a reply. It opens straight away, with no confirm, while the module holds
  `slack-read`, you chose the channel for it in the workspace that's connected, and its address is
  `https` under `.slack.com`. A `thread` of `null` counts as none, so a message's `threadTs` can go
  in as it is.
- `href`, a web link, which needs `open-links` and goes through Heimdall's link rule.

A press goes straight to Heimdall and never to the module, so a module can't open anything without
your click and can't fake one. The link draws in Bifrost's own link look, with the dim text colour
that lightens under the pointer, and its tooltip is the whole URL, or "Open in Slack". It draws off,
at the opacity of Bifrost's other dead controls, while a press would do nothing: under a notice,
without the permission it needs, for a Slack message whose channel isn't chosen or while Slack
isn't connected, and while the module sets `disabled`.

### open-links and its hosts

`open-links` names up to 10 hosts in the manifest, and links to those open straight away while any
other link asks you first. With no `hosts` every link asks (user decision, 2026-12-09).

```json
{"id": "open-links", "reason": "Opens the pages a message links to.",
 "hosts": ["example.com", "*.example.org"]}
```

A host (`LinkHost`) is a domain name in lower-case ASCII, with any other letter written as an
`xn--` label, of 253 characters at most and two labels or more, each 1 to 63 letters, digits and
hyphens that don't start or end with a hyphen. The last label is letters only, so an IP address
can't pass for one, and `localhost` and anything under `.local`, `.localhost`, `.internal` or
`.arpa` are refused, as those reach your Mac or its network rather than the web. `*.` in front
covers every name under a domain of two labels or more but never the domain itself, so
`*.example.org` matches `www.example.org` and `a.b.example.org` and not `example.org`, while
`*.com` is refused. A shared suffix such as `*.co.uk` or `*.github.io` still passes, as the user
decided the rule stops there, so a wildcard trusts everything under it, which for a shared suffix is
everyone's sites. The approval shows each pattern exactly as the module wrote it, with a line for
what each wildcard covers.

### The link rule

A web link (`LinkRule`) is an `https` URL of 2,048 units at most, with no user or password, no port
but 443, a host that passes the rules above, and only the characters a URL can hold as they are,
so nothing hidden, no space and no backslash. A `SourceLink` whose `href` isn't one is refused like
any other bad prop, which pauses the module. A press then goes through these in order (user
decisions, 2026-12-09):

1. A link holding a token of a known form, or any secret Bifrost holds, Slack's tokens among them,
   in the URL or in its percent-decoded forms up to three rounds deep, isn't opened, approved host
   or not. Heimdall's panel says "Bifrost didn't open this link" and "It holds something that looks
   like a token or key, so it stays on your Mac." with OK.
2. A link to a host the module may open straight away opens in your default browser.
3. Any other link asks in Heimdall's panel: "Open this link?", "\<name\> wants to open this link in
   your browser.", the whole URL, wrapped, selectable and never cut, and "It goes to \<host\>.",
   with Open link and Cancel. Open link isn't the default button, so Return opens nothing, and the
   press reads everything again, the module's grant and Bifrost's secrets included, so a link that
   would now be refused gets the notice instead.

A confirm or a notice only goes up while Heimdall's panel is free, so a press while something else
waits there asks nothing.

The secret check is a best effort. It finds tokens of the forms it knows and the secrets Bifrost
holds, but a module that has a secret, such as one you typed or pasted into its field, can still
reverse it, write it in hex or split it over two query values, and an approved host then gets it
with no ask. So a host you allow is trusted with anything in its URL, and a wildcard with
everything under it, which is why the approval says to only allow sites you trust.

Each open, ask and refusal writes a line, at most one a minute for each module, kind and host:
"\<id\>: opened a link to \<host\>.", "\<id\>: asked to open a link to \<host\>.", "\<id\>: a link
to \<host\> wasn't opened, as it held what looks like a secret." and "\<id\>: opened a Slack message
in \<channel\>.", and an open writes its line once the browser has the link. In sample mode nothing
opens, and a press only writes "\<id\>: Sample data: a link to \<host\>.", with `slack.com` for a
Slack message. A link there follows the manifest, as nothing is granted: a web link needs
`open-links`, and a Slack message `slack-read` and a channel the sample file lists.

## Caps

Heimdall keeps every module to these (`ModuleLimits.standard` in Heimdall, `HostLimits` in
`BifrostModuleHostCore`). A text cap counts UTF-16 units rather than characters, as that's what
bounds the bytes once the text is on a line, and one character can carry any number of combining
marks.

| Cap | Value |
| --- | --- |
| Nodes in a module's tree, text nodes included | 5,000, counted once a whole batch is in |
| How deep the tree goes, with the root at 0 | 24 |
| Changes (ops) in one batch | 20,000 |
| Change rate | A bucket of 20,000 ops that refills at 5,000 a second, where a batch costs at least 1 |
| Long text: text nodes and an EmptyState's detail | 8,000 units, line feeds and tabs allowed |
| Short text: labels, titles and option values | 200 units on one line |
| A text field's value | 10,000 units |
| A text field's `maxLength` | 2,000 by default, at most 10,000 |
| `module.js` | 4 MiB of UTF-8, not empty |
| The line that carries the code to the host | 8 MiB |
| Any other line to the host | 64 KiB |
| A line from the host | 1 MiB |
| JSON nesting on a line either way | 16 levels |
| Event lines waiting to go to the host | 64 |
| Lines the host has read but the module hasn't handled | 1,024, past which the host ends |
| Calls waiting for an answer | 32 |
| A call's args and name | 32 KiB of JSON and 64 characters |
| A log line | 4 KiB |
| Log lines | 100 at once, then 20 a second |
| Memory (the host's footprint) | 256 MB, read about every 250 ms |
| Processor time | Three quarters of a core over a minute stops the module |
| Pings | One a second, and five missed in a row stop the module |
| The hello | 5 s |
| A second pause after a Resume | Within 2 minutes stops the module |
| The host's stderr kept for the log | The last 8 KiB |
| Combining marks | At most 4 on one character in a manifest's name, titles and reasons and a call's titles, labels, card texts and notification body |
| Text in the whole tree | 400,000 units across every string, text nodes and props |
| A second backlog overflow | Within 5 s of the first pauses the module |
| Batches waiting for a frame | 2 MiB of the lines they came in (about 20 MB read), past which they're dropped and the panels draw again from a snapshot |
| `bifrost-module.json` | 1 MiB |

Calls have caps of their own, which come from the capability specs in `modules/protocol`
(`CallLimits.standard` in Heimdall):

<!-- generated:call-caps -->

| Cap | Value |
| --- | --- |
| Calls per module | A bucket of 100 that refills at 100 a second, refused with `too-fast` past it |
| Storage sets per module | A bucket of 10 that refills at 10 a second |
| Storage | 1 MiB of encoded values, keys of 1 to 64 characters, a write waits 1 s for each 64 KiB, up to 16 s |
| Notifications per module | A bucket of 10, with one back every 6 s |
| A notification | A title of 1 to 80 units on one line, a body of up to 300 with LF allowed |
| A module job | A prompt of 1 to 8,000 units that isn't blank, an input of up to 24,000 |
| Module jobs | 50 a day unless set (1 to 500), 1 at a time for each module and 2 in all, 10 min to wait and 2 min to run, 1 MiB of output |
| Module jobs for all modules | 200 a day unless set (1 to 1,000, since jobs 2) |
| A Discuss request | A title of 1 to 80 units, up to 8 cards of a label up to 40 and a text of 1 to 4,000, one open at a time, 5 s after a cancel, doubled for each cancel in a row up to 5 min |
| Discuss session ids remembered | The newest 1,000, two for each start |

<!-- /generated:call-caps -->

Installs, updates and the author's tools have caps of their own (`InstallLimits.standard`):

| Cap | Value |
| --- | --- |
| A release's answer from GitHub | 1 MiB, nesting 16, checked on the raw bytes first |
| A tag's answer | 64 KiB |
| Release notes shown | 4,000 units after cleaning, cut at a whole character |
| A read of GitHub's JSON, over HTTPS or `gh`, and `gh`'s login check | 30 s |
| A file download, over HTTPS or `gh`, redirects included | 2 minutes |
| Redirects of a download | 3, over HTTPS, to the four GitHub hosts above |
| Approved tags kept for each module | The newest 100 |
| Versions kept for each module | The installed one and the one before |
| Update checks | 60 s after the window first shows and `installed.json` has opened, then every 24 hours, and on Check for updates |
| A dev reload after a change | 300 ms after the last change (`ModuleLimits.reloadDebounce`) |
| `sample-data.json` | 1 MiB, nesting 16, no link |

Slack and links have caps of their own (`SlackReader`, `SlackBudget`, `ChannelCache`, `CallLimits`,
`LinkRule` and `LinkHost`), and Slack's own limits are in "Reading":

| Cap | Value |
| --- | --- |
| Channels a module can read | 20 |
| Hosts on `open-links` | 10 |
| A web link | 2,048 units |
| `slack.history`'s `limit` | 1 to 50, and 30 when it's left out |
| A message's text | 4,000 units, cut with "…" |
| A channel's messages in memory | The newest 200 |
| Threads and users in memory | 50 and 500 |
| A channel or thread counts as fresh | 60 s, or 10 s with your own Slack app |
| A cold channel's ask waits for its fetch | Up to 10 s, when its queue can start it now |
| Older pages that fill a gap | 3 at most |
| Channel names, users and the channel list | Kept for 1 hour, 1 hour and 10 minutes |
| The names `slack.channels` waits for | 30 s, then `too-fast` |
| The picker's channel list | 999 a page, 10 pages, 30 s to come |
| Fetches waiting for one module | 20 |
| Slack's `Retry-After` | Taken from 1 s to 15 minutes, and 60 s when Slack gives none |
| What the reader holds | Until 30 minutes after the last ask, or a minute after the last running module that asked has stopped |
| A sign-in's wait for its callback | 10 minutes |
| An access token's refresh | When it has 5 minutes or less left |
| A Slack read's or a link's Event log line | One a minute for each module, part and target |

A module that goes over a tree or batch cap is paused, as is one that sends a line over 1 MiB, one
nested too deeply or one that isn't JSON. A line the host won't take ends the host instead, which
shows as a crash, though Heimdall checks its own lines against the host's caps first so that only a
host that's gone wrong meets one. The host keeps a module to the call caps itself: a 33rd call while
32 wait, or args over 32 KiB, gets a refusal such as `too-many-calls` straight from the host, and
Heimdall never hears of it. Every other call reaches Heimdall's router (see "Calls").

A Mac that sleeps, or App Nap holding Bifrost's timers, doesn't count against a module: a tick of
the watchdog that comes more than two pings late starts the count of missed pings and the minute of
processor time again. A module's own timers go by the wall clock, so one that came due while the Mac
slept fires as it wakes.

## Known limits

These are known and left as they are for now.

- The list of sessions Discuss started, which the module's session list leaves out, lives in
  `heimdall.json`. If that file can't be read, Bifrost starts it afresh, and a module with
  `read-sessions` sees the sessions Discuss started before that again.
- If the support folder refuses both a write and a delete until Bifrost quits, something you turned
  off can be on again after a restart. The permission's row says so while it's the case, and Bifrost
  keeps trying until it quits. The same goes for a power cut in the few milliseconds before the disk
  has the change. `docs/behaviour/stores.md` lists what's left under `module-grants`.
- An install, an update or a Go back saves the module's record first and the permissions you
  allowed after it, and a quit waits for both, but a crash between the two leaves the new
  permissions unanswered, so the module's next start asks you for them. A permission the module has
  that you switch off in that approval goes before either, so it's never left on. One
  that hasn't started saving when you quit isn't saved at all, so after the restart an update or a
  Go back leaves the module on the version it was on, and an install leaves it uninstalled.
- A module job's CLI is a child of Bifrost, and Bifrost ends it when the job ends, but if Bifrost
  itself crashes mid-job nothing is left to end it, so it runs until it finishes or gives up on its
  own. Its folder is emptied the next time Bifrost starts.
- A job's answer has to fit the 64 KiB line Heimdall sends the host, so a bigger one reaches the
  module as `call-too-large`, the stand-in for an answer whose line the host wouldn't take, and the
  job still counts against the day's cap, as it ran.
- Discuss refuses a module's own folder and anything inside it, but not a folder above it. A
  session started above a module's folder can read that module's `CLAUDE.md` if it works on files
  there, as it would in any folder you pick.
- A renamed GitHub repo answers its old name with a redirect, which Bifrost's plain HTTPS reads
  refuse, so an install or a check of a module whose repo was renamed says "GitHub sent an answer
  Bifrost couldn't read, so try again later." and doesn't try `gh`, though `gh` would follow it.
  Installing from the new name works.
- A release uploaded before June 2025 has no checksums, so Bifrost refuses it by design until its
  files are uploaded again.
- Bifrost makes the `Modules` folder in the support folder 0700 the way every store's folder is,
  without refusing a link in its place, so a link there would be followed. Everything below it,
  `installed` and each module's folders and files, is opened without following links. Only a
  program already running as you could put a link there, and that program could change the files
  anyway.
- Every Bifrost that connects a workspace through Bifrost's own Slack app shares Slack's one
  history call a minute there, so a busy workspace, or a module with several channels, reads
  slowly until Bifrost is on the Slack Marketplace. A module shows what's held, with `pending`,
  in the meantime, and your own Slack app is the way round it for one workspace.
- A message that gets its first reply after it has left the newest page can't open its thread, as
  only the newest page is read again, so the reader's copy of it still has no replies.
- An edit to an older message the reader holds only shows once the reader has let the channel go,
  30 minutes after the last ask or a minute after the modules that read it have stopped, for the
  same reason.
- A module that draws a `SourceLink` from a URL it found in a message pauses itself when that URL
  isn't a link Heimdall opens, as the `href` is refused like any other bad prop. The framework's
  harness refuses it the same way, so a test with such a message finds it
  (`modules/framework/guides/panels.md`).
- macOS gives `bifrost-dev://` to one Bifrost Dev, and every work tree's Debug build registers
  itself, so a sign-in in one copy can come back to another, which ignores a callback it didn't
  start, and the sign-in waiting in the first copy times out.
- A workspace that restricts which apps its members can add shows Slack's request page and never
  calls back, so the sign-in times out with "Slack didn't connect in time, so try again." until an
  admin approves the app.
- Bifrost Dev keeps Slack's sign-in in the login keychain, where an item is tied to the signature of
  the build that wrote it, so macOS may ask once after a rebuild, and Always Allow is fine. The
  Release app's item is in the data protection keychain, which doesn't ask, unless the keychain sent
  it to the login keychain instead, which the Event log says.
- A module panel that's a tab in Fixed and is also held by a frame of the hidden panel layout keeps
  its ended session counted as open after the hub closes it, until you leave Fixed. Turning
  Developer mode back on in Fixed then starts that dev module with no panel showing until you
  switch back to Panels.
