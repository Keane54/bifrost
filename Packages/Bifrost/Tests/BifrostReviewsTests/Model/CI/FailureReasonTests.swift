// Why a step failed, read from its log. Each log is what the tool prints, about made-up code.
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private let cart = [
    "src/cart/total.test.ts", "src/cart/total.ts", "src/cart/tax.ts", "test_sample.py",
    "src/lib.rs", "cart_test.go", "cart.go", "bad.go", "Tests/CartTests/A.swift",
    "Sources/Cart/Cart.swift", "web/index.ts", "api/index.ts",
]

private struct Log: Sendable, CustomTestStringConvertible {
    let name: String
    let text: String
    var test: String?
    var message: String
    var file: String?
    var line: Int?

    var testDescription: String { name }
}

private let logs = [
    Log(
        name: "vitest",
        text: """
             ✓ src/cart/tax.test.ts (18 tests) 22ms
            ⎯⎯⎯⎯⎯⎯⎯ Failed Tests 1 ⎯⎯⎯⎯⎯⎯⎯
             FAIL  src/cart/total.test.ts > total > adds the tax once
            AssertionError: expected 146.41 to be 121 // Object.is equality
             ❯ src/cart/total.test.ts:14:31
                 12|   it('adds the tax once', () => {
            """, test: "total > adds the tax once",
        message: "AssertionError: expected 146.41 to be 121 // Object.is equality",
        file: "src/cart/total.test.ts", line: 14),
    Log(
        name: "jest",
        text: """
            FAIL src/cart/total.test.ts
              ● total › adds the tax once

                expect(received).toBe(expected) // Object.is equality

                Expected: 121

                  at Promise.then.completed (node_modules/jest-circus/build/utils.js:298:28)
                  at Object.toBe (src/cart/total.test.ts:14:31)
            """, test: "total › adds the tax once",
        message: "expect(received).toBe(expected) // Object.is equality",
        file: "src/cart/total.test.ts", line: 14),
    Log(
        name: "Swift Testing",
        text: """
            ◇ Test addsTwo() started.
            ✘ Test addsTwo() recorded an issue at A.swift:4:24: Expectation failed: total(2, 3) == 5
            ✘ Test addsTwo() failed after 0.001 seconds with 1 issue.
            """, test: "addsTwo()", message: "Expectation failed: total(2, 3) == 5",
        file: "Tests/CartTests/A.swift", line: 4),
    Log(
        name: "XCTest",
        text: "/Users/runner/work/x/x/Tests/CartTests/A.swift:6: error: "
            + "-[CartTests.OldTests testTotal] : XCTAssertEqual failed: (\"-1\") is not (\"5\")",
        test: "CartTests.OldTests testTotal",
        message: "XCTAssertEqual failed: (\"-1\") is not (\"5\")",
        file: "Tests/CartTests/A.swift", line: 6),
    Log(
        name: "pytest",
        text: """
            _________________________________ test_answer __________________________________
            >       assert func(3) == 5
            E       assert 4 == 5

            test_sample.py:6: AssertionError
            =========================== short test summary info ============================
            FAILED test_sample.py::test_answer - assert 4 == 5
            """, test: "test_answer", message: "assert 4 == 5", file: "test_sample.py", line: 6),
    Log(
        name: "pytest can't load a file",
        text: "ERROR test_sample.py - ModuleNotFoundError: No module named 'cart'",
        message: "ModuleNotFoundError: No module named 'cart'", file: "test_sample.py"),
    Log(
        name: "go test",
        text: """
            --- FAIL: TestTotal (0.00s)
                cart_test.go:7: Total(2, 3) = -1, want 5
            FAIL\texample.com/cart\t0.176s
            """, test: "TestTotal", message: "cart_test.go:7: Total(2, 3) = -1, want 5",
        file: "cart_test.go", line: 7),
    Log(
        name: "cargo test",
        text: """
            test tests::it_adds_two ... FAILED
            thread 'tests::it_adds_two' (6020955) panicked at src/lib.rs:12:9:
            assertion `left == right` failed
            error: test failed, to rerun pass `--lib`
            """, test: "tests::it_adds_two", message: "assertion `left == right` failed",
        file: "src/lib.rs", line: 12),
    Log(
        name: "node --test",
        text: """
            ✖ adds the tax once (1.5ms)
            ℹ fail 1
            ✖ adds the tax once (1.5ms)
              AssertionError [ERR_ASSERTION]: 146.41 == 121
                  at TestContext.<anonymous> \
            (file:///home/runner/work/x/x/src/cart/total.test.ts:14:31)
            """,
        test: "adds the tax once", message: "AssertionError [ERR_ASSERTION]: 146.41 == 121",
        file: "src/cart/total.test.ts", line: 14),
    Log(
        name: "Playwright",
        text: """
              1) [chromium] › src/cart/total.test.ts:3:5 › the basket shows the tax ───────────

                Error: expect(locator).toHaveText(expected) failed
            """, test: "the basket shows the tax",
        message: "Error: expect(locator).toHaveText(expected) failed",
        file: "src/cart/total.test.ts", line: 3),
    Log(
        name: "tsc", text: "src/cart/total.ts(12,9): error TS2322: Type 'string' is not a number.",
        message: "TS2322: Type 'string' is not a number.", file: "src/cart/total.ts", line: 12),
    Log(
        name: "tsc in colours",
        text: "src/cart/total.ts:12:9 - error TS2322: Type 'string' is not a number.",
        message: "TS2322: Type 'string' is not a number.", file: "src/cart/total.ts", line: 12),
    Log(
        name: "rustc",
        text: """
            error[E0308]: mismatched types
             --> src/lib.rs:4:18
            error: could not compile `adder` (lib) due to 1 previous error
            """, message: "mismatched types", file: "src/lib.rs", line: 4),
    Log(
        name: "swift build",
        text: """
            error: SwiftCompile normal arm64 /Users/runner/work/x/x/Sources/Cart/Cart.swift \
            failed with a nonzero exit code. Command line:
            /Users/runner/work/x/x/Sources/Cart/Cart.swift:2:28: error: cannot convert it
            error: Build failed
            """, message: "cannot convert it", file: "Sources/Cart/Cart.swift", line: 2),
    Log(
        name: "go build",
        text: """
            # example.com/cart [example.com/cart.test]
            ./bad.go:3:25: cannot use "x" as int value in return statement
            FAIL\texample.com/cart [build failed]
            """, message: "cannot use \"x\" as int value in return statement", file: "bad.go",
        line: 3),
    Log(
        name: "Biome",
        text: """
            src/cart/tax.ts:2:9 lint/suspicious/noDoubleEquals  FIXABLE  ━━━━━━━━━━

              × Using == may be unsafe.
            """, message: "lint/suspicious/noDoubleEquals  FIXABLE  ━━━━━━━━━━",
        file: "src/cart/tax.ts", line: 2),
    Log(
        name: "ESLint",
        text: """
            /home/runner/work/x/x/src/cart/total.ts
              1:10  warning  'addOne' is defined but never used          no-unused-vars
              2:9   error    Use the isNaN function to compare with NaN  use-isnan

            ✖ 2 problems (1 error, 1 warning)
            """, message: "Use the isNaN function to compare with NaN", file: "src/cart/total.ts",
        line: 2),
    Log(
        name: "the workflow",
        text: """
            ##[warning]This action is old.
            ##[error]The version in the tag isn't the one in the package.
            ##[error]Process completed with exit code 1.
            """, message: "The version in the tag isn't the one in the package."),
]

