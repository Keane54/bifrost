// What you said to the switches that work on your own pull requests by themselves (docs/behaviour/
// reviews.md, "Settings > Pull requests"). The open store keeps it, and no automatic round starts
// and no merge is pushed without a yes in there.
//
// Only the confirmed turn-on in Settings gives a consent (ReviewsLinks.confirmed), and for the
// comments it also moves the start of new work to that moment. A change of the setting itself gives
// none, so another write of true (the Debug test port, an import, a settings file) doesn't either,
// and no order of the observed values can lose a confirm.
import BifrostFoundation
import BifrostReviews
import BifrostSettings
import Foundation
import OSLog
import Observation

@MainActor
@Observable
package final class ReviewsConsents {
    // What the open store has for each switch: nothing while no store is open, or while you've said
    // nothing.
    private var said: [AutomaticSwitch: Bool] = [:]
    // The ones confirmed while no store was open. The next open of this run records them, while the
    // setting stays on.
    @ObservationIgnored private var waits: Set<AutomaticSwitch> = []
    @ObservationIgnored private let settings: SettingsStore
    // The worker of ReviewsParts, so the quit waits for the edits of the settings as well.
    @ObservationIgnored private let edits: SerialWork
    @ObservationIgnored private let now: () -> Date
    // One line of the Event log.
    @ObservationIgnored private let eventLine: @MainActor (String) -> Void
    private static let logger = Logger(bifrost: "reviews")

    init(
        settings: SettingsStore, edits: SerialWork, now: @escaping () -> Date,
        eventLine: @escaping @MainActor (String) -> Void
    ) {
        self.settings = settings
        self.edits = edits
        self.now = now
        self.eventLine = eventLine
    }

    package subscript(_ work: AutomaticSwitch) -> Bool? { said[work] }

    // A turn-off ends a confirm that waits for the next open.
    func follow(_ config: ReviewsConfig) {
        waits = waits.filter { config[keyPath: $0.config] }
    }

    // The store records it at once and saves it, and its close waits for that save.
    func confirmed(_ work: AutomaticSwitch, in store: ReviewsStore?) {
        guard let store else {
            waits.insert(work)
            return
        }
        store.change { [now] in work.record(in: &$0, now: now()) }
        read(store)
    }

    func read(_ store: ReviewsStore) {
        said = AutomaticSwitch.allCases.reduce(into: [:]) {
            $0[$1] = store.state[keyPath: $1.consent]
        }
    }

    func clear() { said = [:] }

    // At the open of a store, each switch that's on with no consent in there gets the confirm that
    // waited for it, or else goes off, so it shows the real state. That's all in one settings edit.
    // The Event log says which went off, as a confirm that waited for a store ends with the run.
    func settle(_ store: ReviewsStore) {
        defer { waits = [] }
        var off: [AutomaticSwitch] = []
        for work in AutomaticSwitch.allCases {
            guard settings.settings[keyPath: work.setting],
                store.state[keyPath: work.consent] != true
            else { continue }
            if waits.contains(work) { confirmed(work, in: store) } else { off.append(work) }
        }
        guard !off.isEmpty else { return }
        turn(off, on: false, "Bifrost cannot turn off the automatic work on your pull requests.")
    }

    // Until 2.0 "Resolve merge conflicts automatically" pushed the merges too, so whoever has it on
    // says once whether that goes on.
    var asksAboutPushes: Bool {
        said[.resolveConflicts] == true && said[.pushMerges] == nil
            && settings.settings.reviewsResolveConflicts
    }

    // Yes turns "Push resolved merges automatically" on, for the merges from now on. No leaves it
    // off. Either way it isn't asked again.
    func answerPushes(_ yes: Bool, in store: ReviewsStore) {
        guard asksAboutPushes else { return }
        store.change { $0.mergePushConsent = yes }
        read(store)
        guard yes else { return }
        turn([.pushMerges], on: true, "Bifrost cannot turn on the push of resolved merges.")
    }

    private func turn(_ switches: [AutomaticSwitch], on: Bool, _ failure: String) {
        edits.add { [settings, eventLine] in
            do throws(SettingsError) {
                try await settings.edit { edit in
                    for work in switches { edit[keyPath: work.setting] = on }
                }
                guard !on else { return }
                for work in switches {
                    eventLine(
                        "Reviews: Turned off \"\(work.row.rawValue)\" because no confirmation was "
                            + "found. Turn on again in Settings.")
                }
            } catch {
                Self.logger.error(
                    "\(failure, privacy: .public) \(error.message, privacy: .private)")
            }
        }
    }
}

extension AutomaticSwitch {
    fileprivate var config: KeyPath<ReviewsConfig, Bool> {
        switch self {
        case .autoFix: \.autoFix
        case .resolveConflicts: \.resolveConflicts
        case .pushMerges: \.pushMerges
        case .fixCI: \.fixCI
        }
    }

    fileprivate var consent: KeyPath<ReviewsState, Bool?> {
        switch self {
        case .autoFix: \.autoFixConsent
        case .resolveConflicts: \.conflictConsent
        case .pushMerges: \.mergePushConsent
        case .fixCI: \.ciConsent
        }
    }

    fileprivate func record(in state: inout ReviewsState, now: Date) {
        switch self {
        case .autoFix: state.consentToAutoFix(now: now)
        case .resolveConflicts: state.consentToConflictFix()
        case .pushMerges: state.consentToMergePush()
        case .fixCI: state.consentToCIFix()
        }
    }
}
