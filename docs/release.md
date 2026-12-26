# Releasing Bifrost

A release of Bifrost is a signed, notarised build of the app, published on the Releases page of the
Bifrost repo on GitHub together with the files that let installed copies update themselves, and,
when you ask for them, the two npm packages module authors build with. The Release workflow
(`.github/workflows/release.yml`) builds it on GitHub runners, and a person starts it by hand. This
page explains when a feature is ready for one, how a release runs, how the npm packages go out, how
to pull a release back, how the Electron copies that are still out there move to the native app (the
bridge) and how each release checks that they can, and the one-time set-up behind it all.

## What a release publishes

Each release publishes four files:

| File | What it's for |
| --- | --- |
| `Bifrost-arm64.dmg` | A manual install. The name has no version, so the README link `https://github.com/Keane54/bifrost/releases/latest/download/Bifrost-arm64.dmg` always gets the newest DMG. |
| `Bifrost-<version>-arm64-mac.zip` | The update archive. Both updaters download this same file: the Electron app's updater and Sparkle in the native app. |
| `latest-mac.yml` | The update feed that the Electron app reads. |
| `appcast.xml` | The update feed that the native app reads. |

An Electron copy looks at whichever release is newest when it next checks, however long ago it last
ran, so every release has to carry the Electron feed for as long as one might still be out there.

A release can also publish the module framework, `@bifrost-modules/module-framework`, and the
scaffold, `@bifrost-modules/create-module`, to npm at the app's version, but only when you tick
"Publish module packages to npm" and then approve the `npm` environment's deployment (see "The npm
packages").

## Versions

semantic-release picks the version from the commits since the last tag, with the rules in
`.releaserc.json`. A breaking change gives a new major version, `feat` a new minor version, and
`fix`, `perf`, `revert`, `docs`, `style`, `chore`, `refactor`, `test`, `build` and `ci` a patch.
Any other type, and a merge commit, gives no release. A commit counts as breaking when its type has
a `!` (`feat!: ...`) or its message has a `BREAKING CHANGE:` footer. The tags have the form
`v1.2.3`.

So after 1.7.0, a fix gives 1.7.1, a feature 1.8.0 and a breaking change 2.0.0. The last Electron
release was v0.9.0, and every version from 1.0.0 on is the native app.

The app's version (`CFBundleShortVersionString`) and its build number (`CFBundleVersion`) are both
the semantic-release version, for example 1.0.1. Sparkle decides whether an update is newer by
comparing `CFBundleVersion` with the version in the appcast, and its standard comparator orders
dotted versions, so the build number always rises with the version and there's no second number to
keep in step.

## When a feature is ready

Bifrost is a personal productivity app with very few users, a large automated test suite and
corrections that ship quickly. So the engineering is rigorous and the release process is light.

- **Finished means switched on.** A finished feature goes into the app everybody gets. No demo
  build, single-PR trial, acceptance period, "first" anything, checklist or separate yes for each
  switch stands before that. That nobody has used it by hand yet doesn't block a release, and
  neither does a risk that's only a theory.
- **What it does have to pass:** regression and integration tests, an independent review where it's
  warranted, realistic runs with fixtures and temporary repositories, and Debug and Release builds.
  Data loss, sending something twice, the wrong target, writes nobody asked for, leaked credentials
  and wider permissions get the full care every time. The app's own questions and consents stay.
- **If it's broken, fix it.** If a real correctness or security problem can't be solved now, say so
  and recommend something proportionate. What can wait goes in the backlog.

The owner says yes to merging and publishing.

## How a release runs

Start a release from Actions > Release > Run workflow on `main`, or with the GitHub CLI:

```sh
gh workflow run release.yml -R Keane54/bifrost -f mode=dry-run
```

Use `-f mode=release` for a real release, and add `-f publish_npm=true` to publish the module
packages to npm as well, which is the form's "Publish module packages to npm" box and is off unless
you tick it. There's nothing to type.

### Release notes

semantic-release makes the notes from the commits, by category, with their links and the breaking
changes, and most releases need no more than that. For a release that deserves an introduction, put
one in `docs/releases/<version>.md`, such as `docs/releases/2.1.0.md`. `scripts/release/summary.sh`
puts it above those notes, and without the file they simply go out alone.

Whoever prepares a big release drafts its introduction from the finished work and shows it to the
owner. The bundled `bifrost-release-notes` skill can write that draft, and it leaves the file for
you to read and commit. A small release doesn't need one, and it never holds a release up.

The introduction is about what's in it for the people who use Bifrost, not a second list of the
commits. It's Markdown, and GitHub, Sparkle's update window and the app's What's new dialog all show
it:

- Start with a paragraph and use `##` for the headings. A Bifrost from before 2.0 only shows what's
  above the first heading, and then the notes of the commits.
- Keep each paragraph and each item on one line, as GitHub makes a line break of every new line.
- Headings, lists, bold, `code` and links show well everywhere. Leave out pictures, tables and HTML.
- Leave out the version as a title and a link to the release, as both are there already.

Commit it as `docs(release-notes): …`. That's the one kind of commit that never makes a release, so
writing or correcting an introduction doesn't bring out a new version.

The workflow has eight jobs, and they're split for one reason: no third-party code ever runs next
to the signing keys or the npm token. Building the app runs code from its Swift packages, including
SwiftTerm's build plug-in, publishing runs semantic-release and its plugins from npm, and packing
the npm packages runs the module workspace's own build. On a GitHub runner any step of a job can
reach every secret that job holds, so the jobs that build, pack and publish have no secrets at all,
the job that holds the signing secrets builds nothing and runs no npm code, and the job that
publishes to npm runs nothing but GitHub's own actions and npm itself.

