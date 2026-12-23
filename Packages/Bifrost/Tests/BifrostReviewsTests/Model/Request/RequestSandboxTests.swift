// The --settings value of a request session (docs/behaviour/reviews.md, "Request rounds"): the
// sandbox, the network allow list, the read rules and the deny list.
import BifrostFoundation
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the sandbox of a request session")
struct RequestSandboxTests {
    static let home = "/Users/someone"
    static let reviews = home + "/.bifrost/reviews"
    static let clone = reviews + "/repos/owner-a/repo-a"
    static let paths = SessionPaths(
        clone: clone, worktree: clone + "/.bifrost-worktrees/7",
        inputFolder: clone + "/.bifrost-io/7", reviews: reviews, home: home)

    // The parsed value of the argument, as Claude Code reads it.
    static func settings() throws -> [String: JSONValue] {
        let text = try #require(RequestSandbox.settings(paths))
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        #expect(value == RequestSandbox.value(paths))
        return try #require(value.object)
    }

    static func filesystem() throws -> [String: JSONValue] {
        try #require(try settings()["sandbox"]?.object?["filesystem"]?.object)
    }

    static func strings(_ value: JSONValue?) throws -> [String] {
        try #require(value?.array?.compactMap { $0.string })
    }

    // The sandbox is on with no way out, its network allows no host, and neither Bash nor Edit nor
    // Write can change the .git folder of the clone.
    // The writes stay in the working folders, and the session runs no hook and no statusline.
    @Test func theSandboxBlocksGitHubAndTheGitFolder() throws {
        let settings = try Self.settings()
        let sandbox = try #require(settings["sandbox"]?.object)
        #expect(sandbox["enabled"] == true && sandbox["autoAllowBashIfSandboxed"] == true)
        #expect(sandbox["allowUnsandboxedCommands"] == false)
        // Without it, Claude Code runs the commands with no sandbox when the sandbox can't start.
        #expect(sandbox["failIfUnavailable"] == true)
        let network = try #require(sandbox["network"]?.object)
        #expect(network["strictAllowlist"] == true)
        let hosts = try Self.strings(network["allowedDomains"])
        #expect(hosts.isEmpty)
        let gitFolder = Self.clone + "/.git"
        #expect(sandbox["filesystem"]?.object?["denyWrite"] == [.string(gitFolder)])
        let permissions = try #require(settings["permissions"]?.object)
        #expect(permissions["blockWritesOutsideWorkingDirectories"] == true)
        let deny = try Self.strings(permissions["deny"])
        for rule in [
            "Bash(git push:*)", "Bash(git commit:*)", "Bash(gh:*)", "WebFetch", "WebSearch",
            "Edit(/\(gitFolder)/**)", "Write(/\(gitFolder)/**)",
        ] {
            #expect(deny.contains(rule), "\(rule)")
        }
        #expect(settings["disableAllHooks"] == true)
        #expect(settings["statusLine"] == ["type": "command", "command": "true"])
        // A "/" at the end of a path gives the same rules.
        let slash = SessionPaths(
            clone: Self.clone + "/", worktree: Self.paths.worktree + "/",
            inputFolder: Self.paths.inputFolder + "/", reviews: Self.reviews + "/",
            home: Self.home + "/")
        #expect(RequestSandbox.value(slash) == RequestSandbox.value(Self.paths))
    }

