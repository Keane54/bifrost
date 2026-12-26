// The texts and the names of Hand over (docs/behaviour/actions.md, "Hand over"): the request
// prompt, the first prompt of the new session, the name of the new session and the name of the
// note file.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostSessions

// A Gregorian calendar in a fixed time zone, so the file name of a test never depends on the
// zone of the Mac.
private func calendar(_ zone: String) throws -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: zone))
    return calendar
}

@Suite("the texts of Hand over")
struct HandOverTextTests {
    @Test func theNewNameTakesTheNextFreeNumber() {
        expectEqual(HandOverText.newName("x", taken: []), "x (2)")
        expectEqual(HandOverText.newName("x (2)", taken: []), "x (3)")
        // Each taken name is skipped.
        expectEqual(HandOverText.newName("x (2)", taken: ["x (3)"]), "x (4)")
        expectEqual(HandOverText.newName("x", taken: ["x (2)", "x (3)"]), "x (4)")
        // Only " (n)" at the end is a number.
        expectEqual(HandOverText.newName("x (2) y", taken: []), "x (2) y (2)")
        expectEqual(HandOverText.newName("x(2)", taken: []), "x(2) (2)")
        expectEqual(HandOverText.newName("x ()", taken: []), "x () (2)")
        expectEqual(HandOverText.newName("x (\u{0663})", taken: []), "x (\u{0663}) (2)")
        // A number that is too large for a count is no number.
        let huge = "x (\(Int.max))"
        expectEqual(HandOverText.newName(huge, taken: []), "\(huge) (2)")
    }

    // The base is cut so that the name has 64 Characters or less, and a space at the end of the
    // cut goes. An emoji counts as one Character.
    @Test func aLongNameIsCutBeforeItsNumber() {
        let long = String(repeating: "a", count: 64)
        let name = HandOverText.newName(long, taken: [])
        expectEqual(name, String(repeating: "a", count: 60) + " (2)")
        expectEqual(name.count, NewSessionSpec.maxName)
        let spaced = String(repeating: "b", count: 59) + " cdef"
        expectEqual(
            HandOverText.newName(spaced, taken: []), String(repeating: "b", count: 59) + " (2)")
        let emoji = String(repeating: "\u{1F680}", count: 64)
        expectEqual(
            HandOverText.newName(emoji + " (9)", taken: []),
            String(repeating: "\u{1F680}", count: 59) + " (10)")
    }

    // Each run of characters other than ASCII letters, digits, ".", "_" and "-" becomes one "-".
    // A "-" at the ends goes, the name part has 64 characters or less, and an empty name gives
    // "session". The date and the time are local, in the time zone of the calendar.
    @Test func theNoteFileNameHasOnlySafeCharacters() throws {
        let at = Date(timeIntervalSince1970: 1_795_000_000)  // 2026-11-18 11:06:40 UTC
        let london = try calendar("Europe/London")
        expectEqual(
            HandOverText.noteFileName("my session/../\u{E9} x", at: at, calendar: london),
            "my-session-..-x-20261118-110640.md")
        let tokyo = try calendar("Asia/Tokyo")
        expectEqual(
            HandOverText.noteFileName("bifrost-test-s", at: at, calendar: tokyo),
            "bifrost-test-s-20261118-200640.md")
        expectEqual(
            HandOverText.noteFileName(" -x- ", at: at, calendar: london),
            "x-20261118-110640.md")
        for empty in ["\u{1F680}", "", "---"] {
            expectEqual(
                HandOverText.noteFileName(empty, at: at, calendar: london),
                "session-20261118-110640.md")
        }
        // The cut can leave a "-" at the end, and that "-" goes too.
        let long = String(repeating: "a", count: 63) + " b"
        expectEqual(
            HandOverText.noteFileName(long, at: at, calendar: london),
            String(repeating: "a", count: 63) + "-20261118-110640.md")
        let file = HandOverText.noteFileName("a\0/b\u{202E}c", at: at, calendar: london)
        expectEqual(file, "a-b-c-20261118-110640.md")
    }

    // The rules text keeps its own line breaks, and one line break at its end is not there two
    // times. The request line comes first, and each marker is on a line of its own.
    @Test func thePromptHoldsTheRulesUnchanged() {
        let rules = "# Rules\n\n- Keep the user's words: \"$HOME\" and `code`.\n  Indented.\n"
        let prompt = HandOverText.prompt(rules: rules, requestID: "ab12cd34")
        let lines = prompt.components(separatedBy: "\n")
        expectEqual(lines.first, "Bifrost hand-over request ab12cd34")
        expectEqual(HandOverText.requestLine("ab12cd34"), "Bifrost hand-over request ab12cd34")
        let body = String(rules.dropLast())
        #expect(prompt.contains("\n\n" + body + "\n\nPut the note in your reply"))
        #expect(!prompt.contains("Indented.\n\n\n"))
        expectEqual(
            lines.suffix(3), [HandOverText.noteStart, "<the note>", HandOverText.noteEnd])
        expectEqual(
            lines[2],
            "Write a hand-over note for this session now. Use no tool, write no file, and "
                + "change nothing. A new session continues the work from the note. The rules for "
                + "the note follow.")
        expectEqual(HandOverText.noteStart, "[[BIFROST-HAND-OVER-NOTE-START]]")
        expectEqual(HandOverText.noteEnd, "[[BIFROST-HAND-OVER-NOTE-END]]")
        // A rules text with no line break at its end stays as it is.
        #expect(HandOverText.prompt(rules: "R", requestID: "x").contains("\n\nR\n\n"))
    }

    @Test func theContinuePromptOnlyNamesTheFileOfTheNote() {
        let prompt = HandOverText.continuePrompt(notePath: "/h/n.md")
        expectEqual(
            prompt,
            "Continue the work of an earlier session. Its hand-over note is saved at "
                + "/h/n.md. Read that file first, then continue with its next steps. Ask the user "
                + "when something is not clear.")
    }
}
