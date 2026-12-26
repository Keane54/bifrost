// The colours of code (docs/behaviour/review-diff.md, "Colours"). A mistake may be ugly for a line,
// but it can't run on to the end of the file, and a place can't be outside its line.
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the colours of code", .testTimeLimit)
struct CodeColoursTests {
    // Each line as "<kind> <text>" for what has a colour in it.
    private func shown(_ text: String, _ path: String) -> [[String]] {
        let colours = CodeColours(Data(text.utf8), path: path)
        return text.components(separatedBy: "\n").enumerated().map { index, line in
            let units = Array(line.utf16)
            return colours.line(index + 1).map {
                "\($0.kind) \(String(decoding: units[$0.range], as: UTF16.self))"
            }
        }
    }

    private static let samples: [(String, String, [String])] = [
        (
            "a.swift", #"let size: Int = 0x1F // "no""#,
            ["keyword let", "type Int", "number 0x1F", "comment // \"no\""]
        ),
        (
            "a.swift", ##"f(.default, #"a"b"#, set: 1)"##,
            ["function f", ##"string #"a"b"#"##, "number 1"]
        ),
        (
            "a.swift", #""a \(b ? "c" : d.count) e""#,
            [#"string "a \("#, "string \"c\"", "string ) e\""]
        ),
        (
            "a.tsx", "const a = <p title='b'>Don't</p> // c",
            ["keyword const", "string 'b'", "comment // c"]
        ),
        (
            "a.ts", "x = /[/'`]+/g.test(`a${b}`)",
            ["string /[/'`]+/g", "function test", "string `a${", "string }`"]
        ),
        (
            "a.ts", "type A = { type: 1 / 2 / n }",
            ["keyword type", "type A", "number 1", "number 2"]
        ),
        ("a.py", "@cached\\", ["keyword @cached"]),
        ("a.tsx", "<A>Sign in for {b} // of it</A>", ["type A", "type A"]),
        (
            "a.tsx", "class B<C> extends D<E> { }",
            ["keyword class", "type B", "type C", "keyword extends", "type D", "type E"]
        ),
        ("a.py", "x = None  # don't", ["keyword None", "comment # don't"]),
        ("a.go", "var a = `b\\` + \"c\"", ["keyword var", "string `b\\`", "string \"c\""]),
        ("a.rs", "fn f<'a>(x: &'a str) { 'b' }", ["keyword fn", "type str", "string 'b'"]),
        (
            "a.kt", "val a = \"${b(\"c\")}\"",
            ["keyword val", "string \"${", "function b", "string \"c\"", "string }\""]
        ),
        (
            "a.java", "@Test void f() { return 5L; }",
            [
                "keyword @Test", "keyword void", "function f", "keyword return", "number 5L",
            ]
        ),
        ("a.cpp", "#include <a> // 1'000", ["keyword #include", "comment // 1'000"]),
        ("a.cpp", "int a = 1'000;", ["type int", "number 1'000"]),
        ("a.cs", #"var a = @"c:\" + "b";"#, ["keyword var", #"string @"c:\""#, "string \"b\""]),
        ("a.php", "it's <?php echo 'a'; ?> it's", ["keyword echo", "string 'a'"]),
        (
            "a.rb", "puts \"#{a['b']} c\" if x # d",
            [
                "string \"#{", "string 'b'", "string } c\"", "keyword if", "comment # d",
            ]
        ),
        ("a.sql", "SELECT 'it''s' -- a", ["keyword SELECT", "string 'it''s'", "comment -- a"]),
        (
            "a.sh", "if test $# -gt 1; then echo for; fi # a",
            [
                "keyword if", "number 1", "keyword then", "keyword fi", "comment # a",
            ]
        ),
        ("a.yml", "- name: don't # a", ["keyword name", "comment # a"]),
        (
            "a.yml", "a: [1.5, 'b', true]",
            ["keyword a", "number 1.5", "string 'b'", "keyword true"]
        ),
        (
            "a.json", #"{"a": "b", "c": null}"#,
            [
                "keyword \"a\"", "string \"b\"", "keyword \"c\"", "keyword null",
            ]
        ),
        (
            "a.html", "<a href=\"b\">it's</a><!-- c -->",
            [
                "keyword a", "string \"b\"", "keyword a", "comment <!-- c -->",
            ]
        ),
        (
            "a.scss", "@media { a: url(http://b) 10px; } // c",
            [
                "keyword @media", "function url", "number 10px", "comment // c",
            ]
        ),
        (
            "a.tf", "resource \"a\" \"b\" { c = \"${d[\"e\"]}\" }",
            [
                "keyword resource", "string \"a\"", "string \"b\"", "string \"${", "string \"e\"",
                "string }\"",
            ]
        ),
        // A name right before a bracket is a function, but not a keyword, a type or a "$(".
        (
            "a.ts", "if (a) { b.markTheAttemptAsUnknownForNow(c); new D(e (f)) }",
            [
                "keyword if", "function markTheAttemptAsUnknownForNow", "keyword new", "type D",
            ]
        ),
        (
            "a.swift", "func f(a: Int) { if(g()) {} }",
            [
                "keyword func", "function f", "type Int", "keyword if", "function g",
            ]
        ),
        ("a.sh", "a() { echo $(b) }", ["function a"]),
        // The ID of a commit isn't a number.
        ("a.py", "a = 12ab34cd56", []),
        ("README.md", "let a = 1", []),
        ("LICENSE", "for if", []),
    ]

    @Test(arguments: samples.indices)
    func aLineOfEachLanguage(_ index: Int) {
        let (path, text, expected) = Self.samples[index]
        expectEqual(shown(text, path), [expected])
    }

    @Test func aScriptWithNoEndingGoesByItsFirstLine() {
        expectEqual(
            shown("#!/usr/bin/env python3\nNone", "run"),
            [
                ["comment #!/usr/bin/env python3"], ["keyword None"],
            ])
    }

    @Test func whatStartsOnAnEarlierLineIsKnown() {
        expectEqual(
            shown("/* a\n it's */ let b", "a.swift"),
            [
                ["comment /* a"], ["comment  it's */", "keyword let"],
            ])
        expectEqual(
            shown("/* /* */\n*/ let b", "a.swift"),
            [
                ["comment /* /* */"], ["comment */", "keyword let"],
            ])
        expectEqual(
            shown("`a\n${`b`}\nc` + 1", "a.js"),
            [
                ["string `a"], ["string ${", "string `b`", "string }"], ["string c`", "number 1"],
            ])
        expectEqual(
            shown("cat <<'EOF' | x\nit's\nEOF\nfi", "a.sh"),
            [
                [], ["string it's"], [], ["keyword fi"],
            ])
        expectEqual(
            shown("run: |\n  it's\n\n  # b\nc: 1", "a.yaml"),
            [
                ["keyword run"], ["string it's"], [], ["string # b"], ["keyword c", "number 1"],
            ])
    }

    // The rest of a file never turns into one string or comment.
    @Test(arguments: [
        ("a.swift", "\"\"\""), ("a.swift", "/*"), ("a.swift", "\"\\("), ("a.ts", "`"),
        ("a.ts", "`${"), ("a.ts", "'"), ("a.py", "'''"), ("a.go", "`"), ("a.rs", "\""),
        ("a.sh", "\""), ("a.sh", "x <<EOF"), ("a.php", "<?php '"), ("a.rb", "<<~SQL"),
        ("a.sql", "'"), ("a.cs", "@\""), ("a.html", "<!--"), ("a.html", "<a b=\""),
    ])
    func whatNeverEndsIsNothing(_ path: String, _ opening: String) {
        let line = path == "a.html" ? "<i>" : "a = 1"
        let text = "\(opening)\n" + Array(repeating: line, count: 5).joined(separator: "\n")
        let expected = path == "a.html" ? ["keyword i"] : ["number 1"]
        #expect(shown(text, path).dropFirst().allSatisfy { $0 == expected })
    }

    @Test func placesCountInUTF16() {
        expectEqual(
            shown("\"é🙂\" + 1 // 🙂", "a.go"), [["string \"é🙂\"", "number 1", "comment // 🙂"]])
        // The ending isn't part of a line.
        let windows = CodeColours(Data("// a\r\n/* b\r\n*/".utf8), path: "a.go")
        expectEqual((1...3).map { windows.line($0).map(\.range) }, [[0..<4], [0..<4], [0..<2]])
        // A bad byte is one character in the text, and its line stays plain.
        let bad = CodeColours(Data("// a".utf8) + [0xFF, 0x0A] + Data("// b".utf8), path: "a.go")
        #expect(bad.line(1).isEmpty && bad.line(2).map(\.range) == [0..<4])
    }

    @Test func aLargeFileAndALongLineStayPlain() {
        let line = "let a = 1\n"
        let file = String(repeating: line, count: CodeColours.maxBytes / line.utf8.count + 1)
        expectEqual(CodeColours(Data(file.utf8), path: "a.swift"), .plain)
        let long = "\"" + String(repeating: "a", count: CodeColours.maxLine) + "\"\nlet a"
        expectEqual(shown(long, "a.swift"), [[], ["keyword let"]])
    }

    // Real code cut at any place, with something added that opens or closes: every place is in its
    // line, in order, and none is over another.
    @Test func anyTextGivesPlacesInItsLines() throws {
        let code = try Data(
            contentsOf: Repo.root().appending(
                path: "Packages/Bifrost/Sources/BifrostReviews/Model/Diff/CodeScanner.swift"))
        let added = [
            "`", "${", "\"\"\"", "'", "/*", "\\(", "\\", "<<EOF\n", "?>", "🙂", "|\n", "<a \"",
        ]
        let endings = [
            "swift", "ts", "py", "rs", "cs", "php", "rb", "sql", "sh", "yml", "json", "html", "tf",
        ]
        for (index, ending) in endings.enumerated() {
            let start = index * 701
            var text = Data(code[start..<(start + 4000)])
            for (at, one) in added.enumerated() {
                text.insert(contentsOf: Data(one.utf8), at: at * 300)
            }
            let colours = CodeColours(text, path: "a.\(ending)")
            for (number, line) in text.split(
                separator: 0x0A, omittingEmptySubsequences: false
            ).enumerated() {
                var last = 0
                for colour in colours.line(number + 1) {
                    #expect(colour.range.lowerBound >= last && !colour.range.isEmpty)
                    last = colour.range.upperBound
                }
                #expect(last <= String(decoding: line, as: UTF8.self).utf16.count)
            }
        }
    }

    // Each of these made a scan that looks ahead go over the rest of the file again and again.
    @Test(arguments: [
        ("a.ts", "`${"), ("a.swift", "\"\\("), ("a.c", "/*"), ("a.sh", "<<A "), ("a.js", "= /"),
        ("a.html", "<script>"), ("a.html", "<!--"), ("a.html", "<a \""), ("a.yml", "['"),
    ])
    func aHostileTextEnds(_ path: String, _ part: String) {
        let text = String(repeating: part, count: 100_000 / part.utf8.count)
        #expect(ContinuousClock().measure { _ = shown(text, path) } < .seconds(10))
    }

    @Test func eachSideOfADiffHasItsOwn() async throws {
        let diff = try #require(
            FileDiff(
                old: ["let a = 1"], new: ["None"],
                changes: [LineChange(old: 1..<2, new: 1..<2)]))
        await expectEqual(
            diff.colours(.left, path: "a.swift").line(1).map(\.kind), [.keyword, .number])
        await expectEqual(diff.colours(.right, path: "a.py").line(1).map(\.kind), [.keyword])
        await expectEqual(FileDiff(.binary).colours(.left, path: "a.swift"), .plain)
    }
}
