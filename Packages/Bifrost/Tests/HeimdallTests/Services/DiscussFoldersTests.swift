import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The folder check of Discuss, on real folders and links in a temporary folder.

private func makeFolder(_ path: String) throws {
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
}

private func link(_ path: String, to target: String) throws {
    try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target)
}

private func folder(_ path: String) -> URL {
    URL(filePath: path, directoryHint: .isDirectory)
}

@Suite("Discuss folders", .testTimeLimit)
struct DiscussFoldersTests {
    @Test func aFolderUnderAModuleRootIsRefused() throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let root = temp.appending("Modules")
        try makeFolder("\(root)/data/finder")
        try makeFolder(temp.appending("other"))
        try link(temp.appending("into-data"), to: "\(root)/data")
        let roots = [folder(root)]
        #expect(DiscussFolders.isRefused(folder(root), roots: roots))
        #expect(DiscussFolders.isRefused(folder("\(root)/data/finder"), roots: roots))
        #expect(DiscussFolders.isRefused(folder(temp.appending("into-data")), roots: roots))
        #expect(DiscussFolders.isRefused(folder(temp.appending("into-data/finder")), roots: roots))
        #expect(
            DiscussFolders.isRefused(folder(temp.appending("other/../Modules/data")), roots: roots))
        // A root that's a link guards the folder it points at, by either path.
        let jobs = temp.appending("jobs")
        try makeFolder("\(jobs)/finder")
        try link(temp.appending("jobs-link"), to: jobs)
        let linked = [folder(temp.appending("jobs-link"))]
        #expect(DiscussFolders.isRefused(folder("\(jobs)/finder"), roots: linked))
        #expect(DiscussFolders.isRefused(folder(temp.appending("jobs-link/finder")), roots: linked))
    }

    // Paths no text match would tie to the root: the same folder through the data volume's
    // firmlink, and in another case on a volume that ignores case. Each path is there, so the
    // refusal comes from the folder's identity rather than a failed lookup.
    @Test func anotherSpellingOfAModuleFolderIsRefused() throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        try makeFolder(temp.appending("Modules/data/finder"))
        let roots = [folder(temp.appending("Modules"))]
        let firmlinked = "/System/Volumes/Data\(temp.realPath)/Modules/data/finder"
        try #require(fileExists(firmlinked))
        #expect(DiscussFolders.isRefused(folder(firmlinked), roots: roots))
        let otherCase = temp.appending("modules/DATA/finder")
        try #require(fileExists(otherCase))
        #expect(DiscussFolders.isRefused(folder(otherCase), roots: roots))
    }

    @Test func aFolderElsewhereIsAllowed() throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let root = temp.appending("Modules")
        try makeFolder(root)
        try makeFolder(temp.appending("Modules-old"))
        try makeFolder(temp.appending("work"))
        // A root that isn't there yet holds nothing.
        let roots = [folder(root), folder(temp.appending("jobs"))]
        #expect(!DiscussFolders.isRefused(folder(temp.appending("Modules-old")), roots: roots))
        #expect(!DiscussFolders.isRefused(folder(temp.appending("work")), roots: roots))
        // The folder a root sits in isn't module data itself.
        #expect(!DiscussFolders.isRefused(temp.url, roots: roots))
    }

    @Test func aFolderThatCantBeResolvedIsRefused() throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        try makeFolder(temp.appending("Modules"))
        let roots = [folder(temp.appending("Modules"))]
        #expect(DiscussFolders.isRefused(folder(temp.appending("gone")), roots: roots))
    }
}
