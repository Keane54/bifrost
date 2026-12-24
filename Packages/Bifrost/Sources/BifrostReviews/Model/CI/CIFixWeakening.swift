// Whether a test-only CI fix weakens the tests (docs/behaviour/reviews.md, "CI"), read from the
// patch git gives for the fix commit. It's a check of lines, so it can't see an expected value
// that changed, a looser matcher, a swapped import, an added mock or a hook that rewrites
// results, and the docs say as much.
import BifrostFoundation
import Foundation

extension CIFixRule {
    // The first file of the patch that the fix weakens, or nil. Every file here is a test's text,
    // and a fix weakens one when it:
    // - deletes, renames or copies it (git's "deleted file mode", "rename from" or "copy from"
    //   line), since a test that moves can fall out of its runner's pattern;
    // - only takes lines out of it;
    // - leaves fewer test declarations, or fewer assertions, on its code lines: the lines it
    //   removes count against the lines it adds, so a test taken out counts even when other lines
    //   go in, and a comment never counts, on a line of its own or after code, so commenting a
    //   test out takes it away;
    // - adds more skip, focus or known-issue markers on code lines than it takes out;
    // - adds a comment that holds a line of code it removed, a line that opens a block comment,
    //   which can hide tests that stay in the diff as context, or a line that leaves the file or
    //   part of it out of the build.
    package static func weakened(_ files: [PatchFile]) -> String? {
        files.first(where: weakens)?.path
    }

    private static let movedStarts = ["deleted file mode ", "rename from ", "copy from "]

    private static func weakens(_ file: PatchFile) -> Bool {
        if file.header.contains(where: { line in movedStarts.contains(where: line.hasPrefix) }) {
            return true
        }
        let lines = file.hunks.flatMap(\.lines)
        let added = changed(lines, "+")
        let removed = changed(lines, "-")
        if added.isEmpty && !removed.isEmpty { return true }
        let syntax = CommentSyntax(path: file.path)
        let addedCode = added.filter { !syntax.isComment($0) }
        let removedCode = removed.filter { !syntax.isComment($0) }
        // Each count reads a line the way that keeps the fix held when it's unclear: an added
        // line as holding the least it might, cut at its first comment mark even inside a string,
        // and a removed line as holding the most, with only the comments outside strings taken
        // out. Markers go the other way round, since more of them is what holds.
        let addedLeast = addedCode.map { syntax.cutAtComment($0) }
        let addedMost = addedCode.map { syntax.split($0).code }
        let removedLeast = removedCode.map { syntax.cutAtComment($0) }
        let removedMost = removedCode.map { syntax.split($0).code }
        let go = file.path.hasSuffix(".go")
        if declarations(in: addedLeast, go: go) < declarations(in: removedMost, go: go)
            || assertions(in: addedLeast) < assertions(in: removedMost)
            || markers(in: addedMost) > markers(in: removedLeast)
        {
            return true
        }
        let gone = Set((removedCode + removedMost.map { $0.trimmed() }).filter { !$0.isEmpty })
        return added.contains { line in
            syntax.leavesOutOfBuild(line) || syntax.opensBlock(line)
                || syntax.commentedText(line).map { gone.contains($0) } == true
        }
    }

    // The lines of one side of the patch (+ or -), without git's mark and trimmed. The mark is
    // the line's first scalar, as git writes it, since Swift reads a combining mark after it as
    // part of the same character.
    private static func changed(_ lines: [String], _ mark: Unicode.Scalar) -> [String] {
        lines.filter { $0.unicodeScalars.first == mark }.map {
            String(String.UnicodeScalarView($0.unicodeScalars.dropFirst())).trimmed()
        }
    }

