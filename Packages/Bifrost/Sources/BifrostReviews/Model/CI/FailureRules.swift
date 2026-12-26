// What a line of a CI log looks like when a tool says that something failed in it, a rule for each
// shape (docs/behaviour/review-window.md, "Checks"). Nothing here guesses: a line with no rule says
// nothing, and a bare "Error: ..." has none, as a test that passed can print one too.
import Foundation

struct FailureRule: Sendable {
    enum Kind: Sendable, Equatable {
        case vitest, jest, swiftTesting, xctest, pytest, pytestError, goTest, rustPanic, nodeTest
        case playwright, tsc, xcode, rustc, compiler, goBuild, biome, eslint, workflow
    }

    // Where the message and the place are, when they aren't on the line itself.
    enum Rest: Sendable, Equatable {
        // The message is under it.
        case below
        // The file is the last line over it with no number of its own.
        case above
        case none
    }

    let kind: Kind
    // A line without this isn't one, which is quicker to find out than what the pattern does.
    let word: String
    let pattern: NSRegularExpression
    var rest = Rest.none

    static func pattern(_ text: String) -> NSRegularExpression {
        guard let pattern = try? NSRegularExpression(pattern: text) else {
            preconditionFailure("The pattern \(text) isn't one")
        }
        return pattern
    }

    private init(_ kind: Kind, _ word: String, _ pattern: String, _ rest: Rest = .none) {
        self.kind = kind
        self.word = word
        self.pattern = Self.pattern(pattern)
        self.rest = rest
    }

