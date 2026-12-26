// The Fixed layout's view: the boxes and the right column, the middle with its tabs, and when it
// lets go of a body. Each test has its own window, which is never ordered front, with a suspended
// canvas under the view as the shell has it, both on the same FakeBodies.
import AppKit
import BifrostChatTestSupport
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostWindows

// A body that notes each time it starts or stops showing, as a module panel's host tells the hub
// (ModulePanelHost): it shows while it's in a window and nothing around it is hidden. The hub
// detaches a module none of whose panels shows and draws it again from a snapshot once one does.
private final class ShowingBody: NSView {
    private(set) var reports: [Bool] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        report()
    }

    override func viewDidHide() {
        super.viewDidHide()
        report()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        report()
    }

    private func report() {
        let shown = window != nil && !isHiddenOrHasHiddenAncestor
        if reports.last != shown { reports.append(shown) }
    }
}

@MainActor
@Suite("the Fixed layout view", .serialized, .testTimeLimit, .tags(.window))
struct FixedLayoutViewTests {
    // The view on a list with the rows s1, s2 and s3, a UI store in a new folder and a canvas
    // that fills the window. The model's changes go to the view, as the shell's do in Fixed.
    @MainActor
    private final class Fixture {
        let rows = FakeRowSource()
        let selection: SelectionModel
        let folder: TemporaryFolder
        let store: UIStateStore
        let window: NSWindow
        let layout = WindowLayoutModel(layout: WindowLayout(bounds: LayoutSize(w: 1, h: 1)))
        let bodies = FakeBodies()
        let canvas: CanvasView
        let look = PanelLook()
        let model: FixedLayoutModel
        let sessions = NSView()
        let header = NSView()
        let view: FixedLayoutView

