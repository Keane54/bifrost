import BifrostSessions
import BifrostTestSupport
import BifrostWindows
import Testing

// The rules of the icon of a session: its kind, and the app that shows it.

@Suite("session icon rules")
@MainActor
struct SessionIconRulesTests {
    @Test func theIconKindIsTheKindOfTheRowOrParked() {
        expectEqual(SessionIconRules.iconKind(overviewRow(1, kind: .owned)), .owned)
        expectEqual(SessionIconRules.iconKind(overviewRow(1, kind: .external)), .external)
        expectEqual(SessionIconRules.iconKind(overviewRow(1, state: .parked)), .parked)
        expectEqual(
            SessionIconRules.iconKind(overviewRow(1, state: .parked, kind: .external)), .parked)
    }

    // The app that shows a row. A chat window of Bifrost comes before a terminal app, an owned
    // row that nothing shows is Bifrost, and a parked row has no app.
    @Test func theHolderIsTheChatOfBifrostThenTheTerminalApp() {
        let warp = TerminalApp(name: "Warp", bundle: "/Applications/Warp.app")
        let owned = overviewRow(1, kind: .owned)
        let external = overviewRow(2, kind: .external)
        let parked = overviewRow(3, state: .parked)
        expectEqual(SessionIconRules.holder(owned, inChat: true, terminal: warp), .bifrost)
        expectEqual(SessionIconRules.holder(owned, inChat: true, terminal: nil), .bifrost)
        expectEqual(SessionIconRules.holder(owned, inChat: false, terminal: warp), .terminal(warp))
        expectEqual(SessionIconRules.holder(owned, inChat: false, terminal: nil), .bifrost)
        expectEqual(
            SessionIconRules.holder(external, inChat: false, terminal: warp), .terminal(warp))
        #expect(SessionIconRules.holder(external, inChat: false, terminal: nil) == nil)
        #expect(SessionIconRules.holder(parked, inChat: true, terminal: warp) == nil)
        #expect(SessionIconRules.holder(parked, inChat: false, terminal: warp) == nil)
    }
}
