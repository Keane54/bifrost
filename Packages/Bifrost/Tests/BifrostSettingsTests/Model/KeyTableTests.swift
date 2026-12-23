// The lines of Settings > Keyboard (docs/behaviour/keys.md, "The table of the new Settings").
import Testing

@testable import BifrostKeyboard
@testable import BifrostSettings

@Suite("the table of the keys")
struct KeyTableTests {
    @Test func everyKeyIsInOneLineAndOneColumn() {
        #expect(KeyTable.lines.flatMap(\.slots).count == KeySlot.all.count)
        #expect(Set(KeyTable.lines.flatMap(\.slots)) == Set(KeySlot.all))
        for line in KeyTable.lines {
            #expect(Set(line.slots.map(\.command)).count == 1, "\(line.label)")
            let columns = KeyColumn.allCases.flatMap(line.slots(in:))
            #expect(columns.count == line.slots.count, "\(line.label)")
        }
        #expect(Set(KeyTable.lines.map(\.id)).count == KeyTable.lines.count)
    }

    @Test func anActionHasItsKeysSideBySide() throws {
        let open = try #require(KeyTable.line("open:key2"))
        #expect(open.id == "open:mod")
        #expect(open.slots(in: .anywhere).map(\.text) == ["open:mod"])
        #expect(open.slots(in: .single).map(\.text) == ["open:key", "open:key2"])
        #expect(open.slots(in: .hold).map(\.text) == ["open:hold"])
        #expect(KeyTable.line("no-such-key") == nil)
    }

    @Test func theRunsAreOneLineEach() {
        let runs = KeyTable.groups.flatMap(\.items).compactMap { item in
            if case .run(let name, let lines) = item { "\(name) \(lines.count)" } else { nil }
        }
        #expect(runs.sorted() == ["Load layout 9", "Select row 9", "Set priority 5"])
        #expect(KeyTable.groups.map(\.title).last == "Dictation")
    }
}
