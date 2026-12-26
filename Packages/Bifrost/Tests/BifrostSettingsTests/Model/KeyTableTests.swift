// The lines of Settings > Keyboard (docs/behaviour/keys.md, "Changing a key").
import BifrostTestSupport
import Testing

@testable import BifrostKeyboard
@testable import BifrostSettings

@Suite("the table of the keys")
struct KeyTableTests {
    @Test func everyKeyIsInOneLineAndOneColumn() {
        expectEqual(KeyTable.lines.flatMap(\.slots).count, KeySlot.all.count)
        expectEqual(Set(KeyTable.lines.flatMap(\.slots)), Set(KeySlot.all))
        for line in KeyTable.lines {
            expectEqual(Set(line.slots.map(\.command)).count, 1, "\(line.label)")
            let columns = KeyColumn.allCases.flatMap(line.slots(in:))
            expectEqual(columns.count, line.slots.count, "\(line.label)")
        }
        expectEqual(Set(KeyTable.lines.map(\.id)).count, KeyTable.lines.count)
    }

    @Test func anActionHasItsKeysSideBySide() throws {
        let open = try #require(KeyTable.line("open:key2"))
        expectEqual(open.id, "open:mod")
        expectEqual(open.slots(in: .anywhere).map(\.text), ["open:mod"])
        expectEqual(open.slots(in: .single).map(\.text), ["open:key", "open:key2"])
        expectEqual(open.slots(in: .hold).map(\.text), ["open:hold"])
        #expect(KeyTable.line("no-such-key") == nil)
    }

    @Test func theRunsAreOneLineEach() {
        let runs = KeyTable.groups.flatMap(\.items).compactMap { item in
            if case .run(let name, let lines) = item { "\(name) \(lines.count)" } else { nil }
        }
        expectEqual(runs.sorted(), ["Load layout 9", "Select row 9", "Set priority 5"])
        expectEqual(KeyTable.groups.map(\.title).last, "Dictation")
    }
}
