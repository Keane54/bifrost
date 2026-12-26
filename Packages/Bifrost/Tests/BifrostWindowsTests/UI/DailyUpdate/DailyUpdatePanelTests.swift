import AppKit
import BifrostDailyUpdate
import BifrostFoundation
import BifrostLayout
import BifrostSessions
import BifrostTestSupport
import Foundation
import Observation
import Testing

@testable import BifrostWindows

// The Daily update panel (docs/behaviour/daily-update.md, "The panel") over a real service with a
// state file in a temporary folder. The settings have no ticket source and no merged PRs, so a
// run fails at once with nothing to read: no claude and no gh runs. The confirm dialog, the
// browser and the clipboard are fakes.

private func london() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/London") ?? .gmt
    return calendar
}

// A moment of November 2026 in London. The 18th is a Wednesday, the 21st a Saturday.
private func november(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
    london().date(
        from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))
        ?? .distantPast
}

private func milliseconds(_ date: Date) -> Int { Int(date.timeIntervalSince1970 * 1000) }

// The state file with views of the areas. sent: the areas that are sent at 07:45 today.
private func stateFile(
    _ views: [String: String], sent: [String] = [], lastRun: String? = nil,
    unplaced: String = "[]", day: Int = 18
) -> String {
    let areas = views.map { "\"\($0.key)\": \($0.value)" }.joined(separator: ",")
    let at = milliseconds(november(day, 7, 45))
    let marks = sent.map { "\"\($0)\": \(at)" }.joined(separator: ",")
    return """
        {"version":1,"marks":{"date":"2026-11-\(day)","skipped":false,"sent":{\(marks)},\
        "firstShown":false,"secondShown":false},"lastSent":{},"prevSent":{},\
        "areas":{\(areas)},"unplaced":\(unplaced)\(lastRun.map { ",\"lastRun\":\($0)" } ?? "")}
        """
}

private func view(_ draft: String, edited: Bool = false, items: String = "[]") -> String {
    let text = String(decoding: (try? JSONEncoder().encode(draft)) ?? Data(), as: UTF8.self)
    return #"{"draft":\#(text),"edited":\#(edited),"items":\#(items),"moved":true}"#
}

private let alpha = WorkArea(id: "a1", name: "Alpha", channel: "#team")
private let beta = WorkArea(id: "a2", name: "Beta")

// The settings of a test. The service reads them from its init on.
@MainActor
private final class Config {
    var value: DailySettings

    init(_ value: DailySettings) { self.value = value }
}

// The service of a panel model, as a test sets it.
@MainActor
@Observable
private final class ServiceHolder {
    var service: DailyUpdateService?
}

// The changes that an editor gave.
@MainActor
private final class Edits {
    var texts: [String] = []
}

// Why there is no service, as a test sets it.
@MainActor
private final class Reason {
    var text: String?
}

// The service and the panel model of a test.
@MainActor
private final class PanelHome {
    let folder: TemporaryFolder
    let store: DailyStateStore
    let service: DailyUpdateService
    let model: DailyUpdatePanelModel
    let clock = ManualClock()
    // gh of the merged PRs. It runs nothing.
    let gh = FakeRunner(ExecResult(.exited(1)))
    let opener = FakeOpener()
    let clipboard = FakeClipboard()
    let config: Config
    var asked: [ConfirmText] = []
    var answer = false
    var settingsOpened = 0

