import BifrostFoundation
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
            expectEqual(setup.service.snapshot.rewrite, .init(area: "area-1", heading: 0))
            await setup.service.settled()
            #expect(setup.draft.contains(second) && !setup.draft.contains(Self.first))
            expectEqual(setup.agent.texts.last?.contains("\"task\" : \"part\""), true)
            expectEqual(setup.agent.texts.last?.contains(Self.first), true)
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
            expectEqual(setup.service.snapshot.rewriteFailure?.contains("No more replies."), true)
            expectEqual(setup.service.snapshot.status, .ready)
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
            expectEqual(setup.agent.texts.last?.contains("\"words\" : 120"), true)
            expectEqual(setup.draft, mine.replacing("Nothing", with: "Nothing yet"))
            expectEqual(setup.tab?.work?.newer, [])
            #expect(setup.service.snapshot.isLonger)
        }
    }

    // What Copy gives is the draft: no name of a repository, no fact and no mark.
    @Test func copyHoldsNoEvidence() async throws {
        try await withDraft { setup in
            expectEqual(
                setup.service.copyText("area-1"),
                "**What's moved**\n\(Self.first)\n\n**What's blocked?**\nNothing")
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
            expectEqual(setup.agent.texts.last?.contains("bank"), false)
            expectEqual(setup.tab?.work?.pieces.contains { $0.id == id }, true)
            setup.service.add(id, to: "area-1")
            #expect(setup.draft.contains("Called the bank"))
        }
    }

    // Nobody asked for the user's own words to be written again, so the agent never sees them.
    @Test func aNoteComesBackAsItWasTyped() async throws {
        let again = writerReply([[(Self.first, ["w1"])], [("Nothing", [])]])
        let typed = "Called the bank about SHOP-7, see https://example.com/a: "
            + String(repeating: "they agree. ", count: 40).trimmed()
        try await withDraft([again, again]) { setup in
            setup.service.note(typed, in: "area-1")
            setup.service.refresh()
            await setup.service.settled()
            #expect(setup.draft.contains(Self.first) && setup.draft.contains(typed))
            setup.service.setLonger(true, showing: "area-1")
            await setup.service.settled()
            #expect(setup.draft.contains(Self.first) && setup.draft.contains(typed))
            expectEqual(setup.agent.texts.map { $0.contains("bank") }, [false, false, false])
        }
    }

    // An Undo puts back what was told for every area, so a send of any of them ends it.
    @Test func aSendOfAnotherAreaEndsTheUndo() async throws {
        try await withDraft { setup in
            let id = try #require(setup.tab?.work?.pieces.first?.id)
            setup.service.leaveOut(id, of: "area-1")
            #expect(setup.tab?.canUndo == true)
            setup.service.markSent("area-2")
            #expect(setup.tab?.canUndo == false)
            setup.service.undoChange("area-1")
            expectEqual(setup.store.state.leftOut, [id])
        }
    }

    // What was sent counts as told, but a Redo of it is still about the same day.
    @Test func aRedoOfASentDraftReadsTheSameWork() async throws {
        let second = "The basket stays locally when a payment fails."
        let again = writerReply([[(second, ["w1"])], [("Nothing", [])]])
        try await withDraft([again]) { setup in
            let pieces = setup.tab?.work?.pieces.map(\.id)
            setup.service.markSent("area-1")
            setup.service.redo("area-1")
            await setup.service.settled()
            #expect(setup.draft.contains(second) && setup.tab?.sentAt != nil)
            expectEqual(setup.tab?.work?.pieces.map(\.id), pieces)
            expectEqual(setup.agent.texts.count, 2)
        }
    }

    // A sent draft stays as it was sent, and typing ends the Undo.
    @Test func aSentDraftIsLeftAlone() async throws {
        try await withDraft { setup in
            let id = try #require(setup.tab?.work?.pieces.first?.id)
            setup.service.leaveOut(id, of: "area-1")
            #expect(setup.draft.contains("Nothing\n") && setup.tab?.canUndo == true)
            expectEqual(setup.service.snapshot.leftOut, [id])
            setup.service.edit("area-1", setup.draft + " ")
            expectEqual(setup.tab?.canUndo, false)
            setup.service.markSent("area-1")
            let sent = setup.draft
            setup.service.add(id, to: "area-1")
            setup.service.note("More", in: "area-1")
            setup.service.redoPart(0, of: "area-1")
            #expect(setup.draft == sent && setup.agent.texts.count == 1)
        }
    }
}

