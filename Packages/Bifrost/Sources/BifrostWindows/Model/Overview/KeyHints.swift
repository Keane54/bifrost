// The keys that do something with what's selected in an Overview, for the line at the bottom of it
// (docs/behaviour/overview.md, "The keys at the bottom"). Each is a button as well, which runs the
// command of its slot.
import BifrostKeyboard
import BifrostSessions

package struct KeyHint: Sendable, Equatable {
    // The key as it shows, or nil when it's Off.
    package var key: String?
    package var text: String
    // What a click runs, or nil for plain text.
    package var slot: KeySlot?
    // The line keeps it when there isn't room for all, as no other button does the same.
    package var stays = false
}

package enum KeyHints {
    // What's selected, as far as the keys care.
    package enum Subject: Sendable, Equatable {
        case none
        case ask(button: String)
        case pulls
        case recent
        case recentSession(isOpen: Bool)
        case session(
            hasAgents: Bool, canMessage: Bool, canOpen: Bool = true, canDismiss: Bool = false)
    }

    // A key as the Overview shows it, with nothing between its symbols, or nil when it's Off.
    package static func shown(_ slot: KeySlot, in keys: KeyMap) -> String? {
        keys[slot].chord?.shown.replacing(" ", with: "")
    }

    // hasKeyboard is false while the keyboard is somewhere else, such as in a chat.
    package static func hints(_ subject: Subject, keys: KeyMap, hasKeyboard: Bool) -> [KeyHint] {
        // A hint with its key, or nil when the key is Off.
        func hint(_ slot: KeySlot, _ text: String) -> KeyHint? {
            shown(slot).map { KeyHint(key: $0, text: text, slot: slot) }
        }
        // One that stays without its key, as a button.
        func button(_ slot: KeySlot, _ text: String, stays: Bool = true) -> KeyHint {
            KeyHint(key: shown(slot), text: text, slot: slot, stays: stays)
        }
        func shown(_ slot: KeySlot) -> String? { Self.shown(slot, in: keys) }
        // Return is what the buttons say, and O is the same when somebody turned it Off.
        func open(_ text: String) -> KeyHint? {
            ["open:key2", "open:key"].compactMap(KeySlot.init).lazy
                .compactMap { hint($0, text) }.first
        }
        guard hasKeyboard else {
            return [KeySlot("focus-overview:mod").map { button($0, "Back to Overview") }]
                .compactMap(\.self)
        }
        let arrows = ["select-prev:key", "select-next:key"].compactMap(KeySlot.init)
            .compactMap(shown).joined()
        var hints: [KeyHint?] = [arrows.isEmpty ? nil : KeyHint(key: arrows, text: "Move")]
        switch subject {
        case .none: break
        case .ask(let title): hints.append(open(title))
        case .pulls: hints.append(open("Open"))
        case .recent: hints.append(button(.dismiss, "Dismiss all"))
        case .recentSession(let isOpen):
            hints += [
                button(.showAgents, isOpen ? "Hide" : "Details", stays: false), open("Open"),
                button(.dismiss, "Dismiss"),
            ]
        case .session(let hasAgents, let canMessage, let canOpen, let canDismiss):
            if canOpen { hints.append(open("Open")) }
            if hasAgents { hints.append(button(.showAgents, "Agents", stays: false)) }
            hints.append(hint(.toggleDetails, "Details"))
            if canMessage {
                hints.append(KeySlot("send-message:key").flatMap { hint($0, "Message") })
            }
            if canDismiss { hints.append(button(.dismiss, "Dismiss")) }
        }
        hints.append(button(.nextAlert, "Next alert"))
        return hints.compactMap(\.self)
    }
}