    init(
        at time: Date, areas: [WorkArea], state: String? = nil, mergedPrs: Bool = false
    ) async throws {
        folder = try TemporaryFolder()
        let layout = DailyLayout(folder: folder.url.appending(path: "daily-update"))
        if let state {
            try FileManager.default.createDirectory(
                at: layout.folder, withIntermediateDirectories: true)
            try Data(state.utf8).write(to: layout.stateFile)
        }
        store = try await DailyStateStore.open(layout: layout, log: Recorder<StoreEvent>())
        var settings = DailySettings.defaults
        settings.areas = areas
        settings.mergedPrs = mergedPrs
        let config = Config(settings)
        self.config = config
        let calendar = london()
        let runner = DailyRunner(
            claude: FakeRunner(ExecResult(.exited(1))).claude(),
            gh: GHCommand(path: "gh", environment: [:], folder: layout.runsFolder, runner: gh),
            git: WorkGit(
                environment: [:], skipRoots: SkipRoots([]),
                runner: FakeRunner(ExecResult(.exited(1)))),
            layout: layout, writerFolder: folder.url.appending(path: "writer"),
            skills: folder.url, report: { _ in }, clock: clock, calendar: calendar)
        weak var home: PanelHome?
        let service = DailyUpdateService(
            store: store, runner: runner, settings: { config.value },
            notifier: FakeNotifier(), bounceDock: {}, openPanel: { _ in }, clock: clock,
            now: { time }, calendar: { calendar })
        self.service = service
        model = DailyUpdatePanelModel(
            service: { service }, unavailable: { nil },
            links: DailyPanelLinks(
                confirm: { text in
                    home?.asked.append(text)
                    return home?.answer ?? false
                },
                openSettings: { home?.settingsOpened += 1 }, opener: opener,
                clipboard: clipboard),
            clock: clock, now: { time }, zone: calendar.timeZone)
        home = self
    }

    func finish() async {
        service.stop()
        await service.savesEnded()
        await store.close()
        folder.remove()
    }
}

@MainActor
private func withHome(
    at time: Date = november(18, 8, 0), areas: [WorkArea] = [alpha, beta], state: String? = nil,
    mergedPrs: Bool = false, _ body: (PanelHome) async throws -> Void
) async throws {
    let home = try await PanelHome(at: time, areas: areas, state: state, mergedPrs: mergedPrs)
    do {
        try await body(home)
    } catch {
        await home.finish()
        throw error
    }
    await home.finish()
}

@MainActor
@Suite("the Daily update panel", .testTimeLimit)
struct DailyUpdatePanelTests {
    @Test func oneTabPerAreaThatIsOn() async throws {
        let off = WorkArea(id: "a3", on: false, name: "Gamma")
        try await withHome(areas: [alpha, off, beta]) { home in
            expectEqual(home.model.shown, .tabs)
            expectEqual(home.model.snapshot?.tabs.map(\.id), ["a1", "a2"])
            expectEqual(home.model.snapshot?.tabs.map(\.name), ["Alpha", "Beta"])
            // The first tab that is not sent shows first.
            expectEqual(home.model.shownTab?.id, "a1")
        }
    }

