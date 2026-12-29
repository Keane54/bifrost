// The review window as the shell holds it (docs/behaviour/review-window.md): what it asks the
// services for, and which window the menu bar acts on.
import AppKit
import BifrostFoundation
import BifrostReviews
import BifrostReviewsUI
import BifrostSessions
import BifrostSettings
import BifrostWindows
import Foundation

extension Shell {
    func makeReviewWindow(
        links: ReviewPageLinks, clock: any Clock<Duration>, show: WindowShow.Show
    ) -> ReviewWindow {
        if !isTestHome { Self.keepChoices(links) }
        let page = ReviewPage(links: links, clock: clock, now: { Date() })
        let made = ReviewWindow(page: page, show: show, remembers: !isTestHome)
        made.onKey = { [weak self] in self?.reviewFront($0) }
        made.onClose = { [weak self] in
            self?.reviewSight?.cancel()
            self?.reviewWindow = nil
            self?.reviewFront(false)
        }
        reviewWindow = made
        let window: NSWindow = made.window
        let covers = NotificationCenter.default.notifications(
            named: NSWindow.didChangeOcclusionStateNotification, object: window)
        reviewSight = Task { [weak self] in
            for await _ in covers { self?.tellVisible() }
        }
        return made
    }

    // How you like to read code is this Mac's, as the window's place is.
    private static func keepChoices(_ links: ReviewPageLinks) {
        let name = "review-window-choices"
        links.choices = {
            UserDefaults.standard.data(forKey: name).flatMap {
                try? JSONDecoder().decode(ReviewChoices.self, from: $0)
            } ?? ReviewChoices()
        }
        links.keep = {
            UserDefaults.standard.set(try? JSONEncoder().encode($0), forKey: name)
        }
    }

    // Where Explain doesn't ask is this Mac's as well. The card and Settings share the store.
    func makeExplainStore() -> ExplainStore {
        if isTestHome { return ExplainStore() }
        let name = "explain-choices"
        let saved = UserDefaults.standard.data(forKey: name).flatMap {
            try? JSONDecoder().decode(ExplainChoices.self, from: $0)
        }
        return ExplainStore(saved ?? ExplainChoices()) {
            UserDefaults.standard.set(try? JSONEncoder().encode($0), forKey: name)
        }
    }

    // Each copy of Bifrost has a folder of its own, as two would empty each other's.
    static func makeExplainModel(
        _ services: AppServices, store: ExplainStore, folder: URL,
        isOn: Bool = ExplainModel.isOn
    ) -> ExplainModel {
        let log = services.eventLog.writer
        return ExplainModel(
            store: store, isOn: isOn,
            run: { [weak services] in
                services?.claudeRunner.map { ExplainRun(claude: $0, folder: folder, log: log) }
            },
            model: { [weak services] in
                services?.settings?.settings.reviewsReviewModel ?? .standard
            })
    }

    static func reviewPageLinks(
        _ services: AppServices, clipboard: any Clipboard,
        openOnGitHub: @escaping @MainActor (PRKey) async throws -> Void,
        openSettings: @escaping @MainActor () -> Void, explain: ExplainModel?
    ) -> ReviewPageLinks {
        let links = ReviewPageLinks()
        links.readsOnly = services.readsOnly
        links.list = { [weak services] in
            let snapshot = ReviewsParts.snapshot(
                settings: services?.settings?.settings, parts: services?.reviews,
                claudeMissing: services?.sessions.status == .claudeNotFound)
            let watcher = services?.reviews?.watcher
            var queue = watcher?.queue ?? PRQueue()
            // Nothing else is of any use in the trial build.
            if let trial = services?.trial {
                queue = PRQueue(queue.rows.filter { $0.id == trial }, isPart: queue.isPart)
            }
            return ReviewList(
                phase: snapshot.phase, queue: queue,
                problem: snapshot.problem, lastPoll: snapshot.lastPoll,
                isRefreshing: snapshot.refreshing, account: watcher?.answer?.viewer,
                snooze: TimeInterval((services?.settings?.settings.reviewsPauseMinutes ?? 60) * 60))
        }
        links.run = { [weak services] in services?.reviews?.run($0) }
        links.lastOpened = { [weak services] in services?.reviews?.watcher?.lastOpened }
        links.opened = { [weak services] in services?.reviews?.watcher?.noteOpened($0, at: $1) }
        links.openOnGitHub = { pr in
            Task {
                do { try await openOnGitHub(pr) } catch { NSSound.beep() }
            }
        }
        links.openSettings = openSettings
        // Never where no agent could start.
        links.offersCIFix = { [weak services] pr in
            guard let services, !services.readsOnly, services.trial == nil,
                services.sessions.status != .claudeNotFound,
                let settings = services.settings?.settings
            else { return false }
            return CITip.isOffered(pr.repo, ReviewsConfig(settings))
        }
        links.explain = explain
        links.copy = { clipboard.write($0) }
        connect(links, to: services)
        return links
    }

