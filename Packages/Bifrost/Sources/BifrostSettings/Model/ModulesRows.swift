// The texts of Settings > Modules, as the user approved them with the mockups on 2026-11-30,
// 2026-12-01 and 2026-12-07, and the short form of a module's folder that its row shows.
import BifrostSessions

package enum ModulesRows {
    package static let developerModeHint =
        "Load a module from a folder on this Mac while you build it. Turning this off stops those "
        + "modules and unloads them."
    package static let loadButton = "Load from folder…"
    package static let emptyList = "No modules loaded from a folder yet."
    package static let openButton = "Open"
    package static let reloadButton = "Reload"
    package static let removeButton = "Remove"
    package static func removeConfirm(_ name: String) -> ConfirmText {
        ConfirmText(
            title: "Remove \(name)?",
            body: "Deletes the module's permissions, job settings and stored data. This can't be "
                + "undone.",
            confirm: "Remove")
    }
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
    // What a Release app whose bundled host has gone missing says instead, from the 1D plan's
    // texts the user approved on 2026-12-09.
    package static let notBundledHint =
        "This copy of Bifrost is missing its module host, so download Bifrost again to use modules."
    // What a copy says that has a host but not the lock on the modules' files: another copy of
    // Bifrost has it, or it couldn't be taken, with the reason at the end.
    package static let otherCopyHint =
        "Modules are in use by another copy of Bifrost. Quit that copy, then reopen this one."
    package static func notLockedHint(_ reason: String) -> String {
        "Modules are off, because Bifrost couldn't check whether another copy is running them. "
            + "Quit any other copy, then open this one again. \(reason)"
    }

    // The installed modules, which show with the module host whether Developer mode is on or
    // off. The folder picker of Install from folder… is the system's own panel, so only its
    // message and its button are Bifrost's.
    package static let installedHint =
        "Each module runs in its own sandbox and only gets what you allow."
    package static let installFromGitHubButton = "Install from GitHub…"
    package static let installFromFolderButton = "Install from folder…"
    package static let checkForUpdatesButton = "Check for updates"
    package static let installedEmpty = "No modules installed yet."
    package static let reviewButton = "Review…"
    package static let checking = "Checking for updates…"
    package static let upToDate = "Up to date."
    package static let installPickerMessage =
        "Choose the folder that holds bifrost-module.json and module.js. Bifrost installs its own "
        + "copy of both."
    package static let installPickerButton = "Install"

    // Beside a permission the module says it works without.
    package static let optional = "Optional"
    // Under a permission while Bifrost can't save what the user took away: the switch itself, or
    // one of its channels or a lower daily cap, whose row can still be on. The restart line is for
    // when nothing at all could be written, so what's on disk may still allow it, and trying is
    // false in it when there's no save to try again.
    package static func unsaved(on: Bool, afterRestart: Bool, trying: Bool = true) -> String {
        let still = trying ? " Bifrost is still trying." : ""
        return switch (on, afterRestart) {
        case (false, false): "Off. Bifrost couldn't save this yet and is trying again."
        case (false, true):
            "Off for now, but Bifrost couldn't save it, so it may be on again after a restart."
                + still
        case (true, false): "Bifrost couldn't save this change yet and is trying again."
        case (true, true):
            "Bifrost couldn't save this change, so it may be undone after a restart." + still
        }
    }
    // The same when nothing can be saved for as long as Bifrost runs, on or off.
    package static let unsavedUntilQuit =
        "Bifrost can't save this change. It applies until Bifrost quits, and then the module asks "
        + "again."

    // An entry a later Bifrost wrote that this one can't read, on a row that only has Remove.
    package static let held =
        "This version of Bifrost can't use this module. It's been kept as it was."

    // A dev module's switch for its sample data, and the hint under it.
    package static let sampleDataLabel = "Use sample data"
    package static let sampleDataHint =
        "Answers this module's calls from sample-data.json in its folder, so it never reaches "
        + "your real data."

    // An installed module's version and where it came from, under its name.
    package static func detail(version: String, source: String) -> String {
        "\(version) · \(source)"
    }

    package static func updateButton(_ version: String) -> String {
        "Update to \(version)…"
    }

    package static func goBackButton(_ version: String) -> String {
        "Go back to \(version)"
    }

    // The row's line once the user said Not now to a version that asks for permissions they
    // haven't allowed: the version on offer, how many it asks for, and the one that stays.
    package static func needsAllow(version: String, count: Int, current: String) -> String {
        let more = count == 1 ? "1 more permission" : "\(count) more permissions"
        return "\(version) asks for \(more). \(current) will remain active until you approve."
    }

    // Under slack-read: the channels the user chose for the module, and the button that opens
    // Heimdall's channel picker. The texts the user approved with the plan on 2026-12-09.
    package static let noChannels = "No channels chosen yet."
    package static let chooseChannels = "Choose channels…"
    // The same line while the module has channels it can't read now: Slack isn't connected, or it's
    // connected to a workspace the user hasn't chosen any in.
    package static let channelsWaiting = "Reconnect the workspace to use the chosen channels."
    package static let channelsElsewhere =
        "No channels chosen in this workspace. Those from another workspace are kept."

    package static func channels(_ names: [String]) -> String {
        names.isEmpty ? noChannels : "Channels: " + names.map { "#\($0)" }.joined(separator: ", ")
    }

    // The daily caps the field takes, the same range a manifest can suggest.
    package static let dailyCaps = 1...500

    // How many module jobs the module has run today out of its cap, on the Module jobs heading.
    package static func jobsToday(used: Int, cap: Int) -> String {
        "\(used) of \(cap) today"
    }

    // The daily cap on every module's jobs together, whose label is ModulesRow.jobsInAll, with
    // how many they've started today under it, from the plan's texts the user approved on
    // 2026-12-16. Its field takes the same range as Heimdall.
    package static let dailyCapsInAll = 1...1000

    // A count past the cap shows as the cap, as it can only come from a heimdall.json Heimdall
    // couldn't read, which it counts as full, or from a cap lowered after the jobs ran.
    package static func jobsInAll(used: Int, cap: Int) -> String {
        "\(min(used, cap)) of \(cap) used today"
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
