// The keys as Settings > Keyboard shows them (docs/behaviour/keys.md, "Changing a key"): one line
// for each thing you can do, with its keys side by side. Runs such as Select row 1 to 9 are one
// line that opens. It only says where each slot goes, so a key is still checked and saved by its
// slot.
import BifrostKeyboard

package struct KeyLine: Sendable, Equatable, Identifiable {
    // The text of the first slot, which links and search results use.
    package var id: String
    package var label: String
    package var slots: [KeySlot]

    // The slots of one column.
    package func slots(in column: KeyColumn) -> [KeySlot] { slots.filter { column.has($0) } }
}

package enum KeyColumn: Sendable, CaseIterable {
    case anywhere, single, hold

    package var title: String {
        switch self {
        case .anywhere: "Anywhere"
        case .single: "Single key"
        case .hold: "Hold and click"
        }
    }

    // The dictation key is one you hold too, in a chat.
    package func has(_ slot: KeySlot) -> Bool {
        switch slot.group {
        case .always: self == .anywhere
        case .single: self == .single
        case .hold, .dictation: self == .hold
        }
    }
}

package struct KeyTableGroup: Sendable, Equatable {
    package enum Item: Sendable, Equatable {
        case line(KeyLine)
        // The lines that differ only by their number, under one name.
        case run(String, [KeyLine])
    }

    package var title: String
    package var items: [Item]

    package var lines: [KeyLine] {
        items.flatMap { item in
            switch item {
            case .line(let line): [line]
            case .run(_, let lines): lines
            }
        }
    }
}

package enum KeyTable {
    private enum Part: CaseIterable {
        case sessions, moving, panels, dictation

        var title: String {
            switch self {
            case .sessions: "Sessions"
            case .moving: "Moving around"
            case .panels: "Panels and layouts"
            case .dictation: "Dictation"
            }
        }
    }

    // A new command has to say where it goes, as the switch has no default.
    private static func part(_ command: KeyCommand) -> Part {
        switch command {
        case .newSession, .open, .sendMessage, .runSlash, .interrupt, .rename, .showInfo, .copyId,
            .openProject, .openInTerminal, .takeControl, .resume, .resumeAll, .setPriority, .stop,
            .delete, .showAgents, .dismiss:
            .sessions
        case .selectRow, .selectPrev, .selectNext, .focusOverview, .prevStackTab, .nextStackTab,
            .nextOverviewTab, .prevOverviewTab, .nextAlert, .toggleDetails, .escape:
            .moving
        case .closePanel, .loadLayout, .saveLayout, .eventLog, .usageHud, .openReviewWindow,
            .settings, .toggleFullscreen:
            .panels
        case .dictation: .dictation
        }
    }

    // The name of the run that a command is in, or nil. Clear the priority is no number.
    private static func run(_ command: KeyCommand) -> String? {
        switch command {
        case .selectRow: "Select row"
        case .loadLayout: "Load layout"
        case .setPriority(let number) where number > 0: "Set priority"
        default: nil
        }
    }

    // The groups, with the lines in the order of their first slots.
    package static let groups: [KeyTableGroup] = {
        var commands: [KeyCommand] = []
        for slot in KeySlot.all where !commands.contains(slot.command) {
            commands.append(slot.command)
        }
        return Part.allCases.map { part in
            var items: [KeyTableGroup.Item] = []
            for command in commands where KeyTable.part(command) == part {
                let slots = KeySlot.all.filter { $0.command == command }
                let line = KeyLine(id: slots[0].text, label: slots[0].label, slots: slots)
                guard let name = run(command) else {
                    items.append(.line(line))
                    continue
                }
                if case .run(name, let lines)? = items.last {
                    items[items.count - 1] = .run(name, lines + [line])
                } else {
                    items.append(.run(name, [line]))
                }
            }
            return KeyTableGroup(title: part.title, items: items)
        }
    }()

    package static let lines = groups.flatMap(\.lines)

    // The line with the slot, by the slot's text.
    package static func line(_ slot: String?) -> KeyLine? {
        lines.first { $0.slots.contains { $0.text == slot } }
    }

    // The run that a line is folded into, or nil.
    package static func run(of line: String) -> String? {
        groups.lazy.flatMap(\.items).compactMap { item in
            if case .run(let name, let lines) = item, lines.contains(where: { $0.id == line }) {
                name
            } else {
                nil
            }
        }.first
    }
}
