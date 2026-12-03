// The texts of Settings > Modules, as the user approved them with the mockups on 2026-11-30 and
// 2026-12-01, and the short form of a module's folder that its row shows.

package enum ModulesRows {
    package static let developerModeHint =
        "Load a module from a folder on this Mac while you build it. Turning this off stops those "
        + "modules and unloads them."
    package static let loadButton = "Load from folder…"
    package static let emptyList = "No modules loaded from a folder yet."
    package static let openButton = "Open"
    package static let reloadButton = "Reload"
    package static let removeButton = "Remove"
    // The folder picker that Load from folder… opens. It's the system's own panel, so only its
    // message and its button are Bifrost's.
    package static let pickerMessage =
        "Choose the folder that holds bifrost-module.json and module.js."
    package static let pickerButton = "Load"

    // The parts of an open module row, and the hint for a Bifrost Dev build made without the
    // module host.
    package static let permissionsHeading = "Permissions"
    package static let jobsHeading = "Module jobs"
    package static let modelLabel = "Model"
    package static let dailyCapLabel = "Daily cap"
    package static let noHostHint =
        "This build has no module host. Run scripts/build-module-host.sh, then open Bifrost Dev "
        + "again."

    // The daily caps the field takes, the same range a manifest can suggest.
    package static let dailyCaps = 1...500

    // How many module jobs the module has run today out of its cap, on the Module jobs heading.
    package static func jobsToday(used: Int, cap: Int) -> String {
        "\(used) of \(cap) today"
    }

    // The folder with the home folder shown as "~", so a long path still fits on the row. A
    // folder outside the home, or one that only starts with the same letters, stays as it is.
    package static func shortFolder(_ path: String, home: String) -> String {
        let home = home.count > 1 && home.hasSuffix("/") ? String(home.dropLast()) : home
        guard home.count > 1, home.hasPrefix("/") else { return path }
        if path == home { return "~" }
        guard path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }
}
