// Where the failed tests of pytest stopped (docs/behaviour/review-window.md, "Checks"). Its summary
// names a test without a line, and the traces over it have the lines, each under a heading with the
// name of its test. Give it the lines of a log in their order, and it knows the ones so far.
import Foundation

struct PytestPlaces {
    private struct Key: Hashable {
        var test: String
        var file: String
    }

    private struct Place {
        // nil when two traces of the same name disagree, as nothing says whose is whose.
        var line: Int?
        var trace: Int
    }

    private var places: [Key: Place] = [:]
    // The test whose trace this is, and how many traces came before it.
    private var test: String?
    private var trace = 0

    // The line where the test failed, or nil when no trace of its own says so.
    func line(of test: String, in file: String) -> Int? {
        places[Key(test: Self.name(test), file: file)]?.line
    }

    mutating func read(_ line: String, _ files: LogFiles) {
        switch line.utf8.first {
        case UInt8(ascii: "_"):
            guard let title = Self.title(line, "_") else { return }
            test = Self.name(title)
            trace += 1
        case UInt8(ascii: "="), UInt8(ascii: "-"):
            // What the test printed and the warnings can name a line too, and neither failed there.
            guard let title = Self.title(line, "=") ?? Self.title(line, "-") else { return }
            test = nil
            // Another run of pytest in the same step.
            if title == "FAILURES" { places = [:] }
        default:
            guard let test, line.utf8.count <= FailureReason.mostLine,
                let parts = FailureRule.pythonPlace.parts(["file", "line"], in: line),
                let file = parts["file"].flatMap(files.find),
                let number = parts["line"].flatMap(Int.init)
            else { return }
            let key = Key(test: test, file: file)
            let old = places[key]
            // The last one of a trace is where it stopped.
            let isClear = old == nil || old?.trace == trace || old?.line == number
            places[key] = Place(line: isClear ? number : nil, trace: trace)
        }
    }

    // A heading has "TestCart.test_total" for what the summary calls "TestCart::test_total".
    private static func name(_ test: String) -> String { test.replacing("::", with: ".") }

    // The words of a heading, such as "____ test_total ____". The line between two steps of a
    // trace has only the marks.
    private static func title(_ line: String, _ mark: Character) -> String? {
        guard line.first == mark, line.last == mark else { return nil }
        let inner = line.drop { $0 == mark }
        guard let end = inner.lastIndex(where: { $0 != mark }), inner.first == " ",
            inner[end] == " "
        else { return nil }
        let title = inner[...end].trimmingCharacters(in: .whitespaces)
        return title.contains(where: \.isLetter) ? title : nil
    }
}