    // Each PR builds in its own input folder, which a round can write already, so no rule opens
    // anything for it.
    @Test func eachPRHasItsOwnBuildFolder() throws {
        let folder = Self.paths.inputFolder + "/build"
        #expect(try Self.settings()["env"] == ["SWIFTPM_BUILD_DIR": .string(folder)])
        var other = Self.paths
        other.inputFolder = Self.clone + "/.bifrost-io/8"
        #expect(
            RequestSandbox.value(other).object?["env"]
                == ["SWIFTPM_BUILD_DIR": .string(other.inputFolder + "/build")])
        #expect(try Self.filesystem()["allowWrite"] == nil)
    }

    // Bash can't read the home. Inside it, it can read its own worktree, its own input folder and
    // the .git folder of the clone, which git needs. The folders of the other PRs, the Reviews
    // folder and each secret path are closed by name too.
    @Test func bashReadsOnlyItsOwnFoldersInTheHome() throws {
        #expect(
            try Self.settings()["permissions"]?.object?["blockReadsOutsideWorkingDirectories"]
                == true)
        let filesystem = try Self.filesystem()
        let denyRead = try Self.strings(filesystem["denyRead"])
        for path in [
            Self.reviews, Self.clone + "/.bifrost-io", Self.clone + "/.bifrost-worktrees",
            Self.home + "/.bifrost", Self.home + "/.ssh", Self.home + "/.config/gh",
            Self.home + "/.aws", Self.home + "/.netrc", Self.home + "/.gnupg",
            Self.home + "/.docker", Self.home + "/.npmrc", Self.home + "/.gem/credentials",
            Self.home + "/.kube", Self.home + "/Library/Keychains",
            Self.home + "/.git-credentials", Self.home + "/.cargo/credentials.toml",
        ] {
            #expect(denyRead.contains(path), "\(path)")
        }
        #expect(denyRead.count == 3 + SecretPath.allCases.count)
        #expect(
            try Self.strings(filesystem["allowRead"])
                == [Self.paths.worktree, Self.paths.inputFolder, Self.clone + "/.git"])
        // The home itself is never in the list: an exact rule would also close the git settings
        // that Claude Code opens.
        #expect(!denyRead.contains(Self.home))
    }

    // The folders that the round may read as well are opened for reading only, and a secret path
    // inside one stays on the closed list, which wins over a wider open folder.
    @Test func theOpenedFoldersAreReadOnly() throws {
        let tools = Self.home + "/.gem"
        let text = try #require(
            RequestSandbox.settings(Self.paths, access: RoundAccess(folders: [tools])))
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        let filesystem = try #require(value.object?["sandbox"]?.object?["filesystem"]?.object)
        #expect(try Self.strings(filesystem["allowRead"]).last == tools)
        #expect(try Self.strings(filesystem["denyRead"]).contains(tools + "/credentials"))
        #expect(filesystem["allowWrite"] == nil)
    }

    // The other copies of a closed tool are closed too, so none of them steps in for it.
    @Test func theOtherCopiesOfAClosedToolAreClosed() throws {
        let access = RoundAccess(
            closedTools: [ClosedTool(name: "npm", folder: "/Users/me/tools")],
            closedCopies: ["/opt/homebrew/bin/npm"], closedFiles: ["/Users/me/.nvm/a/etc/npmrc"])
        let text = try #require(RequestSandbox.settings(Self.paths, access: access))
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        let files = value.object?["sandbox"]?.object?["filesystem"]?.object
        #expect(files?["denyRead"]?.array?.contains("/opt/homebrew/bin/npm") == true)
        #expect(files?["denyRead"]?.array?.contains("/Users/me/.nvm/a/etc/npmrc") == true)
        let deny = value.object?["permissions"]?.object?["deny"]?.array
        #expect(deny?.contains("Bash(npm:*)") == true)
    }

    // The commands don't get the secret variables, and the settings hold only their names, since
    // other programs can see the arguments of claude.
    @Test func theSecretVariablesAreTakenAway() throws {
        let access = RoundAccessFinder(
            home: Self.home, environment: ["DEPLOY_TOKEN": "made-up-value", "EDITOR": "vi"]
        ).find()
        let text = try #require(RequestSandbox.settings(Self.paths, access: access))
        #expect(!text.contains("made-up-value"))
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        #expect(
            value.object?["sandbox"]?.object?["credentials"]
                == ["envVars": [["name": "DEPLOY_TOKEN", "mode": "deny"]]])
    }

    // Claude Code leaves the home open to commands when the path a session starts in has a
    // pattern character, so there are no settings for such a path, and the round doesn't start.
    @Test(arguments: ["*", "?", "[", "]", "{", "}"])
    func aPathWithAPatternGivesNoSettings(character: String) {
        let clone = Self.reviews + "/repos/owner-a/re\(character)po"
        let paths = SessionPaths(
            clone: clone, worktree: clone + "/.bifrost-worktrees/7",
            inputFolder: clone + "/.bifrost-io/7", reviews: Self.reviews, home: Self.home)
        #expect(!paths.canCloseHome)
        #expect(RequestSandbox.settings(paths) == nil)
    }

    // The file tools can't read a secret path either: each one has its read rule with the
    // absolute path, a folder for each file below it, a file by its name. The Bifrost folder has
    // no such rule: the working folders are below it, and --restricted keeps the file tools in
    // them.
    @Test func theDenyListHasEachSecretPath() throws {
        let deny = try Self.strings(try Self.settings()["permissions"]?.object?["deny"])
        let folders = SecretPath.allCases.filter { !$0.isFile && $0 != .bifrost }
        for secret in folders {
            #expect(deny.contains("Read(//Users/someone/\(secret.rawValue)/**)"), "\(secret)")
        }
        for secret in SecretPath.allCases where secret.isFile {
            #expect(deny.contains("Read(//Users/someone/\(secret.rawValue))"), "\(secret)")
        }
        #expect(!deny.contains { $0.hasPrefix("Read(") && $0.contains("/.bifrost") })
        #expect(
            Set(SecretPath.allCases.map(\.rawValue))
                == [
                    ".bifrost", ".ssh", ".gnupg", ".aws", ".config/gh", ".netrc",
                    ".git-credentials", ".docker", ".npmrc", ".gem/credentials", ".kube",
                    "Library/Keychains", ".config/gcloud", ".azure", ".vault-token",
                    ".cargo/credentials.toml", ".cargo/credentials", ".m2/settings.xml",
                    ".gradle/gradle.properties", ".composer/auth.json", ".bundle/config",
                    ".pypirc", ".yarnrc.yml", ".pub-cache/credentials.json",
                    "Library/Application Support/gh",
                    "Library/Application Support/dart/pub-credentials.json",
                    ".local/share/uv/credentials", ".local/share/gem/credentials",
                    ".config/mise/age.txt", ".config/mise/github_tokens.toml",
                    ".m2/settings-security.xml", ".config/composer/auth.json",
                    ".nuget/NuGet/NuGet.Config", "miniconda3/.condarc", "miniforge3/.condarc",
                    "anaconda3/.condarc",
                ])
    }
}
