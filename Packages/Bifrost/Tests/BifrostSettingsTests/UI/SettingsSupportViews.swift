import AppKit
import BifrostFoundation
import BifrostKeyboard
import BifrostLook
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostSettings

// The parts of the tests of Settings: a settings store in a temporary folder, and the open model
// with a window that is only noted. The model records each text that it tells a screen reader. A
// test of Live details or Skills gives the live model of its controls (LiveParts).
@MainActor
final class SettingsParts {
    let folder: TemporaryFolder
    let store: SettingsStore
    let model: SettingsModel
    var said: [String] = []
    // True while the window would show.
    private(set) var isOpen = false
    private(set) var shows = 0

    // steps: the steps of the safe write, so a test can hold a write (WriteGate).
    init(steps: WriteSteps = .system, live: LiveModel = LiveModel()) async throws {
        folder = try TemporaryFolder()
        store = await SettingsStore.open(
            file: folder.url.appending(path: "settings.json"), log: Recorder<StoreEvent>(),
            steps: steps)
        model = SettingsModel(store: store, live: live)
        model.announce = { [unowned self] in said.append($0) }
        model.showWindow = { [unowned self] in
            isOpen = true
            shows += 1
        }
        model.closeWindow = { [unowned self] in
            isOpen = false
            model.windowClosed()
        }
        model.open()
    }

    deinit { folder.remove() }
}

// Every row of one part of Settings, one under the other, as their pages draw them.
struct SectionRows: View {
    let model: SettingsModel
    let section: SettingsSection

    private var rows: [SettingsRow] {
        SettingsRow.all.filter { row in
            model.exists(row) && row.ids.contains { $0.section == section }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows, id: \.self) { SettingsRowView(model: model, row: $0) }
        }
        .environment(
            \.settingsPage,
            SettingsPageContext(navigator: model.navigator, style: PanelStyle(model)))
    }
}

// The draft of the field for a new slash command, as Slash commands in Settings saves it.
@MainActor
func slashDraft(_ model: SettingsModel) -> (String) -> TextSave {
    SlashSection.draftSave(model)
}

// The row of the field for a new slash command.
let newSlashRow = SlashSection.newRow

// A page of Settings in a window that is never ordered front.
@MainActor
final class ShownSettings {
    let parts: SettingsParts
    let window: NSWindow
    private(set) var host: NSHostingView<SettingsPageView>
    // A view outside the page that can take the focus.
    let other = NSTextField(string: "")

    init(
        _ page: SettingsPage = .general, steps: WriteSteps = .system,
        live: LiveModel = LiveModel()
    ) async throws {
        UITestApp.prepare()
        parts = try await SettingsParts(steps: steps, live: live)
        window = KeyTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 600), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 720, height: 600))
        host = NSHostingView(rootView: SettingsPageView(model: parts.model, page: page))
        other.frame = NSRect(x: 0, y: 560, width: 200, height: 22)
        window.contentView?.addSubview(other)
        parts.model.endEditing = { [weak window] in _ = window?.makeFirstResponder(nil) }
        parts.model.navigator.pick(page)
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: 720, height: 540)
        window.contentView?.addSubview(host)
        host.layoutSubtreeIfNeeded()
    }

    var store: SettingsStore { parts.store }
    var model: SettingsModel { parts.model }

    // A key event of a US keyboard for this window.
    func key(_ id: String, _ mods: Set<USKeyboard.Mod> = [], down: Bool = true) -> NSEvent? {
        USKeyboard.keyEvent(down: down, id: id, mods: mods, isRepeat: false, window: window)
    }

    // The text field of the page with the accessibility label, after SwiftUI made it.
    func field(_ label: String, sourceLocation: SourceLocation = #_sourceLocation) async
        -> NSTextField?
    {
        var found: NSTextField?
        await render(host, sourceLocation: sourceLocation) {
            found = SettingsFieldTests.textFields(in: host).first {
                $0.accessibilityLabel() == label
            }
            return found != nil
        }
        return found
    }

    // Replace the text of the field with the text, as the user types it. The result is the field
    // editor.
    @discardableResult
    func type(_ text: String, into field: NSTextField) -> NSTextView? {
        #expect(window.makeFirstResponder(field))
        guard let editor = window.firstResponder as? NSTextView else {
            Issue.record("The field does not edit.")
            return nil
        }
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        return editor
    }

    // The key recorder of the page, after SwiftUI made it, or nil.
    var recorder: KeyRecorderView? {
        var next: [NSView] = [host]
        while let view = next.popLast() {
            if let recorder = view as? KeyRecorderView { return recorder }
            next += view.subviews
        }
        return nil
    }

    func close() { window.close() }
}

// A window that acts as the key window, so its text views have an input context. The tests never
// order it front. A picture of it is taken where it is, with the colours of a key window.
final class KeyTestWindow: NSWindow, SnapshotScaled {
    override var backingScaleFactor: CGFloat { CGFloat(Snapshot.scale) }
    override var isKeyWindow: Bool { true }
}

// Let SwiftUI apply the changes of the model to the views under the view until the condition is
// true: SwiftUI updates its views in turns of the run loop. The wait lays out the views and
// checks the condition, then it suspends for 10 ms (waitUntil). During the suspension the run
// loop turns, and the other jobs of the main actor run. The wait has a limit on the real clock.
// At the limit it records an issue at the line of the caller and gives false.
//
// Do not run the run loop in this wait. A nested run of the run loop in a job of the main queue
// does not run the other jobs of the main queue, so each other test that uses the main actor
// stops until the condition is true.
//
// SwiftUI updates the AppKit view of a view (NSViewRepresentable) only when the values of the
// view change. Until AttributeGraph has the compare layout of a type of view, it counts each
// update as a change, and it makes that layout in the background. So the first update of a type
// in a test run can update an AppKit view whose values did not change, and a later one does not.
// A test that needs such an update passes only when it runs first. With AG_ASYNC_LAYOUTS=0 in the
// environment, AttributeGraph makes each layout at once, so each test sees the later behaviour.
@MainActor
@discardableResult
func render(
    _ view: NSView, within limit: Duration = testWaitLimit,
    sourceLocation: SourceLocation = #_sourceLocation, until condition: () -> Bool
) async -> Bool {
    await waitUntil(within: limit, sourceLocation: sourceLocation) {
        view.layoutSubtreeIfNeeded()
        return condition()
    }
}
