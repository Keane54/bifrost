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
        expectEqual(home.opened(), ["~/.cargo/registry", "~/.nvm"])
    }

    // A variable that moves a folder is followed, but never to the home, a secret place or a
    // relative path. The usual place isn't opened then, as the tool doesn't use it either.
    @Test func aMovedFolderIsFollowed() throws {
        let home = try AccessHome()
        try home.make(".nvm", "tools/nvm", ".ssh")
        expectEqual(home.opened(["NVM_DIR": home.path + "/tools/nvm"]), ["~/tools/nvm"])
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
        expectEqual(home.opened(), ["~/.pyenv", "~/store/pyenv"])
    }

    // mise's shims need its settings, or they quietly start another version. Settings that set
    // variables or name a login stay closed.
    @Test func miseSettingsOpenWithoutVariables() throws {
        let home = try AccessHome()
        try home.write(".config/mise/config.toml", "[tools]\nnode = \"26\"\n# [env]\n")
        expectEqual(home.opened(), ["~/.config/mise/config.toml"])
        for text in [
            "[env]\nA = \"b\"\n", "env.A = \"b\"\n", "[tasks.a.env]\nA = \"b\"\n",
            "[ \"env\" ]\n", "[tasks.a]\nenv = { A = \"b\" }\n", "[settings]\ngithub_token = 1\n",
        ] {
            try home.write(".config/mise/conf.d/more.toml", text)
            #expect(home.opened().isEmpty, "\(text)")
        }
    }

    // mise reads one file instead of its folder when this variable names it, so that file opens.
    @Test func miseSettingsInAFileOfTheirOwn() throws {
        let home = try AccessHome()
        try home.write(".config/mise/config.toml", "[tools]\n")
        try home.write("dots/mise.toml", "[tools]\n")
        let environment = ["MISE_GLOBAL_CONFIG_FILE": home.path + "/dots/mise.toml"]
        expectEqual(home.opened(environment), ["~/dots/mise.toml"])
    }

    // mise keeps a key and its GitHub tokens next to its settings, uv and gem keep their logins
    // next to what they install, and npm can keep a token next to a version of Node. None of those
    // opens with the rest.
    @Test func aLoginNextToAToolStaysClosed() throws {
        let home = try AccessHome()
        try home.write(".config/mise/config.toml", "[tools]\nnode = \"26\"\n")
        try home.write(".config/mise/age.txt", "made up")
        try home.write(".config/mise/github_tokens.toml", "[tokens]\n")
        try home.write(".config/mise/conf.d/more.toml", "[tools]\n")
        try home.write(".local/share/uv/credentials/credentials.toml", "made up")
        try home.write(".local/share/gem/credentials", "made up")
        try home.make(".local/share/uv/tools", ".local/share/gem/ruby")
        // The places inside an opened folder that hold a login.
        let inside = [
            ".local/share/pipx/venvs/a/pipx_metadata.json", ".nvm/versions/node/v26/etc/npmrc",
            "miniconda3/conda-meta/state", "miniconda3/envs/a/conda-meta/state",
            "miniconda3/envs/a/etc/conda/activate.d", "miniconda3/etc/conda/activate.d",
        ]
        for path in inside {
            try home.write(path + (path.hasSuffix(".d") ? "/env_vars.sh" : ""), "made up")
        }
        try home.write("miniconda3/envs/a/conda-meta/history", "made up")
        let access = home.access()
        expectEqual(
            home.opened(),
            [
                "~/.config/mise/conf.d", "~/.config/mise/config.toml", "~/.local/share/gem/ruby",
                "~/.local/share/pipx/venvs", "~/.local/share/uv/tools", "~/.nvm", "~/miniconda3",
            ])
        expectEqual(access.closedFiles, inside.map { home.path + "/" + $0 })
        #expect(access.closedTools.isEmpty)
        // A wider folder that the user adds doesn't open them either.
        for path in [
            ".config/mise/age.txt", ".config/mise/github_tokens.toml",
            ".local/share/uv/credentials/credentials.toml", ".local/share/gem/credentials",
        ] {
            #expect(FolderRule.isSecret(home.path + "/" + path, home: home.path), "\(path)")
        }
    }

    // When the tool that the user's own shell starts is in a closed folder, every later copy of it
    // is closed too, so a check stops with an error rather than running with another version.
    @Test func anotherCopyOfAClosedToolNeverStepsIn() throws {
        let home = try AccessHome()
        try home.write("tools/bin/npm", "", runnable: true)
        let other = try AccessHome()
        try other.write("bin/npm", "#!/bin/sh\n", runnable: true)
        try other.write("bin/node", "", runnable: true)
        let path = "\(home.path)/tools/bin:\(other.path)/bin"
        let access = home.access(["PATH": path])
        expectEqual(access.closedTools, [ClosedTool(name: "npm", folder: home.path + "/tools")])
        expectEqual(access.closedCopies, [other.path + "/bin/npm"])
        // The user opened the folder, so the tool runs and nothing else is closed for it.
        let opened = RoundAccessFinder(
            home: home.path, environment: ["PATH": path], added: ["~/tools"]
        ).find()
        #expect(opened.closedTools.isEmpty && opened.closedCopies.isEmpty)
    }

    // macOS starts a program file even when it can't be read, so a copy like that is marked. A
    // script and a link need reading.
    @Test func aCopyThatCanStillStartIsKnown() throws {
        let home = try AccessHome()
        let other = try AccessHome()
        for (name, text) in [("node", "\u{7F}program"), ("npm", "#!/bin/sh\n")] {
            try home.write("tools/bin/" + name, "", runnable: true)
            try other.write("bin/" + name, text, runnable: true)
        }
        try home.write("tools/bin/yarn", "", runnable: true)
        try FileManager.default.createSymbolicLink(
            atPath: other.path + "/bin/yarn", withDestinationPath: other.path + "/bin/node")
        let tools = home.access(["PATH": "\(home.path)/tools/bin:\(other.path)/bin"]).closedTools
        expectEqual(tools.map(\.name), ["node", "npm", "yarn"])
        expectEqual(tools.filter(\.hasOtherCopy).map(\.name), ["node"])
    }

    // A tool that isn't in the home is closed when it's a link to one that is.
    @Test func aLinkToAClosedToolIsClosed() throws {
        let home = try AccessHome()
        try home.write("tools/bin/node", "", runnable: true)
        let other = try AccessHome()
        try other.make("bin")
        try FileManager.default.createSymbolicLink(
            atPath: other.path + "/bin/node", withDestinationPath: home.path + "/tools/bin/node")
        let access = home.access(["PATH": other.path + "/bin"])
        expectEqual(access.closedTools, [ClosedTool(name: "node", folder: home.path + "/tools")])
        expectEqual(access.closedCopies, [other.path + "/bin/node"])
    }

    // A shim of mise starts another version when it can't read mise's settings, so it's closed as
    // long as they are.
    @Test func aShimOfMiseNeedsItsSettings() throws {
        let home = try AccessHome()
        let other = try AccessHome()
        try other.write("bin/mise", "", runnable: true)
        try home.make(".local/share/mise/shims")
        let shims = home.path + "/.local/share/mise/shims"
        try FileManager.default.createSymbolicLink(
            atPath: shims + "/node", withDestinationPath: other.path + "/bin/mise")
        try home.write(".config/mise/config.toml", "[tools]\nnode = \"26\"\n")
        #expect(home.access(["PATH": shims]).closedTools.isEmpty)
        try home.write(".config/mise/config.toml", "[env]\nA = \"b\"\n")
        let access = home.access(["PATH": shims])
        expectEqual(
            access.closedTools, [ClosedTool(name: "node", folder: home.path + "/.config/mise")])
        expectEqual(access.closedCopies, [shims + "/node"])
    }

    // What the user added in Settings goes through the same rule again, by its real path.
    @Test func anAddedFolderIsOpened() throws {
        let home = try AccessHome()
        try home.make(".foo", ".ssh")
        try FileManager.default.createSymbolicLink(
            atPath: home.path + "/link", withDestinationPath: home.path + "/.ssh")
        let access = RoundAccessFinder(
            home: home.path, environment: [:], added: ["~/.foo", "~/link", "~/.ssh", "~/gone"]
        ).find()
        expectEqual(access.folders, [home.path + "/.foo"])
    }

    // The file for the session names what's closed, and leaves out a place that's open by now.
    @Test func theFileForTheSession() throws {
        let access = RoundAccess(
            folders: ["/Users/me/.foo"],
            closedTools: [ClosedTool(name: "npm", folder: "/Users/me/tools")])
        let data = try #require(
            access.file(
                refusedBefore: [
                    RefusedPlace("/Users/me/.foo", .closed),
                    RefusedPlace("/Users/me/.bar", .closed),
                ], home: "/Users/me"))
        try expectEqual(
            JSONDecoder().decode(JSONValue.self, from: data),
            [
                "network": "none", "closedTools": [["name": "npm", "folder": "~/tools"]],
                "refusedBefore": ["~/.bar"],
            ])
    }
}