1. **Check** runs on a cheap Linux runner. It checks that CI passed for the commit at the top of
   `main` and, for a release with `publish_npm` ticked, that the last SDK Compatibility run on
   `main` passed too, as npm never takes the same version twice. It checks the module release table
   has a row for every release that bundles the module host and that the specs keep what every
   release has shipped
   (`node modules/protocol/generate.ts --check-release`, which prints the command that adds each
   missing row, and only warns in a dry run; see "After a release"), and asks semantic-release for
   the next version in a dry run. The dry run also writes the full release notes, with the
   introduction if there is one, to `.release-notes.md` (`scripts/release/save-notes.sh`).
   When no commit since the last release needs a new version, the run stops there and no macOS
   runner starts. The dry run stays in this job because semantic-release checks that it could push a
   tag even in a dry run, and the build job's token can only read.
2. **Build** runs on an `xcode-27` runner with no environment, no secrets and a read-only token. It
   checks that `main` hasn't moved, builds the Release app with its module host and the version
   from the check job, checks its Sparkle settings, and uploads the unsigned app and its version as
   a workflow artifact. The app goes into a `ditto` ZIP first, because an artifact doesn't keep the
   symbolic links and file modes inside `Sparkle.framework`. CI keeps its builds and package
   checkouts between runs to save time, but this job restores no cache and always builds the app
   from scratch. It fetches every package afresh at the revision `Package.resolved` pins, as long as
   the project and `Package.resolved` are in step, as Xcode resolves again rather than failing when
   they disagree. The unsigned app stays on the run for seven days, so the sign job can be re-run.
   The app's debug symbols stay for 90, as an artifact of their own.
3. **Sign** runs on a fresh `xcode-27` runner in the `release` environment, which holds the signing
   secrets and only allows `main`. Its token can only read, and it runs nothing but GitHub's own
   actions, Apple's tools and the repo's scripts. It checks that `main` hasn't moved, downloads the
   artifact and checks its version, and treats the app as data: nothing inside it ever runs, and
   `scripts/release/check-zip.sh` checks every entry of the ZIP stays inside `Bifrost.app`, that
   each link's target, read as bytes so a NUL can't hide in it, only goes down inside the app, and
   that no entry's mode could hide a folder from the next check, as well as that the ZIP holds
   nothing its central directory doesn't list and that each local header agrees with its listing,
   before `ditto` unpacks it. `scripts/release/check-unpack.sh` then checks that nothing but
   `Bifrost.app` came out and that no link inside it leads out, refusing any folder or link it
   can't read rather than skipping it, so a trick the first check missed still leaves nothing
   behind. The release notes come straight from the check job rather than through the artifact,
   so the build can't change the text in Sparkle's update window. The job fetches Sparkle's tools
   (see below), downloads the app of the last Electron release for the bridge check, writes out the
   provisioning profile and the plist inside it, builds a temporary keychain from the Developer ID
   certificate, and runs `scripts/release/prepare.sh` to sign the app and make the release files.
   Then it removes the key files and the profile before it deletes the keychain, so a failed delete
   can't leave them behind, and uploads the files as the `bifrost-files` artifact, which stays on
   the run for seven days in both modes.
4. **Check-app** runs in both modes on a `macos-26` runner, with no environment, no secrets
   and a read-only token, and the publish job waits for it. It checks out the commit the check job
   read, only for the repo's scripts, downloads `bifrost-files`, runs `check-zip.sh` on the update
   ZIP, unpacks it and runs `check-unpack.sh`, and checks the signature and the stapled ticket. Then
   it starts the signed app's pieces: `scripts/release/host-check.sh` runs the bundled module host,
   which has to turn its sandbox on, pass its self-test and say hello, and the app itself runs with
   just `--check-keychain`, which writes, reads and deletes an item of its own in the data
   protection keychain and prints PASS, FAIL or SKIP. macOS won't start an app whose profile doesn't
   allow its entitlements, so this catches a wrong profile too. A runner's keychain can refuse the
   app's group or want a person, which is a SKIP in the job summary rather than a failure, and the
   hands-on covers that on a real Mac. The host's hello comes before its JavaScript engine starts,
   so JavaScriptCore under a release signature stays with the signed run of Heimdall Verification.
   Last, `scripts/release/start-check.sh` starts the whole app and fails when it's gone within 20
   seconds or left a crash report, as a copy that crashes at its start can't update itself out of
   it.
5. **Publish** only runs in release mode, on a Linux runner with no environment and no secrets,
   and with a token that can push. It checks that `main` hasn't moved, downloads the files from the
   sign job and runs semantic-release, which only publishes (see below).
6. **npm-pack** runs beside the build, on a Linux runner with no environment, no secrets and a
   read-only token. It checks out the commit the check job read, installs the module workspace
   from its lockfile, writes the release's version into both packages, and builds and packs them
   with `modules/scripts/pack.ts`. The two tarballs go up as the `npm-packages` artifact, which
   stays on the run for seven days, and each one's SHA-256 goes out as a job output.
7. **npm-publish** only runs in release mode with `publish_npm` ticked, once the publish job has
   found the new tag on GitHub, in the `npm` environment, which only allows `main` and waits for
   your approval before the job starts (see "Two gates before npm"). It holds no secret: npm's
   trusted publishing swaps the job's GitHub OIDC token for a short-lived publish token. It checks
   out nothing and installs nothing, checks that the runner's npm can use trusted publishing,
   downloads the tarballs, checks each one against npm-pack's SHA-256 and that npm's `latest` for
   each package isn't newer than the release, and publishes them with provenance, the framework
   first and the scaffold once npm lists it (see "The npm packages").
8. **Summary** runs last, after a failure too, with a token that can do nothing. It puts the
   version, the result of each job and the links to what was published on the run's page.

Only one release runs at a time, and the next one waits for it. So every job has a time limit, as
GitHub's own is six hours. The sign job's is the longest, since Apple may take two hours for the
app and two for the DMG.

