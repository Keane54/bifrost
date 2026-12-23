// The parts of the search of Settings that aren't about finding a setting by its words
// (docs/behaviour/settings.md, "Finding a setting"): finding a key by its symbols or its typed
// names, for example "⇧ ⌘ T" or "cmd shift t", the key of the search field, and what Esc does in
// it.
import BifrostFoundation
import BifrostKeyboard

package enum SettingsSearch {
    // What Esc does in the search field.
    package enum EscapeAction: Sendable {
        case clear, close, ignore
    }

    // True when each part of the query names a part of the key. Off is no key and never matches.
    package static func keyMatches(_ key: KeyBinding, _ query: String) -> Bool {
        guard let chord = key.chord else { return false }
        let parts = keyParts(query)
        let chordNames = names(of: chord)
        return !parts.isEmpty && parts.allSatisfy { namesPart(chordNames, $0) }
    }

    // Esc in the search field clears the query first. In an empty field, Esc closes Settings, as
    // Esc does outside a text field. During the composition of an input method, Esc only cancels
    // the composition.
    package static func escape(value: String, composing: Bool) -> EscapeAction {
        if composing { return .ignore }
        return value.isEmpty ? .close : .clear
    }

    // True for a key down of Cmd+F with no other modifier. The key matches as each Bifrost key
    // does (Chord.match): on a layout of another script, the place of the F key stands in. A key
    // of a composition never matches.
    package static func isSearchShortcut(_ event: KeyEvent) -> Bool {
        event.isDown && searchChord.match(event) != nil
    }
}

// MARK: - The rules of a key

extension SettingsSearch {
    // The key of the search field.
    private static let searchChord = Chord(.command, key: .character("F"))

    // The names of the modifiers, in the order of a binding: the symbol of the key list, then the
    // typed names.
    private static let modifierNames: [(modifier: KeyEvent.Modifiers, names: [String])] = [
        (.command, ["⌘", "cmd", "command", "mod", "meta"]),
        (.control, ["⌃", "^", "ctrl", "control"]),
        (.option, ["⌥", "alt", "opt", "option"]),
        (.shift, ["⇧", "shift"]),
    ]

    // The names of a named key: the symbols, then the typed names. A function key has no symbol,
    // so its name in lower case is its one name, for example "f5".
    private static func keyNames(of name: KeyName) -> [String] {
        switch name {
        case .arrowDown: ["↓", "down", "arrowdown"]
        case .arrowLeft: ["←", "left", "arrowleft"]
        case .arrowRight: ["→", "right", "arrowright"]
        case .arrowUp: ["↑", "up", "arrowup"]
        case .backspace: ["⌫", "backspace", "delete"]
        case .delete: ["⌦", "delete", "del", "forwarddelete"]
        case .end: ["↘", "end"]
        case .enter: ["↵", "↩", "enter", "return"]
        case .escape: ["⎋", "esc", "escape"]
        case .home: ["↖", "home"]
        case .pageDown: ["⇟", "pagedown", "pgdn"]
        case .pageUp: ["⇞", "pageup", "pgup"]
        case .space: ["␣", "space"]
        case .tab: ["⇥", "tab"]
        case .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12:
            [name.rawValue.lowercased()]
        }
    }

    // The symbols that a query can write with no space between them, for example "⌘⇧T". The
    // caret ^ is a typed form of ⌃ (Control).
    private static let symbols: Set<Character> = [
        "⌘", "⇧", "⌃", "^", "⌥", "↑", "↓", "←", "→", "↵", "↩", "⌫", "⌦", "⇥", "␣", "⎋", "↖", "↘",
        "⇞", "⇟",
    ]

    // The words of a text in lower case. White space separates the words.
    private static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    // The parts of a key query: "cmd+shift+t", "cmd shift t" and "⌘⇧T" all give cmd, shift and t.
    private static func keyParts(_ query: String) -> [String] {
        var text = ""
        for character in query.lowercased() {
            if character == "+" {
                text.append(" ")
            } else if symbols.contains(character) {
                text += " \(character) "
            } else {
                text.append(character)
            }
        }
        return words(text)
    }

    // The names of each part of a chord: each modifier, then the key.
    private static func names(of chord: Chord) -> [[String]] {
        var names = modifierNames.filter { chord.modifiers.contains($0.modifier) }.map(\.names)
        switch chord.key {
        case .named(let name): names.append(keyNames(of: name))
        case .character(let character): names.append([character.lowercased()])
        }
        return names
    }

    // True when the part of a query names a part of a chord. A part of one character must be a
    // name, for example "t" is only the key T. A longer part can be the start of a name, for
    // example "sh" for Shift or "ta" for Tab.
    private static func namesPart(_ names: [[String]], _ part: String) -> Bool {
        names.contains { list in
            list.contains { part.count == 1 ? $0 == part : $0.hasPrefix(part) }
        }
    }
}
