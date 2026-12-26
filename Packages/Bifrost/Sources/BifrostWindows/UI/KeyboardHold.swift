// The one rule for the keyboard (docs/behaviour/keys.md, "Who may move the keyboard"): nothing
// takes it from somebody who's typing, unless they asked for it.
//
// A click or a key moves the keyboard at once, and needs none of this. What ends later, such as a
// start, a Resume or a trust question, does. It takes an Ask when somebody asks for it, and at its
// end the keyboard is free if they've pressed nothing since, or if they aren't typing now. What
// nobody asked for, such as a start by a module, has no Ask.
import AppKit
import BifrostKeyboard
import BifrostLayout

@MainActor
package final class KeyboardHold {
    // With no window, nobody types.
    package weak var window: BifrostWindow?

    package init() {}

    // The moment somebody asked for something that ends later.
    package struct Ask {
        fileprivate let presses: Int
    }

    package func ask() -> Ask { Ask(presses: window?.presses ?? 0) }

    // True when the keyboard has to stay where it is.
    package func stays(since ask: Ask?) -> Bool {
        guard let window, isTypedIn(window) else { return false }
        return ask.map { $0.presses != window.presses } ?? true
    }

    // Open the panel in front with the keyboard, or beside what's being typed. True when it's in
    // front, so the selection may follow.
    @discardableResult
    package func open(_ panel: PanelID, in layout: WindowLayoutModel, since ask: Ask?) -> Bool {
        let stays = stays(since: ask)
        layout.apply(stays ? .show(panel) : .open(panel))
        return !stays
    }

    // A chat, the send box, a text field, any other view that takes text (a terminal), a dialog or
    // a menu has the keyboard.
    private func isTypedIn(_ window: BifrostWindow) -> Bool {
        if window.dialogIsOpen || window.menuIsOpen { return true }
        if window.firstResponder is any NSTextInputClient { return true }
        switch KeyFocus(window.firstResponder, in: window).zone {
        case .chat, .sendBox, .text, .modal: return true
        case .control, .other: return false
        }
    }
}
