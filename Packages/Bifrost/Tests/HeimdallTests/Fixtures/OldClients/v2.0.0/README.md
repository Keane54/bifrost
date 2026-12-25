# The module kept from v2.0.0

This is modules/test/fixtures/released-client as it was then, built with the packages of v2.0.0 by
`node modules/scripts/keep-release.ts v2.0.0`. They came from npm.

Don't rebuild it or change anything in here, as the whole point is that it stays as that SDK made
it. `kept.json` holds the integrity of both packages and the SHA-256 of every file, which
modules/test/kept-releases.test.ts checks. To see that this is what those packages build, run the
same command with `--check`.
