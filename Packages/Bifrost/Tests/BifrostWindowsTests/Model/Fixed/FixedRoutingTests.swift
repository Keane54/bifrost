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
    .dailyUpdate, .module(id: "ab", panel: "p"), .heimdall,
]

private func route(_ action: WindowAction, opened: [PanelID] = []) -> FixedRoute {
    FixedRouting.route(action, opened: opened)
}

@Suite("routing the window actions in the Fixed layout")
struct FixedRoutingTests {
    @Test func eachOpenHasItsRoute() {
        expectEqual(Set(oneOfEachKind.map(\.kind)), Set(PanelKind.allCases))
        expectEqual(route(.open(.chat(session))), .pick(session))
        expectEqual(route(.open(.selectedItem)), .pickSelected)
        for panel in [PanelID.reviews, .usageHud, .serviceStatus] {
            expectEqual(route(.open(panel)), .showRight)
        }
        // Heimdall's approval panel and a module's panel open in the middle too, so an approval
        // and a module show in Fixed.
        let middle: [PanelID] = [
            .showInfo(session), .eventLog, .trust, .dailyUpdate, .performance, .heimdall,
            .module(id: "ab", panel: "p"),
        ]
        for panel in middle { expectEqual(route(.open(panel)), .openInMiddle(panel)) }
        // Settings has a window of its own.
        let nowhere: [PanelID] = [
            .overview(1), .overview(4), .overviewSettings(2), .watchlist, .settings,
        ]
        for panel in nowhere {
            expectEqual(route(.open(panel)), .drop)
        }
        // The middle takes a panel exactly when its kind is one of those above.
        let middleKinds = Set(middle.map(\.kind))
        for panel in oneOfEachKind {
            let inMiddle = route(.open(panel)) == .openInMiddle(panel)
            expectEqual(inMiddle, middleKinds.contains(panel.kind), "\(panel)")
        }
    }

    // A panel that comes by itself adds its tab and changes nothing else.
    @Test func aPanelThatComesByItselfOnlyAddsATab() {
        for panel in oneOfEachKind {
            let inMiddle = route(.open(panel)) == .openInMiddle(panel)
            expectEqual(
                route(.show(panel)), inMiddle ? .addToMiddle(panel) : .drop, "\(panel)")
        }
    }

    @Test func aCloseStaysInTheMiddleOnlyForAPanelOpenThere() {
        let opened: [PanelID] = [.dailyUpdate, .showInfo(session)]
        expectEqual(route(.close(.dailyUpdate), opened: opened), .closeInMiddle(.dailyUpdate))
        expectEqual(
            route(.close(.showInfo(session)), opened: opened), .closeInMiddle(.showInfo(session)))
        expectEqual(route(.close(.showInfo(other)), opened: opened), .passThrough)
        expectEqual(route(.close(.dailyUpdate)), .passThrough)
        expectEqual(route(.close(.chat(session)), opened: opened), .passThrough)
        expectEqual(route(.close(.module(id: "ab", panel: "p")), opened: opened), .passThrough)
        expectEqual(route(.closeActive, opened: opened), .closeFront)
        expectEqual(route(.closeActive), .closeFront)
    }

    // A module's panel opens as a tab in the middle (user decision, 2026-12-07), and a close
    // stays there while it's a tab, as Developer mode going off closes each of a module's panels.
    // A module panel that isn't a tab can only be in the hidden layout, so its close goes there.
    @Test func aModulePanelOpensInTheMiddle() {
        let main = PanelID.module(id: "notes", panel: "main")
        let inbox = PanelID.module(id: "notes", panel: "inbox")
        expectEqual(route(.open(main)), .openInMiddle(main))
        expectEqual(route(.open(inbox), opened: [main]), .openInMiddle(inbox))
        expectEqual(route(.open(main), opened: [main, inbox]), .openInMiddle(main))
        let opened: [PanelID] = [.dailyUpdate, main, inbox]
        expectEqual(route(.close(main), opened: opened), .closeInMiddle(main))
        expectEqual(route(.close(inbox), opened: opened), .closeInMiddle(inbox))
        expectEqual(route(.close(inbox), opened: [.dailyUpdate, main]), .passThrough)
    }

    @Test func layoutEditsAreDroppedAndBoundsPass() {
        let frame = frameID(1)
        let edits: [WindowAction] = [
            .load(LayoutSnapshot(frames: [], memory: [:])), .focus(frame),
            .setRect(frame, rect(0, 0, 100, 100)), .stack(frame, onto: frameID(2)),
            .unstack(.dailyUpdate, rect(0, 0, 100, 100)), .activate(.dailyUpdate), .minimise(frame),
            .restore(frame), .lock(frame, true), .lock(frame, false), .dropFocus,
        ]
        for action in edits {
            expectEqual(route(action, opened: [.dailyUpdate]), .drop, "\(action)")
        }
        expectEqual(route(.bounds(size(h: 900, w: 1440))), .passThrough)
    }

    @Test func aReplaceOfAChatPasses() {
        expectEqual(route(.replace(.chat(session), with: .chat(other))), .passThrough)
        let opened: [PanelID] = [.chat(session), .dailyUpdate]
        expectEqual(
            route(.replace(.chat(session), with: .chat(other)), opened: opened), .passThrough)
        expectEqual(route(.replace(.dailyUpdate, with: .eventLog), opened: opened), .passThrough)
    }
}
