// Where each window action goes in the Fixed layout: a pick of a session, a tab in the middle, the
// right column, the hidden panel layout, or nowhere.
import BifrostFoundation
import BifrostLayout
import BifrostTestSupport
import BifrostWindows
import Testing

private let session: SessionID = "73b5ca76-a4a8-4f97-9764-e41657296414"
private let other: SessionID = "0d5b7c2e-1f3a-4b6c-8d9e-0a1b2c3d4e5f"

// One panel of each kind.
private let oneOfEachKind: [PanelID] = [
    .overview(1), .overviewSettings(2), .selectedItem, .settings, .watchlist, .chat(session),
    .showInfo(session), .eventLog, .usageHud, .serviceStatus, .reviews, .performance, .trust,
    .answer, .reviewDraft, .dailyUpdate, .module(id: "ab", panel: "p"), .heimdall,
]

private func route(_ action: WindowAction, opened: [PanelID] = []) -> FixedRoute {
    FixedRouting.route(action, opened: opened)
}

@Suite("routing the window actions in the Fixed layout")
struct FixedRoutingTests {
    @Test func eachOpenHasItsRoute() {
        #expect(Set(oneOfEachKind.map(\.kind)) == Set(PanelKind.allCases))
        #expect(route(.open(.chat(session))) == .pick(session))
        #expect(route(.open(.selectedItem)) == .pickSelected)
        for panel in [PanelID.reviews, .usageHud, .serviceStatus] {
            #expect(route(.open(panel)) == .showRight)
        }
        // Heimdall's approval panel opens in the middle too, so an approval shows in Fixed.
        let middle: [PanelID] = [
            .settings, .showInfo(session), .eventLog, .reviewDraft, .answer, .trust, .dailyUpdate,
            .performance, .heimdall,
        ]
        for panel in middle { #expect(route(.open(panel)) == .openInMiddle(panel)) }
        for panel in [PanelID.overview(1), .overview(4), .overviewSettings(2), .watchlist] {
            #expect(route(.open(panel)) == .drop)
        }
        #expect(route(.open(.module(id: "ab", panel: "p"))) == .passThrough)
        // The middle takes a panel exactly when its kind is one of those above.
        let middleKinds = Set(middle.map(\.kind))
        for panel in oneOfEachKind {
            let inMiddle = route(.open(panel)) == .openInMiddle(panel)
            #expect(inMiddle == middleKinds.contains(panel.kind), "\(panel)")
        }
    }

    @Test func aCloseStaysInTheMiddleOnlyForAPanelOpenThere() {
        let opened: [PanelID] = [.settings, .showInfo(session)]
        #expect(route(.close(.settings), opened: opened) == .closeInMiddle(.settings))
        #expect(
            route(.close(.showInfo(session)), opened: opened) == .closeInMiddle(.showInfo(session)))
        #expect(route(.close(.showInfo(other)), opened: opened) == .passThrough)
        #expect(route(.close(.settings)) == .passThrough)
        #expect(route(.close(.chat(session)), opened: opened) == .passThrough)
        #expect(route(.close(.module(id: "ab", panel: "p")), opened: opened) == .passThrough)
        #expect(route(.closeActive, opened: opened) == .closeFront)
        #expect(route(.closeActive) == .closeFront)
    }

    @Test func layoutEditsAreDroppedAndBoundsPass() {
        let frame = frameID(1)
        let edits: [WindowAction] = [
            .load(LayoutSnapshot(frames: [], memory: [:])), .focus(frame),
            .setRect(frame, rect(0, 0, 100, 100)), .stack(frame, onto: frameID(2)),
            .unstack(.settings, rect(0, 0, 100, 100)), .activate(.settings), .minimise(frame),
            .restore(frame), .lock(frame, true), .lock(frame, false), .dropFocus,
        ]
        for action in edits {
            #expect(route(action, opened: [.settings]) == .drop, "\(action)")
        }
        #expect(route(.bounds(size(h: 900, w: 1440))) == .passThrough)
    }

    @Test func aReplaceOfAChatPasses() {
        #expect(route(.replace(.chat(session), with: .chat(other))) == .passThrough)
        let opened: [PanelID] = [.chat(session), .settings]
        #expect(route(.replace(.chat(session), with: .chat(other)), opened: opened) == .passThrough)
        #expect(route(.replace(.settings, with: .eventLog), opened: opened) == .passThrough)
    }
}