@Suite("the reason of a failed step", .testTimeLimit)
struct FailureReasonTests {
    private func find(_ text: String) -> (reason: FailureReason?, pointsTo: String?) {
        FailureReason.find(in: text.components(separatedBy: "\n"), files: LogFiles(cart))
    }

    @Test(arguments: logs)
    private func eachToolsOwnWordsAreRead(_ log: Log) throws {
        let reason = try #require(find(log.text).reason)
        expectEqual(reason.test, log.test)
        expectEqual(reason.message, log.message)
        expectEqual(reason.file, log.file)
        expectEqual(reason.line, log.line)
        // What it says is in the lines it names.
        let lines = log.text.components(separatedBy: "\n")
        #expect(reason.lines.contains { lines[$0].contains(reason.message) })
    }

    // A test that passed can print an error, a warning can hold the word, and some lines only say
    // that something failed. None of those is the reason.
    @Test func nothingIsGuessed() {
        let texts = [
            """
             ✓ test/order.test.ts (18 tests) 22ms
            stderr | test/provider.test.ts > gives up when nobody answers
            Error: connect ECONNREFUSED 127.0.0.1:4010
                at afterConnect (src/cart/total.ts:4:2)
            ERROR: Coverage for lines (78.24%) does not meet global threshold (80%)
            ##[error]Process completed with exit code 1.
            """,
            "Sources/Cart/Cart.swift:2:28: warning: error: is a bad name",
            "cart/cart.go:12:3: note: declared here",
            "✓ src/cart/total.test.ts:3:5 › it says error TS1: no",
            "error: something went wrong\n\n\n\n\n    at x (src/cart/total.ts:4:2)",
            "error: Build failed", "",
        ]
        for text in texts {
            let found = find(text)
            #expect(found.reason == nil && found.pointsTo == nil, "\(text)")
        }
    }

