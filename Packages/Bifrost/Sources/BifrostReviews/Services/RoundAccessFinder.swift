// Finds what a round may read next to its own folders (RoundAccess), from the disk and from the
// environment that the sessions get. It only looks at names and links, and it runs nothing, since
// running a tool in the folder of a PR can run the PR's code.
import BifrostFoundation
import Foundation

package struct RoundAccessFinder: Sendable {
    // The real path of the home.
    package var home: String
    package var environment: [String: String]

    // The folders that the user added in Settings, as typed there ("~/.foo").
    package var added: [String]

    package init(home: String, environment: [String: String], added: [String] = []) {
        self.home = home
        self.environment = environment
        self.added = added
    }

    package func find() -> RoundAccess {
        let folders = folders()
        let (tools, copies) = closedTools(folders)
        return RoundAccess(
            folders: folders, secretVariables: SecretVariables.of(environment).keys.sorted(),
            closedTools: tools, closedCopies: copies)
    }

    private func folders() -> [String] {
        let wanted = ToolFolder.all.flatMap { $0.paths(home: home, environment: environment) }
        let extra = added.compactMap { FolderRule.path($0, home: home) }
        return Set((wanted + miseSettings() + extra).flatMap(opened)).sorted()
    }

    // mise's shims read its settings to pick a version, and without them they quietly start
    // another npm from the PATH. The settings can also set variables, and those often hold tokens,
    // so a folder with any of that stays closed.
    private func miseSettings() -> [String] {
        misePlaces.filter { place in
            let files = [place, place + "/conf.d"].flatMap { folder in
                let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
                return names.filter { $0.hasSuffix(".toml") }.map { folder + "/" + $0 }
            }
            return (place.hasSuffix(".toml") ? [place] : files).allSatisfy { file in
                guard let data = FileManager.default.contents(atPath: file) else { return false }
                return !MiseSettings.holdVariables(String(decoding: data, as: UTF8.self))
            }
        }
    }

    // Where mise keeps the settings of the user: its folder, and a file in the home, which it finds
    // on the way up from the worktree.
    private var misePlaces: [String] {
        let places =
            ToolFolder.miseSettings.paths(home: home, environment: environment)
            + ["mise.toml", ".mise.toml"].map { home + "/" + $0 }
        return places.filter { FileManager.default.fileExists(atPath: $0) }
    }

    // The tools whose first copy on the PATH, the one the user's own shell starts, is closed to
    // the round, with the later copies that would step in for it. A shim of mise that can't read
    // mise's settings starts another version by itself, so it counts as closed too.
    private func closedTools(_ folders: [String]) -> ([ClosedTool], [String]) {
        let places = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
            .filter { $0.hasPrefix("/") }
        let closedMise = misePlaces.first { !folders.contains($0) }
        var tools: [ClosedTool] = []
        var copies: Set<String> = []
        for name in ToolNames.all {
            let found = places.map { ($0.hasSuffix("/") ? $0 : $0 + "/") + name }
                .filter(ProgramLookup.isRunnable)
            guard let first = found.first else { continue }
            let real = RealPath.of(first) ?? first
            let place: String
            if let closed = [first, real].first(where: { isClosed($0, folders) }) {
                place = folder(ofTool: closed)
            } else if let closedMise, real.hasSuffix("/mise") {
                place = closedMise
            } else {
                continue
            }
            let others = found.filter { !isClosed($0, folders) }
            copies.formUnion(others)
            tools.append(
                ClosedTool(
                    name: name, folder: place,
                    hasOtherCopy: others.contains { !Self.needsReading($0) }))
        }
        return (tools, copies.sorted())
    }

    // True for a link and for a script, which can't start once they can't be read.
    private static func needsReading(_ path: String) -> Bool {
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil { return true }
        guard let file = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? file.close() }
        return (try? file.read(upToCount: 2)) == Data("#!".utf8)
    }

    private func isClosed(_ path: String, _ folders: [String]) -> Bool {
        let roots = FolderRule.closedRoots + [home]
        let isOpen = folders.contains { FolderRule.isInside(path, $0) }
        return FolderRule.isSecret(path, home: home)
            || (!isOpen && roots.contains { FolderRule.isInside(path, $0) })
    }

    // The folder to open for a tool: the one above its bin folder, since a tool needs its library
    // too, or else its own. A tool right in the home is named itself.
    private func folder(ofTool path: String) -> String {
        func isFine(_ folder: String) -> Bool { FolderRule.refusal(folder, home: home) == nil }
        let own = (path as NSString).deletingLastPathComponent
        let above = (own as NSString).deletingLastPathComponent
        if (own as NSString).lastPathComponent == "bin", isFine(above) { return above }
        return isFine(own) ? own : path
    }

    // The folder and its real path when it exists and the rule allows both, so a link to ~/.ssh
    // opens nothing. The sandbox checks each link on the way as well as the place it leads to, so
    // a folder that's reached through a link needs the two.
    private func opened(_ path: String) -> [String] {
        guard let real = RealPath.of(path), FolderRule.refusal(path, home: home) == nil,
            FolderRule.refusal(real, home: home) == nil
        else { return [] }
        return [path, real]
    }
}