    // A draft from the picked repositories: the evidence of the sentence the user is in, what isn't
    // in the draft, and a piece that's left out and comes back with Undo.
    @Test func theEvidenceFollowsTheSentence() async throws {
        var merged = Piece(keys: ["ticket:A-1"], kind: .work, area: "a1", what: "Renew a loan")
        merged.facts.merged = Fact(.yes, "PR #91")
        merged.links = [PieceLink(label: "PR #91", url: "https://github.com/example/shop/pull/91")]
        let other = Piece(keys: ["b"], kind: .work, area: "a1", what: "A tidy-up")
        let sentences = [
            DraftSentence(id: "1", heading: 0, text: "Renewals are merged.", work: [merged.id]),
            DraftSentence(id: "2", heading: 1, text: "Nothing", work: []),
        ]
        let template = DraftTemplate(DailySettings.defaultTemplate)
        var state = DailyState(marks: .fresh("2026-11-18"))
        state.apply(
            run: [
                DailyAreaResult(
                    id: "a1", moved: true, items: [], draft: template.draft(sentences),
                    work: AreaWork(pieces: [merged, other], sentences: sentences))
            ], unplaced: [], at: november(18, 7, 58), readTo: november(18, 7, 58))
        let file = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        try await withHome(areas: [alpha], state: file) { home in
            let model = home.model
            let tab = try #require(model.shownTab)
            let plain = tab.draft.replacing("**", with: "")
            @MainActor func caret(_ words: String) throws {
                let range = try #require(plain.range(of: words))
                let offset = plain.distance(from: plain.startIndex, to: range.lowerBound)
                model.caret(at: offset + 1, in: plain, of: "a1")
            }
            #expect(model.place(in: tab) == nil)
            expectEqual(model.shownPieces(tab).map(\.what), ["Renew a loan"])
            expectEqual(model.otherPieces(tab).map(\.what), ["A tidy-up"])
            try caret("Nothing")
            #expect(model.shownPieces(tab).isEmpty)
            try caret("Renewals")
            expectEqual(model.shownPieces(tab).map(\.what), ["Renew a loan"])
            expectEqual(model.fact(merged.facts.merged), "Yes (PR #91)")
            expectEqual(model.fact(merged.facts.released), "Not known")
            let begun = Fact(.unknown, "your commits", at: november(18, 7, 0))
            expectEqual(model.fact(begun), "Not known (your commits)")
            // Only what something is known about is listed.
            expectEqual(DailyEvidence.known(of: merged), [.merged])
            #expect(DailyEvidence.known(of: other).isEmpty)
            var started = other
            started.facts.implemented = begun
            expectEqual(DailyEvidence.known(of: started), [.implemented])
            model.leaveOut(merged.id, of: "a1")
            expectEqual(model.shownTab?.draft.contains("Renewals"), false)
            expectEqual(model.otherPieces(try #require(model.shownTab)).count, 2)
            model.undoChange("a1")
            expectEqual(model.shownTab?.draft, tab.draft)
            // A sent draft is only looked at.
            model.markSent("a1")
            #expect(!model.canChange(try #require(model.shownTab)))
        }
    }

    // A note leads to the evidence, goes when it's closed, and is in nothing that leaves the panel.
    @Test func aNoteStaysInThePanel() async throws {
        var open = Piece(keys: ["ticket:A-1"], kind: .work, area: "a1", what: "Renew a loan")
        open.facts.merged = Fact(.no, "PR #91")
        let other = Piece(keys: ["b"], kind: .work, area: "a1", what: "A tidy-up")
        let sentences = [
            DraftSentence(id: "1", heading: 0, text: "Renewals are merged.", work: [open.id]),
            DraftSentence(id: "2", heading: 0, text: "I've tidied up.", work: [other.id]),
        ]
        let draft = DraftTemplate(DailySettings.defaultTemplate).draft(sentences)
        var state = DailyState(marks: .fresh("2026-11-18"))
        state.apply(
            run: [
                DailyAreaResult(
                    id: "a1", moved: true, items: [], draft: draft,
                    work: AreaWork(pieces: [open, other], sentences: sentences))
            ], unplaced: [], at: november(18, 7, 58), readTo: november(18, 7, 58))
        let file = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        for closes in [true, false] {
            try await withHome(areas: [alpha], state: file) { home in
                let model = home.model
                let tab = try #require(model.shownTab)
                let note = try #require(model.notes(tab).first)
                expectEqual(note.text, "The PR is still open.")
                model.inspect(note, of: "a1")
                expectEqual(model.shownPieces(tab).map(\.id), [open.id])
                model.copy("a1")
                expectEqual(home.clipboard.texts, [draft])
                expectEqual(home.clipboard.htmls, [DailyMarkup.html(draft)])
                if closes { model.closeNote(note, of: "a1") } else { model.markSent("a1") }
                let after = try #require(model.shownTab)
                #expect(model.notes(after).isEmpty && after.draft == draft)
            }
        }
    }

    @Test func anUnsentTabHasAMarker() async throws {
        let state = stateFile(["a1": view("One"), "a2": view("Two")], sent: ["a2"])
        try await withHome(state: state) { home in
            let tabs = try #require(home.model.snapshot?.tabs)
            expectEqual(tabs.map { home.model.marker($0) }, [true, false])
            expectEqual(home.model.shownTab?.id, "a1")
            home.model.markSent("a1")
            let after = try #require(home.model.snapshot?.tabs)
            expectEqual(after.map { home.model.marker($0) }, [false, false])
            expectEqual(home.model.sentText(after[0]), "Sent at 08:00")
            // The tab stays after its mark.
            expectEqual(home.model.shownTab?.id, "a1")
        }
        // A day that is not due has no marker.
        try await withHome(at: november(21, 8, 0)) { home in
            let tabs = try #require(home.model.snapshot?.tabs)
            #expect(tabs.allSatisfy { !home.model.marker($0) })
            #expect(home.model.dueText == nil)
            #expect(home.model.skipAction == nil)
        }
    }

    @Test func redoAsksFirstForAChangedDraft() async throws {
        let state = stateFile(["a1": view("Mine", edited: true), "a2": view("Two")])
        try await withHome(state: state) { home in
            home.service.start()
            await home.model.redo("a1")
            expectEqual(home.asked, [DailyUpdatePanelModel.redoText])
            #expect(home.service.manual == nil)
            expectEqual(home.model.snapshot?.tabs.first?.draft, "Mine")
            // A draft that the user did not change runs with no question.
            await home.model.redo("a2")
            expectEqual(home.asked.count, 1)
            let run = try #require(home.service.manual)
            await run.value
            expectEqual(home.model.snapshot?.failure?.text, FailureCode.nothingToRead.text())
            // A yes runs the Redo.
            home.answer = true
            await home.model.redo("a1")
            expectEqual(home.asked.count, 2)
            #expect(home.service.manual != nil)
            await home.service.manual?.value
        }
    }

    @Test func copyGivesStandardMarkdown() async throws {
        let state = stateFile(["a1": view("**Daily update**\n** Done **")])
        try await withHome(state: state) { home in
            home.model.copy("a1")
            // A bold part with white space at its edge is standard Markdown again.
            expectEqual(home.clipboard.texts, ["**Daily update**\n **Done** "])
            expectEqual(home.model.copied, "a1")
            await home.clock.waitForSleepers(1)
            home.clock.advance(by: DailyUpdatePanelModel.copiedTime)
            await home.model.copiedTask?.value
            #expect(home.model.copied == nil)
            // A tab with no draft copies nothing.
            home.model.copy("a2")
            expectEqual(home.clipboard.texts.count, 1)
        }
    }

    // After a failed run, the draft that shows can be yesterday's. Copying today's keeps it for the
    // day, and one of an earlier day makes way.
    @Test func aDraftOfAnEarlierDayHasItsDay() async throws {
        let read = [("a1", november(17, 9, 30)), ("a2", november(18, 7, 30))]
            .map { "\"\($0)\": \(milliseconds($1))" }.joined(separator: ",")
        let state = stateFile(["a1": view("One"), "a2": view("Two")])
            .replacing(#""lastSent":{}"#, with: #""lastSent":{},"readTo":{\#(read)}"#)
        try await withHome(state: state) { home in
            let tabs = try #require(home.model.snapshot?.tabs)
            expectEqual(tabs.map { home.model.oldDraftText($0) != nil }, [true, false])
            expectEqual(home.model.oldDraftText(tabs[0])?.contains("09:30"), true)
            for tab in tabs { home.model.copy(tab.id) }
            expectEqual(home.clipboard.texts, ["One", "Two"])
            expectEqual(
                tabs.map { home.store.state.areas[$0.id]?.copied }, [false, true])
        }
    }

    // A list and its bold headings come out as they went in: through the editor, after a word that
    // the user adds, and on the clipboard, which gets the text and the same as HTML.
    @Test func aListIsCopiedAsItIs() async throws {
        UITestApp.prepare()
        let headings = DraftTemplate("**What's moved**\n**What's next**")
        let items = ["Refunds are out.", "Fines are in review."].enumerated().map { index, text in
            DraftSentence(id: "\(index)", heading: 0, isItem: true, text: text, work: ["w"])
        }
        let draft = headings.draft(
            items + [DraftSentence(id: "n", heading: 1, text: "Nothing", work: [])])
        let list = "**What's moved**\n- Refunds are out.\n- Fines are in review.\n"
        expectEqual(draft, list + "**What's next**\nNothing")

        let editor = DraftEditor.makeTextView()
        let font = NSFont.systemFont(ofSize: 12)
        DraftEditor.update(editor, draft: draft, font: font, boldFont: .boldSystemFont(ofSize: 12))
        editor.insertText(
            " yet", replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
        let edited = DraftEditor.markdown(of: editor.attributedString())
        expectEqual(edited, draft + " yet")

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try await withHome(state: stateFile(["a1": view(edited)])) { home in
            home.model.copy("a1")
            let html = try #require(home.clipboard.htmls.first)
            WorkspaceClipboard(board).write(home.clipboard.texts[0], html: html)
        }
        expectEqual(board.string(forType: .string), edited)
        expectEqual(
            board.string(forType: .html)?.contains(
                "<ul><li>Refunds are out.</li><li>Fines are in review.</li></ul>"), true)
        expectEqual(board.pasteboardItems?.map(\.types), [[.string, .html]])
    }

    @Test func sendIsOffWithItsTip() async throws {
        try await withHome { home in
            let tabs = try #require(home.model.snapshot?.tabs)
            let buttons = tabs.map(home.model.buttons)
            expectEqual(buttons.map(\.sendLabel), ["Send to #team", "Send"])
            #expect(buttons.allSatisfy { !$0.send })
            #expect(
                buttons.allSatisfy {
                    $0.sendTip == "Sending comes with the Slack app. For now, copy the draft."
                })
        }
    }

    // Redo and Refresh are off while a run goes. Copy needs a draft. Mark as sent stays on.
    @Test func theButtonsFollowTheRun() async throws {
        let state = stateFile(["a1": view("One")])
        try await withHome(state: state, mergedPrs: true) { home in
            home.service.start()
            let tabs = try #require(home.model.snapshot?.tabs)
            #expect(home.model.canRefresh)
            expectEqual(tabs.map { home.model.buttons($0).redo }, [true, true])
            expectEqual(tabs.map { home.model.buttons($0).copy }, [true, false])
            expectEqual(tabs.map { home.model.buttons($0).markSent }, [true, true])
            // The run waits in gh. The stop at the end of the test cancels it.
            home.gh.hold()
            home.model.refresh()
            await home.gh.held.wait(for: "the held gh of the run")
            expectEqual(home.model.snapshot?.isRunning, true)
            #expect(!home.model.canRefresh)
            let running = home.model.buttons(tabs[0])
            #expect(!running.redo)
            #expect(running.copy)
            #expect(running.markSent)
            #expect(!running.send)
        }
    }

    // Half a line in "Add item" is still there after a run, another tab and a
    // close of the panel. It's in no text before it's added, and then the field is empty.
    @Test func whatIsTypedWaitsUntilItIsAdded() async throws {
        let words = "Called the supplier"
        let sentences = [DraftSentence(id: "1", heading: 0, text: "Renewals work.", work: ["w"])]
        let draft = DraftTemplate(DailySettings.defaultTemplate).draft(sentences)
        let work = AreaWork(
            pieces: [Piece(keys: ["w"], kind: .work, what: "Renewals")], sentences: sentences)
        var state = DailyState(marks: .fresh("2026-11-18"))
        state.apply(
            run: ["a1", "a2"].map {
                DailyAreaResult(id: $0, moved: true, items: [], draft: draft, work: work)
            }, unplaced: [], at: november(18, 7, 58), readTo: november(18, 7, 58))
        let file = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        try await withHome(state: file, mergedPrs: true) { home in
            let model = home.model
            home.service.start()
            model.typeMissed(words, in: "a1")
            home.gh.hold()
            model.refresh()
            await home.gh.held.wait(for: "the held gh of the run")
            let running = try #require(model.shownTab)
            #expect(model.snapshot?.isRunning == true && !model.canAddMissed(running))
            model.addMissed(to: running)
            model.choose("a2")
            #expect(model.missedText("a2").isEmpty)
            model.panelClosed()
            model.choose("a1")
            expectEqual(model.missedText("a1"), words)

            home.gh.release()
            let ends = Observations { model.snapshot?.isRunning }
            for await isRunning in ends where isRunning == false { break }
            expectEqual(model.missedText("a1"), words)
            model.copy("a1")
            expectEqual(home.clipboard.texts.last?.contains(words), false)

            let tab = try #require(model.shownTab)
            try #require(model.canAddMissed(tab))
            model.addMissed(to: tab)
            expectEqual(model.shownTab?.draft.contains(words), true)
            #expect(model.missedText("a1").isEmpty)
        }
    }

    @Test func noAreaShowsTheSettingsButton() async throws {
        let off = WorkArea(id: "a3", on: false, name: "Gamma")
        try await withHome(areas: [off]) { home in
            expectEqual(home.model.shown, .noArea)
            home.model.openSettings()
            expectEqual(home.settingsOpened, 1)
        }
        // With no service, the panel says why, or shows nothing while the service starts.
        let reason = Reason()
        let model = DailyUpdatePanelModel(
            service: { nil }, unavailable: { reason.text }, links: DailyPanelLinks(),
            clock: ManualClock(), now: Date.init, zone: .gmt)
        expectEqual(model.shown, .starting)
        reason.text = DailyUpdateService.noClaudeText
        expectEqual(model.shown, .unavailable(DailyUpdateService.noClaudeText))
    }

    @Test func aFailedRunKeepsMarkAsSentOn() async throws {
        let at = milliseconds(november(18, 7, 30))
        let state = stateFile(
            ["a1": view("One")], lastRun: #"{"at":\#(at),"ok":false,"failure":"no-user"}"#)
        try await withHome(state: state) { home in
            let snapshot = try #require(home.model.snapshot)
            expectEqual(snapshot.failure?.text, FailureCode.noUser.text())
            expectEqual(home.model.statusText, "Couldn't write the drafts")
            #expect(home.model.refreshText == nil)
            expectEqual(home.model.skipAction, .skip)
            // The buttons of the day stay on after the failure.
            let buttons = home.model.buttons(try #require(snapshot.tabs.first))
            #expect(buttons.markSent)
            #expect(buttons.sent == nil)
            #expect(buttons.redo)
            #expect(home.model.canRefresh)
            home.model.markSent("a1")
            expectEqual(home.model.snapshot?.tabs.first?.sentAt, november(18, 8, 0))
            home.model.undoSent("a1")
            home.model.skipToday()
            expectEqual(home.model.skipAction, .undo)
            expectEqual(home.model.snapshot?.tabs.allSatisfy { !home.model.marker($0) }, true)
            home.model.undoSkip()
            expectEqual(home.model.skipAction, .skip)
        }
    }

    @Test func onlyAnHttpsItemLinkOpens() async throws {
        let items = """
            [{"kind":"ticket","id":"T-1","title":"Safe","url":"https://board.example.com/T-1"},\
            {"kind":"ticket","id":"T-2","title":"Plain","url":"http://board.example.com/T-2"},\
            {"kind":"ticket","id":"T-3","title":"Script","url":"javascript:alert(1)"},\
            {"kind":"pr","id":"PR-4","title":"No link"}]
            """
        let state = stateFile(["a1": view("One", items: items)])
        try await withHome(state: state) { home in
            let list = try #require(home.model.snapshot?.tabs.first?.items)
            let opens = list.map { DailyUpdatePanelModel.link(of: $0) != nil }
            expectEqual(opens, [true, false, false, false])
            for item in list.dropFirst() { #expect(home.model.open(item) == nil) }
            await home.model.open(list[0])?.value
            expectEqual(home.opener.calls, [.browse("https://board.example.com/T-1")])
        }
    }

    @Test func theStatusLineTellsTheDay() async throws {
        let at = milliseconds(november(18, 7, 30))
        let unplaced = #"[{"kind":"ticket","id":"T-9","title":"Lost"}]"#
        let state = stateFile(
            ["a1": view("One")], lastRun: #"{"at":\#(at),"ok":true}"#, unplaced: unplaced)
        try await withHome(state: state) { home in
            expectEqual(home.model.dueText, "Due 10:00")
            expectEqual(home.model.refreshText, "Updated 07:30")
            expectEqual(home.model.unplacedText, "1 ticket fits no area")
            #expect(!home.model.showsUnplaced)
            home.model.toggleUnplaced()
            #expect(home.model.showsUnplaced)
            // A click on a reminder asks for a tab.
            home.model.show(area: "a2")
            expectEqual(home.model.shownTab?.id, "a2")
        }
    }

    // The editor shows the draft again only for a new draft or a new font, so a change of the
    // user keeps its caret.
    @Test func theEditorShowsADraftAgainOnlyWhenItChanged() {
        let draft = "**Done** today"
        let again = DailyUpdatePanelModel.showsDraftAgain
        #expect(!again(draft, draft, false))
        #expect(again("New", draft, false))
        #expect(again(draft, draft, true))
    }

    // The open run follows the service: a panel that got its body before the service started
    // runs the drafts when the service comes. A body that went before runs nothing: its wait
    // ends with the body, so the service that comes later gets no open from it.
    @Test func theOpenRunWaitsForTheService() async throws {
        UITestApp.prepare()
        try await withHome { home in
            home.service.start()
            let holder = ServiceHolder()
            let model = DailyUpdatePanelModel(
                service: { holder.service }, unavailable: { nil }, links: DailyPanelLinks(),
                clock: home.clock, now: { november(18, 8, 0) }, zone: .gmt)
            let panels = DailyUpdatePanels(model: model)
            _ = panels.body(for: .dailyUpdate)
            let gone = try #require(panels.opening)
            panels.releaseBody(for: .dailyUpdate)
            #expect(panels.opening == nil)
            holder.service = home.service
            await gone.value
            #expect(home.service.manual == nil)
            #expect(home.service.snapshot.failure == nil)
            // A new body of the panel with the service there runs the open.
            _ = panels.body(for: .dailyUpdate)
            let opening = try #require(panels.opening)
            await opening.value
            await home.service.manual?.value
            expectEqual(home.service.snapshot.failure?.text, FailureCode.nothingToRead.text())
        }
    }

    // The editor has its own undo. The same draft from the service keeps the text and its undo.
    // A new draft clears the undo, so Cmd+Z never acts on the text of an earlier draft.
    @Test func aNewDraftClearsTheUndoOfTheEditor() {
        UITestApp.prepare()
        let font = NSFont.systemFont(ofSize: 12)
        let bold = NSFont.boldSystemFont(ofSize: 12)
        let edits = Edits()
        let editor = DraftEditor(draft: "**Done** today", font: font, boldFont: bold) {
            edits.texts.append($0)
        }
        let coordinator = editor.makeCoordinator()
        let view = DraftEditor.makeTextView()
        view.delegate = coordinator
        DraftEditor.update(view, draft: editor.draft, font: font, boldFont: bold)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        window.contentView?.addSubview(view)
        #expect(window.makeFirstResponder(view))
        view.insertText(" now", replacementRange: view.selectedRange())
        expectEqual(edits.texts.last, "**Done** today now")
        expectEqual(view.undoManager?.canUndo, true)
        DraftEditor.update(view, draft: "**Done** today now", font: font, boldFont: bold)
        expectEqual(view.string, "Done today now")
        expectEqual(view.undoManager?.canUndo, true)
        DraftEditor.update(view, draft: "New", font: font, boldFont: bold)
        expectEqual(view.string, "New")
        expectEqual(view.undoManager?.canUndo, false)
        view.insertText("!", replacementRange: view.selectedRange())
        view.undoManager?.undo()
        expectEqual(view.string, "New")
    }

    // A refresh ends while the user types. The next words go where they were typing and not to the
    // end, which is under the last heading.
    @Test func aRefreshLeavesTheCaretWhereItWas() throws {
        UITestApp.prepare()
        let font = NSFont.systemFont(ofSize: 12)
        let view = DraftEditor.makeTextView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(view)
        func show(_ text: String) {
            DraftEditor.update(view, draft: text, font: font, boldFont: font)
        }
        func typeAfter(_ words: String, _ more: String) throws {
            let range = (view.string as NSString).range(of: words)
            try #require(range.location != NSNotFound)
            view.setSelectedRange(NSRange(location: NSMaxRange(range), length: 0))
            view.insertText(more, replacementRange: view.selectedRange())
        }
        show("Moved\nReminders are up. I did the fines\n\nNext\nNothing")
        #expect(window.makeFirstResponder(view))
        try typeAfter("I did the fines", ", and")
        show("Moved\nReminders are merged now. I did the fines, and\n\nNext\nSend the texts")
        view.insertText(" more", replacementRange: view.selectedRange())
        expectEqual(
            view.string,
            "Moved\nReminders are merged now. I did the fines, and more\n\nNext\n"
                + "Send the texts")
        // What stood before the caret is gone, so what came after it says where.
        let caret = DraftTextView.caret
        let rest = "The rest of it is still here."
        expectEqual(caret(5, "Old. " + rest, rest), 0)
        #expect(caret(3, "One", "Two") == 3 && caret(0, "One", "Two") == 0)
    }

    // The space above a heading and the indent of a list item follow what the user types, and the
    // text, the caret and the undo are as they'd be without them.
    @Test func headingsAndListsHaveTheirSpace() throws {
        UITestApp.prepare()
        let font = NSFont.systemFont(ofSize: 13)
        let view = DraftEditor.makeTextView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(view)
        let draft = "**Daily update**\n**What's moved**\n- Fines are out.\n\n**Next**\nNothing"
        DraftEditor.update(view, draft: draft, font: font, boldFont: .boldSystemFont(ofSize: 13))
        #expect(window.makeFirstResponder(view))
        func style(_ words: String) throws -> NSParagraphStyle {
            let place = (view.string as NSString).range(of: words).location
            try #require(place != NSNotFound)
            let style = view.textStorage?.attribute(
                .paragraphStyle, at: place, effectiveRange: nil)
            return try #require(style as? NSParagraphStyle)
        }
        try expectEqual(style("Daily update").paragraphSpacingBefore, 0)
        try expectEqual(style("What's moved").paragraphSpacingBefore, 10)
        try expectEqual(style("Next").paragraphSpacingBefore, 0)
        #expect(try style("Fines").headIndent > 0 && style("Nothing").headIndent == 0)
        expectEqual(DraftEditor.markdown(of: view.attributedString()), draft)

        // A new item in the list, and back again.
        let end = NSMaxRange((view.string as NSString).range(of: "Fines are out."))
        view.setSelectedRange(NSRange(location: end, length: 0))
        view.insertText("\n", replacementRange: view.selectedRange())
        view.insertText("Search", replacementRange: view.selectedRange())
        try expectEqual(style("Search").headIndent, 0)
        view.setSelectedRange(NSRange(location: end + 1, length: 0))
        view.insertText("- ", replacementRange: view.selectedRange())
        #expect(try style("Search").headIndent > 0)
        expectEqual(view.selectedRange(), NSRange(location: end + 3, length: 0))
        expectEqual(
            DraftEditor.markdown(of: view.attributedString()),
            draft.replacing("are out.", with: "are out.\n- Search"))
        while view.undoManager?.canUndo == true { view.undoManager?.undo() }
        expectEqual(DraftEditor.markdown(of: view.attributedString()), draft)
        try expectEqual(style("What's moved").paragraphSpacingBefore, 10)
    }

    // The editor shows a bold part bold with no stars, and gives Markdown back.
    @Test func theEditorShowsBoldAndGivesMarkdownBack() {
        let font = NSFont.systemFont(ofSize: 12)
        let bold = NSFont.boldSystemFont(ofSize: 12)
        let text = DraftEditor.attributed("**Done** today\nNext", font: font, boldFont: bold)
        expectEqual(text.string, "Done today\nNext")
        expectEqual(text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, bold)
        expectEqual(text.attribute(.font, at: 5, effectiveRange: nil) as? NSFont, font)
        expectEqual(DraftEditor.markdown(of: text), "**Done** today\nNext")
        // Text typed after the bold part keeps its attribute, so it is bold too.
        let typed = NSMutableAttributedString(attributedString: text)
        let attributes = typed.attributes(at: 3, effectiveRange: nil)
        typed.insert(NSAttributedString(string: " all", attributes: attributes), at: 4)
        expectEqual(DraftEditor.markdown(of: typed), "**Done all** today\nNext")
    }
}
