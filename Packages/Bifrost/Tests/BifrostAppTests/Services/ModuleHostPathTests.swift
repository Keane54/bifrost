import BifrostApp
import BifrostSettings
import BifrostTestSupport
import Foundation
import Testing

// Where Bifrost finds the module host: the key's host in a build that names one, as Bifrost Dev
// does, else the one in the app's own Contents/Helpers, as the Release app has. Only an absolute
// path to a regular file that can run counts, not a link to one or a link on the way to it, so a
// host that isn't there leaves modules off and Settings > Modules says why. The files and fake
// apps are made in a temporary folder, and nothing runs.
@Suite("the module host path")
struct ModuleHostPathTests {
    @Test func onlyAnAbsolutePathToAFileThatCanRunCounts() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let host = folder.url.appending(path: "bifrost-module-host").path(percentEncoded: false)
        let plain = folder.url.appending(path: "notes.txt").path(percentEncoded: false)
        let files = FileManager.default
        #expect(files.createFile(atPath: host, contents: Data("#!/bin/sh\n".utf8)))
        #expect(files.createFile(atPath: plain, contents: Data("text".utf8)))
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: host)
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: plain)

        let link = folder.url.appending(path: "host-link").path(percentEncoded: false)
        try files.createSymbolicLink(atPath: link, withDestinationPath: host)

        expectEqual(ModuleHostPath.usable(host), host)
        #expect(ModuleHostPath.usable(link) == nil)
        #expect(ModuleHostPath.usable(plain) == nil)
        #expect(ModuleHostPath.usable(folder.url.path(percentEncoded: false)) == nil)
        #expect(ModuleHostPath.usable(host + ".missing") == nil)
        #expect(ModuleHostPath.usable("bifrost-module-host") == nil)
        #expect(ModuleHostPath.usable("$(SRCROOT)/.build/module-host/bifrost-module-host") == nil)
        #expect(ModuleHostPath.usable("") == nil)
        #expect(ModuleHostPath.usable(nil) == nil)
        expectEqual(ModuleHostPath.infoKey, "BifrostModuleHost")
    }

    // Only a Debug build takes the key from its Info.plist. A Release build gets nil without the
    // value being read at all, even when it names a host that could run, so nothing outside the
    // signed app can point it at another host.
    @Test func aReleaseBuildNeverReadsTheKey() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let host = folder.url.appending(path: "module-host/bifrost-module-host")
        try makeHost(host)
        let path = host.path(percentEncoded: false)
        expectEqual(ModuleHostPath.usable(path), path)

        let reads = Counter()
        #expect(ModuleHostPath.key(info: reads.read(path), debugBuild: false) == nil)
        expectEqual(reads.count, 0)
        expectEqual(ModuleHostPath.key(info: reads.read(path), debugBuild: true), path)
        expectEqual(reads.count, 1)
        #expect(ModuleHostPath.key(info: nil, debugBuild: true) == nil)
        #expect(ModuleHostPath.key(info: 42, debugBuild: true) == nil)
        #expect(ModuleHostPath.key(info: [path], debugBuild: true) == nil)
    }

    // A build with no key runs the host in its own Contents/Helpers, which is where
    // scripts/release/add-host.sh puts it, and an empty key counts as none.
    @Test func aReleaseAppUsesItsBundledHost() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let app = folder.url.appending(path: "Bifrost.app", directoryHint: .isDirectory)
        let host = app.appending(path: "Contents/Helpers/bifrost-module-host")
        try makeHost(host)
        let path = host.path(percentEncoded: false)

        expectEqual(ModuleHostPath.bundledPath, "Contents/Helpers/bifrost-module-host")
        expectEqual(ModuleHostPath.host(key: nil, app: app), path)
        #expect(ModuleHostPath.problem(key: nil, app: app) == nil)
        expectEqual(ModuleHostPath.host(key: "", app: app), path)
        #expect(ModuleHostPath.problem(key: "", app: app) == nil)
    }

    // A Release app whose Helpers has no host it can run has no host at all and says so with
    // the Release text, which tells the user to download Bifrost again.
    @Test func aReleaseAppWithNoHostSaysSo() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let app = folder.url.appending(path: "Bifrost.app", directoryHint: .isDirectory)
        let files = FileManager.default
        try files.createDirectory(
            at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        #expect(ModuleHostPath.host(key: nil, app: app) == nil)
        expectEqual(ModuleHostPath.problem(key: nil, app: app), .notBundled)

        // A host that can't run doesn't count either.
        let host = app.appending(path: ModuleHostPath.bundledPath)
        try makeHost(host)
        try files.setAttributes(
            [.posixPermissions: 0o644], ofItemAtPath: host.path(percentEncoded: false))
        #expect(ModuleHostPath.host(key: nil, app: app) == nil)
        expectEqual(ModuleHostPath.problem(key: nil, app: app), .notBundled)

        let missingApp = folder.url.appending(path: "Gone.app", directoryHint: .isDirectory)
        expectEqual(ModuleHostPath.problem(key: nil, app: missingApp), .notBundled)

        expectEqual(HostProblem.notBundled.text, ModulesRows.notBundledHint)
        expectEqual(
            HostProblem.notBundled.text,
            "This copy of Bifrost is missing its module host, so download Bifrost again "
                + "to use modules.")
    }

    // A build that names a host only ever runs that one, even with a host in its Helpers, and one
    // it names but can't run hasn't been built yet, so Settings > Modules keeps the Bifrost Dev
    // text that says how to build it.
    @Test func aDevBuildKeepsItsKeyAndItsText() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let app = folder.url.appending(path: "Bifrost Dev.app", directoryHint: .isDirectory)
        try makeHost(app.appending(path: ModuleHostPath.bundledPath))
        let key = folder.url.appending(path: "module-host/bifrost-module-host")
        let keyPath = key.path(percentEncoded: false)

        #expect(ModuleHostPath.host(key: keyPath, app: app) == nil)
        expectEqual(ModuleHostPath.problem(key: keyPath, app: app), .notBuilt)
        let unfilled = "$(SRCROOT)/.build/module-host/bifrost-module-host"
        #expect(ModuleHostPath.host(key: unfilled, app: app) == nil)
        expectEqual(ModuleHostPath.problem(key: unfilled, app: app), .notBuilt)

        try makeHost(key)
        expectEqual(ModuleHostPath.host(key: keyPath, app: app), keyPath)
        #expect(ModuleHostPath.problem(key: keyPath, app: app) == nil)

        expectEqual(HostProblem.notBuilt.text, ModulesRows.noHostHint)
    }

    // A link where the host or the Helpers folder should be could point the app at a host from
    // outside it, so neither counts, even when what it points at could run. Nor does a folder
    // where the host should be.
    @Test func aLinkInHelpersIsntAHost() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let files = FileManager.default
        let elsewhere = folder.url.appending(path: "elsewhere", directoryHint: .isDirectory)
        let outside = elsewhere.appending(path: "bifrost-module-host")
        try makeHost(outside)

        let linkedHost = folder.url.appending(path: "Linked.app", directoryHint: .isDirectory)
        let helpers = linkedHost.appending(path: "Contents/Helpers", directoryHint: .isDirectory)
        try files.createDirectory(at: helpers, withIntermediateDirectories: true)
        try files.createSymbolicLink(
            at: linkedHost.appending(path: ModuleHostPath.bundledPath), withDestinationURL: outside)
        #expect(ModuleHostPath.host(key: nil, app: linkedHost) == nil)
        expectEqual(ModuleHostPath.problem(key: nil, app: linkedHost), .notBundled)

        let linkedHelpers = folder.url.appending(path: "Helpers.app", directoryHint: .isDirectory)
        try files.createDirectory(
            at: linkedHelpers.appending(path: "Contents"), withIntermediateDirectories: true)
        try files.createSymbolicLink(
            at: linkedHelpers.appending(path: "Contents/Helpers"), withDestinationURL: elsewhere)
        #expect(ModuleHostPath.host(key: nil, app: linkedHelpers) == nil)
        expectEqual(ModuleHostPath.problem(key: nil, app: linkedHelpers), .notBundled)

        let linkedContents = folder.url.appending(path: "Contents.app", directoryHint: .isDirectory)
        let realContents = folder.url.appending(path: "real-contents", directoryHint: .isDirectory)
        try makeHost(realContents.appending(path: "Helpers/bifrost-module-host"))
        try files.createDirectory(at: linkedContents, withIntermediateDirectories: true)
        try files.createSymbolicLink(
            at: linkedContents.appending(path: "Contents"), withDestinationURL: realContents)
        #expect(ModuleHostPath.host(key: nil, app: linkedContents) == nil)
        expectEqual(ModuleHostPath.problem(key: nil, app: linkedContents), .notBundled)

        let folderHost = folder.url.appending(path: "Folder.app", directoryHint: .isDirectory)
        try files.createDirectory(
            at: folderHost.appending(path: ModuleHostPath.bundledPath, directoryHint: .isDirectory),
            withIntermediateDirectories: true)
        #expect(ModuleHostPath.host(key: nil, app: folderHost) == nil)
        expectEqual(ModuleHostPath.problem(key: nil, app: folderHost), .notBundled)
    }

    // Counts how often the key's value is read, so a test can tell a Release build never reads it.
    private final class Counter {
        var count = 0

        func read(_ value: String) -> Any? {
            count += 1
            return value
        }
    }

    // Makes a file that can run at the URL, with the folders above it.
    private func makeHost(_ url: URL) throws {
        let files = FileManager.default
        try files.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(
            files.createFile(
                atPath: url.path(percentEncoded: false), contents: Data("#!/bin/sh\n".utf8),
                attributes: [.posixPermissions: 0o755]))
    }
}
