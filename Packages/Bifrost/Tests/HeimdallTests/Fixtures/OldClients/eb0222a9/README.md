# The unreleased Slack and links client from eb0222a9

This is a small module built with the module SDK as it stood on main at eb0222a9, the newest main
commit without the router rewrite, and kept compiled. That SDK added Slack reads and the SourceLink
block after v1.7.0 (a36d1394), and there's been no release since, so it's unreleased: no release
carries it. It's kept so the router and Heimdall's block checks can be held to what that client
sends and draws, and its provenance is recorded here apart from the v1.7.0 client's.

Don't rebuild it with a newer SDK, as the whole point is that the bundle stays as that SDK made
it. OldClientFixtureTests fails if any of the digests below stops matching.

## Provenance

- Commit: eb0222a967ad67ac7fee81a9d00c029c4a0f2497, on main.
- Why this commit: the router rewrite started from 0a9d18ff and later merged main at eb0222a9,
  which is the newest commit with none of the rewrite in it. Between the two, the module workspace
  only moved @types/node and @types/react, which never reach a bundle, so the SDK source is the
  same at both, and eb0222a9 is the main the rewrite is measured against.
- SDK: modules/framework at that commit, built from its own source in a worktree of that commit.
- Toolchain: Node 24.21.0 and pnpm 12.3.4 (the commit's packageManager pin), with the commit's
  own modules/pnpm-lock.yaml, which gives esbuild 0.28.2, React 19.3.1, react-reconciler 0.34.0
  and TypeScript 7.0.2.

## Recipe

Run from the repo, in a worktree of the commit so nothing from the current checkout is used:

```sh
git worktree add --detach .worktrees/old-client-eb0222a9 eb0222a967ad67ac7fee81a9d00c029c4a0f2497
cd .worktrees/old-client-eb0222a9/modules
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

- built/module.js (157,527 bytes):
  bb7b494d8c3d0bd9de14c88bfc2472e03e51bccd7172cd8f9a1cda0d0f464ecd, which is also the codeSha256
  in built/bifrost-module.json
- built/bifrost-module.json: 23fa81ca4410932561542e742de39cceec57ed4af3bfbf04b2f53e90082158dc
- built/sample-data.json: a9463cc9df95a11f88eaa62b8fd8e7f6f2fee44c6d0884be7d5c3bdcac8a72be

What it was built from, in source/:

- source/bifrost-module.json: 6c7a14c5b820a1ae6ca4780b951f89368aaf0ce4019cbf53c4ee515d5be68b95
- source/sample-data.json, the same file as built/sample-data.json:
  a9463cc9df95a11f88eaa62b8fd8e7f6f2fee44c6d0884be7d5c3bdcac8a72be
- source/src/module.tsx: 3f8e206a5224e9aa3392a2fb395b5065d76d60b0764fd95ddb4a9e7d33e421f9
- source/tsconfig.json: 8ac42a5968af90e3601b4e1c9fdf92f668be3a9cddd62a42dc3dea876ab7a0cd

OldClientFixtureTests also holds the folder to exactly these files and this README, so nothing can
be added to built/ or source/ without the test saying so. source/ is kept byte for byte as it went
into the build, so the comment at the top of module.tsx keeps the shorter wording it had then.

## What it checks

OldClientTests loads built/ as Bifrost loads a dev module and runs it in sample mode in the real
module host, with Heimdall's router answering over the sample services and this sample-data.json,
whose slack.channels lists the channels the module counts as chosen. The module makes each call
through the public client, then logs a line saying what the client gave back or threw, and the
test reads those lines from the host's log rather than asking the router.

- channels: slack.channels gives the two chosen channels.
- history-default: a history read that leaves limit out gets the newest 30 of the channel's 32
  messages, an old default.
- history-explicit: a read with limit 2 gets the newest two, in full.
- user: the module looks up who wrote the newest message, and links to it in its thread.
- panel: the panel's two SourceLinks, one to that Slack message and one to a web page, get through
  Heimdall's block checks with exactly the props the SDK sent.
- not-chosen: a channel sample-data.json doesn't list is refused with channel-not-chosen.
- refusal: sessions.list, which the manifest doesn't ask for, is refused with not-allowed, and the
  client throws its own BifrostCallError with that code.
