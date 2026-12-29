import BifrostFoundation
import BifrostLayout

// Which chat windows are open, visible and focused. The attach target of a window is
// AttachRules.target (AttachRules.swift).

// The view of a chat window. visible: the window shows the chat (the frame is not minimised and
// the chat is its active tab). focused: the chat is visible in the frame that has the focus (the
// top frame, until a click on the background of the canvas).
package struct ChatView: Sendable, Equatable {
    package var visible: Bool
    package var focused: Bool
    // The keys go to it as soon as it's focused. The PR Workspace shows one at the size of the one
    // in front, and gives it the keys itself.
    package var takesKeys: Bool

    package init(visible: Bool, focused: Bool, takesKeys: Bool = true) {
        self.visible = visible
        self.focused = focused
        self.takesKeys = takesKeys
    }

    // The view of a chat that no panel shows.
    package static let hidden = ChatView(visible: false, focused: false)
}

package enum ChatViews {
    // The session IDs of all open chats, also behind a tab and in minimised frames, in the order of
    // the frames and of their tabs. The ones inside an Overview come with it.
    package static func openChatIds(_ layout: WindowLayout) -> [SessionID] {
        layout.openPanels.compactMap { if case .chat(let id) = $0 { id } else { nil } }
    }

    // The view of each open chat of the layout, by session ID.
    package static func views(_ layout: WindowLayout) -> [String: ChatView] {
        let focused = layout.focusedPanel
        var shown: Set<PanelID> = []
        for frame in layout.frames where !frame.minimised {
            shown.insert(frame.active)
            shown.formUnion(layout.inside[frame.active]?.shown ?? [])
        }
        var views: [String: ChatView] = [:]
        for panel in layout.openPanels {
            guard case .chat(let session) = panel else { continue }
            views[session.text] = ChatView(
                visible: shown.contains(panel), focused: panel == focused)
        }
        return views
    }

    // The session IDs that are focused in after and were not focused in before.
    package static func gainedFocus(_ before: [String: ChatView], _ after: [String: ChatView])
        -> Set<String>
    {
        let focused = after.filter { $0.value.focused }.keys
        return Set(focused.filter { before[$0]?.focused != true })
    }
}
