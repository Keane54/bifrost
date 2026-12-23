# A compiled development client built from the v1.7.0 source

This is a small module built with the module SDK exactly as it stood at the v1.7.0 tag, and kept
compiled, so Heimdall's router can be held to what that client really sends and how it reads the
answers. At v1.7.0 only Bifrost Dev carried the module host (that tag's
scripts/build-module-host.sh says the Release app has no host yet), so this is a development
client: it shows what a module built from that source does against the current router, not that
anyone ran modules in the released app.

Don't rebuild it with a newer SDK, as the whole point is that the bundle stays as that SDK made
it. OldClientFixtureTests fails if any of the digests below stops matching.

## Provenance

- Commit: 882d2ecddc5afc5ec671e3202628d36cc3006394, the commit the v1.7.0 tag points at.
- SDK: modules/framework at that commit, built from its own source in a worktree of that commit.
- Toolchain: Node 24.21.0 and pnpm 12.3.4 (the commit's packageManager pin), with the commit's
  own modules/pnpm-lock.yaml, which gives esbuild 0.28.2, React 19.3.1, react-reconciler 0.34.0
  and TypeScript 7.0.2.

## Recipe

Run from the repo, in a worktree of the commit so nothing from the current checkout is used:

```sh
git worktree add --detach .worktrees/old-client-v1.7.0 v1.7.0
cd .worktrees/old-client-v1.7.0/modules
pnpm install --frozen-lockfile --prefer-offline
pnpm build
mkdir host-check/old-client
cp -R <this folder>/source/. host-check/old-client/
cd host-check/old-client
../../node_modules/.bin/tsc -p tsconfig.json
node ../../framework/lib/cli.js build
```

The folder only sits inside host-check so the bundle resolves the framework and React from that
workspace, the way an author's module resolves them from its own. tsc checks the source against
that SDK's types, and lib/cli.js is that SDK's bifrost-module command, whose build checks the
manifest and sample data as that SDK did and writes dist/. Two builds in a row gave the same
bytes, and the bundle holds no path from the machine that built it. Copy dist/ here as built/
(the repo ignores every dist/), then take the worktree away with git worktree remove.

## Digests (SHA-256)

- built/module.js (157,051 bytes):
  aed59b29d5424f38e1e18ecca35c1e85c10ed605fa4c9a9e4714654577154110, which is also the codeSha256
  in built/bifrost-module.json
- built/bifrost-module.json: 931cac1facf522cf775d9fdc30b3f6960e11b50acae070bede1ff425330c2e7e
- built/sample-data.json: 75cccdceee676ca657569cc7282cb91a5cee70f6997ee30055eab40e83d46a92

What it was built from, in source/:

- source/bifrost-module.json: 35dd510a8e9134aa20eefd179ae11cb7ab64cb8d4c43a3aaf0ca8b5eee40673f
- source/sample-data.json, the same file as built/sample-data.json:
  75cccdceee676ca657569cc7282cb91a5cee70f6997ee30055eab40e83d46a92
- source/src/module.tsx: 53c5f0e3a9b4efc8ed32d458765bdacebf14100c991173c724ebb5aaa084c3c0
- source/tsconfig.json: 8ac42a5968af90e3601b4e1c9fdf92f668be3a9cddd62a42dc3dea876ab7a0cd

OldClientFixtureTests also holds the folder to exactly these files and this README, so nothing can
be added to built/ or source/ without the test saying so.

## What it checks

OldClientTests loads built/ as Bifrost loads a dev module and runs it in sample mode in the real
module host, with Heimdall's router answering over the sample services and this sample-data.json.
The module makes each call through the public client, then logs a line saying what the client
gave back or threw, and the test reads those lines from the host's log rather than asking the
router.

- storage-default: storage.get of a key that holds nothing reads as null, an old default.
- job-default: a job that leaves json out is a text job, another old default.
- job-explicit: a job with an input and json set to true gets its JSON answer back.
- sessions, notify and storage-roundtrip: the module picks the sessions that need you out of the
  answer, sends a notification about them with no body (an old default too), keeps their names in
  storage and reads them back, and its panel shows the same heading.
- refusal: usage.get, which the manifest doesn't ask for, is refused with not-allowed, and the
  client throws its own BifrostCallError with that code.