`scripts/release/build-app.sh` builds the app in the build job. It adds the `BIFROST_CUTOVER`
compile condition on the `xcodebuild` command line only, so the published app is allowed to start
while a Release build from the build configuration alone still refuses to, and the rules check that
keeps the condition out of the build configuration stays valid. Xcode asks a person once to trust
each build plug-in of a Swift package, which a runner can't answer, so in CI (where GitHub sets
`CI=true`) both `build-app.sh` and `scripts/check.sh` pass `-skipPackagePluginValidation`. On a Mac
the prompt stays.

Once the app is built, `scripts/release/strip-app.sh` takes the symbol table out of Bifrost's own
executable, which is about half of the app on disk. A crash report of a released app then has
addresses where the names of Bifrost's functions were. To read one, download `debug-symbols` from
the release's run and give `atos` the dSYM in it, with `-l` for the load address in the report:
`atos -arch arm64 -o Bifrost.app.dSYM/Contents/Resources/DWARF/Bifrost -l <load address> <address>`.
The script stops the build when the dSYM is missing or belongs to another build. It leaves Sparkle
and the module host alone.

After that, `build-app.sh` builds the module host with SwiftPM in release mode, as the module host
check does, and `scripts/release/add-host.sh` puts it in the app's `Contents/Helpers`, the one place
the Release app looks for it. It only takes a 64-bit arm64 executable that isn't a link, and refuses
anything else in that folder, so nothing else can get into the app that way.

The split protects the signing keys, not what the app contains. A bad package or build plug-in
could still put its code into the app, and the sign job would sign and notarise it. What guards the
contents is `Package.resolved`, which pins every package to a revision, and a careful look at each
package update.

`prepare.sh` makes the files in the sign job, with one script for each step in `scripts/release/`:

1. `check-sparkle.sh` checks the Sparkle settings in the app: the feed address and the full public
   key.
2. The profile goes into the app as `Contents/embedded.provisionprofile`, and `entitlements.sh`
   writes the app's entitlements: audio input from `App/Bifrost/Bifrost.entitlements`, plus
   `keychain-access-groups` with `<team>.<bundle id>` for Slack's sign-in in the data protection
   keychain, and the `com.apple.application-identifier` and `com.apple.developer.team-identifier`
   a restricted entitlement like that needs.
3. `sign-app.sh` signs the app from the inside out with the hardened runtime: Sparkle's XPC
   services, its `Autoupdate` tool and `Updater.app`, the Sparkle framework, any other code, the
   module host in `Contents/Helpers` as `<bundle id>.module-host` with no entitlements, and last
   the app with those entitlements. `codesign --deep` would sign every nested item the same way,
   so the script never uses it. `Downloader.xpc` keeps the entitlements Sparkle gives it, so the
   script first checks that the build didn't add any: Sparkle 2.10.1 gives it none. It also
   refuses anything in `Contents/Helpers` but the host.
4. `notarise.sh` sends the app to Apple's notary service with `notarytool` and staples the ticket,
   and `verify-app.sh` then checks the signatures, the team, the hardened runtime, exactly those
   four entitlements, the embedded profile, the host's signature, identifier and lack of
   entitlements, the version, the ticket and Gatekeeper.
5. `ditto -c -k --sequesterRsrc --keepParent` makes the update ZIP, and `bridge-check.sh` runs the
   bridge check on it (see below).
6. `make-dmg.sh` makes the DMG and signs it, and `notarise.sh` notarises and staples it too.
7. `latest-mac.sh` writes `latest-mac.yml`. `sparkle-sign.sh` signs the ZIP with the Sparkle
   private key and checks that signature against the public key inside the app, and `appcast.sh`
   writes `appcast.xml` with the release notes as the item's description, less any control
   characters, and `xmllint` checks that it's well formed, as Sparkle refuses a feed it can't parse.

Before any of that, `prepare.sh` checks that the app's version is the version it was given, so it
never signs the wrong build, and `profile-check.sh` checks the profile is a Developer ID one for
this team and App ID, with a keychain group that covers the app, that it names the signing
certificate, and that it hasn't expired: macOS won't start an app whose restricted entitlements
its profile doesn't allow, or one signed with a certificate the profile doesn't name, as happens
once the certificate's renewed and the profile isn't. A profile with less than 30 days left still
passes, with a warning to make a new one. `prepare.sh` also refuses an app that is itself a symbolic
link, or that holds a link pointing outside the app, because `codesign` follows links and would
otherwise sign files elsewhere on the runner.

semantic-release then runs for real in the publish job. It works out the version and the notes
again, and its exec plugin runs `check-dist.sh` as the prepare step, which checks that `dist/`
holds the files of exactly that version. If anything changed since the check job, the release stops
before the tag. Otherwise semantic-release pushes the tag and its github plugin publishes the
release with the four files. No commit goes back to `main`. The text of the GitHub release comes
from this run and the appcast's text from the dry run, both made from the same commit,
so they only differ if the date in the heading changes in between.

If someone pushes to `main` while the release runs, semantic-release quietly makes no release and
still succeeds. So the publish job checks afterwards that the tag `v<version>` is on GitHub, and
fails with a clear message if it isn't. Start the workflow again in that case; the signed files of
the failed run stay in its `bifrost-files` artifact. It also asks for the four files without a
token, a few times over a minute, as a release that's still a draft has its tag too.

The exec plugin passes the release notes to `save-notes.sh` as base64, so the text of a commit
message never reaches the shell as code.

A dry run goes through the first four jobs and npm-pack, with the next version, or the last one
when no release is due. Its notes are the full notes of the dry run, or a line that says so when
no release is due. It keeps the files and the two npm tarballs as downloads on the workflow run for
seven days, and makes no tag, no release and nothing on npm, whatever `publish_npm` says. Start
with a dry run before each release, and never skip it before the first one that publishes to npm.

A dry run's app has the version number of the release that comes after it. So a Mac you've installed
one on is never offered that release, as Sparkle finds the same number and says you're up to date.
Install the release's DMG over it.

