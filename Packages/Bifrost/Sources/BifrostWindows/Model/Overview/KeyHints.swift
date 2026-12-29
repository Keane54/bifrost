// The keys that do something with what's selected in an Overview, for the line at the bottom of it
// (docs/behaviour/overview.md, "The keys at the bottom"). Each is a button as well.
import BifrostKeyboard
import BifrostSessions

package struct KeyHint: Sendable, Equatable {
    package enum Does: Sendable, Equatable {
        // What the key of the slot does.
        case slot(KeySlot)
        // Take back what the line says was just done.
        case undo
    }

    // The key as it shows, or nil when it's Off.
    package var key: String?
    package var text: String
    package var does: Does
    // The line keeps it when there isn't room for all, as no other button does the same.
    package var stays = false

    package static let undo = KeyHint(key: "⌘Z", text: "Undo", does: .undo, stays: true)
}

package enum KeyHints {
    // What's selected, as far as the keys care.
    package enum Subject: Sendable, Equatable {
        case none
        // There's no session at all.
        case empty
        // The heading of a folded group.
        case heading
        // A session, a folder to trust or the pull requests. open is nil when there's nothing to
        // go to, and mark is what D does.
        case line(
            open: String?, mark: ActionID?, canInterrupt: Bool = false, canMessage: Bool = false,
            canResume: Bool = false)
    }

    // A key as the Overview shows it, with nothing between its symbols, or nil when it's Off.
    package static func shown(_ slot: KeySlot, in keys: KeyMap) -> String? {
        keys[slot].chord?.shown.replacing(" ", with: "")
    }

    // hasKeyboard is false while the keyboard is somewhere else, such as in a chat.
    package static func hints(
        _ subject: Subject, hasNextAlert: Bool = false, keys: KeyMap, hasKeyboard: Bool
    ) -> [KeyHint] {
        // One that stays without its key, as a button.
        func button(_ slot: KeySlot, _ text: String, stays: Bool = true) -> KeyHint {
            KeyHint(key: shown(slot, in: keys), text: text, does: .slot(slot), stays: stays)
        }
        // One that goes when its key is Off.
        func hint(_ id: String, _ text: String) -> KeyHint? {
            KeySlot(id).map { button($0, text, stays: false) }.flatMap { $0.key == nil ? nil : $0 }
        }
        // Return is what the buttons say, and O is the same when somebody turned it Off.
        func open(_ text: String) -> KeyHint? {
            var open = hint("open:key2", text) ?? hint("open:key", text)
            open?.stays = true
            return open
        }
        guard hasKeyboard else {
            return [KeySlot("focus-overview:mod").map { button($0, "Back to Overview") }]
                .compactMap(\.self)
        }
        var hints: [KeyHint?] = []
        switch subject {
        case .none: break
        case .empty: hints = [KeySlot("new-session:mod").map { button($0, "New session") }]
        case .heading: hints = [open("Open")]
        case .line(let title, let mark, let canInterrupt, let canMessage, let canResume):
            if canResume { hints.append(KeySlot("resume:mod").map { button($0, "Resume") }) }
            hints.append(title.flatMap(open))
            // Mark as unread is only in the menus, so a second D doesn't undo the first.
            if let mark, mark != .markUnread { hints.append(button(.dismiss, mark.label)) }
            if canInterrupt { hints.append(hint("interrupt:key", "Interrupt")) }
            if canMessage { hints.append(hint("send-message:key", "Message")) }
        }
        if hasNextAlert { hints.append(button(.nextAlert, "Next alert")) }
        return hints.compactMap(\.self)
    }
}