        init(size: CGSize = CGSize(width: 1200, height: 800)) async throws {
            UITestApp.prepare()
            rows.apply(ids: [s1, s2, s3])
            selection = SelectionModel(list: .reading(rows))
            folder = try TemporaryFolder()
            store = await UIStateStore.open(
                file: folder.url.appending(path: "ui-state.json"), clock: ManualClock(),
                log: Recorder<StoreEvent>())
            let rect = NSRect(origin: .zero, size: size)
            window = SnapshotWindow(
                contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            bodies.titles = [.dailyUpdate: "Daily update"]
            canvas = CanvasView(model: layout, bodies: bodies, settings: CanvasSettings())
            model = FixedLayoutModel(selection: selection, store: store)
            view = FixedLayoutView(
                model: model, bodies: bodies, layout: layout, look: look, sessions: sessions,
                chatHeader: header)
            layout.onChange = { [weak self] change in self?.canvas.modelChanged(change) }
            model.onChange = { [weak self] in self?.view.update() }
            let content = NSView(frame: rect)
            canvas.frame = rect
            content.addSubview(canvas)
            window.contentView = content
        }

        deinit { folder.remove() }

        // Fixed takes the window as the shell does it: the canvas lets go, the view goes on top
        // and lays out, which gives the model its width, then shows the bodies.
        func enter() {
            canvas.isSuspended = true
            canvas.isHidden = true
            layout.router = model
            view.frame = window.contentView?.bounds ?? .zero
            window.contentView?.addSubview(view)
            view.layoutSubtreeIfNeeded()
            view.update()
        }

        // Back to the panels as the shell does it (LayoutSwitch.leaveFixed): the model stops
        // routing, each tab no frame holds opens as a panel, the front one last so it ends up on
        // top, the middle empties, the view lets go of every body and leaves, and the canvas shows
        // the layout again. The shell shows none of the model's changes once it has stopped
        // routing, so nor does this.
        func leave() {
            let front = model.topPanel
            let tabs = model.opened.filter { $0 != front } + (front.map { [$0] } ?? [])
            layout.router = nil
            for panel in tabs where panel == front || layout.layout.frame(of: panel) == nil {
                layout.apply(.open(panel))
            }
            model.onChange = {}
            model.closeAll()
            view.tearDown()
            view.removeFromSuperview()
            canvas.isHidden = false
            canvas.isSuspended = false
        }

        func session(_ id: String) throws -> SessionID { try #require(SessionID(id)) }

        // A rect in layout units in points at the look's scale.
        func points(_ rect: LayoutRect) -> CGRect { look.metrics.points(rect) }

        // Where a view sits in the Fixed view.
        func place(of shown: NSView) -> CGRect { view.convert(shown.bounds, from: shown) }

        func close() { window.close() }
    }

    @Test func theRightColumnHoldsReviewsUsageAndStatus() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.enter()
        let frames = FixedLayoutRules.frames(in: LayoutSize(w: 1200, h: 800), rightShows: true)
        let boxes = FixedLayoutRules.boxes(in: try #require(frames.right))
        let right = f.view.rightBoxes
        let titles = right.map { $0.titleLabel?.stringValue }
        expectEqual(titles, ["Reviews", "Usage", "Service status"])
        let rects = [boxes.reviews, boxes.usage, boxes.status].map { f.points($0) }
        expectEqual(right.map { $0.frame }, rects)
        expectEqual(f.view.sessionsBox.frame, f.points(frames.sessions))
        expectEqual(f.view.middleBox.frame, f.points(frames.middle))
        #expect(f.view.sessionsBox.titleLabel == nil)
        #expect(f.sessions.superview === f.view.sessionsBox.content)
        for (box, panel) in zip(right, FixedLayoutModel.rightPanels) {
            let body = try #require(f.bodies.views[panel])
            // Under the title bar and inside the border.
            let frame = box.frame
            #expect(body.superview === box.content)
            expectEqual(
                f.place(of: body),
                CGRect(
                    x: frame.minX + 1, y: frame.minY + 29, width: frame.width - 2,
                    height: frame.height - 30))
        }
    }

    @Test func theColumnsFollowTheScale() async throws {
        let f = try await Fixture(size: CGSize(width: 1440, height: 900))
        defer { f.close() }
        f.enter()
        expectEqual(f.model.width, 1440)
        #expect(f.model.rightShows)
        let reviews = try #require(f.bodies.views[.reviews])
        f.look.interfaceScale = 150
        f.view.applyLook()
        f.view.layoutSubtreeIfNeeded()
        // 1440 points are 960 units at 150 %, under the 1052 three columns need.
        expectEqual(f.model.width, 960)
        #expect(!f.model.rightShows)
        #expect(f.view.rightBoxes.allSatisfy { $0.isHidden })
        let frames = FixedLayoutRules.frames(in: LayoutSize(w: 960, h: 600), rightShows: false)
        expectEqual(f.view.sessionsBox.frame, f.points(frames.sessions))
        expectEqual(f.view.middleBox.frame, f.points(frames.middle))
        // Inside, the sessions host sits within the border, which is 1.5 points at 150 %.
        expectEqual(f.place(of: f.sessions), f.view.sessionsBox.frame.insetBy(dx: 1.5, dy: 1.5))
        #expect(reviews.window == nil)
        #expect(f.bodies.released.isEmpty)
    }

    @Test func aFoldKeepsTheRightBodiesUnreleased() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.enter()
        let shown = FixedLayoutModel.rightPanels.compactMap { f.bodies.views[$0] }
        expectEqual(shown.count, 3)
        f.model.toggleRight()
        #expect(f.view.rightBoxes.allSatisfy { $0.isHidden })
        #expect(shown.allSatisfy { $0.window == nil })
        #expect(f.bodies.released.isEmpty)
        let folded = FixedLayoutRules.frames(in: LayoutSize(w: 1200, h: 800), rightShows: false)
        expectEqual(f.view.middleBox.frame, f.points(folded.middle))
        f.model.toggleRight()
        #expect(zip(f.view.rightBoxes, shown).allSatisfy { $1.superview === $0.content })
        #expect(FixedLayoutModel.rightPanels.allSatisfy { f.bodies.made[$0] == 1 })
    }

