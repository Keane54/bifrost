import BifrostTestSupport
import Foundation
import Synchronization
import Testing

// What a failure of expectEqual says, and where. These checks use #expect on purpose, as
// expectEqual can't be what proves itself.
struct ExpectEqualTests {
    private struct Row: Equatable {
        var name: String
        var width: Double
    }

    // The same description for every value, as some types of the system have.
    private struct Opaque: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
        var number: Int
        var description: String { "a thing" }
        var debugDescription: String { "a thing" }
    }

    private struct Hidden: Equatable, CustomReflectable, CustomStringConvertible {
        var number: Int
        var description: String { "a secret" }
        var customMirror: Mirror { Mirror(self, children: []) }
    }

    // The one issue that the check records.
    private func issue(_ check: () -> Void) throws -> Issue {
        let issues = Mutex<[Issue]>([])
        withKnownIssue(isIntermittent: true) {
            check()
        } matching: { issue in
            issues.withLock { $0.append(issue) }
            return true
        }
        let all = issues.withLock { $0 }
        try #require(all.count == 1)
        return all[0]
    }

    private func message<Value: Equatable>(
        _ value: Value, _ other: Value, _ comment: Comment? = nil
    ) throws -> String {
        try issue { expectEqual(value, other, comment, sourceLocation: Self.nowhere) }
            .comments.map(\.rawValue).joined(separator: "|")
    }

    // A place with no file, so a message has only what it says of the values.
    private static let nowhere = SourceLocation(
        fileID: "Kit/Caller.swift", filePath: "/nonexistent/Caller.swift", line: 7, column: 3)

    @Test func equalValuesPassAndLeaveTheCommentAlone() {
        var asked = false
        func comment() -> Comment? {
            asked = true
            return nil
        }
        expectEqual(3, 3, comment())
        expectEqual(["a": [1]], ["a": [1]])
        expectEqual(nil as String?, nil)
        #expect(!asked)
    }

    @Test func aFailureSaysBothValuesAndTheComment() throws {
        #expect(try message(3, 4) == "3 isn't 4.")
        #expect(try message(3, 4, "the width") == "3 isn't 4.\nthe width")
        #expect(try message("a ", "a") == #""a " isn't "a"."#)
        #expect(
            try message(Row(name: "a", width: 1), Row(name: "a", width: 2))
                == #"Row(name: "a", width: 1.0) isn't Row(name: "a", width: 2.0)."#)
    }

    @Test func aFailureIsAnErrorAtTheLineOfTheCheck() throws {
        let line = #line + 1
        let here = try issue { expectEqual(1, 2) }
        #expect(here.sourceLocation?.line == line)
        #expect(here.sourceLocation?.fileID == #fileID)
        #expect(here.severity == .error)

        // A helper hands on the line of its own caller.
        let theirs = try issue { expectEqual(1, 2, sourceLocation: Self.nowhere) }
        #expect(theirs.sourceLocation == Self.nowhere)
    }

    @Test func aFailureShowsTheCheckFromTheSource() throws {
        let widths = [3, 4]
        let one = try issue {
            expectEqual(widths.count, 5, "the widths")
        }
        #expect(
            one.comments.map(\.rawValue) == [
                "2 isn't 5.\nthe widths\nCheck: expectEqual(widths.count, 5, \"the widths\")"
            ])
        let two = try issue {
            expectEqual(
                widths.count,
                5)
        }
        #expect(
            two.comments.map(\.rawValue) == ["2 isn't 5.\nCheck: expectEqual(widths.count, 5)"])
    }

    @Test func anOptionalReadsAsItsValue() throws {
        #expect(try message(3 as Int?, 4) == "3 isn't 4.")
        #expect(try message(nil, "a" as String?) == #"nil isn't "a"."#)
        #expect(try message([1, 2] as [Int]?, nil) == "[1, 2] isn't nil.")
        #expect(try message([1] as [Int]?, [2]).contains("Missing: 2\nExtra: 1"))
        #expect(try message(.some(nil), nil as Int??) == "Optional(nil) isn't nil.")
    }

    @Test func aLongTextSaysWhereItDiffers() throws {
        let start = String(repeating: "x", count: 70)
        let one = try message(start + " one", start + " two")
        #expect(one.hasPrefix("\"\(start) one\" isn't \"\(start) two\"."))
        let xs = String(repeating: "x", count: 19)
        #expect(
            one.hasSuffix(
                "They first differ at character 72: …\"\(xs) one\" isn't …\"\(xs) two\"."))

        let lines = "first line\n\(start)\nthird: "
        #expect(
            try message(lines + "a", lines + "b")
                .contains("They first differ at line 3, character 8: "))
        // Two values whose descriptions are long say it too.
        #expect(
            try message(Row(name: start, width: 1), Row(name: start, width: 2))
                .contains("They first differ at character 92: "))
    }

    @Test func aVeryLongTextIsCut() throws {
        let start = String(repeating: "x", count: 9000)
        let text = try message(start + "a", start + "b")
        #expect(text.contains("… (9001 characters in all) isn't "))
        #expect(text.contains("They first differ at character 9001: "))
        #expect(text.count < 8300)
    }

    @Test func aListSaysWhatIsMissingAndExtraAndWhereItDiffers() throws {
        #expect(
            try message(["a", "b", "x", "d"], ["a", "b", "c", "d", "e"]) == """
                ["a", "b", "x", "d"] isn't ["a", "b", "c", "d", "e"].
                Missing: "c", "e"
                Extra: "x"
                They first differ at [2]: "x" isn't "c".
                """)
        #expect(
            try message([1, 2], [1, 2, 2]) == """
                [1, 2] isn't [1, 2, 2].
                Missing: 2
                They first differ at [2]: the end isn't 2.
                """)
        #expect(
            try message([1, 2, 3], [3, 2, 1]) == """
                [1, 2, 3] isn't [3, 2, 1].
                They have the same items in another order.
                They first differ at [0]: 1 isn't 3.
                """)
        #expect(
            try message([1, 2, 3][1...], [2, 4]).contains("They first differ at [1]: 3 isn't 4."))
        #expect(
            try message(Data([1, 2]), Data([1, 3])) == """
                [1, 2] isn't [1, 3].
                Missing: 3
                Extra: 2
                They first differ at [1]: 2 isn't 3.
                """)
    }

    @Test func aLongListNamesAFewAndCountsTheRest() throws {
        #expect(
            try message(Array(0..<5), Array(0..<30))
                .contains("Missing: 5, 6, 7, 8, 9, 10, 11, 12, 13, 14 and 15 more\n"))
        // Two big lists with nothing in common only say where, and at once.
        let text = try message(Array(0..<100_000), Array(200_000..<300_000))
        #expect(text.hasSuffix("They first differ at [0]: 0 isn't 200000."))
        #expect(!text.contains("Missing"))
    }

    @Test func aSetSaysWhatIsMissingAndExtra() throws {
        let text = try message(["a", "c", "b"] as Set, ["d", "a"])
        #expect(text.hasSuffix(".\nMissing: \"d\"\nExtra: \"b\", \"c\""))
    }

    @Test func aDictionarySaysWhichKeysDiffer() throws {
        let text = try message(["a": 1, "b": 2, "c": 3], ["a": 1, "b": 5, "d": 4])
        #expect(
            text.hasSuffix(".\nMissing: \"d\": 4\nExtra: \"c\": 3\nDifferent: \"b\": 2 isn't 5"))
    }

    @Test func valuesWithTheSameDescriptionStillSayMore() throws {
        #expect(try message(Opaque(number: 1), Opaque(number: 2)).contains("number: 1"))
        #expect(
            try message(Hidden(number: 1), Hidden(number: 2))
                == "Both read a secret, but they aren't equal.")
        #expect(try message(Double.nan, .nan) == "Both read nan, but they aren't equal.")
    }

    // These are only Equatable on the main actor, where the check runs too.
    @MainActor @Test func itemsOfTheMainActorCanBeCompared() throws {
        let text = try message([OnMain(1), OnMain(2)], [OnMain(1), OnMain(3)])
        #expect(text.contains("They first differ at [1]: "))
    }
}

@MainActor private struct OnMain: @MainActor Equatable {
    var number: Int
    init(_ number: Int) { self.number = number }
}
