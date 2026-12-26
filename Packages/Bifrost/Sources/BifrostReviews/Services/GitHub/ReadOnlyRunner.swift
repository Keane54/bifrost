// The one way out of Bifrost Inside, the build you can try on your real pull requests: every gh and
// git the app starts goes through here, and only what reading, cloning and comparing need gets by.
// It lists what may run rather than what may not, as a push can be spelled in more ways than one,
// so an agent, a push or a write that some part of the app still asks for never starts.
//
// The trial build goes through here too. In that one a command that isn't a read gets one more
// chance: TrialWrites looks whether it's a write to the one pull request the build was made for.
import BifrostFoundation
import BifrostSessions
import Foundation
import System

package struct ReadOnlyRunner: CommandRunner {
    // They read, or write only in a clone, and none of them sends anything.
    private static let git: Set = [
        "cat-file", "check-attr", "clone", "config", "diff", "diff-tree", "fetch", "for-each-ref",
        "grep", "ls-files", "ls-tree", "maintenance", "merge-base", "merge-tree", "remote",
        "rev-list", "rev-parse", "update-ref",
    ]
    // The options of those commands, as GitCommand writes them. Git has others that start a
    // program (--upload-pack, --ext-diff, --textconv), also under a shorter name, so one that isn't
    // here is refused. A command that reading gains may need its options added.
    private static let gitOptions = Set(
        """
        --all --ancestry-path --auto --branches --cc --date-order --diff-algorithm=myers \
        --directory --dst-prefix=b/ --exclude-standard --filter=blob:none --find-renames \
        --fixed-strings --full-index --full-name --full-tree --ignore-case --ignore-missing \
        --ignore-submodules=all --ignore-submodules=none --ignored --indent-heuristic \
        --inter-hunk-context=0 --is-ancestor --line-number --max-count=1 --max-count=1000 \
        --missing=print --name-only --no-abbrev --no-checkout --no-color --no-column \
        --no-commit-id --no-deref --no-empty-directory --no-ext-diff --no-messages \
        --no-recurse-submodules --no-renames --no-tags --no-textconv --no-walk --not --numstat \
        --origin --others --parents --patch --progress --quiet --raw --refmap= --remotes \
        --single-branch --src-prefix=a/ --stage --submodule=short --template= --unified=3 \
        --verify --write-tree -I -O/dev/null -d -e -l -l1000 -p -r -s -v -z
        """.split(separator: " ").map(String.init))
    // The ones with a value of their own, which none of these can run.
    private static let gitValues = [
        "--glob=refs/bifrost/", "--merge-base=", "--points-at=", "--source=",
    ]
    // A format is listed whole, as one that asks about a signature runs your gpg.program.
    private static let gitFormats: Set = [
        "--format=%(objectname) %(refname)", "--format=%(refname)",
        "--format=%(refname:lstrip=3)", "--format=%T %P",
        "--format=%H%x00%P%x00%ct%x00%an%x00%s",
    ]
    // What GitCommand sets for one command. Any other setting could name a program.
    private static let gitSettings: Set = [
        "attr.tree=", "core.attributesFile=/dev/null", "core.bigFileThreshold=512m",
        "core.precomposeunicode=true", "core.quotePath=false", "diff.algorithm=histogram",
        "gc.autoDetach=false", "http.lowSpeedLimit=1", "http.lowSpeedTime=60",
        "maintenance.autoDetach=false", "merge.default=text",
        "merge.directoryRenames=false", "merge.renameLimit=7000", "merge.renames=true",
        "merge.renormalize=false",
    ]
    private static let gitFlags: Set = ["--literal-pathspecs", "--no-optional-locks"]
    private static let readFlags: Set = ["--include", GitHubRead.escapeFlag]

    private let base: any CommandRunner
    // git and gh run only in here, so a repository of your own is out of reach.
    private let folder: FilePath
    // What comes first in each git command of a test home, and nothing in any other.
    private let testHome: [String]
    private let writes: TrialWrites?
    private let refused: @Sendable (Command, String) -> Void

    // writes: only in the trial build. refused gets the command and why it didn't run.
    package init(
        _ base: any CommandRunner, in folder: URL, testHome: [String] = [],
        writes: TrialWrites? = nil, refused: @escaping @Sendable (Command, String) -> Void
    ) {
        self.base = base
        self.testHome = testHome
        self.writes = writes
        self.folder = FilePath(folder.path(percentEncoded: false)).lexicallyNormalized()
        self.refused = refused
    }

    package func run(_ command: Command) async -> ExecResult {
        if let why = await refusal(of: command) { return refuse(command, why) }
        return await base.run(command)
    }

    package func run(_ command: Command, started: @escaping @Sendable (pid_t) -> Void) async
        -> ExecResult
    {
        if let why = await refusal(of: command) { return refuse(command, why) }
        return await base.run(command, started: started)
    }

    package func run(_ command: Command, onStderr: @escaping @Sendable (Data) -> Void) async
        -> ExecResult
    {
        if let why = await refusal(of: command) { return refuse(command, why) }
        return await base.run(command, onStderr: onStderr)
    }

    // nil: it may run.
    private func refusal(of command: Command) async -> String? {
        if allows(command) { return nil }
        guard let writes, isInside(command.directory) else { return GitHubError.readOnlyRefusal }
        return await writes.refusal(of: command, on: base)
    }

    private func refuse(_ command: Command, _ why: String) -> ExecResult {
        refused(command, why)
        return ExecResult(.notStarted, stderr: GitHubError.readOnlyRefusal)
    }

    // Whether it only reads.
    package func allows(_ command: Command) -> Bool {
        switch (command.executable as NSString).lastPathComponent {
        case "gh": isInside(command.directory) && Self.reads(command)
        case "git": isInside(command.directory) && readsWithGit(command.arguments)
        // How the app learns the PATH that has gh and git, and nothing else a shell could run.
        default: command.arguments == LoginShell.arguments
        }
    }

    private func isInside(_ path: String?) -> Bool {
        path.map { FilePath($0).lexicallyNormalized().starts(with: folder) } ?? false
    }

    // gh makes a POST by itself as soon as a call has a field or an input, so a REST read has
    // neither, and a flag that isn't known here is refused. A GraphQL call is always a POST, so its
    // text decides. It has to be the very bytes Bifrost writes for a query, so what's checked is
    // what GitHub gets.
    private static func reads(_ command: Command) -> Bool {
        if command.arguments == GitHubQuery.arguments {
            guard let input = command.input,
                let body = try? JSONDecoder().decode(JSONValue.self, from: input),
                GitHubJSON.encode(body) == input, let text = body.object?["query"]?.string
            else { return false }
            return GitHubQuery.isRead(text)
        }
        guard command.arguments.first == "api", command.input?.isEmpty ?? true else { return false }
        let rest = command.arguments.dropFirst().filter { !readFlags.contains($0) }
        guard rest.count == 1, let path = rest.first else { return false }
        return !path.hasPrefix("-") && path != "graphql"
    }

    // Every command starts with the settings that keep git from running a program of yours, and
    // after them only what GitCommand writes gets by. The command is the first word that isn't one
    // of git's own options, and an option that isn't known here could take the next word as its
    // value and hide it.
    private func readsWithGit(_ arguments: [String]) -> Bool {
        let start = testHome + RepoGit.config + RepoGit.networkConfig
        guard arguments.starts(with: start) else { return false }
        var rest = arguments.dropFirst(start.count)
        while let word = rest.popFirst() {
            if word == "-c" {
                guard let setting = rest.popFirst(),
                    Self.gitSettings.contains(setting) || Self.keepsAddress(setting)
                else { return false }
            } else if let path = Self.value(of: word) {
                guard isInside(path) else { return false }
            } else if !Self.gitFlags.contains(word) {
                return Self.reads(word, Array(rest))
            }
        }
        return false
    }

    private static func reads(_ command: String, _ words: [String]) -> Bool {
        switch command {
        // git config can write to your own settings, and git remote can change where a push goes.
        case "config":
            return words.starts(with: ["--get-all", "--end-of-options"]) && words.count == 3
                || GitExpiry.allCases.contains { words == [$0.rawValue, "never"] }
        case "remote":
            return words == ["get-url", "--all", "origin"]
                || words == ["get-url", "--push", "--all", "origin"]
        // Without these, a diff runs the program that your settings name for it. After "--" git
        // takes them for paths, so they only count before it.
        case "diff", "diff-tree":
            let options = words.prefix { $0 != "--" && $0 != "--end-of-options" }
            guard options.contains("--no-ext-diff"), options.contains("--no-textconv") else {
                return false
            }
        default: guard git.contains(command) else { return false }
        }
        var rest = words[...]
        while let word = rest.popFirst(), word != "--", word != "--end-of-options" {
            // What grep looks for can be any text.
            if command == "grep", word == "-e" {
                _ = rest.popFirst()
            } else if word.hasPrefix("-"), !gitOptions.contains(word), !gitFormats.contains(word),
                !gitValues.contains(where: word.hasPrefix)
            {
                return false
            }
        }
        return true
    }

    // A rule that only says an address stays what it is (RepoGit).
    private static func keepsAddress(_ setting: String) -> Bool {
        for rule in [".insteadOf=", ".pushInsteadOf="] {
            let parts = setting.components(separatedBy: rule)
            if parts.count == 2, parts[0] == "url." + parts[1] { return true }
        }
        return false
    }

    private static func value(of word: String) -> String? {
        for option in ["--git-dir=", "--work-tree="] where word.hasPrefix(option) {
            return String(word.dropFirst(option.count))
        }
        return nil
    }
}
