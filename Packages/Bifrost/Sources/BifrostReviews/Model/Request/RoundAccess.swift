// What one round may read next to its own folders. Bifrost makes it from the disk and the
// environment of the sessions right before the turn (RoundAccessFinder), and never from anything
// in the repository, a comment or a result.

package struct RoundAccess: Sendable, Equatable {
    // The paths that the round's commands can read, sorted: the folders of the build tools that
    // exist, each with its real path when it's reached through a link.
    package var folders: [String]

    // The names of the variables that the round's commands don't get, sorted (SecretVariables).
    package var secretVariables: [String]

    package init(folders: [String] = [], secretVariables: [String] = []) {
        self.folders = folders
        self.secretVariables = secretVariables
    }
}