    // The first rule that a line fits is the one it has, so the narrow ones come first.
    static let all: [FailureRule] = [
        // Tests.
        FailureRule(
            .vitest, "FAIL",
            #"^\s*FAIL\s+(?:\|?[\w@./\- ]+?\|?\s+)?(?<file>[\w@./\-\[\]]+\.\w+) > (?<test>.+)$"#,
            .below),
        FailureRule(.jest, "\u{25CF}", #"^\s*● (?<test>.+ › .+)$"#, .below),
        FailureRule(
            .swiftTesting, "recorded an issue",
            #"^. (?:Test|Suite) "?(?<test>.+?)"? recorded an issue(?: with .*?)?"#
                + #" at (?<file>[^:]+\.swift):(?<line>\d+):\d+: (?<msg>.+)$"#),
        FailureRule(
            .xctest, ": error: -[",
            #"^(?<file>/[^:]+\.swift|/[^:]+\.mm?):(?<line>\d+): error: -\[(?<test>[^\]]+)\]"#
                + #" : (?<msg>.+)$"#),
        FailureRule(
            .pytest, "FAILED ",
            #"^FAILED (?<file>[^:]+\.py)::(?<test>\S+)(?: - (?<msg>.+))?$"#),
        FailureRule(
            .pytestError, "ERROR ",
            #"^ERROR (?<file>[^: ]+\.py)(?:::(?<test>\S+))?(?: - (?<msg>.+))?$"#),
        FailureRule(.goTest, "--- FAIL: ", #"^\s*--- FAIL: (?<test>\S+) \([\d.]+s\)$"#, .below),
        FailureRule(
            .rustPanic, "panicked at",
            #"^thread '(?<test>[^']+)'(?: \(\d+\))? panicked at "#
                + #"(?<file>[^:]+\.rs):(?<line>\d+):\d+:$"#, .below),
        FailureRule(.nodeTest, "\u{2716}", #"^\s*✖ (?<test>.+?) \([\d.]+ms\)$"#, .below),
        FailureRule(
            .playwright, " \u{203A} ",
            #"^\s*\d+\) (?:\[[^\]]+\] › )?(?<file>[^:]+\.\w+):(?<line>\d+):\d+ › "#
                + #"(?<test>.+?)[ ─]*$"#, .below),
        // Compilers and linters.
        FailureRule(
            .tsc, "error TS",
            #"^(?<file>[^\s(:][^(:]*\.[cm]?[jt]sx?)[(:](?<line>\d+)[,:]\d+\)?(?::| -) error "#
                + #"(?<msg>TS\d+: .+)$"#),
        FailureRule(
            .xcode, "failed with a nonzero exit code",
            #"^error: (?<msg>\w+) (?<file>/\S+) failed with a nonzero exit code\b.*$"#),
        FailureRule(
            .rustc, "error",
            #"^error(?:\[E\d+\])?: "#
                + #"(?<msg>(?!could not compile|aborting due|test failed).+)$"#),
        FailureRule(
            .compiler, "error: ",
            #"^(?<file>[^\s:][^:]*\.\w+):(?<line>\d+):\d+: (?:fatal )?error: (?<msg>.+)$"#),
        FailureRule(
            .goBuild, ".go:",
            #"^(?:vet: )?(?<file>[\w./\-]+\.go):(?<line>\d+):\d+: (?<msg>.+)$"#),
        FailureRule(
            .biome, ":",
            #"^(?<file>[\w@./\-\[\]]+\.\w+):(?<line>\d+):\d+ "#
                + #"(?<msg>(?:lint|parse|assist|suppressions)[\w/]*.*)$"#, .below),
        FailureRule(
            .eslint, " error ",
            #"^\s+(?<line>\d+):\d+\s+error\s+(?<msg>.+?)\s{2,}[@\w/\-]+$"#, .above),
        // What the workflow says itself.
        FailureRule(
            .workflow, "error", #"^(?:##\[error\]|::error(?: [^:]*)?::)(?<msg>.+)$"#),
    ]

    // These say that something failed and never what.
    static let empty = pattern(
        #"^(?:(?:error: )?(?:Build failed|fatalError|A test failed|failures?"#
            + #"|Command failed with exit code \d+\.?|Test failed\. See above.*"#
            + #"|test failed, to rerun .*|.*failed with a nonzero exit code\.?.*)"#
            + #"|(?:##\[error\])?(?:Process completed with exit code \d+\.?"#
            + #"|The process .* failed with exit code \d+))$"#)
    // A warning, a note, or a test that starts or passes. An error's words mean nothing in one.
    static let passed = pattern(
        #"^\s*[✔✓◇]|^(?:\S+:\d+:\d+: )?(?:warning|note): |^::(?:warning|notice|debug)"#
            + #"|^##\[(?:warning|debug|command)\]"#)
    // A test that passed, for the tools whose name for it is of that one test and no other. A job
    // can run what failed again.
    static let passedTest = pattern(
        #"^Test Case '-\[(?<test>[^\]]+)\]' passed|^\s*--- PASS: (?<go>\S+) \("#)
    // Playwright lists what passed in the end under this, and the next count ends that list.
    static let flaky = pattern(#"^\s*\d+ flaky$"#)
    static let count = pattern(#"^\s*\d+ [a-z ]+(?:\(|$)"#)
    static let playwrightNumber = pattern(#"^\s*\d+\) (?<name>.+?)[ ─]*$"#)
    // A line about a failure that says which file has the rest.
    static let namesLog = pattern(
        #"(?i)(?:log|output|report|details?)\)?:?\s*(?:in|at|is)?\s*"#
            + #"(?<file>[\w./\-]+\.(?:log|txt|xml|html|xcresult))"#)
    // The line of a stack that says where in the code it was.
    static let stack = [
        #"^\s*❯ (?:.+? )?(?<file>[^\s:()]+\.\w+):(?<line>\d+):\d+"#,
        #"^\s+at (?:.+? \()?(?:file://)?(?<file>[^\s:()]+\.\w+):(?<line>\d+):\d+\)?"#,
        python,
        #"^\s*-->\s*(?<file>[^\s:]+):(?<line>\d+):\d+"#,
        #"^\s+(?<file>[\w./\-]+_test\.go):(?<line>\d+): "#,
    ].map(pattern)
    static let pythonPlace = pattern(python)
    private static let python = #"^(?<file>[\w./\-]+\.py):(?<line>\d+): "#
    // Lines with nothing to read in them.
    static let noise = pattern(#"^\s*$|^##\[(?:end)?group\]|^\s*[⎯─=_\-]{5,}|\[ELIFECYCLE\]"#)
    static let isResult = pattern(#"Error|failed|expected"#)
    static let hasNumber = pattern(#"^\s+\d+:\d+\s"#)
}

extension NSRegularExpression {
    func fits(_ text: String) -> Bool {
        firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    // The named parts of the first match, those that matched. nil: it doesn't fit.
    func parts(_ names: [String], in text: String) -> [String: String]? {
        let whole = text as NSString
        guard let match = firstMatch(in: text, range: NSRange(location: 0, length: whole.length))
        else { return nil }
        var parts: [String: String] = [:]
        for name in names where pattern.contains("(?<\(name)>") {
            let range = match.range(withName: name)
            if range.location != NSNotFound { parts[name] = whole.substring(with: range) }
        }
        return parts
    }
}