    // The pull request you have open: what GitHub says about it, its comparison from Bifrost's own
    // clone, and what's saved of your review.
    private static func connect(_ links: ReviewPageLinks, to services: AppServices) {
        let reader: @MainActor () throws -> OpenPRReader = { [weak services] in
            guard let reader = services?.reviews?.reader else {
                throw RepoError.git("Bifrost isn\u{2019}t watching GitHub now.")
            }
            return reader
        }
        let files: @MainActor () -> ReviewFiles? = { [weak services] in
            services?.reviews?.store?.files
        }
        links.head = { [weak services] pr in
            let head = try await reader().head(pr)
            // The rules of a repository follow it to another name.
            if let id = head.repository {
                services?.reviews?.store?.change { $0.rules.seen(pr.repo, as: id) }
            }
            return head
        }
        links.rules = { [weak services] in services?.reviews?.store?.state.rules[$0] ?? [] }
        links.changeRules = { [weak services] change in
            services?.reviews?.store?.change { change(&$0.rules) }
        }
        links.talk = { try await reader().talk($0) }
        links.commitChecks = { try await reader().commitChecks($0) }
        links.checkLog = { try await reader().log($0, job: $1) }
        // With nothing to ask, the copying says why.
        links.hasCopy = { await (try? reader())?.hasCopy($0) ?? false }
        links.copyRepository = { try await reader().copy($0) }
        links.copyProgress = { [weak services] in
            services?.reviews?.repos?.clones.progress[$0.repo]
        }
        links.cancelCopy = { [weak services] in
            services?.reviews?.repos?.clones.cancelClone($0.repo)
        }
        links.canCopyAhead = { [weak services] in
            services?.reviews?.repos?.clones.canCloneAhead($0.repo) ?? false
        }
        links.copyAhead = { [weak services] in
            try await services?.reviews?.repos?.clones.cloneAhead($0.repo)
        }
        links.now = { try await reader().now($0, $1) }
        links.compare = { try await reader().compare($0, $1) }
        links.compareCommit = { try await reader().reader($0).compare(from: $1.parent, to: $1.id) }
        links.commitSize = { try await reader().reader($0).size(of: $1) }
        links.diff = { try await reader().reader($0).diff($1, in: $2) }
        links.diffSince = { try await reader().reader($0).diff($1, since: $2) }
        links.find = { try await reader().reader($0).find($1, in: $2) }
        links.move = { try await reader().reader($0).move($1, of: $0, to: $2) }
        links.hasReview = { (files()?[$0].reviewed ?? LastReview.none) != LastReview.none }
        links.saved = { [weak services] in
            services?.reviews?.store?.review($0) ?? SavedReview()
        }
        links.type = { [weak services] in services?.reviews?.store?.type($0, $1) }
        links.draftTrouble = { pr in
            guard let files = files() else { return .off }
            if let shut = files.shut(pr) { return .shut(shut) }
            if files.unsaved.contains(pr) { return .unsaved }
            if files[pr].draft.hasUnread { return .newer }
            return files.unreadable(pr).map(DraftTrouble.movedAside)
        }
        // The trial build is one that only reads too. It writes to its PR, but it pushes nothing.
        let pushes = !services.readsOnly
        links.sendsFixes = pushes
        links.askedAlready = { [weak services] pr, head in
            services?.reviews?.rounds?.askedAlready(for: head, on: pr) ?? []
        }
        if pushes { links.rerunner = { [weak services] in services?.reviews?.rerunner } }
        links.fixer = { [weak services] in
            guard let services, pushes, services.sessions.status != .claudeNotFound,
                let rounds = services.reviews?.rounds
            else { return nil }
            return CheckFixer(
                off: { [weak rounds] in rounds?.ciAskOff($0, $1) },
                start: { [weak rounds] in
                    guard let rounds else { return .busy }
                    return await rounds.askForCIFix($0, head: $1)
                })
        }
        links.proposals = { [weak services] in services?.reviews?.proposalsFlow(for: $0) }
        links.fix = { [weak services] pr, change, head in
            guard let rounds = services?.reviews?.rounds else { throw CancellationError() }
            return try await reader().fix(change, on: head, of: pr, by: rounds)
        }
        links.rewordFix = { [weak services] in
            guard let rounds = services?.reviews?.rounds else {
                return ProposalTexts.notNow(.notReady)
            }
            return await rounds.rewordFix($1, to: $2, on: $0)
        }
        links.merge = { [weak services] pr in
            services?.reviews?.watcher?.mine.first { $0.id == pr }?.merge
        }
        links.isBusy = { [weak services] in services?.reviews?.isBusy($0) ?? true }
        links.mergeShown = { try await reader().merge($1, of: $0) }
        // While nothing's pushed from here, only My PRs asks this.
        links.asksAboutPushes = { [weak services] in
            pushes && services?.reviews?.asksAboutPushes ?? false
        }
        // Merging is as large a step as a push, so the trial build does neither.
        if pushes { links.merger = { [weak services] in services?.reviews?.merger } }
        links.mergeOffer = { [weak services] pr in
            guard let row = services?.reviews?.watcher?.mine.first(where: { $0.id == pr }),
                case .mine(_, .readyToMerge(let offer)) = row.state
            else { return nil }
            return (offer, row.checksNote)
        }
        links.agent = { [weak services] pr in services.flatMap { agentFacts(pr, $0) } }
        // A build that only reads couldn't send it either, and the trial build can.
        let isTrial = services.trial != nil
        if isTrial || !services.readsOnly {
            links.updater = { [weak services] in services?.reviews?.updater }
            links.ownChanges = { [weak services] in services?.reviews?.ownChanges }
        }
        // Bifrost Inside has the sheet too, and nothing goes from it.
        links.submission = { [weak services] pr, facts, look in
            guard let submitter = services?.reviews?.submitter, let files = files() else {
                return nil
            }
            let model = SubmitModel(
                pr: pr, facts: facts, look: look, submitter: submitter, files: files)
            model.onlyComments = isTrial
            return model
        }
    }

