import AppKit

// The bodies and the titles of the panels. The canvas asks for the body of a panel when a frame
// shows it as the active panel. The body view stays the same view while the panel is in a frame:
// a stack, a tab change, a minimise and a tear-out move the view, but do not make it again. When
// the panel leaves the last frame (a close, or a load of a layout without it), the canvas calls
// releaseBody. A later open makes a new body.
@MainActor
public protocol PanelBodies: AnyObject {
    // The body view of the panel. The first call makes it. The next calls give the same view
    // until releaseBody.
    func body(for panel: PanelID) -> NSView
    // The title of the panel for its tab, its frame and its side bar button.
    func title(for panel: PanelID) -> String
    // The dim text after the title in the tab and the frame, for example the name of the tab set
    // of an Overview, or nil. The default is nil.
    func titleSuffix(for panel: PanelID) -> String?
    // The small badges after the title of the active panel, for example "Dev" on a module that's
    // in development. The default is none.
    func titleBadges(for panel: PanelID) -> [String]
    // The action in the title bar of the active panel, for example Refresh on a module panel, or
    // nil. The canvas asks again for each click, so the click runs the action of now. The
    // default is nil.
    func titleAction(for panel: PanelID) -> TitleAction?
    // The panel is in no frame now. The provider can stop the work of the body and drop it.
    func releaseBody(for panel: PanelID)
}

extension PanelBodies {
    public func titleSuffix(for panel: PanelID) -> String? { nil }
    public func titleBadges(for panel: PanelID) -> [String] { [] }
    public func titleAction(for panel: PanelID) -> TitleAction? { nil }
}

// A button a panel puts in its title bar after its badges, for example Refresh on a module panel.
// A strong action has something waiting for it and shows its label in the strong text colour. A
// bar too narrow for the whole label has the action in the Panel menu instead.
public struct TitleAction {
    public let label: String
    public let strong: Bool
    public let perform: @MainActor () -> Void

    public init(label: String, strong: Bool = false, perform: @escaping @MainActor () -> Void) {
        self.label = label
        self.strong = strong
        self.perform = perform
    }

    // Runs the action. Code outside the tests calls this rather than perform, as
    // scripts/check_forbidden.py reads any ".perform(" as a selector call.
    @MainActor
    public func run() { perform() }
}

// One part of the panel bodies, for example the chat terminals. The shell joins the parts into
// the PanelBodies of the canvas. A part gives nil for a panel that it does not make.
@MainActor
public protocol PanelBodiesPart: AnyObject {
    // The body view of the panel. The next calls give the same view until releaseBody.
    func body(for panel: PanelID) -> NSView?
    // The title of a panel that the part makes, when the part knows it better than PanelTitle
    // does, for example a module panel's title from its manifest. The default is nil.
    func title(for panel: PanelID) -> String?
    // The dim text after the title of a panel that the part makes, or nil. The default is nil.
    func titleSuffix(for panel: PanelID) -> String?
    // The badges after the title of a panel that the part makes. The default is none.
    func titleBadges(for panel: PanelID) -> [String]
    // The title bar action of a panel that the part makes, or nil. The default is nil.
    func titleAction(for panel: PanelID) -> TitleAction?
    // The panel is in no frame now.
    func releaseBody(for panel: PanelID)
}

extension PanelBodiesPart {
    public func title(for panel: PanelID) -> String? { nil }
    public func titleSuffix(for panel: PanelID) -> String? { nil }
    public func titleBadges(for panel: PanelID) -> [String] { [] }
    public func titleAction(for panel: PanelID) -> TitleAction? { nil }
}