    @Test func thePickedChatSitsUnderItsHeader() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.enter()
        f.model.pick(s1)
        let body = try #require(f.bodies.views[.chat(f.session(s1))])
        let frames = FixedLayoutRules.frames(in: LayoutSize(w: 1200, h: 800), rightShows: true)
        let middle = f.points(frames.middle)
        #expect(!f.header.isHidden)
        #expect(f.view.tabStrip.isHidden)
        #expect(f.view.emptyMiddle.isHidden)
        expectEqual(
            f.place(of: f.header),
            CGRect(
                x: middle.minX + 1, y: middle.minY + 1, width: middle.width - 2, height: 44))
        expectEqual(
            f.place(of: body),
            CGRect(
                x: middle.minX + 1, y: middle.minY + 45, width: middle.width - 2,
                height: middle.height - 46))
    }

    // A chat that a canvas frame also holds only leaves the window when another pick comes, and
    // back in Panels the frame shows it again. A chat that no frame holds is let go.
    @Test func aNewPickReleasesTheOldChatOnlyWhenNoFrameHoldsIt() async throws {
        let f = try await Fixture()
        defer { f.close() }
        let one = PanelID.chat(try f.session(s1))
        let two = PanelID.chat(try f.session(s2))
        f.layout.apply(.open(one))
        let frame = try #require(f.layout.layout.frame(of: one))
        let body = try #require(f.bodies.views[one])
        f.enter()
        f.model.pick(s1)
        #expect(body.isDescendant(of: f.view))
        f.model.pick(s2)
        #expect(body.superview == nil)
        #expect(f.bodies.released.isEmpty)
        #expect(try #require(f.bodies.views[two]).isDescendant(of: f.view))
        f.model.pick(s3)
        expectEqual(f.bodies.released, [two])
        f.view.tearDown()
        f.view.removeFromSuperview()
        f.canvas.isSuspended = false
        #expect(f.canvas.frameView(frame.id)?.shownBody === body)
        #expect(body.window === f.window)
        expectEqual(f.bodies.made[one], 1)
        #expect(!f.bodies.released.contains(one))
    }

    @Test func aPanelInFrontTakesTheMiddleAndTheTabsShow() async throws {
        let f = try await Fixture()
        defer { f.close() }
        let one = PanelID.chat(try f.session(s1))
        f.bodies.titles[one] = "alpha"
        f.enter()
        f.model.pick(s1)
        let chat = try #require(f.bodies.views[one])
        f.layout.apply(.open(.dailyUpdate))
        let daily = try #require(f.bodies.views[.dailyUpdate])
        let frames = FixedLayoutRules.frames(in: LayoutSize(w: 1200, h: 800), rightShows: true)
        let middle = f.points(frames.middle)
        #expect(!f.view.tabStrip.isHidden)
        // The header stays under the tabs, so the right column's toggle is always in reach.
        #expect(!f.header.isHidden)
        expectEqual(
            f.place(of: f.view.tabStrip),
            CGRect(
                x: middle.minX + 1, y: middle.minY + 1, width: middle.width - 2, height: 28))
        expectEqual(
            f.place(of: f.header),
            CGRect(
                x: middle.minX + 1, y: middle.minY + 29, width: middle.width - 2, height: 44))
        expectEqual(
            f.place(of: daily),
            CGRect(
                x: middle.minX + 1, y: middle.minY + 73, width: middle.width - 2,
                height: middle.height - 74))
        // The chat is out of the window but kept.
        #expect(chat.window == nil)
        #expect(f.bodies.released.isEmpty)
        let tabs = f.view.tabStrip.rootView.tabs
        expectEqual(tabs.map(\.title), ["alpha", "Daily update"])
        expectEqual(tabs.map(\.front), [false, true])
        expectEqual(tabs.map { $0.close == nil }, [true, false])
        // The chat tab brings the same body back, and the Daily update is kept in turn.
        tabs[0].show()
        #expect(chat.isDescendant(of: f.view))
        #expect(daily.window == nil)
        expectEqual(f.bodies.made[one], 1)
        #expect(f.bodies.released.isEmpty)
        // Closing the last tab lets go of its body and the strip goes.
        f.view.tabStrip.rootView.tabs[1].close?()
        expectEqual(f.bodies.released, [.dailyUpdate])
        #expect(f.view.tabStrip.isHidden)
        #expect(!f.header.isHidden)
    }

