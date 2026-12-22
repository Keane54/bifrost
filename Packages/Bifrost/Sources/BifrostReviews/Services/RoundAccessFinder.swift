// Finds what a round may read next to its own folders (RoundAccess), from the disk and from the
// environment that the sessions get. It only looks at names and links, and it runs nothing, since
// running a tool in the folder of a PR can run the PR's code.
import BifrostFoundation
import Foundation

package struct RoundAccessFinder: Sendable {
    // The real path of the home.
    package var home: String
    package var environment: [String: String]

    package init(home: String, environment: [String: String]) {
        self.home = home
        self.environment = environment
    }

    package func find() -> RoundAccess {
        RoundAccess(
            folders: folders(), secretVariables: SecretVariables.of(environment).keys.sorted())
    }

    private func folders() -> [String] {
        let wanted = ToolFolder.all.flatMap { $0.paths(home: home, environment: environment) }
        return Set((wanted + miseSettings()).flatMap(opened)).sorted()
    }

    // mise's shims read its settings to pick a version, and without them they quietly start
    // another npm from the PATH. The settings can also set variables, and those often hold tokens,
    // so a folder with any of that stays closed.
    private func miseSettings() -> [String] {
        ToolFolder.miseSettings.paths(home: home, environment: environment).filter { folder in
            let files = [folder, folder + "/conf.d"].flatMap { place in
                let names = (try? FileManager.default.contentsOfDirectory(atPath: place)) ?? []
                return names.filter { $0.hasSuffix(".toml") }.map { place + "/" + $0 }
            }
            return files.allSatisfy { file in
                guard let data = FileManager.default.contents(atPath: file) else { return false }
                return !MiseSettings.holdVariables(String(decoding: data, as: UTF8.self))
            }
        }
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
