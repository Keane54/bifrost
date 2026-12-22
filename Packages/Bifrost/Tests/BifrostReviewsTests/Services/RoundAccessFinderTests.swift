// What a round may read next to its own folders, from a made-up home (docs/behaviour/reviews.md,
// "What a round can read").
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// A made-up home with the folders and the files of a test.
final class AccessHome {
    let folder: TemporaryFolder
    let path: String

    init() throws {
        folder = try TemporaryFolder()
        path = try #require(RealPath.of(folder.path))
    }

    deinit { folder.remove() }

    func make(_ folders: String...) throws {
        for name in folders {
            try FileManager.default.createDirectory(
                atPath: path + "/" + name, withIntermediateDirectories: true)
        }
    }

    func write(_ name: String, _ text: String, runnable: Bool = false) throws {
        try make((name as NSString).deletingLastPathComponent)
        let file = path + "/" + name
        try text.write(toFile: file, atomically: false, encoding: .utf8)
        if runnable {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file)
        }
    }

    func access(_ environment: [String: String] = [:]) -> RoundAccess {
        RoundAccessFinder(home: path, environment: environment).find()
    }

    // The opened folders, from the home on.
    func opened(_ environment: [String: String] = [:]) -> [String] {
        access(environment).folders.map { FolderRule.shown($0, home: path) }
    }
}

@Suite("what a round may read")
struct RoundAccessFinderTests {
    // Only the folders of known tools that exist are opened, and only the parts of a folder that
    // keeps logins as well.
    @Test func theToolFoldersThatExistAreOpened() throws {
        let home = try AccessHome()
        try home.make(
            ".nvm", ".cargo/registry", ".cargo/other", ".gradle/caches/build-cache-1", "Documents",
            "Library/Developer/Xcode/DerivedData", ".ssh")
        #expect(home.opened() == ["~/.cargo/registry", "~/.nvm"])
    }

    // A variable that moves a folder is followed, but never to the home, a secret place or a
    // relative path. The usual place isn't opened then, as the tool doesn't use it either.
    @Test func aMovedFolderIsFollowed() throws {
        let home = try AccessHome()
        try home.make(".nvm", "tools/nvm", ".ssh")
        #expect(home.opened(["NVM_DIR": home.path + "/tools/nvm"]) == ["~/tools/nvm"])
        for place in [home.path, home.path + "/.ssh", "tools/nvm", "/", "/Users"] {
            #expect(home.opened(["NVM_DIR": place]).isEmpty, "\(place)")
        }
    }

    // A link is judged by where it goes, and one that's fine is opened with the place it leads to.
    @Test func aLinkToASecretPlaceOpensNothing() throws {
        let home = try AccessHome()
        try home.make(".ssh", "store/pyenv")
        try FileManager.default.createSymbolicLink(
            atPath: home.path + "/.nvm", withDestinationPath: home.path + "/.ssh")
        try FileManager.default.createSymbolicLink(
            atPath: home.path + "/.pyenv", withDestinationPath: home.path + "/store/pyenv")
        #expect(home.opened() == ["~/.pyenv", "~/store/pyenv"])
    }

    // mise's shims need its settings, or they quietly start another version. Settings that set
    // variables or name a login stay closed.
    @Test func miseSettingsOpenWithoutVariables() throws {
        let home = try AccessHome()
        try home.write(".config/mise/config.toml", "[tools]\nnode = \"26\"\n# [env]\n")
        #expect(home.opened() == ["~/.config/mise"])
        for text in [
            "[env]\nA = \"b\"\n", "env.A = \"b\"\n", "[tasks.a.env]\nA = \"b\"\n",
            "[ \"env\" ]\n", "[tasks.a]\nenv = { A = \"b\" }\n", "[settings]\ngithub_token = 1\n",
        ] {
            try home.write(".config/mise/conf.d/more.toml", text)
            #expect(home.opened().isEmpty, "\(text)")
        }
    }
}
