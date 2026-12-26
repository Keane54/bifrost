import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The desk's offers to clear a module's data. It's a file of its own in HeimdallDeskTests'
// suite, as that file's rig is private to it. Nothing here starts a session.

@MainActor
private final class ClearDesk {
    // What the desk did, in order: "open" and "close".
    private(set) var events: [String] = []
    private(set) var desk: HeimdallDesk!

    init() {
        desk = HeimdallDesk(
            limits: .standard, clock: ManualClock(), roots: { [] },
            startSession: { _, _ in .failure(.startGaveNoId) }, recordSession: { _ in },
            open: { [unowned self] in self.events.append("open") },
            // Closing Heimdall's panel releases its body, which calls panelClosed straight back.
            close: { [unowned self] in
                self.events.append("close")
                self.desk.panelClosed()
            },
            refusesFolder: { _, _ in true })
    }

    // Offers in a task of its own, as the core does, and comes back once it's on the desk.
    func offer(_ module: String) async -> Task<Bool, Never> {
        let desk = desk!
        let held = desk.held
        let task = Task { await desk.offerClear(ask(module)) }
        await waitUntil { desk.held == held + 1 }
        return task
    }

    var shows: ClearDataAsk? {
        guard case .clearData(let ask)? = desk.current?.kind else { return nil }
        return ask
    }
}

private func ask(_ module: String) -> ClearDataAsk {
    ClearDataAsk(
        module: module, moduleName: module.capitalized, source: "/Users/test/\(module)",
        permission: .slackRead)
}

extension HeimdallDeskTests {
    // Offers queue and show one at a time, as approvals do, and each answers its own asker:
    // true only for Clear data, false for Keep. A click on an offer that's gone does nothing.
    @Test func clearOffersQueueAndAnswerTheirAsker() async throws {
        let rig = ClearDesk()
        let ideas = await rig.offer("ideas")
        let notes = await rig.offer("notes")
        expectEqual(rig.events, ["open"])
        expectEqual(rig.shows, ask("ideas"))
        let first = try #require(rig.desk.current?.id)

        rig.desk.answerClear(true, item: first)
        #expect(await ended(ideas))
        expectEqual(rig.shows, ask("notes"))
        rig.desk.answerClear(true, item: first)
        expectEqual(rig.shows, ask("notes"))
        rig.desk.answerClear(false, item: try #require(rig.desk.current?.id))
        #expect(!(await ended(notes)))
        #expect(rig.desk.current == nil)
        expectEqual(rig.events, ["open", "close"])
    }

    // Only an offer's own buttons answer it: an approval's, a picker's or a link's answer for
    // the same item does nothing.
    @Test func onlyClearAnswersAClearOffer() async throws {
        let rig = ClearDesk()
        let offer = await rig.offer("ideas")
        let item = try #require(rig.desk.current?.id)
        rig.desk.answer(true, item: item)
        rig.desk.savePick(["C0123ABCD"], item: item)
        rig.desk.answerLink(true, item: item)
        expectEqual(rig.shows, ask("ideas"))
        rig.desk.answerClear(false, item: item)
        #expect(!(await ended(offer)))
    }

    // Bifrost taking an offer off the desk is never the user's Clear data: a drop of the module,
    // of its clearData only, Developer mode going off for it, a close of the panel and a cancel of
    // the asking task all give false. A drop of another kind, or of another module, leaves it.
    @Test func anOfferBifrostTakesAwayClearsNothing() async throws {
        let rig = ClearDesk()
        let dropped = await rig.offer("ideas")
        rig.desk.drop(module: "ideas", only: .channels)
        rig.desk.drop(module: "notes")
        expectEqual(rig.shows, ask("ideas"))
        rig.desk.drop(module: "ideas", only: .clearData)
        #expect(!(await ended(dropped)))

        let forgotten = await rig.offer("ideas")
        rig.desk.drop(module: "ideas")
        #expect(!(await ended(forgotten)))

        let devOff = await rig.offer("ideas")
        let notes = await rig.offer("notes")
        rig.desk.clear(modules: ["ideas"])
        #expect(!(await ended(devOff)))
        expectEqual(rig.shows, ask("notes"))

        let closed = await rig.offer("ideas")
        rig.desk.panelClosed()
        #expect(!(await ended(notes)))
        #expect(!(await ended(closed)))
        #expect(rig.desk.current == nil)

        let cancelled = await rig.offer("ideas")
        cancelled.cancel()
        #expect(!(await ended(cancelled)))
        #expect(await waitUntil { rig.desk.current == nil })
    }

    // An offer on the desk keeps a module's Discuss request and a link confirm off it, as any
    // item does.
    @Test func anOfferKeepsAsksOffTheDesk() async throws {
        let rig = ClearDesk()
        let offer = await rig.offer("ideas")
        let link = try #require(LinkRule.web("https://example.com/a"))
        let linkAsk = LinkAsk(module: "notes", moduleName: "Notes", source: "/tmp", url: link)
        #expect(!rig.desk.confirmLink(linkAsk) { _ in })
        #expect(!rig.desk.refuseLink(moduleName: "Notes"))
        rig.desk.answerClear(false, item: try #require(rig.desk.current?.id))
        #expect(!(await ended(offer)))
    }
}
