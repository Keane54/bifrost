# One bundle on a Bifrost with Slack and on one without

built/ is the small module in modules/framework/test/fixtures/same-bundle, built with the module
framework's client from this tree, apart from the client's generated files. Those come from the
protocol generator made against a test baseline of v1.7.0's surface (storage, notify,
bifrost-data, jobs and discuss, each at revision 1, with no Slack and no links) rather than the
release table's frozen baseline, which stays as it is. So Slack sits above the baseline in this
bundle, and `bifrost.slack.history` is only there when the Bifrost it runs on lists it in its host
inventory.

The module looks for a word in a channel's newest messages. With `bifrost.slack.history` it reads
the channel and keeps what it read in its storage. Without it, it searches only the messages it
already loaded, kept from an earlier read, which sample-data.json puts in its storage, and its
panel says so. It logs a `same-bundle` line for each step saying what it saw.

## What checks it

SameBundleRealHostTests runs this one bundle, unchanged, in the real module host three times, with
Heimdall's router over the sample services and this sample-data.json, and counts the calls as they
reach Bifrost's end of the pipe:

- on a Bifrost whose inventory has no Slack, `history` isn't there, the fallback reads its storage
  and no Slack call crosses the pipe
- on this build's own inventory, one `slack.history` reaches the sample Slack service and the
  fallback isn't used
- on this build's own inventory with slack-read not allowed, the call is still there, comes back
  `not-allowed` and nothing falls back

scripts/module-host-check/old-clients.sh runs that suite, as check.sh's old-clients step, and
SameBundleFixtureTests checks the folder in the test sandbox and that a copy whose `requires` is
above the inventory is refused at Load before any host starts.

## Rebuilding it

Swift can't run Node, so the build is committed, and modules/framework/test/same-bundle.test.ts
fails when it's stale, which any change to the client, the generator, the specs or the module
makes it. To rebuild it, from the repo's root once `pnpm install` has run in modules:

```sh
node modules/framework/test/same-bundle.ts
```

It writes built/module.js, built/bifrost-module.json (with module.js's SHA-256 as `codeSha256`)
and built/sample-data.json, through the framework's own build path, Vite with the input rule and
the syntax guard, and with its checks of the manifest and the sample data. The fixture has no
package.json and reaches the framework by a relative path, so it says what it would declare and
where its declared framework is, through options only the workspace's fixtures pass. The same test
holds the bundle to the framework's own build when it's made against the release table's baseline,
so the generated files are the only difference. Commit what it writes.