    // A module tab behind another tab leaves the window, so its host tells the hub it doesn't
    // show and the module stops drawing, and it joins the window again when its tab comes back to
    // the front, where the hub draws it from a snapshot. The body is kept all along, so the
    // module runs on behind the other tab.
    @Test func aModuleTabOutOfFrontLeavesTheWindow() async throws {
        let f = try await Fixture()
        defer { f.close() }
        let module = PanelID.module(id: "notes", panel: "main")
        let body = ShowingBody()
        f.bodies.given[module] = body
        f.bodies.titles[module] = "Notes"
        f.enter()
        f.layout.apply(.open(module))
        #expect(body.isDescendant(of: f.view.middleBox))
        expectEqual(body.reports, [true])
        #expect(f.layout.layout.frame(of: module) == nil)
        f.layout.apply(.open(.dailyUpdate))
        #expect(body.window == nil)
        expectEqual(body.reports, [true, false])
        let tabs = f.view.tabStrip.rootView.tabs
        expectEqual(tabs.map(\.title), [FixedTexts.chatTab, "Notes", "Daily update"])
        tabs[1].show()
        #expect(body.isDescendant(of: f.view.middleBox))
        expectEqual(body.reports, [true, false, true])
        // The chat's tab in front takes it out the same way.
        f.view.tabStrip.rootView.tabs[0].show()
        #expect(body.window == nil)
        expectEqual(body.reports, [true, false, true, false])
        #expect(f.bodies.released.isEmpty)
        // Closing its tab lets go of it, which closes the panel in the hub.
        f.view.tabStrip.rootView.tabs[1].close?()
        expectEqual(f.bodies.released, [module])
    }

    // Leaving Fixed opens each tab no frame holds as a panel, the front one last, so a module's
    // tabs end up in frames of their own with the bodies they had, and the module runs on with
    // nothing made or let go. The front tab's frame is on top.
    @Test func leavingFixedPutsModuleTabsInFrames() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.view.handBack = { [canvas = f.canvas] in canvas.adopt($0, body: $1) }
        let main = PanelID.module(id: "notes", panel: "main")
        let inbox = PanelID.module(id: "notes", panel: "inbox")
        f.enter()
        f.layout.apply(.open(main))
        f.layout.apply(.open(inbox))
        f.layout.apply(.open(.dailyUpdate))
        f.view.tabStrip.rootView.tabs[2].show()
        expectEqual(f.model.front, .panel(inbox))
        let bodies = try [main, inbox].map { try #require(f.bodies.views[$0]) }
        #expect(bodies[0].window == nil)
        f.leave()
        for (panel, body) in zip([main, inbox], bodies) {
            let frame = try #require(f.layout.layout.frame(of: panel))
            expectEqual(frame.panels, [panel])
            #expect(f.canvas.frameView(frame.id)?.shownBody === body)
            #expect(body.window === f.window)
            expectEqual(f.bodies.made[panel], 1)
        }
        expectEqual(f.layout.layout.topFrame?.active, inbox)
        #expect(f.layout.layout.frame(of: .dailyUpdate) != nil)
        // Only the right column's bodies, which no frame holds, are let go.
        expectEqual(f.bodies.released, [PanelID.reviews, .usageHud, .serviceStatus].sorted())
    }

