import BifrostFoundation
import BifrostSessions

// The texts and the rules of Live details in Settings, of the warning dot of the side bar and of
// the Setup dialog (docs/behaviour/live.md, "Live details in Settings"). The rules are pure, so
// the tests can check each one.

extension LiveStatus {
    // True when Bifrost read the version of Claude Code and it's too old for the mod of the app.
    package var isClaudeTooOld: Bool { !versionOk && claudeVersion != nil }
}

// The state of Live details for the user. A status that Bifrost has not read yet is loading.
package enum LiveNotice: Sendable, Equatable {
    case loading, notInstalled, off
    // The plugin is on, Bifrost listens, and the mod folder has the files of the app, or the ones
    // of an earlier Bifrost that the start left there for an older Claude Code.
    case on(sessions: Int)
    // Bifrost cannot read the plugin state, or the plugin is on with no listener, with files that
    // this Claude Code is too old for, with other files or with an error of Claude Code. The text
    // tells why.
    case problem(String)

    package static func of(_ status: LiveStatus?) -> LiveNotice {
        guard let status else { return .loading }
        switch status.plugin {
        case .unknown: return .problem(status.error ?? LiveTexts.notChecked)
        case .notInstalled: return .notInstalled
        case .disabled: return .off
        case .enabled:
            if !status.listening { return .problem(status.error ?? LiveTexts.notReceiving) }
            // An older Claude Code refuses the files of the app, so nothing comes from them.
            if status.modCurrent, status.isClaudeTooOld {
                return .problem(LiveTexts.liveVersionNote)
            }
            // The start copies the files only for a version that's new enough, so other files say
            // nothing with an older one or with one that Bifrost couldn't read.
            if !status.modCurrent, status.versionOk { return .problem(LiveTexts.filesDiffer) }
            // The server listens, so the error is one of the plugin list: the plugin didn't load.
            if let error = status.error { return .problem(error) }
            return .on(sessions: status.liveSessions)
        }
    }

    // The state line of the Live details section.
    package var stateLine: String {
        switch self {
        case .loading: "Checking Live details..."
        case .notInstalled: "Not installed."
        case .off: "Off."
        case .on(let sessions):
            sessions == 1
                ? "On. 1 session is sending live details."
                : "On. \(sessions) sessions are sending live details."
        case .problem(let message): message
        }
    }

    package var isProblem: Bool {
        if case .problem = self { return true }
        return false
    }

    // True when Live details is on. The hint of an empty Event log shows while it is false.
    package var isOn: Bool {
        if case .on = self { return true }
        return false
    }
}

// The texts of Live details. The Setup dialog and the Live details section share them.
package enum LiveTexts {
    // In place of "claude was not found." when Try again looked for claude and didn't find it, so
    // the press shows.
    package static let claudeStillNotFound =
        "Bifrost looked again, but claude still wasn't found."
    // The note after a good Install or Turn on of Live details or of the skills.
    package static let reloadNote =
        "Sessions that run now get the change after /reload-plugins or a restart."
    package static let withoutLive =
        "Without Live details, alerts come a little later and there is no model, context or cost. "
        + "Can be turned on later in Settings > Sessions."
    package static let removeConfirm = ConfirmText(
        title: "Remove Live details",
        body: "Bifrost turns off Live details, and removes the plugin and the folder "
            + "~/.bifrost/mod.",
        confirm: "Remove")
    // The note for a Claude Code that is older than the minimum of Live details.
    package static let liveVersionNote =
        "Live details needs Claude Code \(ClaudeVersionCheck.liveMinimum) or later."
    package static let versionCheckFailed = "Bifrost couldn't check the Claude Code version."
    // For a claude that runs but gives no version that Bifrost can read.
    package static let versionNotRead = "Bifrost couldn't read the version of Claude Code."
    // The line above the steps of Install. The Skills section uses it too.
    package static let installLead = "Install makes these changes:"

    static let notChecked = "Bifrost couldn't check Live details."
    static let notReceiving =
        "Live details is on, but Bifrost isn't receiving it. Try Turn off, then Turn on."
    static let filesDiffer =
        "Live details uses files that don't match this Bifrost. "
        + "Restart Bifrost, or remove it and install it again."
    static let stepCopy = "Copy the Live details plugin files to the folder ~/.bifrost/mod."
    static let stepPlugin =
        #"Add that folder as the plugin marketplace "bifrost-local", then install the plugin "#
        + #""bifrost-live" for your user with claude plugin."#
}