    // The test cases and groups the lines declare, in the test tools of the repos: Jest, Vitest,
    // Mocha, Jasmine and Playwright (it, test, describe and their forms), RSpec, XCTest and Swift
    // Testing, pytest, unittest and Minitest, JUnit, Kotlin, C#, PHPUnit and Rust. Go's are its
    // Test, Benchmark, Fuzz and Example functions and its subtests, and only in a Go file, where
    // a func whose name starts with a lower-case test is a plain helper.
    private static func declarations(in lines: [String], go: Bool) -> Int {
        let declaration = #/
            \b(?:it|test|describe|context|specify|suite)
                (?:\.(?:only|skip|todo|each|concurrent|sequential|serial|parallel|fails|failing
                    |fixme|describe|step|skipIf|runIf))*\s*\(
            | \b(?:it|specify|scenario|example|describe|context|feature)\s+['"]
            | @(?:Test|ParameterizedTest|RepeatedTest|TestFactory|TestTemplate)\b
            | \[(?:Test|Fact|Theory|TestMethod|TestCase)\b
            | \b(?:def|function)\s+test\w*
            | \bclass\s+Test\w*
            | \#\[(?:\w+::)*test\b
            /#
        let function =
            go
            ? #/\bfunc\s+(?:\([^)]*\)\s*)?(?:Test|Benchmark|Fuzz|Example)(?![a-z])|\.Run\s*\(/#
            : #/\bfunc\s+test\w*/#
        return lines.reduce(0) {
            $0 + $1.matches(of: declaration).count + $1.matches(of: function).count
        }
    }

    // The assertions the lines make: expect and assert in their forms (expect(, assert.equal(,
    // assertEqual(, assertThat(, assert_eq!(, a bare assert statement), XCTest's and Swift
    // Testing's, C#'s Assert, testify's require, Chai's and Cypress's should, Go's t.Error and
    // t.Fatal, pytest.raises and RSpec's is_expected. Swift's \b follows Unicode's word rules,
    // which don't break at a dot between letters, so a name that can follow one
    // (self.assertEqual, cy.get().should) starts after any character that isn't part of a word.
    // The optional ! of a Rust macro sits in its own group, so a long run of spaces after a name
    // is never split every possible way between two \s*. A helper such as expectEqual counts, by
    // the capital after expect, and expectation( and expected( don't, as they assert nothing.
    private static func assertions(in lines: [String]) -> Int {
        let assertion = #/
            (?:^|\W)(?:expect(?:[A-Z]\w*)?|assert\w*|XCTAssert\w*|XCTFail|XCTUnwrap|Assert\.\w+
                |require\.\w+|should\w*)(?:\s*!)?\s*[(.]
            | ^assert\b
            | \#require\s*\(
            | \bIssue\.record\s*\(
            | \bt\.(?:Errorf?|Fatalf?|Fail|FailNow)\s*\(
            | \bpytest\.raises\b
            | \bis_expected
            /#
        return lines.reduce(0) { $0 + $1.matches(of: assertion).count }
    }

    // The markers that skip, focus or excuse a test in the same tools, Go and Python's unittest
    // included: .skip(, .only(, .todo(, .fails(, xit(, fit(, pending(, self.skipTest(,
    // pytest.xfail(, Swift Testing's .disabled( and .enabled(if:, withKnownIssue, XCTSkip,
    // t.Skip(, @Disabled, @Ignore, [Ignore], Skip = and #[ignore], Playwright's test.fail( and
    // JUnit's assumptions, pytest's module-wide pytestmark and ExUnit's skip tags. The names that
    // can follow a dot (unittest.SkipTest, Assumptions.assumeTrue) start after any character that
    // isn't part of a word, as above.
    private static func markers(in lines: [String]) -> Int {
        let marker = #/
            \.(?:skip|only|todo|fixme|skipIf|runIf|disabled|fails|failing|skipTest|xfail
                |importorskip)\s*[(.]
            | \.enabled\s*\(\s*if\s*:
            | \b(?:xit|xdescribe|xtest|xcontext|xspecify|xscenario|fit|fdescribe|ftest|fcontext
                |pending)\s*\(
            | (?:^|\W)(?:withKnownIssue|XCTSkip|XCTSkipIf|XCTSkipUnless|XCTExpectFailure
                |SkipTest)\b
            | \.Skip(?:Now|f)?\s*\(
            | @(?:pytest\.mark\.(?:skip|skipif|xfail)|unittest\.(?:skip\w*|expectedFailure)
                |Disabled\w*|Ignore)\b
            | \[Ignore\b
            | \bSkip\s*=
            | \#\[ignore\b
            | \btest\.fail\s*\(
            | (?:^|\W)assume\w*\s*\(
            | \bpytest\.mark\.(?:skip|skipif|xfail)\b
            | @(?:moduletag|tag)\s+(?::skip\b|skip:)
            /#
        return lines.reduce(0) { $0 + $1.matches(of: marker).count }
    }
}

// How a test file's language writes comments, by its last extension: "#" for Python, Ruby and
// the like, "//" and "/* */" for the C family, both for PHP, and none for anything else, such as
// a JSON fixture. An HTML comment counts in any file. Each line comes trimmed.
private struct CommentSyntax {
    private static let hashExtensions: Set<String> = [
        "py", "pyi", "rb", "ex", "exs", "r", "jl", "pl", "pm", "coffee", "cr", "nim", "yaml",
        "yml", "php",
    ]
    private static let slashExtensions: Set<String> = [
        "ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs", "swift", "go", "rs", "java", "kt",
        "kts", "scala", "groovy", "cs", "fs", "dart", "c", "h", "cc", "cpp", "hpp", "m", "mm",
        "php", "vue", "svelte", "css", "scss", "less",
    ]

    let hash: Bool
    let slash: Bool
    // PHP 8's attributes, #[Test], start with "#" but aren't comments.
    let attributes: Bool

    init(path: String) {
        let name = path.split(separator: "/").last ?? ""
        let last = name.split(separator: ".").last.map { $0.lowercased() } ?? ""
        hash = Self.hashExtensions.contains(last)
        slash = Self.slashExtensions.contains(last)
        attributes = last == "php"
    }

    func isComment(_ line: String) -> Bool {
        if line.hasPrefix("<!--") { return true }
        if slash, line.hasPrefix("//") || line.hasPrefix("/*") || line.hasPrefix("*") {
            return true
        }
        return hash && line.hasPrefix("#") && !(attributes && line.hasPrefix("#["))
    }

    // The text a comment holds without its comment marks, from a comment line or from the first
    // comment after code, or nil for a line with no comment or one that holds nothing.
    func commentedText(_ line: String) -> String? {
        var text: Substring
        if isComment(line) {
            text = Substring(line)
            for (open, close) in [("<!--", "-->"), ("/*", "*/")] where text.hasPrefix(open) {
                text = text.dropFirst(open.count)
                if text.hasSuffix(close) { text = text.dropLast(close.count) }
            }
        } else {
            guard let comment = split(line).comment else { return nil }
            text = Substring(comment)
        }
        let inner = text.drop(while: { $0 == "/" || $0 == "*" || $0 == "#" }).trimmed()
        return inner.isEmpty ? nil : inner
    }

    // The line cut at its first comment mark, even one inside a string, so it holds the least
    // code it might.
    func cutAtComment(_ line: String) -> String {
        var marks: [String] = []
        if slash { marks += ["//", "/*"] }
        if hash { marks.append("#") }
        let cut = marks.compactMap { line.range(of: $0)?.lowerBound }.min()
        return cut.map { String(line[..<$0]) } ?? line
    }

    // The code of a line with its comments taken out, and the text of its first comment. A mark
    // inside quotes stays code, and a closed /* */ in the middle goes with the code after it
    // kept, so the code is the most the line might hold. A quote it reads wrongly, such as a
    // Rust lifetime, keeps more as code, which only ever holds more.
    func split(_ line: String) -> (code: String, comment: String?) {
        var code = ""
        var comment: String?
        var quote: Character?
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if let open = quote {
                code.append(character)
                index = line.index(after: index)
                if character == "\\", index < line.endIndex {
                    code.append(line[index])
                    index = line.index(after: index)
                } else if character == open {
                    quote = nil
                }
                continue
            }
            let rest = line[index...]
            if slash, rest.hasPrefix("//") {
                return (code, comment ?? String(rest.dropFirst(2)))
            }
            if slash, rest.hasPrefix("/*") {
                let body = rest.dropFirst(2)
                guard let close = body.range(of: "*/") else {
                    return (code, comment ?? String(body))
                }
                comment = comment ?? String(body[..<close.lowerBound])
                code.append(" ")
                index = close.upperBound
                continue
            }
            if hash, character == "#", !(attributes && rest.hasPrefix("#[")) {
                return (code, comment ?? String(rest.dropFirst()))
            }
            if character == "\"" || character == "'" || character == "`" { quote = character }
            code.append(character)
            index = line.index(after: index)
        }
        return (code, comment)
    }

    // True for a line that leaves the file, or part of it, out of the build or the test run,
    // comment or not: Go's //go:build and // +build constraints, Rust's #![cfg(...)],
    // #[cfg(...)] and #[cfg_attr(...)], a preprocessor #if in the C family, Swift and C#, and
    // Ruby's and Perl's __END__.
    func leavesOutOfBuild(_ line: String) -> Bool {
        if line.hasPrefix("//go:build") || line == "__END__" { return true }
        if line.hasPrefix("//"), line.dropFirst(2).trimmed().hasPrefix("+build") { return true }
        if ["#![cfg", "#[cfg(", "#[cfg_attr("].contains(where: line.hasPrefix) { return true }
        guard slash else { return false }
        return ["#if", "#ifdef", "#ifndef"].contains { start in
            line.hasPrefix(start + " ") || line.hasPrefix(start + "(")
        }
    }

    // True for a line that opens a block comment and doesn't close it: "/*" with no "*/" after
    // it, "#if false" or "#if 0" in the C family, a line that starts a Python string block with
    // """ or ''' and doesn't end it, Ruby's =begin, or "<!--" with no "-->" after it.
    func opensBlock(_ line: String) -> Bool {
        if Self.opens(line, "<!--", "-->") { return true }
        if slash, !line.hasPrefix("//") {
            if Self.opens(line, "/*", "*/") { return true }
            for start in ["#if false", "#if 0"]
            where line == start || line.hasPrefix(start + " ") {
                return true
            }
        }
        guard hash else { return false }
        if line == "=begin" || line.hasPrefix("=begin ") { return true }
        return ["\"\"\"", "'''"].contains { quotes in
            line.hasPrefix(quotes) && line.components(separatedBy: quotes).count % 2 == 0
        }
    }

    // True when the last open mark of the line comes after its last close mark, or it has no
    // close mark.
    private static func opens(_ line: String, _ open: String, _ close: String) -> Bool {
        guard let opened = line.range(of: open, options: .backwards) else { return false }
        guard let closed = line.range(of: close, options: .backwards) else { return true }
        return closed.lowerBound < opened.upperBound
    }
}