Every action in the workflows is pinned to the commit SHA of a release, with the tag in a comment
beside it, because a tag can be moved. To update an action, look up the commit of its new tag and
change both. The `packageManager` fields in `package.json` and `modules/package.json` pin pnpm the
same way, with the SHA-512 hash of its package, and a scaffolded module gets the same pin from
`modules/create-module/src/versions.ts`, which a test holds to both.

### When a release stops halfway

- **No Mac came.** GitHub cancels a job that gets no runner in 15 minutes, with "The job was not
  acquired by Runner of type hosted even after multiple attempts", and skips the jobs after it.
  Nothing tries again by itself, so look in now and then while a release runs. Use "Re-run failed
  jobs" on the run, as often as it takes: until the publish job starts, nothing is public, and the
  jobs that passed keep their files for seven days.
- **`main` moved.** The build, sign and publish jobs check that `main` is still at the commit the
  run started with, so after a push to it a re-run fails every time, and only a new run helps. Keep
  `main` still until the release is out.
- **An upload failed.** The tag goes up before the files, so the tag is there while the release is
  still a draft that only you can see. "Re-run failed jobs" on its own doesn't help, as
  semantic-release finds the tag and has nothing to do, and the job then fails on the files. Look at
  the [releases page](https://github.com/Keane54/bifrost/releases) first. If the version is a draft,
  delete it with its tag, and then use "Re-run failed jobs" on the same run:

  ```sh
  gh release delete v<version> -R Keane54/bifrost --cleanup-tag
  ```

  If there's a tag and no draft, delete just the tag with `git push origin :refs/tags/v<version>`.
  Never do either to a release that's public, as Macs may have it already.

### How the sign job gets Sparkle's tools

`sign_update` reads the Sparkle private key, so the sign job must never run a copy that a build
could have touched, which is why it restores no cache. `scripts/release/sparkle-tools.sh` writes a
throwaway package whose only dependency is Sparkle at the revision pinned in the project's
`Package.resolved`, not at its version tag, since a tag can be moved. It resolves the package with
`swift package resolve`, so no other package, SwiftTerm included, comes into the job. The resolve
fetches Sparkle at that revision, then compiles and runs only Sparkle's `Package.swift`, inside
SwiftPM's manifest sandbox, to learn where the binary artifact lives and what its checksum is. It
downloads the artifact and checks it against that checksum, so the revision pins the tools too. It
builds no target and runs no plug-in: SwiftPM only runs build plug-ins during a build and command
plug-ins through `swift package <command>`, and Sparkle's package has no plug-ins anyway, just one
binary target. As a second check, the script compares the resolved revision with the pin.
`prepare.sh` insists on being told where the tools are (`SPARKLE_BIN`), so it never falls back to
the copy in `.build/spm`.

### The npm packages

Module authors build with two packages from `modules/`, the framework
(`@bifrost-modules/module-framework`) and the scaffold (`@bifrost-modules/create-module`), and a
release that publishes them puts both out at the app's version, docs-only releases included. Every
release builds and packs both, whether it publishes them or not. Every copy in the repo says 0.0.0,
and the pack job writes the real version into both before it packs them, so a scaffold always pins
the framework it was released with. `docs/writing-modules.md` is the guide for authors.

npm's provenance check wants each package's `repository` to be the repo that publishes it, so the
pack job writes `repository.url` from `GITHUB_REPOSITORY`, which always names the repo the run
belongs to. The tarballs it uploads are the only thing npm-publish gets, and
since any job in the run can replace an artifact, the pack job also writes each tarball's SHA-256
as a job output, which no other job can change. npm-publish won't publish a tarball that doesn't
match it.

npm-publish needs npm 11.5.1 or later for trusted publishing and stops with a clear line if the
runner's Node 26 has an older one, in which case pin a newer Node 26 in that job. It publishes the
framework first, as the scaffold's modules depend on it, and skips a version npm already lists, so
it never tries to put a second tarball under the same number. The scaffold only goes once npm lists
the framework version it pins: npm can take a moment to list a version it's just taken, so the job
asks again every 10 seconds for two minutes, and if npm still doesn't list it, or can't be reached,
the job stops with the scaffold unpublished and says so. So a scaffold on npm always points at a
framework that's there too. Its token only lasts the job, and npm's trusted publisher for each
package names this workflow and the `npm` environment, so no other workflow or branch can publish.

#### Two gates before npm

Nothing goes to npm unless two separate things say yes:

1. **The `publish_npm` input.** The Run workflow form's "Publish module packages to npm" box (or
   `-f publish_npm=true`) is off by default, and npm-publish only runs for a release with it
   ticked. A dry run never publishes, whatever the box says. It's part of the workflow, so a change
   to it goes through review like any other change to the repo.
2. **Your approval of the `npm` environment.** The environment has you as its required reviewer,
   so once npm-publish is due the run stops at it with "Waiting for review", and nothing of the job
   runs, the OIDC token included, until you press Review deployments and approve it. Self-approval
   is allowed, as the person who starts a release is the one who approves it, and Reject leaves npm
   alone. The environment also allows administrators to bypass its rules, which is left on as
   you're the repo's only administrator, so in practice the gate is your approval, which you can
   also skip as that administrator.

#### A day's wait before a new framework installs

A scaffolded module's `pnpm-workspace.yaml` sets `minimumReleaseAge: 1440`, and its `package.json`
pins the framework at an exact version, so for about a day after the packages go to npm, a module
made with the new scaffold can't install the framework it pins. Tried against a local registry
with the pinned pnpm, 12.3.4:

- `pnpm install` in a new module whose framework is under a day old stops with "within the
  minimumReleaseAge cutoff" wherever nothing can answer, as in CI or a script. In a terminal pnpm
  asks whether to add the version to `minimumReleaseAgeExclude` and go on: No stops it, and Yes
  writes that exemption into the module's `pnpm-workspace.yaml`. It never waits, and with an exact
  pin there's nothing older to fall back to. Only `minimumReleaseAgeStrict: false` would let it
  through.
