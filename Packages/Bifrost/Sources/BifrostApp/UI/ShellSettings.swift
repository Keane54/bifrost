// The ways into Settings (docs/behaviour/settings.md, "Links and Back"): the menu, the Help menu
// and the links of the other parts, each with the way back to where it was. The window is made here
// too, once the settings store is open.
import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostReviews
import BifrostSettings
import BifrostWindows
import Foundation

// An open of Settings that came before the settings store was open.
struct WaitingSettings {
    var target: SettingsTarget?
    var origin: SettingsOrigin?
}

extension Shell {
    // MARK: - The window

    // A test home remembers no page and no place.
    func makeSettingsNavigator() -> SettingsNavigator {
        let defaults: UserDefaults? = isTestHome ? nil : .standard
        return SettingsNavigator(page: RememberedPage.read(defaults)) {
            RememberedPage.write($0, defaults)
        }
    }

    func makeSettingsWindow(_ model: SettingsModel) {
        let show = WindowShow.show(testHome: isTestHome, headless: headless)
        let (host, layer) = (settingsDialogs, settingsDialogs.view)
        settingsWindow = SettingsWindow(
            model: model,
            dialogs: SettingsDialogs(
                layer: layer, isOpen: { host.isOpen }, focus: { layer.focus($0, from: $1) }),
            remembers: !isTestHome
        ) {
            ShellWindow.presentWindow($0, show)
        }
        guard let waiting = waitingSettings else { return }
        waitingSettings = nil
        openSettings(waiting.target, from: waiting.origin)
    }

    // Settings isn't a panel, so its open never reaches the layout, and the side bar, the key and
    // the menus don't have to know that. Any other open has to be seen, so the main window comes up
    // when Settings is in front of it.
    func takesOpen(_ action: WindowAction) -> Bool {
        guard case .open(let panel) = action else { return false }
        guard panel == .settings else {
            leaveSettings()
            return false
        }
        openSettings(nil, from: nil)
        return true
    }

    // A panel or a dialog of the main window that Settings asks for would come up behind it.
    func leaveSettings() {
        guard let settingsWindow, frontWindow === settingsWindow.window else { return }
        showForAlert()
    }

    // Where a sheet of Settings goes: its own window while that's in front, else the main one.
    var settingsSheetWindow: NSWindow {
        guard let settingsWindow, frontWindow === settingsWindow.window else {
            return window.window
        }
        return settingsWindow.window
    }

    // MARK: - The ways in

    // Settings… in the app menu. The build that only reviews has none.
    public func openSettings() {
        openSettings(nil, from: nil)
    }

    // At a page or a row, with where Back leads.
    func openSettings(_ target: SettingsTarget?, from origin: SettingsOrigin?) {
        guard !services.readsOnly else { return }
        guard let model = settingsModel else {
            waitingSettings = WaitingSettings(target: target, origin: origin)
            return
        }
        if let target { model.open(target, from: origin) } else { model.open() }
    }

    func openSettingsFromDailyUpdate() {
        openSettings(
            SettingsTarget(SettingsPage.dailyUpdate),
            from: SettingsOrigin(title: "Daily update") { [weak self] in
                self?.showForAlert()
                self?.layout.apply(.open(.dailyUpdate))
            })
    }

    // From the review window. Back brings it to the front again, with the pull request it had.
    func openSettingsFromReview(at target: SettingsTarget? = nil) {
        openSettings(
            target ?? reviewsTarget,
            from: SettingsOrigin(title: ReviewWindowText.name) { [weak self] in
                self?.openReviewWindow()
            })
    }

    func openSettingsFromReviews() {
        openSettings(
            reviewsTarget,
            from: SettingsOrigin(title: "Reviews") { [weak self] in
                self?.showForAlert()
                self?.layout.apply(.open(.reviews))
            })
    }

    // From an entry of the Event log, to the row that it names. With no name it's Live details, as
    // that's where the events of a session come from.
    func openSettingsFromEventLog(at name: String = SettingsRow.live.name) {
        openSettings(
            SettingsRow.all.first { $0.name == name }.map { SettingsTarget($0) },
            from: SettingsOrigin(title: "Event log") { [weak self] in
                self?.showForAlert()
                self?.layout.apply(.open(.eventLog))
            })
    }

    // Off, Reviews needs Watch GitHub. On, its Open Settings is about handling comments.
    private var reviewsTarget: SettingsTarget {
        let watches = services.settings?.settings.reviewsWatch == true
        return SettingsTarget(.reviews(watches ? .autoFix : .watch))
    }

    // An item of the Help menu.
    public func openHelp(_ item: HelpItem) {
        guard !services.readsOnly else { return }
        if item == .shortcuts {
            openSettings(SettingsTarget(SettingsPage.keyboard), from: nil)
            return
        }
        showForAlert()
        switch item {
        case .shortcuts: break
        case .eventLog: layout.apply(.open(.eventLog))
        case .performance: layout.apply(.open(.performance))
        case .releaseNotes: openReleaseNotes()
        case .introduction: settingsModel?.showIntroduction()
        }
    }
}
