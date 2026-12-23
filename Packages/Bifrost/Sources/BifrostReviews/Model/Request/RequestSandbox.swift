// The --settings value of a request session (docs/behaviour/reviews.md, "Request rounds"). The
// session has Bash, so Claude Code's sandbox and permission rules keep a PR body or a comment from
// making Claude post, push, read secrets or send data out:
// - No statusline, and no hook at all: a PR head can hold a .claude folder with hooks.
// - The sandbox is on. Bash runs in it with no prompt, and no command can run outside it.
// - The network allows no host at all, with the strict allow list, so a Bash call that asks for
//   one is refused. A package registry would be a way out too: the name of a package can carry
//   text, and some registries take uploads.
// - The commands don't get the variables of RoundAccess.secretVariables. Only their names are
//   here, since the settings are an argument that other programs can see.
// - Bash can't write the .git folder of the clone. The worktree of the PR is a linked worktree,
//   so its git data is in that folder, and Bifrost runs git there.
// - Bash can't read the home of the user, the other homes or the other disks
//   (blockReadsOutsideWorkingDirectories). Inside them it can read its own worktree, its own input
//   folder, the .git folder of the clone, which git needs, and the folders of RoundAccess. Claude
//   Code itself also opens the global git settings and the parts of ~/.claude that commands need.
//   The rest of the disk, such as /opt/homebrew and /tmp, stays readable.
// - The folders of the other PRs, the Reviews folder and each secret path (SecretPath) are closed
//   by name as well, so they stay closed inside a wider folder that RoundAccess opens.
// - A tool whose own folder is closed is refused as a command, and every other copy of it is closed
//   too (RoundAccess.closedCopies), so a check doesn't run with another version.
// - Claude Code only closes the home when the path of the session has no pattern character, so
//   settings gives nil for such a path (SessionPaths.canCloseHome).
// - Without failIfUnavailable, Claude Code runs the commands with no sandbox when the sandbox
//   can't start.
// - The file tools stay in the working folders (--restricted, PRSessionArgs).
// - Edit and Write can't write outside the worktree and the input folder.
// - The deny list stops a commit, the push, gh, the web tools and the reads of the secret paths
//   by the file tools. It also stops Edit and Write in the .git folder of the clone, so that
//   block does not rest on one key only. A rule path that starts with "//" is an absolute path.
// Each path must be the real path that Claude Code compares; the round gives them.
//
// The settings also give the commands SWIFTPM_BUILD_DIR, so a Swift build goes to the input folder
// of the PR and leaves nothing in its worktree. No rule changes for it.
import BifrostFoundation
import Foundation

// A file or a folder below the home of the user that a request session never reads: the sandbox
// read rules refuse Bash, and the deny list refuses the file tools. This enum is the one list of
// them.
package enum SecretPath: String, CaseIterable, Sendable {
    // The folder of Bifrost: the Reviews state (the token of each round) and every clone.
    case bifrost = ".bifrost"
    case ssh = ".ssh"
    case gnupg = ".gnupg"
    case aws = ".aws"
    case gh = ".config/gh"
    case ghData = "Library/Application Support/gh"
    case netrc = ".netrc"
    case gitCredentials = ".git-credentials"
    // The whole folder, so also its config.json with the logins of the registries.
    case docker = ".docker"
    case npm = ".npmrc"
    case gem = ".gem/credentials"
    case kube = ".kube"
    case keychains = "Library/Keychains"
    case gcloud = ".config/gcloud"
    case azure = ".azure"
    case vault = ".vault-token"
    // The logins that build tools keep next to the packages a round may read.
    case cargo = ".cargo/credentials.toml"
    case oldCargo = ".cargo/credentials"
    case maven = ".m2/settings.xml"
    case gradle = ".gradle/gradle.properties"
    case composer = ".composer/auth.json"
    case bundler = ".bundle/config"
    case pypi = ".pypirc"
    case yarn = ".yarnrc.yml"
    case dart = ".pub-cache/credentials.json"
    case newDart = "Library/Application Support/dart/pub-credentials.json"
    case uv = ".local/share/uv/credentials"
    case newGem = ".local/share/gem/credentials"
    case miseKey = ".config/mise/age.txt"
    case miseTokens = ".config/mise/github_tokens.toml"
    case mavenKey = ".m2/settings-security.xml"
    case newComposer = ".config/composer/auth.json"
    case nuget = ".nuget/NuGet/NuGet.Config"
    // The address of a private channel has its token in it.
    case miniconda = "miniconda3/.condarc"
    case miniforge = "miniforge3/.condarc"
    case anaconda = "anaconda3/.condarc"

    // True for a file. Each other secret path is a folder.
    package var isFile: Bool {
        switch self {
        case .netrc, .gitCredentials, .npm, .gem, .vault, .cargo, .oldCargo, .maven, .gradle,
            .composer, .bundler, .pypi, .yarn, .dart, .newDart, .newGem, .miseKey, .miseTokens,
            .mavenKey, .newComposer, .nuget, .miniconda, .miniforge, .anaconda:
            true
        default: false
        }
    }
}