- A store or metadata cache that already holds the version doesn't help, online or offline, and
  nor does a lockfile that already has it, even with `--frozen-lockfile`, as pnpm checks the
  publish time every time.
- `pnpm create @bifrost-modules/module` waits about a day of its own accord, even with no setting,
  so on publication day it runs the previous release's scaffold, which pins the previous framework
  and installs fine. It does that even when the older versions are deprecated, as the 0.0.1 set-up
  versions are, with a warning.
- `npx @bifrost-modules/create-module` has no wait in npm 11, so it runs the new scaffold at once,
  and the module it makes can't install until the framework is a day old.

So once the packages are on npm, wait a day before you announce them or point authors at the new
version. That matters most for the first release that publishes, when the version `pnpm create`
falls back to is the 0.0.1 set-up one. The template exempts nothing from the wait, and changing
that would be a change to the supply-chain policy rather than to how a release runs.

#### Skipping npm when the app and the packages share a version

The app and both packages share the semantic-release version, so a release that doesn't publish to
npm leaves the packages at the last version that was published. Module authors see that version as
npm's latest, and `pnpm create @bifrost-modules/module` makes a module with that release's scaffold,
which pins that release's framework, so the two always match. A module built with it keeps working
on the newer app, as Bifrost keeps older modules running, but it can't use anything the newer app's
framework adds until the packages are published. npm's version numbers then have a gap, such as
1.2.0 followed by 1.4.0, and a version that's skipped stays skipped: once a newer one is out,
npm-publish stops before publishing an older version rather than move npm's `latest` tag back, and
npm refuses one published without a tag too, so let the next release that publishes carry the
change. Giving the packages versions of their own, apart from the app's, is a possible future
change, and not something the workflow does today.

#### When npm publication is declined, interrupted or only partly done

- **Declined.** With the box unticked, npm-publish is skipped and the app ships alone. A skipped
  job can't be re-run into publishing, as a re-run keeps the run's inputs, so those packages stay
  unpublished and the next release with the box ticked publishes its own version. With the box
  ticked but the deployment rejected, the job ends without running, and "Re-run failed jobs" on the
  same run asks for your approval again, while the artifact lasts.
- **Interrupted.** If npm-publish fails or is cancelled after semantic-release has pushed the tag,
  use "Re-run failed jobs" on the same run. That reruns only npm-publish, which asks for your
  approval again, uses the same artifact, checks the tarballs against npm-pack's checksums again,
  skips whichever package went up before and publishes the rest. Starting the workflow again
  doesn't help, as a new run finds no commit that needs a release, so the build, sign, publish and
  both npm jobs all skip.
- **Partly done after the app has shipped.** If the framework went up and the scaffold didn't, as
  when npm took too long to list the framework, authors still get the previous scaffold, which pins
  the previous framework, so nothing they make is broken, and re-running the job publishes the
  scaffold. The other way round can't happen, as the scaffold waits for its framework.
- **Too late to re-run.** The `npm-packages` artifact stays on the run for seven days. After that,
  or once a later version is on npm, leave the gap: the version stays missing from npm, and the
  next release that publishes carries its changes. Re-running an older run after a newer version is
  out doesn't move npm's `latest` tag back: npm-publish reads each package's `latest` first and
  stops with nothing published when it's newer than the run's version, or when npm can't say what
  it is.

## After a release

A release that bundles the module host promises modules everything its specs list, so what it
shipped has to be written down before the next one goes out. Once its tag is on GitHub, fetch the
tags and open a small PR with what this makes:

```sh
git fetch --tags
node modules/protocol/generate.ts --record-release v1.8.0
```

It reads the contract from the tag, never from your checkout, and adds the release's row to
`modules/protocol/releases.json` and a file to `modules/protocol/released/` for each revision of the
core and of a capability that no release had shipped before, along with the table in
`docs/behaviour/modules.md` and the SDK's catalogue, which are made from them. From then on a change
that takes away or narrows any of it is refused rather than put up for review. Nothing else writes
those files, and nobody edits them by hand. The first row is 2.0.0's, and v1.7.0 and every release
before it needs none, as they had no module host.

### Keep a module from the first release

The first release with a row, which is 2.0.0, also gets a module built with the packages it
published, kept for good, so every later Bifrost can be shown to go on running what that release's
authors made. From the moment the row's in, `modules/test/kept-releases.test.ts` fails until it's
there, so both go in the same PR. Once both packages are on npm:

