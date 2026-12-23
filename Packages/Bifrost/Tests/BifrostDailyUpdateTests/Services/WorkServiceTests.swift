import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDailyUpdate

// The service with a picked repository (docs/behaviour/daily-update.md, "The evidence"): what one
// click does, and what an Undo brings back. git is real, and the agent is made up.
@MainActor
@Suite("the service with a picked repository", .testTimeLimit, .tags(.realProcess))
struct WorkServiceTests {
    @MainActor
    private struct Setup {
        let home: RunHome
        let store: DailyStateStore
        let service: DailyUpdateService
        let agent: MadeUpAgent

        var tab: DailySnapshot.Tab? { service.snapshot.tabs.first }
        var draft: String { tab?.draft ?? "" }
    }

    private static let first = "I've kept the basket locally."

    // A draft that's there after one refresh. replies come after its own.
    private func withDraft(
        _ replies: [String] = [], _ body: (Setup) async throws -> Void
    ) async throws {
        let home = try RunHome()
        defer { home.finish() }
        try home.writeRules()
        let shop = try ThrowawayRepo("shop", in: home.folder)
        try shop.commit("Hold the basket when a payment fails", at: day(1, 12))
        var settings = settings()
        settings.mergedPrs = false
        settings.repos = [DailyRepo(path: shop.path)]
        settings.format.template = "**What's moved**\n\n**What's blocked?**"
        let agent = MadeUpAgent(
            [writerReply([[(Self.first, ["w1"])], [("Nothing", [])]])] + replies)
        let store = try await DailyStateStore.open(layout: home.layout)
        let config = settings
        let service = DailyUpdateService(
            store: store, runner: home.runner(agent: agent), settings: { config },
            notifier: FakeNotifier(), bounceDock: {}, openPanel: { _ in }, clock: ManualClock(),
            now: { wednesday(11, 0) }, calendar: { calendar() })
        service.start()
        service.refresh()
        await service.settled()
        let setup = Setup(home: home, store: store, service: service, agent: agent)
        do {
            try await body(setup)
        } catch {
            service.stop()
            await store.close()
            throw error
        }
        service.stop()
        await service.savesEnded()
        await store.close()
    }

    @Test func undoBringsTheOldWordingBack() async throws {
        let second = "The basket stays locally when a payment fails."
        try await withDraft([writerReply([[(second, ["w1"])]])]) { setup in
            let before = setup.draft
            #expect(before.contains(Self.first))
            setup.service.redoPart(0, of: "area-1")
            #expect(setup.service.snapshot.rewrite == .init(area: "area-1", heading: 0))
            await setup.service.settled()
            #expect(setup.draft.contains(second) && !setup.draft.contains(Self.first))
            #expect(setup.agent.texts.last?.contains("\"task\" : \"part\"") == true)
            #expect(setup.agent.texts.last?.contains(Self.first) == true)
            #expect(setup.tab?.canUndo == true && setup.tab?.edited == false)
            setup.service.undoChange("area-1")
            #expect(setup.draft == before && setup.tab?.canUndo == false)
        }
    }

    // The writing fails: the draft stays, and the panel says why.
    @Test func aFailedPartLeavesTheDraft() async throws {
        try await withDraft { setup in
            let before = setup.draft
            setup.service.redoPart(0, of: "area-1")
            await setup.service.settled()
            #expect(setup.draft == before && setup.service.snapshot.rewrite == nil)
            #expect(setup.service.snapshot.rewriteFailure?.contains("No more replies.") == true)
            #expect(setup.service.snapshot.status == .ready)
        }
    }

    // Longer keeps what the user changed, and the next runs keep to the length.
    @Test func aBitMoreKeepsMyWords() async throws {
        let longer = "I've kept the basket locally, so people needn't start again."
        try await withDraft([writerReply([[(longer, ["w1"])], [("Nothing yet", [])]])]) { setup in
            let mine = setup.draft.replacing(Self.first, with: "The basket stays.")
            setup.service.edit("area-1", mine)
            setup.service.setLonger(true, showing: "area-1")
            await setup.service.settled()
            #expect(setup.agent.texts.last?.contains("\"words\" : 120") == true)
            #expect(setup.draft == mine.replacing("Nothing", with: "Nothing yet"))
            #expect(setup.tab?.work?.newer == [])
            #expect(setup.service.snapshot.isLonger)
        }
    }

    // What Copy gives is the draft: no name of a repository, no fact and no mark.
    @Test func copyHoldsNoEvidence() async throws {
        try await withDraft { setup in
            #expect(
                setup.service.copyText("area-1")
                    == "**What's moved**\n\(Self.first)\n\n**What's blocked?**\nNothing")
        }
    }

    // A note that's left out isn't sent, and it's there to put back after a refresh.
    @Test func aNoteLeftOutWaitsToBePutBack() async throws {
        let again = writerReply([[(Self.first, ["w1"])], [("Nothing", [])]])
        try await withDraft([again]) { setup in
            setup.service.note("Called the bank", in: "area-1")
            let id = try #require(setup.tab?.work?.pieces.last?.id)
            setup.service.leaveOut(id, of: "area-1")
            setup.service.refresh()
            await setup.service.settled()
            #expect(setup.agent.texts.count == 2 && !setup.draft.contains("bank"))
            #expect(setup.agent.texts.last?.contains("bank") == false)
            #expect(setup.tab?.work?.pieces.contains { $0.id == id } == true)
            setup.service.add(id, to: "area-1")
            #expect(setup.draft.contains("Called the bank"))
        }
    }

    // A sent draft stays as it was sent, and typing ends the Undo.
    @Test func aSentDraftIsLeftAlone() async throws {
        try await withDraft { setup in
            let id = try #require(setup.tab?.work?.pieces.first?.id)
            setup.service.leaveOut(id, of: "area-1")
            #expect(setup.draft.contains("Nothing\n") && setup.tab?.canUndo == true)
            #expect(setup.service.snapshot.leftOut == [id])
            setup.service.edit("area-1", setup.draft + " ")
            #expect(setup.tab?.canUndo == false)
            setup.service.markSent("area-1")
            let sent = setup.draft
            setup.service.add(id, to: "area-1")
            setup.service.note("More", in: "area-1")
            setup.service.redoPart(0, of: "area-1")
            #expect(setup.draft == sent && setup.agent.texts.count == 1)
        }
    }
}