// The buttons of the Live details section and of the Skills section. retry reads the status
// again.
package enum LiveActionID: String, Sendable, CaseIterable {
    case install, enable, disable, remove, retry

    // The label of the button. The search of Settings also reads it.
    package var label: String {
        switch self {
        case .install: "Install"
        case .enable: "Turn on"
        case .disable: "Turn off"
        case .remove: "Remove"
        case .retry: "Try again"
        }
    }

    // The action of the control, or nil for retry.
    package var action: LiveAction? {
        switch self {
        case .install: .install
        case .enable: .enable
        case .disable: .disable
        case .remove: .uninstall
        case .retry: nil
        }
    }
}

package enum LiveRules {
    // The status when the status read fails. The notice then shows the reason, with Try again.
    package static func unknownStatus(_ message: String) -> LiveStatus {
        LiveStatus(
            plugin: .unknown, modCurrent: false, listening: false, liveSessions: 0,
            claudeVersion: nil, versionOk: false, error: message)
    }

    // The changes of Install, in the order that Install makes them.
    package static let steps = [LiveTexts.stepCopy, LiveTexts.stepPlugin]

    // The general notice about the version of Claude Code, or nil. A version that Bifrost has not
    // read yet gives nil.
    package static func versionNotice(_ version: ClaudeVersionCheck?) -> String? {
        guard let version, !version.ok else { return nil }
        guard let found = version.version else {
            return version.missing
                ? ActionRefusal.claudeNotFound.message : LiveTexts.versionNotRead
        }
        return "Claude Code \(found) is older than \(version.minimum), which Bifrost needs. "
            + "Update Claude Code."
    }

    // The general notice about the version, also for a failed check. Settings > General shows
    // it at the top, and the Live details section under the Claude Code line.
    package static func claudeVersionNotice(_ version: ClaudeVersionCheck?, failed: Bool)
        -> String?
    {
        failed ? LiveTexts.versionCheckFailed : versionNotice(version)
    }

    // The Claude Code line of the Live details section, or nil. A failed check and a missing
    // claude give nil, because the notice gives the reason.
    package static func claudeVersionLine(_ version: ClaudeVersionCheck?, failed: Bool) -> String? {
        guard let version else { return failed ? nil : "Checking Claude Code..." }
        return version.version.map { "Claude Code \($0)" }
    }

    // The note for a Claude Code that is too old for Live details, or nil. With no version, the
    // version notice already says why there's none, and a state line with the same text is enough.
    package static func liveVersionNote(_ status: LiveStatus?) -> String? {
        let note = LiveTexts.liveVersionNote
        guard let status, status.isClaudeTooOld, LiveNotice.of(status) != .problem(note) else {
            return nil
        }
        return note
    }

    // True when Bifrost has a warning about Live details or Claude Code: the side bar Settings
    // button and the Live details tab then show a dot. A failed version check is a warning too. A
    // version that is too old for Live details counts only while the plugin is installed, because
    // a plugin that is not installed is the choice of the user.
    package static func hasWarning(
        _ status: LiveStatus?, _ version: ClaudeVersionCheck?, versionFailed: Bool
    ) -> Bool {
        if LiveNotice.of(status).isProblem { return true }
        if claudeVersionNotice(version, failed: versionFailed) != nil { return true }
        return setupChosen(status) && liveVersionNote(status) != nil
    }

    // The buttons of the Live details section.
    package static func actions(_ status: LiveStatus?) -> [LiveActionID] {
        guard let status else { return [] }
        switch status.plugin {
        case .unknown: return [.retry]
        case .notInstalled: return [.install]
        case .disabled: return [.enable, .remove]
        case .enabled:
            // Turn on refuses a Claude Code that's too old, so it's no way out of a problem then.
            if LiveNotice.of(status).isOn || status.isClaudeTooOld { return [.disable, .remove] }
            return [.disable, .enable, .remove]
        }
    }

    // The Setup dialog shows before the first choice, when the plugin is not installed or its
    // state is unknown. An unknown state shows the dialog with the problem.
    package static func shouldShowSetup(setupDone: Bool, _ status: LiveStatus?) -> Bool {
        guard !setupDone, let status else { return false }
        return status.plugin == .notInstalled || status.plugin == .unknown
    }

    // An installed plugin, on or off, is already a choice. Then the setup is done with no dialog.
    package static func setupChosen(_ status: LiveStatus?) -> Bool {
        status?.plugin == .enabled || status?.plugin == .disabled
    }
}
