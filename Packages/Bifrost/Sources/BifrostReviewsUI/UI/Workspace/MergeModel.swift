// What the sheet of Merge shows and does (docs/behaviour/review-window.md, "Merging"), apart from
// how it looks. Whether a merge may go, and what became of it, is all in MergeFlow, which reads
// GitHub once more before it writes. The panel's Merge button uses the same one.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class MergeModel {
    // What the one button does.
    package enum Action: Sendable, Equatable {
        case merge
        // One is in doubt, so this only looks for it.
        case checkAgain
        // Read the pull request again.
        case tryAgain
        case openOnGitHub
    }

    // What a click merges, and what GitHub said about it. It only changes after a click or its
    // result, and never under your pointer.
    private struct Shown {
        var offer: MergeOffer
        var note: String?
        var facts: MergeFacts
        // The ones the row offers and GitHub allows now.
        var methods: [MergeMethod]
        var hold: MergeRefusal?
    }

    package let pr: PRKey
    private var shown: Shown?
    // What GitHub would say in each method's commit. nil: it's on its way.
    private var given: [MergeMethod: MergeMessage]?
    // What you've made of it. A part you haven't touched isn't in there, so it follows GitHub.
    private var typed: [MergeMethod: MergeMessage] { didSet { keep(typed) } }
    package private(set) var method: MergeMethod?
    private var problem: GitHubError?
    private var isReading = false
    // From the click on, so a second one does nothing.
    private var isMerging = false
    // Tried again, and the list hasn't been looked up since.
    private var waitsForList = false
    // Why the last click didn't merge it.
    private var refusal: MergeRefusal?
    @ObservationIgnored private let flow: MergeFlow
    @ObservationIgnored private let links: ReviewPageLinks
    // It's merged, so the sheet is done.
    @ObservationIgnored package var merged: () -> Void = {}
    @ObservationIgnored private let keep: ([MergeMethod: MergeMessage]) -> Void

    // typed: what you'd made of the commit in an earlier sheet. keep hears of each change to it.
    package init(
        pr: PRKey, flow: MergeFlow, links: ReviewPageLinks,
        typed: [MergeMethod: MergeMessage] = [:],
        keep: @escaping ([MergeMethod: MergeMessage]) -> Void = { _ in }
    ) {
        self.pr = pr
        self.typed = typed
        self.keep = keep
        self.flow = flow
        self.links = links
        method = links.mergeOffer(pr)?.offer.method
        base = links.mergeOffer(pr)?.offer.base
    }

    // MARK: - What it shows

    // Where it goes. From the list until GitHub has said it.
    package private(set) var base: String?

    package var title: String {
        let target = base.map { " into \(withoutHiddenCharacters($0))" } ?? ""
        return "\(MergeWords.button(method))\(target)?"
    }

    package var isRunning: Bool { isMerging || flow.running.contains(pr) }
    package var isMerged: Bool {
        flow.results[pr]?.base != nil || shown?.facts.fresh.state == .merged
    }
    // GitHub may have merged it.
    package var isInDoubt: Bool {
        !isMerged && (flow.waitsForPoll(pr) || flow.results[pr] == .notConfirmed)
    }

    // What goes, for as long as it can.
    package var facts: MergeFacts? {
        shown?.hold == nil && !isMerged && !isInDoubt ? shown?.facts : nil
    }
    package var methods: [MergeMethod] { facts == nil ? [] : shown?.methods ?? [] }
    // What the list says about its checks.
    package var note: String? { facts == nil ? nil : shown?.note }

    // The method whose commit the sheet shows. A rebase makes none of its own.
    package var messageMethod: MergeMethod? {
        facts == nil || method == .rebase ? nil : method
    }
    package var isLoadingMessage: Bool { messageMethod != nil && given == nil }

    // What the commit will say. nil when there's nothing to show or to edit, as GitHub didn't say
    // what it would be, and then that part stays GitHub's.
    package var commitTitle: String? {
        messageMethod.flatMap { typed[$0]?.title ?? given?[$0]?.title }
    }
    package var commitBody: String? {
        messageMethod.flatMap { typed[$0]?.body ?? given?[$0]?.body }
    }

    // GitHub has no commit without a title.
    private var lacksTitle: Bool { commitTitle?.trimmed().isEmpty == true }

    // What became of the last click, or why it can't be merged from here.
    package var status: String? {
        if isMerged { return "Merged" }
        if isInDoubt { return "\(MergeResult.notConfirmed.message)." }
        if let refusal { return refusal.message }
        // Of a click in a sheet that was closed before this came.
        switch flow.results[pr] {
        case .failed(let error, _)?: return error.message
        case .refused(let refusal, _)?: return refusal.message
        case .notThere?: return "Still not merged. You can try again."
        case .merged?, .notConfirmed?, nil: break
        }
        if let problem { return "Couldn\u{2019}t load the pull request. \(problem.message)" }
        if shown == nil, !isRunning { return "Loading\u{2026}" }
        return shown?.hold?.message
    }

    // nil: there's nothing to do here.
    package var action: Action? {
        if isMerged { return nil }
        if isInDoubt { return .checkAgain }
        if problem != nil { return .tryAgain }
        guard let hold = shown?.hold else { return .merge }
        return hold.isForGitHub ? .openOnGitHub : .tryAgain
    }

    package var button: String? {
        switch action {
        case .merge: MergeWords.button(method)
        case .checkAgain: "Check again"
        case .tryAgain: "Try again"
        case .openOnGitHub: "Open on GitHub"
        case nil: nil
        }
    }

    // Not before it has said what goes, with the texts of the commit or without the ones that
    // nobody knows.
    package var canAct: Bool {
        guard let action, !isRunning, !isReading else { return false }
        return switch action {
        case .merge: facts != nil && given != nil && method != nil && !lacksTitle
        case .checkAgain, .tryAgain: !links.list().isRefreshing
        case .openOnGitHub: links.openOnGitHub != nil
        }
    }

    // MARK: - The reads

    // What became of an earlier one has been in Overview, so the sheet starts with how it is now.
    package func open() async {
        flow.clear(pr)
        await read()
    }

    // The sheet closed, so what it said has been seen. One that's still going ends up in Overview.
    package func closed() { flow.clear(pr) }

    private func read() async {
        guard !isReading, !flow.isBusy(pr), !isMerged, !isInDoubt else { return }
        isReading = true
        defer { isReading = false }
        let facts: MergeFacts
        do throws(GitHubError) {
            facts = try await flow.facts(pr)
        } catch {
            (shown, given, problem) = (nil, nil, error)
            return
        }
        // The texts of before stay up until the new ones are here, as you may be typing in them.
        problem = nil
        // The row can be older than GitHub's answer, and then a merge of what it offers is refused
        // here as it would be after the click.
        guard let (offer, note) = links.mergeOffer(pr) else {
            let fresh = facts.fresh
            let offer = MergeOffer(
                head: fresh.head, base: fresh.base, method: .merge, methods: fresh.allowed)
            shown = Shown(offer: offer, facts: facts, methods: [], hold: .notReady)
            if isMerged { merged() }
            return
        }
        let methods = offer.methods.filter(facts.fresh.allowed.contains)
        if method.map(methods.contains) != true {
            method = methods.contains(offer.method) ? offer.method : methods.first
        }
        let hold = MergeRule.refusal(facts.fresh, confirmed: offer, method: method ?? offer.method)
        base = offer.base
        shown = Shown(offer: offer, note: note, facts: facts, methods: methods, hold: hold)
        if isMerged { return merged() }
        guard hold == nil else { return }
        do throws(GitHubError) {
            given = try await flow.messages(pr, methods)
        } catch {
            given = [:]
        }
    }

    // A look at GitHub has settled the one in doubt, or one from an earlier sheet is done. A click
    // in this sheet reads by itself.
    package func settled() async {
        if isMerged { return merged() }
        guard !isInDoubt, !isRunning else { return }
        if case .failed(let error)? = refusal, error.writeMayHaveHappened { refusal = nil }
        if refusal == nil { await read() }
    }

    // Bifrost has looked at GitHub again. Only a Try again waits for that.
    package func polled() async {
        guard waitsForList else { return }
        waitsForList = false
        await read()
    }

    // MARK: - What you do with it

    package func choose(_ new: MergeMethod) {
        guard !isRunning, methods.contains(new) else { return }
        method = new
    }

    // The same words as GitHub's are GitHub's again.
    package func type(title: String) {
        guard !isRunning, let method = messageMethod else { return }
        typed[method, default: MergeMessage()].title =
            title == given?[method]?.title ? nil : title
    }

    package func type(body: String) {
        guard !isRunning, let method = messageMethod else { return }
        typed[method, default: MergeMessage()].body = body == given?[method]?.body ? nil : body
    }

    // action: what the button said. When it says something else by now, the click does nothing.
    package func act(_ action: Action, click: UserClick) async {
        guard canAct, action == self.action else { return }
        switch action {
        case .openOnGitHub: links.openOnGitHub?(pr)
        // It has no way to send anything.
        case .checkAgain: links.run(.refresh)
        case .tryAgain:
            (refusal, waitsForList) = (nil, true)
            flow.clear(pr)
            // The list may be what's old.
            links.run(.refresh)
            await read()
            // It wasn't the list.
            if self.action != .tryAgain { waitsForList = false }
        case .merge: await merge(click)
        }
    }

    private func merge(_ click: UserClick) async {
        guard let shown, let method else { return }
        refusal = nil
        isMerging = true
        defer { isMerging = false }
        // The row has to offer the same merge still, as in the panel.
        guard links.mergeOffer(pr)?.offer.matches(shown.offer, method: method) == true else {
            refusal = .notReady
            return await read()
        }
        do throws(MergeRefusal) {
            try await flow.merge(
                pr, shown.offer, method: method, message: typed[method] ?? MergeMessage(),
                click: click)
            merged()
        } catch {
            refusal = error
            // The list is behind what GitHub says.
            if error == .notReady { links.run(.refresh) }
            await read()
        }
    }
}