    // The line pytest gives a test is the one from the trace under that test's own heading.
    private struct Trace: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let text: String
        var line: Int?
    }

    @Test(arguments: [
        Trace(
            testDescription: "two failed tests in a file",
            text: """
                =================================== FAILURES ===================================
                _______________________________ test_total_adds ________________________________
                test_sample.py:12: AssertionError
                ______________________________ test_empty_is_zero ______________________________
                test_sample.py:87: AssertionError
                =========================== short test summary info ============================
                FAILED test_sample.py::test_total_adds - assert 0 == 5
                FAILED test_sample.py::test_empty_is_zero - assert 0 == 1
                """, line: 12),
        Trace(
            testDescription: "only the other test has a line",
            text: """
                _______________________________ test_total_adds ________________________________
                E   Failed: Timeout >5.0s
                ______________________________ test_empty_is_zero ______________________________
                test_sample.py:87: AssertionError
                FAILED test_sample.py::test_total_adds - Failed: Timeout >5.0s
                FAILED test_sample.py::test_empty_is_zero - assert 0 == 1
                """),
        Trace(
            testDescription: "a test in a class that stops in a helper",
            text: """
                __________________________ TestCart.test_total[1-a::b] ___________________________
                test_sample.py:12:\u{20}
                _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
                test_sample.py:3: AssertionError
                ----------------------------- Captured stdout call -----------------------------
                test_sample.py:40: printed by the test
                =============================== warnings summary ===============================
                test_sample.py:50: DeprecationWarning
                FAILED test_sample.py::TestCart::test_total[1-a::b] - assert 0 == 5
                """, line: 3),
        Trace(
            testDescription: "two tests of the same name",
            text: """
                __________________________________ test_total __________________________________
                test_sample.py:12: AssertionError
                __________________________________ test_total __________________________________
                test_sample.py:30: AssertionError
                FAILED test_sample.py::test_total - assert 0 == 5
                """),
        Trace(
            testDescription: "another run after the summary",
            text: """
                FAILED test_sample.py::test_total - Failed: Timeout >5.0s
                =================================== FAILURES ===================================
                __________________________________ test_other __________________________________
                test_sample.py:87: AssertionError
                """),
    ])
    private func aLineOfPytestIsTheTestsOwn(_ trace: Trace) throws {
        let reason = try #require(find(trace.text).reason)
        expectEqual(reason.file, "test_sample.py")
        expectEqual(reason.line, trace.line)
    }

    // Looking up through the log again for each failed test took longer the more of them there
    // were, over a minute for these. One pass takes well under a second, and the limit is far above
    // that, so a busy Mac doesn't fail it.
    @Test func thousandsOfFailedTestsAreReadInOnePass() {
        let count = 3000
        var lines: [String] = []
        for test in 0..<count {
            lines.append("____________ test_total ____________")
            lines += (0..<5).map { "    total = add(total, \($0))" }
            lines.append("tests/test_\(test).py:\(test + 1): AssertionError")
        }
        lines += (0..<count).map { "FAILED tests/test_\($0).py::test_total - assert 0 == 1" }
        let files = LogFiles((0..<count).map { "tests/test_\($0).py" })
        var line: Int?
        let time = ContinuousClock().measure {
            line = FailureReason.find(in: lines, files: files).reason?.line
        }
        expectEqual(line, 1)
        #expect(time < .seconds(6), "\(time)")
    }

    // A job that runs what failed once more says so further down, and then the reason is whatever
    // else is wrong. Another browser's or another class's test of the same name says nothing.
    @Test func aTestThatPassedInTheEndIsntTheReason() {
        let error = "src/cart/total.ts(12,9): error TS2322: Not a number."
        let place = "/Users/runner/work/x/x/Tests/CartTests/A.swift:6: error: "
        let browser = "[firefox] › web/index.ts:3:1 › cart › adds the tax ───"
        let logs = [
            (
                place + "-[CartTests.OldTests testTotal] : No.",
                "Test Case '-[CartTests.OldTests testTotal]' passed (0.1 seconds)."
            ),
            (
                "--- FAIL: TestTotal (0.00s)\n    cart_test.go:14: got 146",
                "--- PASS: TestTotal (0.00s)"
            ),
            (
                "  1) \(browser)\n\n    Error: 146",
                "  1 flaky\n    \(browser)\n  9 passed (2s)"
            ),
        ]
        for (failed, passed) in logs {
            expectEqual(find(failed + "\n" + passed + "\n" + error).reason?.test, nil)
            #expect(find(passed + "\n" + failed + "\n" + error).reason?.test != nil, "\(failed)")
            let other = passed.replacing("OldTests", with: "NewTests")
                .replacing("TestTotal", with: "TestTax").replacing("firefox", with: "webkit")
            #expect(find(failed + "\n" + other).reason?.test != nil, "\(failed)")
        }
    }

    // One with a place says more than what the workflow makes of it, wherever it is.
    @Test func whatHasAPlaceComesFirst() {
        let found = find(
            """
            ##[error]The build broke.
            src/cart/tax.ts(3,14): error TS2304: Cannot find name 'rate'.
            src/cart/total.ts(12,9): error TS2322: Not a number.
            """)
        expectEqual(found.reason?.file, "src/cart/tax.ts")
        expectEqual(found.reason?.lines, 1..<2)
    }

    @Test func aFileElsewhereIsPointedTo() {
        let found = find("2 suites failed. The full output: build/reports/unit.xml\nerror: failure")
        #expect(found.reason == nil && found.pointsTo == "build/reports/unit.xml")
    }

    // Two files that end alike, one that isn't in the repository, and one that a tool brought.
    @Test func aFileIsOnlyNamedWhenItsSurelyThatOne() {
        let all = LogFiles(cart)
        for path in [
            "index.ts", "src/other.ts", "/etc/total.ts", "../total.ts", "node_modules/a/cart.go",
            "/home/runner/work/x/x/total.ts", "/opt/hostedtoolcache/cart.go",
        ] { #expect(all.find(path) == nil, "\(path)") }
        expectEqual(all.find("web/index.ts"), "web/index.ts")
        expectEqual(all.find("cart/total.ts"), "src/cart/total.ts")
        expectEqual(all.find("./cart.go"), "cart.go")
        expectEqual(all.find(#"D:\a\x\x\src\cart\total.ts"#), "src/cart/total.ts")
        expectEqual(all.find("/opt/runner/_work/x/x/cart.go"), "cart.go")
    }
}

@Suite("the log of a failed step", .testTimeLimit)
struct LogTextTests {
    private func read(_ lines: [String]) -> LogText {
        let text = lines.map { "2026-11-04T09:00:00.1234567Z \($0)" }.joined(separator: "\n")
        return LogText.read(
            Data(("\u{FEFF}" + text + "\n").utf8), files: LogFiles(cart))
    }

    // GitHub's times go, the reason is up with a bit around it, and more comes each way.
    @Test func theLinesAroundTheReasonAreUp() {
        var lines = (1...60).map { "line \($0)" }
        lines[40] = "src/cart/total.ts(12,9): error TS2322: Not a number."
        let log = read(lines)
        #expect(log.lines == lines && log.hidden == 0)
        expectEqual(log.shown, 38..<50)
        expectEqual(log.shown(more: LogText.more), 18..<60)
        expectEqual(log.shown(more: 1000), 0..<60)
        lines[44] = ""
        for at in 45..<50 { lines[at] = "" }
        expectEqual(read(lines).shown, 38..<44)
    }

    // With no reason it's the end, up to where GitHub says that it failed.
    @Test func withNoReasonTheEndIsUp() {
        let lines = (1...30).map { "line \($0)" }
        let end = ["", "##[error]Process completed with exit code 1.", "cleaning up"]
        expectEqual(read(lines + end).shown, 18..<30)
        expectEqual(read(["a", "b"]).shown, 0..<2)
        expectEqual(read([]).lines, [])
        expectEqual(read(["##[error]Process completed with exit code 1."]).shown, 0..<1)
    }

    // A secret is gone before anything is read from the text, the reason too, and a key over some
    // lines leaves the numbers of the ones after it as they were.
    @Test func noSecretIsInItAnywhere() {
        let token = "npm_" + String(repeating: "a", count: 36)
        let begin = "-----BEGIN" + " PRIVATE KEY-----"
        let end = "-----END" + " PRIVATE KEY-----"
        let log = read([
            begin, String(repeating: "M", count: 64), end,
            "src/cart/total.ts(12,9): error TS2322: \(token) isn't a number.",
        ])
        expectEqual(log.hidden, 2)
        expectEqual(log.reason?.message, "TS2322: *** isn't a number.")
        expectEqual(log.lines.count, 4)
        #expect(!log.lines.joined().contains("MMMM") && !log.lines.joined().contains("npm_"))
        expectEqual(log.reason?.lines, 3..<4)
    }
}
