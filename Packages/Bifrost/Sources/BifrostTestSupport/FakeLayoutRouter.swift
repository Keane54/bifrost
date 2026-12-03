import BifrostFoundation
import BifrostLayout

// A router for the tests: it keeps each action it's asked about and takes all of them or none,
// and its top panel and chat are whatever the test sets.
@MainActor
package final class FakeLayoutRouter: LayoutRouter {
    package var takes: Bool
    package var topPanel: PanelID?
    package var shownChat: SessionID?
    package private(set) var seen: [WindowAction] = []

    package init(takes: Bool, topPanel: PanelID? = nil, shownChat: SessionID? = nil) {
        self.takes = takes
        self.topPanel = topPanel
        self.shownChat = shownChat
    }

    package func route(_ action: WindowAction) -> Bool {
        seen.append(action)
        return takes
    }
}
