// The review window as the shell holds it (docs/behaviour/review-window.md): what it asks the
// services for, and which window the menu bar acts on.
import AppKit
import BifrostFoundation
import BifrostReviews
import BifrostSessions
import BifrostSettings
import BifrostWindows
import Foundation

extension Shell {
    func makeReviewWindow(
        links: ReviewPageLinks, clock: any Clock<Duration>, show: WindowShow.Show
    ) -> ReviewWindow {
        let page = ReviewPage(links: links, clock: clock, now: { Date() })
        let made = ReviewWindow(page: page, show: show, remembers: !isTestHome)
        made.onKey = { [weak self] in self?.reviewFront($0) }
        made.onClose = { [weak self] in
            self?.reviewWindow = nil
            self?.reviewFront(false)
        }
        reviewWindow = made
        return made
    }

    static func reviewPageLinks(
        _ services: AppServices, clipboard: any Clipboard,
        openOnGitHub: @escaping @MainActor (PRKey) async throws -> Void,
        openSettings: @escaping @MainActor () -> Void
    ) -> ReviewPageLinks {
        let links = ReviewPageLinks()
        links.list = { [weak services] in
            let snapshot = ReviewsParts.snapshot(
                settings: services?.settings?.settings, parts: services?.reviews,
                claudeMissing: services?.sessions.status == .claudeNotFound)
            let watcher = services?.reviews?.watcher
            return ReviewList(
                phase: snapshot.phase, queue: watcher?.queue ?? PRQueue(),
                problem: snapshot.problem, lastPoll: snapshot.lastPoll,
                isRefreshing: snapshot.refreshing, account: watcher?.answer?.viewer)
        }
        links.run = { [weak services] in services?.reviews?.run($0) }
        links.opened = { [weak services] in services?.reviews?.watcher?.noteOpened($0) }
        links.openOnGitHub = { pr in
            Task {
                do { try await openOnGitHub(pr) } catch { NSSound.beep() }
            }
        }
        links.openSettings = openSettings
        links.copy = { clipboard.write($0) }
        #if DEBUG
        SampleReview.fill(links)
        #endif
        return links
    }

    // The menu bar is built again only when this changes.
    func reviewFront(_ isFront: Bool) {
        guard isFront != isReviewFront else { return }
        isReviewFront = isFront
        onReviewFront(isFront)
    }

    // MARK: - The window in front

    // The window that has the keys, or the one its sheet or its panel belongs to.
    private var frontWindow: NSWindow? {
        var window = keyWindow()
        while let above = window?.sheetParent ?? window?.parent { window = above }
        return window
    }

    // The review window, or a sheet of it, has the keys. With the app in the background no window
    // has them, though the menu bar keeps its Review menu.
    var hasReviewFocus: Bool {
        guard let reviewWindow else { return false }
        return frontWindow === reviewWindow.window
    }

    // The window the menu bar acts on.
    public var front: FrontWindow {
        guard let front = frontWindow, front !== window.window else { return .main }
        if let reviewWindow, front === reviewWindow.window {
            return .review(reviewWindow.menuState)
        }
        return .other(closable: front.styleMask.contains(.closable))
    }

    // Runs the action in the window in front. False when that's the main window, or when the action
    // is the app's.
    public func runInFront(_ action: MenuItemModel.Action) -> Bool {
        switch front {
        case .main: return false
        case .review: return reviewWindow?.run(action) ?? false
        case .other(let closable):
            switch action {
            case .closePanel:
                if closable { frontWindow?.performClose(nil) }
                return true
            case .mode, .toggleFullScreen, .zoom, .minimize, .zoomWindow: return true
            default: return false
            }
        }
    }
}