    // What the agent is up to on the pull request. nil: there's no agent on this Mac.
    private static func agentFacts(_ pr: PRKey, _ services: AppServices) -> AgentFacts? {
        guard services.sessions.status != .claudeNotFound else { return nil }
        guard let reviews = services.reviews, let watcher = reviews.watcher,
            let state = reviews.store?.state
        else { return AgentFacts() }
        // Yours come first, as in the queue.
        let rows = [watcher.mine, watcher.toReview, watcher.reviewed, watcher.closed].joined()
        let row = rows.first { $0.id == pr }
        let isReview = row?.tab != .mine
        let round = state.prs[pr]?.round
        var facts = AgentFacts(
            row: row,
            session: reviews.session(of: pr, in: services.sessions.rows).map {
                $0.state == .needsYou || round?.askedAt != nil ? .needsYou : .open
            }, since: round?.startedAt)
        facts.isUpdating = round?.updates != nil
        facts.update = reviews.rounds?.findingsUpdate(of: pr)
        facts.others = state.prs.count { key, one in
            key != pr
                && one.round.map { ($0.kind == .review) == isReview && $0.askedAt == nil } ?? false
        }
        facts.isHeldUp = reviews.rounds?.queue.heldUp.contains(pr) ?? false
        facts.pushesMerges = state.allowsMergePush(
            services.settings?.settings.reviewsPushMerges ?? false)
        return facts
    }

    // The menu bar asks when it's built, which is whenever the review window comes to the front.
    public var offersExplain: Bool { explainModel.isOffered }

    // The menu bar is built again only when this changes.
    func reviewFront(_ isFront: Bool) {
        guard isFront != isReviewFront else { return }
        isReviewFront = isFront
        onReviewFront(isFront)
    }

    // MARK: - The window in front

    // The window that has the keys, or the one its sheet or its panel belongs to.
    var frontWindow: NSWindow? {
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

    // Nobody can see or reach the panels of the main window, so Close Panel leaves them alone.
    public var panelsHidden: Bool {
        window.window.isMiniaturized || window.window.dialogIsOpen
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
            // The panels of macOS, such as About, can't be minimised.
            case .minimize:
                if let front = frontWindow, front.styleMask.contains(.miniaturizable) {
                    front.performMiniaturize(nil)
                }
                return true
            case .zoomWindow:
                if let front = frontWindow, front.styleMask.contains(.resizable) {
                    front.performZoom(nil)
                }
                return true
            case .mode, .toggleFullScreen, .zoom: return true
            default: return false
            }
        }
    }
}

extension PullsWaiting {
    // Those that others asked you to review, and your own whose checks failed.
    init(_ queue: PRQueue) {
        func ids(where fits: (PRQueueRow) -> Bool) -> Set<String> {
            Set(queue.rows.filter(fits).map(\.id.text))
        }
        self.init(
            toReview: ids { $0.group == .forReview },
            failedChecks: ids { row in
                row.group == .needsAttention
                    && ([row.reason] + row.others).contains { $0.about == .checks && $0.isBad }
            })
    }
}
