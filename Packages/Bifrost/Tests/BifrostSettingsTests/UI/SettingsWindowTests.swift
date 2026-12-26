// The Settings window (docs/behaviour/settings.md, "The window"). No test orders it front.
import AppKit
import BifrostFoundation
import BifrostKeyboard
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostSettings

@MainActor
@Suite("the Settings window", .serialized, .testTimeLimit, .tags(.window))
struct SettingsWindowTests {
    // What the window asks of the app, which is there before the window is.
    @MainActor
    private final class App {
        var presented = 0
        var asks = false
    }

    @MainActor
    private final class Shown {
        let parts: SettingsParts
        let model: SettingsModel
        let window: SettingsWindow
        private let app = App()
        var presented: Int { app.presented }
        var said: [String] = []
        // Bifrost's own dialog, as the app gives it: one with a button that takes the focus.
        let layer = NSView()
        let answer = NSButton(title: "Cancel", target: nil, action: nil)
        var asks: Bool {
            get { app.asks }
            set { app.asks = newValue }
        }

        init(
            size: NSSize = NSSize(width: 860, height: 620), steps: WriteSteps = .system
        ) async throws {
            UITestApp.prepare()
            parts = try await SettingsParts(steps: steps)
            model = SettingsModel(store: parts.store)
            let (app, answer) = (app, answer)
            layer.addSubview(answer)
            let dialogs = SettingsDialogs(layer: layer, isOpen: { app.asks }) { wanted, _ in
                wanted === answer ? wanted : answer
            }
            window = SettingsWindow(model: model, dialogs: dialogs, remembers: false) { _ in
                app.presented += 1
            }
            model.announce = { [unowned self] in said.append($0) }
            window.window.setContentSize(size)
            model.open()
            window.window.contentView?.layoutSubtreeIfNeeded()
        }

        func close() { window.window.close() }

        // True from the close button to the end of the close.
        var closed = false

        func pressClose() {
            let close = model.closeWindow
            model.closeWindow = { [unowned self] in
                closed = true
                close()
            }
            window.window.performClose(nil)
        }

        func key(_ id: String) throws -> NSEvent {
            try #require(
                USKeyboard.keyEvent(
                    down: true, id: id, mods: [.meta], isRepeat: false, window: window.window))
        }