extension WorkServiceTests {
    // The user goes on while the Redo runs: what they typed stays, and so does what they sent.
    @Test(arguments: [true, false])
    func aRedoLeavesWhatWasDoneMeanwhile(isSent: Bool) async throws {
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
            [Self.first, "I've kept the basket on this Mac."].map {
                writerReply([[($0, ["w1"])], [("Nothing", [])]])
            })
        let gate = TestGate()
        let store = try await DailyStateStore.open(layout: home.layout)
        let config = settings
        let service = DailyUpdateService(
            store: store, runner: home.runner(agent: HeldAgent(agent: agent, gate: gate)),
            settings: { config }, notifier: FakeNotifier(), bounceDock: {}, openPanel: { _ in },
            clock: ManualClock(), now: { wednesday(9, 0) }, calendar: { calendar() })
        service.start()
        service.refresh()
        await service.settled()
        service.redo("area-1")
        await gate.waitUntilHolding()
        var mine = service.snapshot.tabs.first?.draft ?? ""
        if isSent {
            service.markSent("area-1")
        } else {
            mine = mine.replacing(Self.first, with: "The basket stays.")
            service.edit("area-1", mine)
        }
        gate.openAll()
        await service.settled()
        let tab = service.snapshot.tabs.first
        #expect(!mine.isEmpty && !service.snapshot.isRunning && agent.texts.count == 2)
        expectEqual(tab?.draft, mine)
        expectEqual(
            tab?.work?.newer.map(\.sentence.text),
            isSent ? [] : ["I've kept the basket on this Mac."])
        service.stop()
        await service.savesEnded()
        await store.close()
    }
}

// The made-up agent, whose second run waits at a gate.
private struct HeldAgent: CommandRunner {
    let agent: MadeUpAgent
    let gate: TestGate

    func run(_ command: Command) async -> ExecResult {
        if command.arguments != ["--version"], agent.commands.values.count == 1 {
            await gate.pass()
        }
        return await agent.run(command)
    }
}

extension WorkServiceTests {
    // One draft being rewritten at the draft time isn't the day's drafts. The reminder waits for
    // it, writes them, and only then says they're ready.
    @Test(arguments: ["Longer", "Redo this part", "Redo"])
    func aRewriteAtTheDraftTimeIsNotTheDaysDrafts(_ kind: String) async throws {
        let home = try RunHome()
        defer { home.finish() }
        try home.writeRules()
        let shop = try ThrowawayRepo("shop", in: home.folder)
        try shop.commit("Hold the basket when a payment fails", at: day(1, 12))
        var settings = settings()
        settings.mergedPrs = false
        settings.repos = [DailyRepo(path: shop.path)]
        settings.format.template = "**What's moved**\n\n**What's blocked?**"
        func draft(_ text: String) -> String {
            writerReply([[(text, ["w1"])], [("Nothing", [])]])
        }
        let rewritten = "I've kept the basket on this Mac."
        let agent = MadeUpAgent([
            draft(Self.first),
            kind == "Redo this part"
                ? writerReply([[(rewritten, ["w1"])]]) : draft(rewritten),
            draft("The basket stays when a payment fails."),
        ])
        let gate = TestGate()
        let store = try await DailyStateStore.open(layout: home.layout)
        let (clock, notifier) = (ManualClock(), FakeNotifier())
        let (config, time) = (settings, Recorder<Date>())
        time.record(wednesday(9, 0))
        let service = DailyUpdateService(
            store: store, runner: home.runner(agent: HeldAgent(agent: agent, gate: gate)),
            settings: { config }, notifier: notifier, bounceDock: {}, openPanel: { _ in },
            clock: clock, now: { time.values.last ?? .distantPast }, calendar: { calendar() })
        service.start()
        service.refresh()
        await service.settled()
        switch kind {
        case "Longer": service.setLonger(true, showing: "area-1")
        case "Redo": service.redo("area-1")
        default: service.redoPart(0, of: "area-1")
        }
        await gate.waitUntilHolding()
        time.record(wednesday(9, 30))
        clock.advance(by: .seconds(30 * 60))
        await clock.waitForSleepers(exactly: 1)
        #expect(notifier.shown.isEmpty)
        gate.openAll()
        await waitUntil { !notifier.shown.isEmpty }
        await service.settled()
        expectEqual(notifier.shown.map(\.body), [DailyUpdateService.readyText])
        expectEqual(agent.texts.count, 3)
        expectEqual(
            service.snapshot.tabs.first?.draft.contains("The basket stays when a payment fails."),
            true)
        #expect(!service.snapshot.isRunning && service.snapshot.rewrite == nil)
        service.stop()
        await service.savesEnded()
        await store.close()
    }
}
