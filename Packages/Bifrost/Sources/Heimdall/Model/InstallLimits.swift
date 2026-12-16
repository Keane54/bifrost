// The caps Heimdall keeps on installing and updating modules. Everything uses `standard`, and the
// fields are vars so a test can lower one. The two file caps are the ones Load keeps, so a module
// that loads from a folder fits a release too.
package struct InstallLimits: Sendable, Equatable {
    // The most bifrost-module.json and module.js can be.
    package var manifestBytes: Int
    package var codeBytes: Int
    // The most a release answer and a tag ref answer from GitHub can be, and how deep either can
    // nest, which is checked on the raw bytes before anything decodes them.
    package var releaseBytes: Int
    package var tagRefBytes: Int
    package var nesting: Int
    // The UTF-16 units of a release's notes the update approval shows, counted once they're
    // cleaned and cut between whole characters.
    package var notesUnits: Int
    // How long one JSON read can take, over HTTPS or through gh, and gh's login check too.
    package var requestTimeout: Duration
    // How long a file download can take, redirects included. It gets longer than a JSON read, as
    // a 4 MiB module.js would need a steady megabit or so to arrive within 30 s.
    package var fileTimeout: Duration
    // How many redirects a download can follow, each over HTTPS to one of GitHub's file hosts.
    package var redirectHops: Int
    // The approved tags each module keeps, the newest ones.
    package var keptTags: Int
    // When the first update check runs after the installed store opens, and how often after that.
    package var firstCheck: Duration
    package var checkEvery: Duration
    // The most a dev module's sample-data.json can be. It nests no deeper than a release answer.
    package var sampleDataBytes: Int

    package static let standard = InstallLimits(
        manifestBytes: ModuleFolder.manifestBytes, codeBytes: ModuleLimits.standard.codeBytes,
        releaseBytes: 1_048_576, tagRefBytes: 64 * 1_024, nesting: 16, notesUnits: 4_000,
        requestTimeout: .seconds(30), fileTimeout: .seconds(120), redirectHops: 3, keptTags: 100,
        firstCheck: .seconds(60), checkEvery: .seconds(24 * 60 * 60), sampleDataBytes: 1_048_576)
}
