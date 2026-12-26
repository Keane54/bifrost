// The links of the Reviews panel and the trust panel to the Reviews part of the app (ReviewsParts).
import BifrostFoundation
import BifrostLayout
import BifrostReviews
import BifrostReviewsUI
import BifrostSessions
import BifrostSettings
import BifrostWindows
import Foundation

extension Shell {
    // The links of the Reviews panel to the services. The shell sets the links that need the
    // window in wire().
    static func reviewsLinks(_ services: AppServices) -> ReviewsPanelLinks {
        let links = ReviewsPanelLinks()
        links.snapshot = { [weak services] in
            ReviewsParts.snapshot(
                settings: services?.settings?.settings, parts: services?.reviews,
                claudeMissing: services?.sessions.status == .claudeNotFound)
        }
        links.run = { [weak services] in services?.reviews?.run($0) }
        links.refreshTimes = { [weak services] in services?.reviews?.watcher?.refreshTimes() }
        links.session = { [weak services] pr in
            services?.reviews?.session(of: pr, in: services?.sessions.rows ?? [])
        }
        links.approver = { [weak services] in services?.reviews?.approver }
        links.merger = { [weak services] in services?.reviews?.merger }
        links.writes = { [weak services] in services?.reviews?.writes }
        links.isBusy = { [weak services] in services?.reviews?.isBusy($0) ?? true }
        links.changesToDiscard = { [weak services] pr in
            await services?.reviews?.rounds?.changesToDiscard(pr) ?? .notNow
        }
        links.discard = { [weak services] pr, click in
            await services?.reviews?.rounds?.discardChanges(pr, click: click) ?? .notNow
        }
        links.folded = { [weak services] in
            reviewsFolded(services?.uiState?.state.reviewsFolded ?? [])
        }
        links.setFolded = { [weak services] folded in
            services?.uiState?.change { $0.reviewsFolded = Set(folded.map(\.foldName)) }
        }
        return links
    }

    // The links of the trust panel to the services, for the clone of a repository. As above, those
    // to the window come in wire().
    static func trustLinks(_ services: AppServices) -> TrustPanelLinks {
        let links = TrustPanelLinks()
        links.openTrustRun = { [weak services] in await services?.reviews?.setup?.openTrust($0) }
        links.isTrusted = { [weak services] in
            await services?.reviews?.setup?.isTrusted($0) ?? false
        }
        links.trustChanges = { [weak services] in
            services?.reviews?.trustChanges() ?? AsyncStream { $0.finish() }
        }
        links.trusted = { [weak services] in services?.reviews?.setup?.trusted($0) }
        links.trustStepEnded = { [weak services] in services?.reviews?.rounds?.trustStepEnded($0) }
        return links
    }

    // The folded groups of the Reviewed tab from their names in ui-state.json. A name this copy
    // doesn't know, from a newer one say, reads as nothing, and the next fold writes only the
    // names it knows.
    static func reviewsFolded(_ names: Set<String>) -> Set<ReviewVerdict> {
        Set(names.compactMap(ReviewVerdict.init(foldName:)))
    }
}
