import AppKit
import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostApp
@testable import BifrostLayout
@testable import BifrostLook
@testable import BifrostWindows

// The switch between the panels and the Fixed layout on its own: the canvas and the real dialogs in
// a window that's never ordered front, a list with no services behind it, and the focus noted down
// rather than given. ShellTests has the switch with real chats in the whole window.
@MainActor
private final class SwitchScope {
    let folder: TemporaryFolder
    let store: UIStateStore
    let window: NSWindow
    let layout = WindowLayoutModel(layout: WindowLayout(bounds: LayoutSize(w: 1, h: 1)))
    let canvas: CanvasView
    let dialogs: DialogHost
    let layoutSwitch: LayoutSwitch
    // Every chat that was given the focus.
    private(set) var focused: [SessionID?] = []

    init() async throws {
        UITestApp.prepare()
        folder = try TemporaryFolder()
        store = await UIStateStore.open(
            file: folder.url.appending(path: "ui-state.json"), clock: ManualClock(),
            log: Recorder<StoreEvent>())
        let look = PanelLook()
        let list = SessionListModel.reading(FakeRowSource())
        let selection = SelectionModel(list: list)
        let fixed = FixedLayoutModel(selection: selection, store: store)
        let bodies = PanelBodiesHub(parts: [], look: look, rows: { [] }, waiting: [])
        canvas = CanvasView(model: layout, bodies: bodies, settings: CanvasSettings(blur: .none))
        dialogs = DialogHost(look: look, clock: ManualClock())
        canvas.dialogLayer = dialogs.view
        let content = ShellContentView(sideBar: NSView(), canvas: canvas)
        window = SnapshotWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        content.layoutSubtreeIfNeeded()
        layoutSwitch = LayoutSwitch(
            fixed: fixed,
            sessions: FixedSessionsModel(
                fixed: fixed, list: list, selection: selection, runner: { nil }, look: look,
                menu: { nil }, settingsDot: { nil }, openSettings: {}),
            header: FixedChatHeaderModel(
                fixed: fixed, selection: selection, runner: { nil }, menu: { nil },
                usageDot: { nil }, look: look),
            layout: layout, store: store, canvas: canvas, content: content, bodies: bodies,
            dialogs: dialogs.view, look: look)
        layoutSwitch.focusChat = { [unowned self] in focused.append($0) }
    }

    func finish() async {
        window.close()
        await store.saveNow()
        folder.remove()
    }
}

@MainActor
@Suite("the layout switch", .serialized, .testTimeLimit, .tags(.window))
struct LayoutSwitchTests {
    // The dialog layer moves with the layout, and whoever holds it lets go first, so after a
    // round trip it still sits on top of the canvas. A dialog in Fixed shows over the columns.
    // The view is made once.
    @Test func theDialogLayerMovesWithTheMode() async throws {
        let scope = try await SwitchScope()
        let (layoutSwitch, canvas) = (scope.layoutSwitch, scope.canvas)
        let layer = scope.dialogs.view
        #expect(layer.superview === canvas)
        // A switch to the layout the window already shows does nothing: the layer stays put
        // and the top frame's chat doesn't take the focus.
        let alpha = try #require(SessionID(FakeClaude.alpha.sessionId))
        scope.layout.apply(.open(.chat(alpha)))
        layoutSwitch.set(.panels)
        #expect(scope.focused.isEmpty)
        #expect(layer.superview === canvas)
        #expect(canvas.subviews.last === layer)
        layoutSwitch.set(.fixed)
        let view = try #require(layoutSwitch.view)
        #expect(canvas.dialogLayer == nil)
        #expect(view.dialogLayer === layer)
        #expect(view.subviews.last === layer)
        let text = ConfirmText(title: "Reset all keys", body: "b", confirm: "Reset all keys")
        let answer = Task { await scope.dialogs.confirm(text, openFolder: nil, onBusy: {}) }
        await waitUntil { scope.dialogs.isOpen }
        #expect(layer.superview === view)
        scope.dialogs.escape()
        await expectEqual(answer.value, false)
        layoutSwitch.set(.panels)
        #expect(view.dialogLayer == nil)
        #expect(canvas.dialogLayer === layer)
        #expect(canvas.subviews.last === layer)
        // Back in Panels the top frame's chat has the focus.
        expectEqual(scope.focused, [alpha])
        layoutSwitch.set(.fixed)
        #expect(layoutSwitch.view === view)
        #expect(layer.superview === view)
        layoutSwitch.set(.panels)
        #expect(layer.superview === canvas)
        await scope.finish()
    }
}