1. Make it:

   ```sh
   pnpm --dir modules install --frozen-lockfile && pnpm --dir modules build
   node modules/scripts/keep-release.ts v2.0.0
   ```

   It downloads the framework and the scaffold and holds each to the integrity npm lists for it.
   With those, outside the repo, it makes a module as an author would, from the source in
   `modules/test/fixtures/released-client`, which makes every call and uses the storage, reading,
   job, Discuss and Slack hooks. When a release has a new call, add it there first. It builds the
   module twice, which has to give the same bytes, and runs it in the release's own test harness.
   Everything goes in `Packages/Bifrost/Tests/HeimdallTests/Fixtures/OldClients/v2.0.0`: `source`
   with its lockfile, `built`, the host inventory that release hands a module (`host.json`), what
   the module saw and drew (`seen.json`) and the integrities and digests (`kept.json`).

   If the release never got to npm, download the `npm-packages` artifact from its run within the
   seven days it's kept, and add `--from <the artifact's folder>`. Once that's gone too, pack them
   again from the tag, as the run's npm-pack job does, and add `--rebuilt`, which has the fixture's
   README say so:

   ```sh
   git worktree add --detach .worktrees/v2.0.0-packages v2.0.0
   (
     cd .worktrees/v2.0.0-packages
     pnpm --dir modules install --frozen-lockfile --ignore-scripts
     for package in modules/framework modules/create-module; do
       (cd "$package" && npm pkg set version=2.0.0 repository.type=git \
         repository.url=git+https://github.com/Keane54/bifrost.git)
     done
     node modules/scripts/pack.ts --out .build/npm
   )
   node modules/scripts/keep-release.ts v2.0.0 --rebuilt \
     --from .worktrees/v2.0.0-packages/.build/npm
   ```

   Run step 2 before `git worktree remove --force .worktrees/v2.0.0-packages`, as it needs them too.

2. Check that somebody else would get the same from the same packages:

   ```sh
   node modules/scripts/keep-release.ts v2.0.0 --check
   ```

   It builds the source that's kept, so it goes on working after the module in `fixtures` changes.
   Packages that didn't come from npm need the same `--from` again.

3. Run it in the module host that was released, which needs a checkout of the tag:

   ```sh
   git worktree add --detach .worktrees/v2.0.0 v2.0.0
   kept=Packages/Bifrost/Tests/HeimdallTests/Fixtures/OldClients/v2.0.0
   cp -R "$kept" ".worktrees/v2.0.0/$kept"
   .worktrees/v2.0.0/scripts/build-module-host.sh
   .worktrees/v2.0.0/scripts/module-host-check/old-clients.sh
   git worktree remove --force .worktrees/v2.0.0
   ```

   "Old clients in the real host" compares what the module saw there with `seen.json`. This is the
   one time the released host itself is tried, as its source stays at the tag and can be built
   again. No binary of it is kept, since a host only ever ships inside its own app.
4. Run `pnpm --dir modules exec vitest run test/kept-releases.test.ts` and commit the folder with
   the row.

From then on every run of the tests holds the three ways round to it. The kept build runs in today's
harness and in today's real host. The kept source builds with today's SDK. What that builds runs on
the released Bifrost, played from `host.json`. Nothing in the folder changes again, and the older
fixtures beside it stay as they are.

A later release only needs one of its own when its SDK changed the client in a way that matters,
such as how it makes a call, reads the inventory or draws. The same steps make it, and nothing says
when one's missing, so decide it as you add the row.

### When to do it

Do this straight after each release, dry runs aside. The next release's check job stops until every
release has its row, and says which command to run for one that was missed. The protocol README
(`modules/protocol/README.md`, "What a release promised" and "The release table") has the rest.

## Pulling a release back

When a release turns out to be bad, turn it back into a draft straight away, so no more Macs get it,
and then fix it with a new release:

```sh
gh release edit v<version> -R Keane54/bifrost --draft=true
gh release view -R Keane54/bifrost
```

A draft isn't public, so GitHub's newest release is the one before it again, which the second
command shows. The README's DMG link and both update feeds follow it, as they all read
`releases/latest`, and the app's Release notes leave drafts out. The tag stays, and should.

That stops the update spreading, but it doesn't take it off a Mac that has it. The feed then offers
the older version, and Sparkle never installs one that's older than the app it's in, so those
copies stay where they are until something newer comes out.

A Mac that had already downloaded the update still installs it when Bifrost quits, and turning off
the automatic updates doesn't stop that. Until it's in, or skipped, "Check now" also offers that one
and never looks for the fix. Settings > General shows the version that's waiting, and "Check now"
and then Skip This Version in Sparkle's window is the only way to keep it off.

So the way out is forward. Fix it on `main`, or revert the commit, and start the Release workflow
again: semantic-release counts from the tag of the pulled release, so after 1.8.0 the next fix is
1.8.1, and every copy that starts takes it. One that crashes at its start never gets as far as
looking, so tell those people to download the DMG and install it over the app. Its notes only cover
the commits since that tag, so say what the pulled release brought as well in an introduction (see
"Release notes"). If the pulled release has a row in `modules/protocol/releases.json`, keep it, and
if it doesn't have one yet, add it as usual, as some Macs run that version and the next release's
check goes by its tag.

Before you start the new run, look at the pulled release's own. If it's still waiting for the `npm`
approval, press Reject. Nothing goes to npm then, and the new run can start: a waiting run holds the
next one back for up to 30 days, and starting it once more only drops the one that's in line.

If the release published the npm packages too, npm's `latest` still points at them, and drafting
the GitHub release doesn't change that. Put both packages back to the last good version npm has, the
scaffold first so nobody makes a new module that pins the bad framework:

```sh
npm login
npm view @bifrost-modules/create-module versions
npm dist-tag add @bifrost-modules/create-module@<last good version> latest
npm dist-tag add @bifrost-modules/module-framework@<last good version> latest
npm deprecate @bifrost-modules/create-module@<version> "Pulled, use another version."
npm deprecate @bifrost-modules/module-framework@<version> "Pulled, use another version."
```

If npm has no earlier version worth going back to, as when the bad release is the first that
published, leave `latest` where it is, deprecate both and fix forward.

Don't unpublish them: npm never takes the same version again, and a module that pins that framework
would stop installing. Don't re-run the pulled release's npm-publish job either, as it would put up
whichever package was missing and move `latest` onto it. A module already built with the bad
framework carries it in its own `module.js`, so its author has to update the framework and release
the module again. The next release that publishes to npm moves `latest` on by itself.

## The bridge

The installed Electron copies update with electron-updater 6.8.11, which hands the install to
Squirrel.Mac. They read `latest-mac.yml` of the newest release on GitHub, download the ZIP it
names, check its size and its SHA-512 hash, and hand it to Squirrel.Mac. Squirrel.Mac unpacks the
ZIP, takes the app inside that has the same bundle ID as the running app, and installs it only if
it meets the running app's designated code requirement: in practice, the same bundle ID signed by
the same Developer ID team. The native release app has the Electron app's bundle ID and is signed
by the same team, so any native release can take an Electron copy's place.

The bridge must never reach a Mac older than macOS 26 (user decision, 2026-11-15), and
`latest-mac.yml` says so in `minimumSystemVersion`. electron-updater compares that value with the
Darwin kernel version (`os.release()`) rather than the macOS version, and macOS 26.0 is Darwin
25.0.0, so the feed says `25.0.0`. Writing `26.0` wouldn't work, because it isn't a
semver version and electron-updater quietly skips the check, and `26.0.0` would block macOS 26 too.
A Mac on an older macOS keeps the Electron app until it's on macOS 26, and then needs one manual
install of the DMG.

After the bridge, the native app updates itself with Sparkle 2. It reads `appcast.xml` of the
newest release (`SUFeedURL`, which is `releases/latest/download/appcast.xml`), and before it
installs an update it checks the ZIP's EdDSA signature against the public key built into the app
(`SUPublicEDKey`). Both values come from `Config/Release.xcconfig`, and `UpdatePolicy` only turns
Sparkle on in the release app when both are there.

## The bridge check

Every release and every dry run checks that an Electron copy would still accept the update, in two
steps, and neither needs a published release:

1. The sign job compares the code requirements. It downloads the update ZIP of the last Electron
   release (`BRIDGE_FROM_TAG` in `release.yml`, which is `v0.9.0`), checks that it really holds an
   Electron app (`electron-app.sh`), and reads that app's designated requirement with `codesign`.
   Then it unpacks the new ZIP the way Squirrel.Mac does and checks the app inside against that
   requirement with `codesign --verify --deep --strict --test-requirement`. The job fails if the
   new app doesn't meet it.
2. It builds the update files. It writes the update ZIP and `latest-mac.yml` in the form that
   electron-updater reads, and a dry run gives you both to look at.

## One-time steps

### Secrets

The sign job reads these secrets from the `release` environment of the Bifrost repo:

| Secret | Value |
| --- | --- |
| `CSC_LINK` | The Developer ID Application certificate and its private key, as a `.p12` file in base64. |
| `CSC_KEY_PASSWORD` | The password of the `.p12` file. |
| `APPLE_API_KEY_P8` | The text of the App Store Connect API key (`.p8`), for notarisation. |
| `APPLE_API_KEY_ID` | The key ID of that API key. |
| `APPLE_API_ISSUER` | The issuer ID of that API key. |
| `SPARKLE_PRIVATE_KEY` | The private key of the Sparkle key pair. |
| `BIFROST_PROFILE` | The Developer ID provisioning profile (`.provisionprofile`) in base64, for the App ID with a keychain group of `<team>.*`. |

The first five already exist from the Electron releases and don't change. The workflow reads the
signing identity and the team ID from the certificate itself (`signing-identity.sh`), so no secret
holds a signing name.

`BIFROST_PROFILE` is a binary file, so the secret holds it as base64. Download the profile from
Apple's portal and store it with:

```sh
base64 -i <file> | gh secret set BIFROST_PROFILE --env release -R <owner>/<repo>
```

The sign job writes it out with `base64 --decode`, as it does `CSC_LINK`, then decodes the plist
inside it with `security cms -D` for `profile-check.sh`. The secret has to be base64: a profile
holds NUL bytes, which a secret can't carry, so one stored straight from the file arrives cut
short, and the step stops and says to store it again with that command. The secret is never
printed. The profile isn't a key, as every released app carries a copy, but both files stay in the
runner's temp folder only until the cleanup step removes them with the key files. When Apple's
portal says the profile is close to expiring, or the release warns that it is, make a new one for
the same App ID and replace the secret the same way.

Keep these secrets in the `release` environment and nowhere else. Environment secrets only reach a
job that names the environment, which keeps them away from the build and publish jobs, and a copy
as a repository or organisation secret would undo that.

### The Sparkle key pair

The key pair exists: you made it on 2026-11-18. Its private key lives in your login Keychain and in
your backup, and its public key is in `Config/Release.xcconfig` as `SPARKLE_PUBLIC_KEY`. Keep the
pair for good, as the installed apps only accept updates signed with the private key that matches
the public key they were built with.

An xcconfig file treats `//` as the start of a comment, so a key containing `//` would be cut short
without any error. If you ever paste in a new key, write each `//` as `/$()/`.
`scripts/release/check-sparkle.sh` compares the key in the built app with the full line of the file,
and CI and every release run it.

The Release workflow signs with the copy in the `SPARKLE_PRIVATE_KEY` secret. If you ever have to
set that secret again, run these on the Mac whose Keychain holds the key, from the repo after a
package resolve (a `check.sh` run does one):

```sh
tools=.build/spm/artifacts/sparkle/Sparkle/bin
"$tools/generate_keys" -p
"$tools/generate_keys" -x ~/sparkle-private-key.txt
gh secret set SPARKLE_PRIVATE_KEY --env release -R Keane54/bifrost < ~/sparkle-private-key.txt
rm ~/sparkle-private-key.txt
```

The first command prints the public key, which must be the value of `SPARKLE_PUBLIC_KEY`. The
second exports the private key to a file outside the repo, the third stores it in the `release`
environment next to the other signing secrets, and the last deletes the file.

### How CI runs the checks

Each phase of `scripts/check.sh` is a step in one of CI's jobs, and a release needs all of them to
pass. TypeScript & SDK runs the module workspace's checks on Linux, and Application & SDK runs the
rest on one Mac, with the few TypeScript tests that need one. The Swift tests are three of the
phases, `tests-1` to `tests-3`, and the job's summary lists the test targets in each.
`scripts/check-tests.sh` holds those lists and the TypeScript tests that stay on the Mac. A new test
target goes in one of the shares, a new phase goes in a job of `ci.yml` and in that job's
`CHECK_PHASES`, and the checks fail until it does. To run one phase on your own Mac, use
`scripts/check.sh --phase resolve`, then `scripts/check.sh --phase tests-1`.

### The pinned Xcode

CI, the Release workflow and Heimdall Verification all pin Xcode 27.3 with `DEVELOPER_DIR`, on
GitHub's `xcode-27` image, which runs macOS 27. If the image doesn't have that version, the step
"Verify Xcode version" fails and lists the versions it does have. Change `DEVELOPER_DIR` in
`ci.yml`, in the build and sign jobs of `release.yml` and in the two jobs of
`module-host-check.yml` that pin it, all together, as `modules/test/host-check-workflow.test.ts`
fails when they differ. CI runs the renderer contract in the real module host on every change, so a
new Xcode always gets one.

The jobs that only run the finished app, release's check-app and Heimdall Verification's signed
check, stay on `macos-26` or include it, as macOS 26 is the oldest Bifrost runs on. The Swift tests
themselves now run only on macOS 27, as GitHub's `macos-26` image has no Xcode 27.

### Node

CI, the Release workflow and Heimdall Verification take their Node from `.node-version` at the
repo's root, which holds just the major, 26, and each setup step asks for its newest patch with
`check-latest`, so every run is on the current 26.x and nobody has to bump a patch number.
npm-publish, which checks nothing out, and a new module's own release workflow name the same major
themselves. The file never holds a patch, as that would hold back only the jobs that read it and
leave those two on a different Node, and `modules/test/host-check-workflow.test.ts` fails if it
does or if any step goes its own way.

The SDK Compatibility workflow is the one exception. It runs create-module's tests and a quick
check of `bifrost-module` on 26.13.0, the oldest Node the packages accept, so a change that needs a
newer one fails there rather than on an author's machine. Every package's `engines`, create-module's
`oldestNode` and that job's version have to agree, which
`modules/test/minimum-node-workflow.test.ts` checks, so when the floor moves, change all three
together.

### npm and trusted publishing

The packages live in the `bifrost-modules` organisation on npm, and the account that owns it keeps
two-factor authentication on. The workflow can't publish to npm until it's each package's trusted
publisher, and setting that up takes a few steps by hand, once, before the first release with the
npm jobs:

1. In the GitHub repo's Settings > Environments, add an environment called `npm` whose deployment
   branches are `main` only. Do this before any release run, as GitHub makes a missing environment
   with no rules the first time a job names it, and this rule is the only branch check trusted
   publishing gets. Under Required reviewers add yourself, and leave "Prevent self-review" off, so
   the person who starts a release can approve it. "Allow administrators to bypass configured
   protection rules" stays on, as you're the only administrator (see "Two gates before npm").
2. Publish each package once by hand, as npm only lets you link a trusted publisher to a package
   that already exists. Publish the tarballs `pack-all` makes, as it clears each package's `lib/`
   before it builds, so nothing an older build left on your Mac goes up with them. From the repo
   root on `main`:

   ```sh
   pnpm --dir modules install --frozen-lockfile --ignore-scripts
   pnpm --dir modules seed-offline
   pnpm --dir modules test
   (cd modules/framework && npm pkg set version=0.0.1)
   (cd modules/create-module && npm pkg set version=0.0.1)
   pnpm --dir modules pack-all
   git checkout -- modules/framework/package.json modules/create-module/package.json
   npm login
   cd .build/npm
   npm publish bifrost-modules-module-framework-0.0.1.tgz --access public --ignore-scripts
   npm publish bifrost-modules-create-module-0.0.1.tgz --access public --ignore-scripts
   ```

   `seed-offline` fills pnpm's cache for the scaffold's offline test, as `check.sh` does, and the
   test comes before the version change, as it packs both packages at 0.0.0 and checks what's in
   them.

3. On npmjs.com, open each package's Settings > Trusted publisher, pick GitHub Actions, and enter
   the repo's owner and name, the workflow file `release.yml` and the environment `npm`. No
   `NPM_TOKEN` secret is needed.
4. Run the first release with the npm jobs within the time npm allows after linking, so the first
   publish from the workflow lands while the link is fresh.

Once the workflow has published, it's worth setting each package's Publishing access to require
two-factor authentication and disallow tokens, and marking the set-up versions:

```sh
npm deprecate @bifrost-modules/module-framework@0.0.1 "Set-up version, use a newer one."
npm deprecate @bifrost-modules/create-module@0.0.1 "Set-up version, use a newer one."
```

## Testing the release scripts

These tests cover everything that doesn't need a secret:

- `scripts/test-release.sh` is a step of `check.sh`. It tests the reading of the
  signing identity, `latest-mac.yml` against a fixture ZIP, the appcast item, the check of the
  release files before publishing, the Sparkle settings (with the real resolved values of
  `Config/Release.xcconfig`), the Sparkle signature with a new test key, the checks of the Sparkle
  pin, the bridge check with ad hoc signed test apps, the signing order and the `Downloader.xpc`
  entitlements with a copy of Sparkle.framework, the module host's signature, the Release
  entitlements, the profile check with a made-up decoded profile (and made-up certificates), the ZIP
  check with ZIPs that try to write outside the app or hide an entry from their central directory,
  the unpack check on what `ditto` really unpacks, `verify-app.sh`'s entitlement, profile and host
  checks on an ad hoc app, `host-check.sh` with fake hosts (and its hello against the host
  protocol's own test), and the checks `prepare.sh` runs before it signs anything, including the
  symbolic links and the profile. It never reads the Keychain, builds no Release app and uses no
  network.
- `scripts/test-release-config.sh` runs semantic-release with a copy of `.releaserc.json` in
  temporary repos, with no network. Besides the version rules, it checks that a dry run saves the
  full notes, with and without an introduction, that a run with the files of the right version
  pushes the tag, and that files of another version stop it first. It needs `pnpm install
  --frozen-lockfile` first, and CI runs it on every push.
- `modules/test/release-workflow.test.ts` and `modules/test/packages.test.ts` run in `check.sh`'s
  `modules` step. The first reads the check-app job and the two npm jobs from `release.yml` and
  checks their guards, permissions and pins, tries the summary on made-up results, runs check-app's
  keychain step on fake apps, and runs the steps that write the version and publish, with a fake
  npm for the publish, so nothing reaches the registry. The second packs both packages as npm would
  take them and checks each tarball's files and `package.json`.

Never run `build-app.sh` on a Mac: it builds the Release app, which has the Electron app's bundle
ID. `prepare.sh` needs the signing secrets, so only the sign job runs it.