// The real paths of the folders of one request session, for its rules.
package struct SessionPaths: Sendable, Equatable {
    // The clone of the repository.
    package var clone: String
    // The worktree of the PR, below the clone.
    package var worktree: String
    // The input folder of the PR, below the clone.
    package var inputFolder: String
    // The Reviews folder: the state of Reviews and every clone.
    package var reviews: String
    // The home of the user (the user database), which holds the secret paths.
    package var home: String

    // Each path loses a "/" at its end.
    package init(
        clone: String, worktree: String, inputFolder: String, reviews: String, home: String
    ) {
        self.clone = Self.plain(clone)
        self.worktree = Self.plain(worktree)
        self.inputFolder = Self.plain(inputFolder)
        self.reviews = Self.plain(reviews)
        self.home = Self.plain(home)
    }

    // False when Claude Code wouldn't close the home to the commands of a session in these folders.
    package var canCloseHome: Bool {
        ![clone, worktree, inputFolder, reviews, home].contains(where: FolderRule.hasPattern)
    }

    private static func plain(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}

package enum RequestSandbox {
    // The commands and the tools that the session can never use.
    package static let deniedTools = [
        "Bash(git push:*)", "Bash(git commit:*)", "Bash(gh:*)", "WebFetch", "WebSearch",
    ]

    // Where SwiftPM builds, in place of the .build folder beside the package. Its help doesn't
    // mention it. A SwiftPM that doesn't know it, or a script that clears it, uses .build as ever,
    // and the copy is then kept. 2.1 wants to keep this folder from one round to the next.
    package static let buildVariable = "SWIFTPM_BUILD_DIR"

    // The settings for the folders of the session, as one argument. No shell reads it. nil when
    // the encoder fails or the home would stay open: then the round does not start, because empty
    // settings have no sandbox.
    package static func settings(_ paths: SessionPaths, access: RoundAccess = RoundAccess())
        -> String?
    {
        guard paths.canCloseHome else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value(paths, access: access)) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    // The settings as a JSON value.
    package static func value(_ paths: SessionPaths, access: RoundAccess = RoundAccess())
        -> JSONValue
    {
        let gitFolder = paths.clone + "/.git"
        // The worktree and the input folder are below the folder of Bifrost, and --restricted
        // keeps the file tools in them, so the deny rule of that folder is for Bash only.
        let fileSecrets = SecretPath.allCases.filter { $0 != .bifrost }
        let deny =
            deniedTools + fileSecrets.map { readRule($0, home: paths.home) }
            + ["Edit(/\(gitFolder)/**)", "Write(/\(gitFolder)/**)"]
            + access.closedTools.map { "Bash(\($0.name):*)" }
        let denyRead =
            [
                paths.reviews, paths.clone + "/" + ReviewsLayout.ioFolder,
                paths.clone + "/" + ReviewsLayout.worktreesFolder,
            ] + SecretPath.allCases.map { paths.home + "/" + $0.rawValue } + access.closedCopies
            + access.closedFiles
        let allowRead = [paths.worktree, paths.inputFolder, gitFolder] + access.folders
        return [
            "statusLine": ["type": "command", "command": "true"],
            "disableAllHooks": true,
            "env": [buildVariable: .string(paths.inputFolder + "/" + ReviewsLayout.buildFolder)],
            "permissions": [
                "blockWritesOutsideWorkingDirectories": true,
                "blockReadsOutsideWorkingDirectories": true,
                "deny": .array(deny.map(JSONValue.string)),
            ],
            "sandbox": [
                "enabled": true,
                "failIfUnavailable": true,
                "autoAllowBashIfSandboxed": true,
                "allowUnsandboxedCommands": false,
                "filesystem": [
                    "denyWrite": [.string(gitFolder)],
                    "denyRead": .array(denyRead.map(JSONValue.string)),
                    "allowRead": .array(allowRead.map(JSONValue.string)),
                ],
                "network": [
                    "allowedDomains": [],
                    "strictAllowlist": true,
                ],
                "credentials": [
                    "envVars": .array(
                        access.secretVariables.map { ["name": .string($0), "mode": "deny"] })
                ],
            ],
        ]
    }

    // The deny rule of the reads of a secret path by the file tools, with its absolute path. A
    // rule with /** does not match a file, so the rule of a file names the file, and the rule of
    // a folder names each file below it.
    private static func readRule(_ secret: SecretPath, home: String) -> String {
        let path = "/" + home + "/" + secret.rawValue
        return secret.isFile ? "Read(\(path))" : "Read(\(path)/**)"
    }
}
