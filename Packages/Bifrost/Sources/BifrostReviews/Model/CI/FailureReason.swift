// Why a step of a CI job failed, as its own log says it (docs/behaviour/review-window.md,
// "Checks"): the test, the message, and the file and line in the repository. It's pure text with no
// guesses. Every word is copied from the log, and a file is only named when it's surely that one.
import Foundation

// Every file of the repository, for what a path in a log can mean.
package struct LogFiles: Sendable {
    private let paths: Set<String>
    // By the name at the end, as the search for a part of a path would take long otherwise.
    private let byName: [Substring: [String]]

    package init(_ paths: some Sequence<String>) {
        self.paths = Set(paths)
        byName = Dictionary(grouping: self.paths) { Self.name($0[...]) }
    }

    private static func name(_ path: Substring) -> Substring {
        path.lastIndex(of: "/").map { path[path.index(after: $0)...] } ?? path
    }

    // Where a runner puts the repository, and the ways a tool writes the folder it's in.
    private static let checkouts = [
        // work/<repository>/<repository>/, and _work on a runner of your own.
        #"^(?:file://)?/(?:[^/]+/)+?_?work/[^/]+/[^/]+/"#, #"^[A-Z]:/a/[^/]+/[^/]+/"#,
        #"^/github/workspace/"#,
    ].map(FailureRule.pattern)
    private static let outside = FailureRule.pattern(
        #"(?:^|/)node_modules/|^node:|/toolchains?/|^/usr/|site-packages|/\.cargo/|/rustc/"#
            + #"|DerivedData|(?:^|/)\.build/"#)

    // The repository's own path for a path in a log, or nil. It never picks one of two.
    func find(_ path: String) -> String? {
        var path = path.replacing("\\", with: "/").trimmingCharacters(in: .whitespaces)
        if Self.outside.fits(path) { return nil }
        for checkout in Self.checkouts {
            let whole = NSRange(location: 0, length: path.utf16.count)
            guard let match = checkout.firstMatch(in: path, range: whole),
                let range = Range(match.range, in: path)
            else { continue }
            path.removeSubrange(range)
            // It's from the top of the repository, so it's this file or none.
            return paths.contains(path) ? path : nil
        }
        if path.hasPrefix("./") { path.removeFirst(2) }
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("../") else { return nil }
        // A tool can run in a folder of the repository and leave that out.
        let ends = (byName[Self.name(path[...])] ?? []).filter {
            $0 == path || $0.hasSuffix("/" + path)
        }
        return ends.count == 1 ? ends[0] : nil
    }
}

package struct FailureReason: Sendable, Equatable {
    // The test that failed, when it was one.
    package var test: String?
    package var message: String
    // A file of the repository, and the line in it.
    package var file: String?
    package var line: Int?
    // The lines of the log that say it, counted from 0.
    package var lines: Range<Int>

    package static let mostMessage = 400
    // A line longer than this is never the one that says why.
    static let mostLine = 20_000
    private static let mostUnder = 60

    private struct Found {
        var kind: FailureRule.Kind
        var reason: FailureReason

        // One with a place comes before one without, and otherwise the first one.
        var rank: Int {
            if reason.test != nil { return 0 }
            if reason.file != nil { return reason.line != nil ? 1 : 2 }
            return kind == .workflow ? 3 : 4
        }
    }

    // The reason the lines give, or else the file they send you to for it.
    package static func find(
        in lines: [String], files: LogFiles
    ) -> (reason: FailureReason?, pointsTo: String?) {
        let best = found(in: lines, files).enumerated().min {
            ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset)
        }?.element
        if let best, best.rank < 3 { return (best.reason, nil) }
        if let other = lines.lazy.compactMap(otherLog).first { return (nil, other) }
        return (best?.reason, nil)
    }

    private static func otherLog(_ line: String) -> String? {
        guard line.count <= mostLine, line.contains("FAIL") || line.contains("fail") else {
            return nil
        }
        return FailureRule.namesLog.parts(["file"], in: line)?["file"]
    }

    private static func found(in lines: [String], _ files: LogFiles) -> [Found] {
        var all: [Found] = []
        // Which rule each line has, as the end of one failure is where the next one starts.
        let rules = lines.map(rule)
        let hasPytest = rules.contains { $0?.kind == .pytest }
        var pytest = PytestPlaces()
        let passes = passes(in: lines)
        for (at, line) in lines.enumerated() {
            if hasPytest { pytest.read(line, files) }
            guard let rule = rules[at], !FailureRule.passed.fits(line) else { continue }
            let limit = min(at + 1 + mostUnder, lines.count)
            let end =
                (at + 1..<limit).first {
                    rules[$0].map { $0.kind != .workflow && $0.kind != .nodeTest } ?? false
                } ?? limit
            // Any tool can print "error: ...", and Rust says where right under it.
            let isRust = rule.kind == .rustc
            if let reason = reason(
                rule, at: at, end: isRust ? min(end, at + 4) : end, in: lines, files, pytest),
                !isRust || reason.file != nil,
                passes[name(of: reason, rule, line), default: -1] < at
            {
                all.append(Found(kind: rule.kind, reason: reason))
            }
        }
        return all
    }

    // The last line that says a test passed, for each one that has such a line.
    private static func passes(in lines: [String]) -> [String: Int] {
        var passes: [String: Int] = [:]
        var isFlaky = false
        for (at, line) in lines.enumerated() where line.utf8.count <= mostLine {
            if holds(line, "flaky"), FailureRule.flaky.fits(line) {
                isFlaky = true
            } else if isFlaky, FailureRule.count.fits(line) {
                isFlaky = false
            } else if isFlaky {
                // The line has the same row of dashes after it as the failure has.
                passes[line.trimmingCharacters(in: CharacterSet(charactersIn: " ─"))] = at
            } else if holds(line, "' passed") || holds(line, "--- PASS: "),
                let parts = FailureRule.passedTest.parts(["test", "go"], in: line),
                let test = parts["test"] ?? parts["go"]
            {
                passes[test] = at
            }
        }
        return passes
    }

    // What passes(in:) calls the test. Playwright's has the browser and the place as well.
    private static func name(
        of reason: FailureReason, _ rule: FailureRule, _ line: String
    ) -> String {
        rule.kind == .playwright
            ? FailureRule.playwrightNumber.parts(["name"], in: line)?["name"] ?? ""
            : reason.test ?? ""
    }

    private static func rule(_ line: String) -> FailureRule? {
        guard line.utf8.count <= mostLine else { return nil }
        return FailureRule.all.first { holds(line, $0.word) && $0.pattern.fits(line) }
    }

    // Most lines hold none of the words, and this has to look at every one of them.
    private static func holds(_ line: String, _ word: String) -> Bool {
        var (line, word) = (line, word)
        return line.withUTF8 { line in
            word.withUTF8 { word in
                guard let start = line.baseAddress, let first = word.baseAddress else {
                    return false
                }
                return memmem(start, line.count, first, word.count) != nil
            }
        }
    }

    private static func reason(
        _ rule: FailureRule, at: Int, end: Int, in lines: [String], _ files: LogFiles,
        _ pytest: PytestPlaces
    ) -> FailureReason? {
        guard let parts = rule.pattern.parts(["file", "line", "test", "msg"], in: lines[at])
        else { return nil }
        var message = parts["msg"]
        var last = at
        if message == nil, rule.rest == .below {
            let under = (at + 1..<max(end, at + 1)).first {
                !FailureRule.noise.fits(lines[$0])
            }
            message = under.map { lines[$0].trimmingCharacters(in: .whitespaces) }
            last = under ?? at
            // The short list of what failed comes before the reasons.
            if rule.kind == .nodeTest, message.map(FailureRule.isResult.fits) != true {
                return nil
            }
        }
        var file = parts["file"].flatMap(files.find)
        var line = file == nil ? nil : parts["line"].flatMap(Int.init)
        if rule.rest == .above {
            let over = (0..<at).last { !FailureRule.hasNumber.fits(lines[$0]) }
            file = over.flatMap { files.find(lines[$0]) }
            line = file == nil ? nil : parts["line"].flatMap(Int.init)
        }
        // One with a place of its own that isn't in the repository is about something else. What
        // comes under pytest's summary is too, as its traces are over it.
        let isSummary = rule.kind == .pytest || rule.kind == .pytestError
        if line == nil, parts["line"] == nil, !isSummary,
            let place = place(in: lines[at + 1..<max(end, at + 1)], files) {
            (file, line) = place
        }
        if rule.kind == .pytest, let file, let test = parts["test"] {
            line = pytest.line(of: test, in: file)
        }
        guard let message, !FailureRule.empty.fits(message) else { return nil }
        return FailureReason(
            test: parts["test"], message: String(message.prefix(mostMessage)), file: file,
            line: line, lines: at..<(last + 1))
    }

    // The first line of a stack that's in the repository.
    private static func place(
        in lines: ArraySlice<String>, _ files: LogFiles
    ) -> (String?, Int?)? {
        for line in lines where line.utf8.count <= mostLine {
            for pattern in FailureRule.stack {
                guard let parts = pattern.parts(["file", "line"], in: line),
                    let file = parts["file"].flatMap(files.find),
                    let number = parts["line"].flatMap(Int.init)
                else { continue }
                return (file, number)
            }
        }
        return nil
    }
}
