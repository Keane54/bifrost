// The rows of Updates in Settings (docs/behaviour/updates.md, "Updates in Settings"): the setting
// of the automatic checks, the version of the app, the time of the last check, Check now and
// Release notes. The updater of the app, Sparkle, shows an update and its progress with its own
// window, so the section has no state line and no Update button. Check now is off unless the
// updater runs (it is off in Bifrost Dev), and the row then says why.
import BifrostLook
import Foundation
import SwiftUI

// The values and the actions of the updater that the section needs. The shell gives them
// (SettingsLinks.updates). The default does nothing, so a test that gives no link starts no
// check.
package struct UpdatesLinks {
    // The version of the app (CFBundleShortVersionString), or nil.
    package var version: String?
    package var state: UpdaterState
    // Start a check for updates. Sparkle shows the result.
    package var check: @MainActor () -> Void
    // Open the release notes dialog.
    package var openReleaseNotes: @MainActor () -> Void
    // The time of now, for the text of the last check.
    package var now: @MainActor () -> Date

    @MainActor
    package init(
        version: String? = nil, state: UpdaterState = UpdaterState(),
        check: @escaping @MainActor () -> Void = {},
        openReleaseNotes: @escaping @MainActor () -> Void = {},
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.version = version
        self.state = state
        self.check = check
        self.openReleaseNotes = openReleaseNotes
        self.now = now
    }
}

@MainActor
package struct UpdatesSection {
    let model: SettingsModel

    package init(model: SettingsModel) {
        self.model = model
    }

    private var links: UpdatesLinks { model.links.updates }

    // MARK: - What the section shows

    package var versionText: String { UpdatesRows.versionText(links.version) }

    package var lastCheckText: String {
        UpdatesRows.lastCheckText(links.state.lastCheck, now: links.now())
    }

    // True when the button Check now works: the updater runs and no check runs now.
    package var canCheck: Bool { links.state.phase == .idle }

    // The text under Check for updates: the reason of an updater that does not run, the line of a
    // check that runs, else nil.
    package var checkNowReason: String? {
        switch links.state.phase {
        case .off: UpdatesRows.offReason
        case .checking: UpdatesRows.checkingLine
        case .idle: nil
        }
    }

    // MARK: - The actions

    package func checkNow() {
        guard canCheck else { return }
        links.check()
    }

    package func openReleaseNotes() {
        links.openReleaseNotes()
    }

    // MARK: - The view

    @ViewBuilder
    func rowView(_ row: UpdatesRow) -> some View {
        let style = PanelStyle(model)
        let label = row.rawValue
        switch row {
        case .auto:
            CheckRow(
                model: model, row: id(row), label: label,
                isOn: model.store.settings.autoUpdate, set: { $0.autoUpdate = $1 })
        case .version:
            SettingRow(model: model, row: id(row), label: label) {
                Text(versionText).foregroundStyle(SettingsLook.second).textSelection(.enabled)
            }
        case .lastCheck:
            SettingRow(model: model, row: id(row), label: label) {
                Text(lastCheckText).foregroundStyle(SettingsLook.second).textSelection(.enabled)
            }
        case .checkNow:
            SettingRow(model: model, row: id(row), label: label, hint: checkNowReason) {
                Button(UpdatesRows.checkNowButton) { checkNow() }
                    .buttonStyle(SettingsLook.button(style))
                    .disabled(!canCheck)
                    .accessibilityLabel(label)
            }
        case .releaseNotes:
            SettingRow(model: model, row: id(row), label: label) {
                Button(UpdatesRows.releaseNotesButton) { openReleaseNotes() }
                    .buttonStyle(SettingsLook.button(style))
                    .accessibilityLabel(label)
            }
        }
    }

    private func id(_ row: UpdatesRow) -> SettingsRowID {
        SettingsRowID(.updates, row.rawValue)
    }
}
