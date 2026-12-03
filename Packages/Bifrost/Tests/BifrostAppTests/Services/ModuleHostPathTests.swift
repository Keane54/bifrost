import BifrostApp
import BifrostTestSupport
import Foundation
import Testing

// Where Bifrost Dev finds the module host: only an absolute path to a regular file that can run
// counts, not a link to one, so a host that isn't built, or a key whose build setting wasn't
// filled in, leaves modules off. The files are made in a temporary folder, and nothing runs.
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

        #expect(ModuleHostPath.usable(host) == host)
        #expect(ModuleHostPath.usable(link) == nil)
        #expect(ModuleHostPath.usable(plain) == nil)
        #expect(ModuleHostPath.usable(folder.url.path(percentEncoded: false)) == nil)
        #expect(ModuleHostPath.usable(host + ".missing") == nil)
        #expect(ModuleHostPath.usable("bifrost-module-host") == nil)
        #expect(ModuleHostPath.usable("$(SRCROOT)/.build/module-host/bifrost-module-host") == nil)
        #expect(ModuleHostPath.usable("") == nil)
        #expect(ModuleHostPath.usable(nil) == nil)
        #expect(ModuleHostPath.infoKey == "BifrostModuleHost")
    }

    // A build that names a host it can't run is missing it, so Settings > Modules says how to
    // build it, and a build that names none, as the Release app does, isn't.
    @Test func aHostTheBuildNamesButCantRunIsMissing() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let host = folder.url.appending(path: "bifrost-module-host").path(percentEncoded: false)
        #expect(ModuleHostPath.missing(host))
        #expect(ModuleHostPath.missing("$(SRCROOT)/.build/module-host/bifrost-module-host"))
        #expect(FileManager.default.createFile(atPath: host, contents: Data("#!/bin/sh\n".utf8)))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: host)
        #expect(!ModuleHostPath.missing(host))
        #expect(!ModuleHostPath.missing(""))
        #expect(!ModuleHostPath.missing(nil))
    }
}
