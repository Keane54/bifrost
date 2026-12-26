import Observation

// Why each module's files couldn't be used, by id: the last time a start, a Load's or a Reload's
// read tried, or folderGone when DevModules.checkFolders found the folder has gone. The hub's
// starts write it for either kind of module, and DevModules for its own.
@MainActor
@Observable
final class ModuleProblems {
    private var refusals: [String: LoadRefusal] = [:]
    // How many times each module's problem has been written, so a folder check that a newer
    // answer overtook while it looked leaves that answer alone.
    @ObservationIgnored private var writes: [String: Int] = [:]

    subscript(id: String) -> LoadRefusal? { refusals[id] }

    func set(_ id: String, _ refusal: LoadRefusal?) {
        refusals[id] = refusal
        writes[id, default: 0] += 1
    }

    func writes(of id: String) -> Int { writes[id, default: 0] }
}