        var page: NSView? { window.content.pages[model.navigator.page] }
    }

    @Test func theSidebarFollowsThePageAndAPickChangesIt() async throws {
        let s = try await Shown()
        defer { s.close() }
        expectEqual(s.presented, 1)
        let table = s.window.sidebar.table
        // Modules has no host here, so there are seven pages in two groups with one gap.
        expectEqual(table.numberOfRows, 8)
        expectEqual(table.selectedRow, 0)
        table.selectRowIndexes([1], byExtendingSelection: false)
        expectEqual(s.model.navigator.page, .appearance)
        s.model.navigator.open(SettingsTarget(SettingsPage.dailyUpdate))
        #expect(await waitUntil { table.selectedRow == table.numberOfRows - 1 })
        expectEqual(s.model.navigator.page, .dailyUpdate)
    }

    @Test func aSearchShowsResultsAndReturnOpensTheFirst() async throws {
        let s = try await Shown()
        defer { s.close() }
        s.model.navigator.search("snooze")
        s.window.refresh()
        let content = s.window.content
        #expect(!content.results.isHidden)
        expectEqual(s.page?.isHidden, true)
        expectEqual(s.window.sidebar.table.selectedRow, -1)
        expectEqual(s.said.last?.contains("result"), true)
        s.window.sidebar.openChoice()
        s.window.refresh()
        expectEqual(s.model.navigator.marked?.row, .reviews(.pauseTime))
        #expect(content.results.isHidden)
        expectEqual(s.page?.isHidden, false)
        expectEqual(content.back.title, #""snooze""#)
        // Cmd+[ is Back, as the button is.
        #expect(s.window.window.performKeyEquivalent(with: try s.key("[")))
        expectEqual(s.model.navigator.query, "snooze")
        s.model.navigator.search("xyzzy")
        s.window.refresh()
        #expect(!content.results.isHidden)
        expectEqual(s.said.last, #"No settings match "xyzzy"."#)
    }

    @Test func theFootOfTheSidebarCountsWhatIsChanged() async throws {
        let s = try await Shown()
        defer { s.close() }
        let button = s.window.sidebar.changed
        #expect(button.isHidden)
        try await s.parts.store.edit { $0.rowFlash = false }
        s.window.refresh()
        #expect(!button.isHidden && button.title == "1 changed")
        button.performClick(nil)
        s.window.refresh()
        expectEqual(button.state, .on)
        #expect(!s.window.content.results.isHidden)
        expectEqual(s.window.sidebar.table.selectedRow, -1)
        s.model.navigator.pick(.general)
        s.window.refresh()
        expectEqual(button.state, .off)
    }

    // Some rows are drawn by another one, and a result that shows one of those would be empty. A
    // long row is only named, so it can't be.
    @Test func everyRowThatAResultShowsDrawsSomething() async throws {
        let s = try await Shown()
        defer { s.close() }
        let page = SettingsPageContext(
            navigator: s.model.navigator, style: PanelStyle(s.model), isResult: true)
        for row in SettingsRow.all where !row.isLong && s.model.exists(row) {
            let view = SettingsRowView(model: s.model, row: row).environment(\.settingsPage, page)
            await expectEqual(shownLabels(view), [row.name], "\(row.name)")
        }
    }

    // A result is the row itself, and what's typed in it is in the page's own field too.
    @Test func aResultIsTheLiveRow() async throws {
        let s = try await Shown()
        defer { s.close() }
        s.model.navigator.search("font size")
        s.window.refresh()
        let results = s.window.content.results
        #expect(await render(results) { Self.fields(in: results).contains { $0.isEditable } })
        s.model.typed(.general(.font), "Terminal font size").text = "300"
        func shows(_ view: NSView) -> Bool {
            Self.fields(in: view).contains { $0.stringValue == "300" }
        }
        #expect(await render(results) { shows(results) })
        s.model.navigator.pick(.appearance)
        s.window.refresh()
        let page = try #require(s.page)
        #expect(await render(page) { shows(page) })
    }

    // A key that's taken names the other action, and only one recorder listens.
    @Test func aTakenKeyNamesTheOtherAction() async throws {
        let s = try await Shown()
        defer { s.close() }
        s.model.navigator.pick(.keyboard)
        s.window.refresh()
        let open = try #require(KeySlot("open:mod"))
        let section = KeysSection(model: s.model)
        section.startRecording(open)
        let page = try #require(s.page)
        #expect(await render(page) { Self.recorders(in: page).count == 1 })
        let key = try #require(KeyEvent(try s.key("n"), isComposing: false))
        #expect(section.record(key, for: open) == nil)
        expectEqual(s.model.recording?.conflict?.text, "new-session:mod")
        s.model.recording = nil
        s.model.navigator.search("open")
        s.window.refresh()
        section.startRecording(open)
        let results = s.window.content.results
        #expect(await render(results) { Self.recorders(in: results).count == 1 })
        #expect(await render(page) { Self.recorders(in: page).isEmpty })
    }

    private static func views<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> [Kind] {
        view.subviews.flatMap { ($0 as? Kind).map { [$0] } ?? views(kind, in: $0) }
    }

    private static func fields(in view: NSView) -> [NSTextField] {
        views(NSTextField.self, in: view)
    }

    private static func recorders(in view: NSView) -> [KeyRecorderView] {
        views(KeyRecorderView.self, in: view)
    }

    // A page that has shown keeps its view, and with it the scroll place and what's typed.
    @Test func aPageStaysWhenYouLeaveIt() async throws {
        let s = try await Shown()
        defer { s.close() }
        let general = try #require(s.page)
        s.model.navigator.pick(.keyboard)
        s.window.refresh()
        #expect(general.isHidden)
        s.model.navigator.pick(.general)
        s.window.refresh()
        #expect(s.page === general)
        #expect(!general.isHidden)
        s.close()
        s.model.open()
        #expect(s.page === general)
    }

    // Every page draws at the smallest size, and nothing on it is wider than the page.
    @Test func everyPageFitsTheSmallestWindow() async throws {
        let s = try await Shown(size: SettingsWindow.minSize)
        defer { s.close() }
        for page in SettingsPage.allCases where s.model.has(page) {
            s.model.navigator.pick(page)
            s.window.refresh()
            s.window.window.contentView?.layoutSubtreeIfNeeded()
            let host = try #require(s.page)
            #expect(host.frame.width >= 380, "\(page)")
            await render(host) { !Self.scrollViews(in: host).isEmpty }
            for scroll in Self.scrollViews(in: host) {
                let width = scroll.documentView?.frame.width ?? 0
                #expect(width <= scroll.contentView.bounds.width + 1, "\(page)")
            }
        }
        #expect(s.window.window.frame.width <= SettingsWindow.minSize.width + 1)
    }

    static func scrollViews(in view: NSView) -> [NSScrollView] {
        view.subviews.flatMap { ($0 as? NSScrollView).map { [$0] } ?? scrollViews(in: $0) }
    }

    // MARK: - Closing

    // Closing ends the edit of the field you're in and waits for its save, so what you typed is
    // in the file before the window goes.
    @Test func closingEndsTheEditAndWaitsForTheSave() async throws {
        let gate = WriteGate()
        defer { gate.openAll() }
        let s = try await Shown(steps: gate.steps)
        defer { s.close() }
        s.model.navigator.pick(.appearance)
        s.window.refresh()
        let page = try #require(s.page)
        func family() -> NSTextField? {
            Self.fields(in: page).first { $0.accessibilityLabel() == "Terminal font family" }
        }
        await render(page) { family() != nil }
        let field = try #require(family())
        #expect(s.window.window.makeFirstResponder(field))
        let editor = try #require(s.window.window.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(
            "Menlo", replacementRange: NSRange(location: NSNotFound, length: 0))
        s.pressClose()
        try #require(await gate.waitUntilWriting())
        #expect(!s.closed)
        gate.openAll()
        #expect(await waitUntil { s.closed })
        expectEqual(s.parts.store.settings.terminalFont.family, "Menlo")
    }

    // A text that can't be saved stops the first close and shows its row. Closing again closes, and
    // the text is still there the next time.
    @Test func aRefusedTextStopsTheFirstCloseOnly() async throws {
        let s = try await Shown()
        defer { s.close() }
        let slash = SlashSection(model: s.model)
        slash.edit("/compact")
        s.pressClose()
        #expect(await waitUntil { s.model.error(of: SlashSection.newRow) != nil })
        #expect(await waitUntil { !s.model.isSaving })
        #expect(!s.closed)
        expectEqual(s.model.navigator.marked?.row, .slash)
        s.window.window.performClose(nil)
        #expect(await waitUntil { s.closed })
        s.model.open()
        expectEqual(s.model.draftText(SlashSection.draftID), "/compact")
    }

    // A question shows in Bifrost's own dialog over this window. It has to be answered before the
    // window closes, and until then nothing behind it takes the keys.
    @Test func aQuestionHoldsTheWindow() async throws {
        let s = try await Shown()
        defer { s.close() }
        s.model.navigator.open(SettingsTarget(SettingsPage.keyboard), from: nil)
        s.model.navigator.search("snooze")
        s.window.refresh()
        let window = s.window.window
        #expect(s.layer.isDescendant(of: try #require(window.contentView)))
        s.asks = true
        s.pressClose()
        #expect(!s.model.isSaving && !s.closed)
        _ = window.performKeyEquivalent(with: try s.key("f"))
        #expect(window.makeFirstResponder(s.window.sidebar.table))
        #expect(window.firstResponder === s.answer)
        s.asks = false
        #expect(window.performKeyEquivalent(with: try s.key("f")))
        #expect(window.firstResponder !== s.answer)
        window.performClose(nil)
        #expect(await waitUntil { s.closed })
    }

    // MARK: - Pictures

    // With BIFROST_PICTURES=1, what each page looks like, in .build/pictures, for a person to hold
    // against the approved prototype. Taking a picture takes the view out of its window, so each
    // has a window of its own.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
    func pictures() async throws {
        let tall = NSSize(width: 860, height: 900)
        for page in SettingsPage.allCases where page != .modules {
            try await picture("\(page)", tall) { $0.model.navigator.pick(page) }
            try await picture("\(page)-narrow", SettingsWindow.minSize) {
                $0.model.navigator.pick(page)
            }
        }
        try await picture("found", tall) { $0.model.navigator.search("snooze") }
        try await picture("no-match", tall) { $0.model.navigator.search("xyzzy") }
        try await picture("changed", tall) { $0.window.sidebar.changed.performClick(nil) }
        try await picture("linked", tall) {
            $0.model.open(
                SettingsTarget(.reviews(.pauseTime)), from: SettingsOrigin(title: "Reviews") {})
        }
        try await picture("refused", tall) {
            $0.model.navigator.pick(.appearance)
            $0.model.refuse(
                .general(.snap), reason: "Enter a whole number from 0 to 32.", keepsText: true)
        }
        try await picture("laptop", NSSize(width: 1180, height: 760)) {
            $0.model.navigator.pick(.pullRequests)
        }
    }

    private func picture(
        _ name: String, _ size: NSSize, _ prepare: (Shown) -> Void
    ) async throws {
        let s = try await Shown(size: size)
        defer { s.close() }
        try await s.parts.store.edit {
            $0.rowFlash = false
            $0.reviewsWatch = true
            $0.snapDistance = 12
        }
        prepare(s)
        s.window.refresh()
        s.window.accent.isStrong = true
        s.answer.isHidden = true
        try await save(try #require(s.window.window.contentView), name)
    }

    private func save(_ view: NSView, _ name: String) async throws {
        // SwiftUI fills in the rows in a few turns of the run loop.
        for _ in 0..<20 {
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        let image = try #require(Snapshot.image(of: view, background: ThemeTokens.bg.nsColor))
        let folder = try Repo.root().appending(path: ".build/pictures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(to: folder.appending(path: "settings-\(name).png"))
    }
}
