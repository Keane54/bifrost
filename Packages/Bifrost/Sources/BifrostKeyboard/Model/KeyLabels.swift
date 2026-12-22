// The texts of the key editor (docs/behaviour/keys.md, "Slots and bindings"): the label of each key
// slot, the title of each slot group and the shown form of a key. A label of an action has no
// three full stops, as a menu item has.

extension KeySlot {
    // The label of the slot in the key editor.
    package var label: String {
        switch command {
        case .newSession: "New session"
        case .selectRow(let row): "Select row \(row)"
        case .selectPrev: "Select the previous row"
        case .selectNext: "Select the next row"
        case .focusOverview: "Move focus to the Overview"
        case .open: "Open"
        case .sendMessage: "Send message"
        case .runSlash: "Run slash command"
        case .interrupt: "Interrupt"
        case .rename: "Rename"
        case .showInfo: "Show Info"
        case .copyId: "Copy session ID"
        case .openProject: "Open project in the default app"
        case .openInTerminal: "Open in terminal"
        case .takeControl: "Take control"
        case .resume: "Resume"
        case .resumeAll: "Resume all"
        case .setPriority(0): "Clear the priority"
        case .setPriority(let priority): "Set priority \(priority)"
        case .closePanel: "Close the focused panel"
        case .stop: "Stop session"
        case .delete: "Delete session"
        case .prevStackTab: "Previous tab in the stack"
        case .nextStackTab: "Next tab in the stack"
        case .nextOverviewTab: "Next Overview tab"
        case .prevOverviewTab: "Previous Overview tab"
        case .loadLayout(let number): "Load layout \(number)"
        case .saveLayout: "Save the layout"
        case .eventLog: "Event log"
        case .usageHud: "Usage HUD"
        case .settings: "Settings"
        case .toggleFullscreen: "Toggle Fullscreen"
        case .escape: "Open or close Settings, or leave the send box"
        case .dictation: "Dictation key"
        }
    }
}

extension Chord {
    // The key as the key editor shows it: the symbols of the modifiers in the order of the macOS
    // menus (Control, Option, Shift, Cmd), then the key, with a space between the parts. For
    // example "⇧ ⌘ T", "⌃ ⌘ F" or "⌘ ↑". The search of Settings finds a key by this form
    // (SettingsSearch).
    package var shown: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("⌃") }
        if modifiers.contains(.option) { parts.append("⌥") }
        if modifiers.contains(.shift) { parts.append("⇧") }
        if modifiers.contains(.command) { parts.append("⌘") }
        parts.append(key.shown)
        return parts.joined(separator: " ")
    }
}

extension Chord.Key {
    // The key in the key editor: a symbol for the arrows, Enter, Backspace, Delete, Tab and
    // Space, "Esc" for Escape, and else the name of the key.
    fileprivate var shown: String {
        guard case .named(let name) = self else { return self.name }
        switch name {
        case .arrowUp: return "↑"
        case .arrowDown: return "↓"
        case .arrowLeft: return "←"
        case .arrowRight: return "→"
        case .enter: return "↵"
        case .escape: return "Esc"
        case .backspace: return "⌫"
        case .delete: return "⌦"
        case .tab: return "⇥"
        case .space: return "␣"
        default: return name.rawValue
        }
    }
}

extension SlotGroup {
    // The title of the group in the key editor.
    package var title: String {
        switch self {
        case .always: "Shortcuts that work at all times"
        case .single: "Single keys (not in a chat window or a text box)"
        case .hold: "Hold a key and click a row"
        case .dictation: "Hold to dictate in a chat window"
        }
    }
}