    @Test func tearDownReleasesWhatTheLayoutDoesNotHold() async throws {
        let f = try await Fixture()
        defer { f.close() }
        let one = PanelID.chat(try f.session(s1))
        f.layout.apply(.open(.reviews))
        f.layout.apply(.open(one))
        f.enter()
        f.model.pick(s1)
        f.layout.apply(.open(.dailyUpdate))
        let held = [one, .reviews, .usageHud, .serviceStatus, .dailyUpdate].compactMap {
            f.bodies.views[$0]
        }
        expectEqual(held.count, 5)
        f.view.tearDown()
        #expect(held.allSatisfy { !$0.isDescendant(of: f.view) })
        expectEqual(f.bodies.released, [PanelID.usageHud, .serviceStatus, .dailyUpdate].sorted())
        // Out of the window, as in Panels, a change of the model asks for no body.
        f.view.removeFromSuperview()
        let made = f.bodies.made
        f.model.pick(s2)
        expectEqual(f.bodies.made, made)
        f.canvas.isSuspended = false
        expectEqual(f.bodies.views[.reviews]?.isDescendant(of: f.canvas), true)
        expectEqual(f.bodies.views[one]?.isDescendant(of: f.canvas), true)
    }

    // A chat in a back tab of a canvas frame, which the canvas never asked for, gets its body from
    // Fixed. When the pick moves on, the frame still holds the chat, so the body goes to the
    // canvas, and the canvas lets go of it once the tab closes and the panels come back.
    @Test func aBackTabBodyGoesToTheCanvasWhenFixedLetsGo() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.view.handBack = { [canvas = f.canvas] in canvas.adopt($0, body: $1) }
        let one = PanelID.chat(try f.session(s1))
        f.canvas.isSuspended = true
        f.layout.apply(.open(one))
        f.layout.apply(.open(.eventLog))
        let back = try #require(f.layout.layout.frame(of: one))
        let front = try #require(f.layout.layout.frame(of: .eventLog))
        f.layout.apply(.stack(front.id, onto: back.id))
        expectEqual(f.layout.layout.frame(of: one)?.active, .eventLog)
        #expect(f.bodies.made[one] == nil)
        f.enter()
        f.model.pick(s1)
        expectEqual(f.bodies.made[one], 1)
        f.model.pick(s2)
        #expect(!f.bodies.released.contains(one))
        f.layout.apply(.close(one))
        f.view.tearDown()
        f.view.removeFromSuperview()
        f.canvas.isSuspended = false
        #expect(f.bodies.released.contains(one))
    }

    // Closing the tab of the trust panel or of Heimdall says no to its question, also when a frame
    // of the hidden layout has the panel. Going back to Panels isn't a no.
    @Test(arguments: [PanelID.trust, .heimdall])
    func aClosedQuestionClosesItsHiddenFrame(panel: PanelID) async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.view.handBack = { [canvas = f.canvas] in canvas.adopt($0, body: $1) }
        f.canvas.isSuspended = true
        f.layout.apply(.open(panel))
        f.enter()
        f.layout.apply(.open(panel))
        expectEqual(f.model.topPanel, panel)
        f.model.close(panel)
        #expect(f.layout.layout.frame(of: panel) == nil)
        #expect(f.bodies.released.contains(panel))

        let kept = try await Fixture()
        defer { kept.close() }
        kept.view.handBack = { [canvas = kept.canvas] in canvas.adopt($0, body: $1) }
        kept.enter()
        kept.layout.apply(.open(panel))
        kept.leave()
        #expect(kept.layout.layout.frame(of: panel) != nil)
        #expect(!kept.bodies.released.contains(panel))
    }

    // After tearDown, while the view is still in the window on its way out, a late update() asks
    // for no body. The next entry shows the columns again.
    @Test func anUpdateAfterTearDownAsksForNoBody() async throws {
        let f = try await Fixture()
        defer { f.close() }
        let two = PanelID.chat(try f.session(s2))
        f.enter()
        f.model.pick(s1)
        f.view.tearDown()
        let made = f.bodies.made
        f.view.update()
        f.model.pick(s2)
        expectEqual(f.bodies.made, made)
        #expect(f.view.window != nil)
        f.view.removeFromSuperview()
        f.enter()
        expectEqual(f.bodies.views[.reviews]?.isDescendant(of: f.view), true)
        expectEqual(f.bodies.views[two]?.isDescendant(of: f.view), true)
    }

    @Test func theDialogLayerSitsOnTop() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.enter()
        let dialogs = NSView()
        f.view.dialogLayer = dialogs
        #expect(f.view.subviews.last === dialogs)
        expectEqual(dialogs.frame, f.view.bounds)
        f.model.pick(s1)
        f.layout.apply(.open(.dailyUpdate))
        #expect(f.view.subviews.last === dialogs)
        f.view.setFrameSize(NSSize(width: 1300, height: 820))
        expectEqual(dialogs.frame, f.view.bounds)
        // Leaving, Fixed lets go first and then the canvas takes it.
        f.view.dialogLayer = nil
        #expect(dialogs.superview == nil)
        f.canvas.dialogLayer = dialogs
        #expect(dialogs.superview === f.canvas)
        // Should the canvas take it before Fixed lets go, that late let-go leaves it there.
        f.canvas.dialogLayer = nil
        f.view.dialogLayer = dialogs
        f.canvas.dialogLayer = dialogs
        f.view.dialogLayer = nil
        #expect(dialogs.superview === f.canvas)
    }

    @Test func withNoPickTheMiddleSaysPickASession() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.enter()
        #expect(f.model.chatSession == nil)
        #expect(!f.view.emptyMiddle.isHidden)
        #expect(f.view.emptyMiddle.window === f.window)
        expectEqual(f.view.emptyMiddle.rootView.text, FixedTexts.emptyMiddle)
        #expect(!f.bodies.made.keys.contains { $0.kind == .chat })
        // The header stays, with only the toggle, and the text sits under it.
        #expect(!f.header.isHidden)
        let frames = FixedLayoutRules.frames(in: LayoutSize(w: 1200, h: 800), rightShows: true)
        let middle = f.points(frames.middle)
        expectEqual(
            f.place(of: f.header),
            CGRect(
                x: middle.minX + 1, y: middle.minY + 1, width: middle.width - 2, height: 44))
        expectEqual(
            f.place(of: f.view.emptyMiddle),
            CGRect(
                x: middle.minX + 1, y: middle.minY + 45, width: middle.width - 2,
                height: middle.height - 46))
        // With a tab open the chat's tab says Chat, and it brings the text back.
        f.layout.apply(.open(.dailyUpdate))
        #expect(f.view.emptyMiddle.isHidden)
        let chatTab = try #require(f.view.tabStrip.rootView.tabs.first)
        expectEqual(chatTab.title, FixedTexts.chatTab)
        chatTab.show()
        #expect(!f.view.emptyMiddle.isHidden)
        #expect(try #require(f.bodies.views[.dailyUpdate]).window == nil)
    }

    // A part that comes after the start gives a new body (PanelBodiesHub.add). Fixed drops its
    // old view without a release and shows the new one in the same place.
    @Test func aReloadedBodyIsAskedForAgain() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.enter()
        let old = try #require(f.bodies.views[.reviews])
        f.bodies.replaceBody(of: .reviews)
        f.view.reloadBodies([.reviews, .dailyUpdate])
        let new = try #require(f.bodies.views[.reviews])
        #expect(new !== old)
        #expect(old.superview == nil)
        #expect(new.superview === f.view.rightBoxes.first?.content)
        expectEqual(f.bodies.made[.reviews], 2)
        #expect(f.bodies.released.isEmpty)
    }
}
