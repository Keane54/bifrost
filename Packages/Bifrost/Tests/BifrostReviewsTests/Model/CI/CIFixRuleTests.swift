// Which CI fixes go out at once and which wait on a card for the user (docs/behaviour/reviews.md,
// "CI"). Only a fix of test files that doesn't weaken them goes at once, and the session can only
// make the rule stricter. The tables use the folders and names of the repos Bifrost works on.
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// A git diff of one file with one hunk of the lines, each with its first character, as git writes
// it. header: the lines between "diff --git" and the hunk, the default for a changed file. The
// first character is read as a scalar, as git counts it, so a combining mark can't hide it.
private func file(_ path: String, _ lines: [String], header: [String]? = nil) -> String {
    let old = lines.count { $0.unicodeScalars.first == " " || $0.unicodeScalars.first == "-" }
    let new = lines.count { $0.unicodeScalars.first == " " || $0.unicodeScalars.first == "+" }
    let top =
        header ?? ["index 1111111..2222222 100644", "--- a/\(path)", "+++ b/\(path)"]
    let hunk = lines.isEmpty ? [] : ["@@ -1,\(old) +1,\(new) @@"] + lines
    return (["diff --git a/\(path) b/\(path)"] + top + hunk).joined(separator: "\n") + "\n"
}

// A changed test line: the old expectation out and the new one in.
private func changed(_ path: String) -> String {
    file(path, [" it('limits', () => {", "-  expect(limit).toBe(10)", "+  expect(limit).toBe(20)"])
}

// Test files that lose a test or an assertion, with the lines of their one hunk.
private let fewerTests: [(String, [String])] = [
    ("tests/limit.test.ts", ["-it('b', () => {", "-  expect(b).toBe(1)", "-})", "+"]),
    ("tests/limit.test.ts", ["-it('b', () => {", "-  expect(b).toBe(1)", "-})", "+// later"]),
    (
        "tests/limit.test.ts",
        ["-  expect(a).toBe(1)", "-  expect(b).toBe(2)", "+  log(b)", "+  expect(a).toBe(1)"]
    ),
    (
        "Tests/AppTests/LimitTests.swift",
        ["-    func testLimit() {", "+    func disabled_testLimit() {"]
    ),
    ("tests/limit_test.go", ["-func TestLimit(t *testing.T) {", "+func testLimit(t *testing.T) {"]),
    ("tests/test_limit.py", ["-def test_limit():", "+def check_limit():"]),
    ("tests/test_limit.py", ["-    assert limit() == 10", "+    limit()"]),
    ("Tests/AppTests/LimitTests.swift", ["-    #expect(limit == 10)", "+    _ = limit"]),
    ("Tests/AppTests/LimitTests.swift", ["-    expectEqual(limit, 10)", "+    _ = limit"]),
]

// Test files that change a line and keep every assertion: #expect as expectEqual, and two words
// that start like an assertion and aren't one.
private let sameAssertions: [(String, [String])] = [
    (
        "Tests/AppTests/LimitTests.swift",
        ["-    #expect(limit == 10)", "+    expectEqual(limit, 10)"]
    ),
    (
        "Tests/AppTests/LimitTests.swift",
        ["-    let done = expectation(description: name)", "+    let done = signal(name)"]
    ),
    ("tests/limit.test.ts", ["-  const total = expected(10)", "+  const total = wanted(10)"]),
]

// Test files with a line commented out or a block comment opened, with the lines of their hunk.
private let commentedOut: [(String, [String])] = [
    ("tests/limit.test.ts", ["-it('b', () => {", "+// it('b', () => {"]),
    ("tests/limit.test.ts", ["-  const total = sum(a, b)", "+  //const total = sum(a, b)"]),
    ("tests/test_limit.py", ["-    total = add(1, 2)", "+    # total = add(1, 2)"]),
    ("tests/limit.test.ts", ["+/*", " it('b', () => {", "   expect(b).toBe(1)", " })", "+*/"]),
    ("tests/limit.test.ts", ["+/* skip for now", " it('b', () => {})"]),
    ("Tests/AppTests/LimitTests.swift", ["+#if false", "     func testLimit() {}", "+#endif"]),
    (
        "tests/test_limit.py",
        ["+\"\"\"", " def test_limit():", "     assert limit() == 3", "+\"\"\""]
    ),
    ("tests/limit_test.rb", ["+=begin", " def test_limit", "+=end"]),
    ("tests/limit.test.ts", ["-  expect(a).toBe(1)", "+  noop() // expect(a).toBe(1)"]),
    ("tests/limit.test.ts", ["-it('b', () => {})", "+foo() /* it('b', () => {}) */"]),
    ("tests/test_limit.py", ["-    assert total == 3", "+    total  # assert total == 3"]),
    (
        "Tests/AppTests/LimitTests.swift",
        ["-    func testLimit() {}", "+    func helper() {} // func testLimit() {}"]
    ),
    ("tests/limit.test.ts", ["-  const total = sum(a, b)", "+  noop() // const total = sum(a, b)"]),
]

// Test files with a line added that keeps the file, or part of it, out of the build.
private let leftOut: [(String, [String])] = [
    ("tests/limit_test.go", ["+//go:build ignore", "+", " package limit"]),
    ("tests/limit_test.go", ["+// +build ignore", " package limit"]),
    ("tests/integration.rs", ["+#![cfg(any())]", " use limit::cap;"]),
    ("tests/integration.rs", ["+#[cfg(windows)]", " #[test]", " fn caps() {}"]),
    ("tests/integration.rs", ["+#[cfg_attr(ci, ignore)]", " #[test]"]),
    ("Tests/AppTests/LimitTests.swift", ["+#if os(Linux)", "     func testLimit() {}", "+#endif"]),
    ("tests/LimitTests.cs", ["+#if WINDOWS", " [Fact]", "+#endif"]),
    ("tests/limit_test.rb", ["+__END__", " def test_limit", " end"]),
]

@Suite("the rule that holds a CI fix for the user", .testTimeLimit)
struct CIFixRuleTests {
    // A test folder with no source root above it, Maven's and Gradle's src/test/<language>, a
    // test name in a language's code, or a Swift test in a test target.
    @Test(arguments: [
        "tests/a.test.ts", "test/helpers.ts", "__tests__/limit.ts", "packages/core/tests/limit.ts",
        "apps/web/e2e/login.ts", "Packages/Bifrost/Tests/BifrostReviewsTests/CIRoundTests.swift",
        "Packages/Bifrost/Tests/BifrostReviewsTests/Fixtures/poll.json", "e2e/login.spec.ts",
        "e2e/support/pages.ts", "src/limit.test.ts", "src/Button.spec.tsx", "lib/limit.spec.mjs",
        "src/__tests__/limit.test.js", "app/test/page.test.tsx", "tests/fixtures/data.csv",
        "__fixtures__/user.json", "src/test/java/com/acme/LimitTest.java",
        "app/src/test/kotlin/LimitTest.kt", "src/test/resources/fixtures/user.json",
        "App/BifrostTests/LayoutTests.swift", "App/BifrostUITests/LaunchTest.swift",
        "tests/fixtures/data.json", "test/testdata/values.yaml",
    ])
    func aTestPathCounts(_ path: String) {
        #expect(CIFixRule.isTest(path))
    }

    // App code, anything that isn't plainly a test, and config, scripts, manifests and lockfiles
    // even inside a test folder or with a test name.
    @Test(arguments: [
        "src/limit.ts", "Sources/App/Limit.swift", "Sources/App/ABTest.swift", "test.ts",
        "src/testing/helpers.ts", "contest/a.ts", "fixtures/data.json", "specs/plan.md",
        "package.json", "tests/package.json", "pnpm-lock.yaml", "tests/fixtures/yarn.lock",
        "tsconfig.json", "tsconfig.test.json", "tests/tsconfig.json", "vitest.config.ts",
        "tests/jest.config.js", "playwright.config.ts", "e2e/playwright.config.ts",
        "tests/karma.conf.js", ".github/workflows/ci.yml", "tests/.eslintrc.json",
        "test/.env", "tests/.config/setup.ts", "eslint.config.mjs", "tests/eslint.config.js",
        "tests/run.sh", "src/limit.test.sh", "Tests/Package.swift", "Tests/Package.resolved",
        "Tests/App.xctestplan", "Tests/Config/Tests.xcconfig", "test/Makefile",
        "tests/Dockerfile", "tests/requirements.txt", "tests/biome.json",
    ])
    func otherPathsDoNotCount(_ path: String) {
        #expect(!CIFixRule.isTest(path))
    }

    // A test folder below a source root can be app code, such as a route or helpers a library
    // exports, and only a code file's name makes a test, so a spec or a test config isn't one.
    // Maven's src/test needs a language folder under it.
    @Test(arguments: [
        "app/test/page.tsx", "src/test/helpers.ts", "src/__tests__/helpers.ts",
        "src/components/test/Fake.tsx", "src/app/(group)/test/page.tsx", "lib/tests/index.js",
        "pages/e2e/index.tsx", "Sources/App/Tests/Limit.swift", "src/__fixtures__/user.json",
        "src/test/main/Limit.java", "api/openapi.spec.yaml", "schema/user.spec.json",
        "config/app.test.json", "docs/limit.spec.md", "src/a.test.ts.bak",
    ])
    func appCodeAndOtherSpecsAreNotTests(_ path: String) {
        #expect(!CIFixRule.isTest(path))
    }

    // The settings of an environment called test go out with a deployment, so they aren't tests.
    // Neither is any other file of data that isn't in a folder for fixtures.
    @Test(arguments: [
        "terraform/environments/test/main.tf", "terraform/environments/test/test.tfvars",
        "live/test/terragrunt.hcl", "k8s/test/deployment.yaml", "k8s/test/resources/service.yml",
        "config/test/values.yaml", "environments/test/app.json", "environments/test/app.env",
        "fixtures/test/app.json", "tests/fixtures/main.tf",
    ])
    func theSettingsOfATestEnvironmentAreNotTests(_ path: String) {
        #expect(!CIFixRule.isTest(path))
    }

    // A snapshot or an image a test compares against, and a file a test runner loads by itself,
    // never count, since a change to one changes what passes or how every test runs.
    @Test(arguments: [
        "src/__snapshots__/Button.test.tsx.snap", "tests/__snapshots__/a.test.ts.snap",
        "tests/a.test.ts.snap", "e2e/login.spec.ts-snapshots/login-chromium-darwin.png",
        "tests/__image_snapshots__/home.png", "tests/fixtures/shot.png", "e2e/files/form.pdf",
        "tests/pytest.ini", "tests/conftest.py", "tests/unit/conftest.py", "tests/setup.ts",
        "test/setupTests.js", "tests/test-setup.ts", "e2e/global-setup.ts",
        "e2e/global.teardown.ts", "e2e/auth.setup.ts", "tests/jest.setup.js",
        "e2e/vitest.workspace.ts", "tests/__mocks__/client.ts", "src/api/__mocks__/client.ts",
        "__mocks__/fs.js", "test/test_helper.rb", "tests/bootstrap.php", "tests/phpunit.xml",
        "test/mocha.opts", "src/test/resources/junit-platform.properties", "tests/settings.ini",
        "tests/fixtures/app.toml",
    ])
    func snapshotsAndRunnerFilesAreNotTests(_ path: String) {
        #expect(!CIFixRule.isTest(path))
    }

    // A fix of test files only that keeps them as strong as before goes at once, a new test file
    // and a plain comment included.
    @Test func aTestOnlyFixGoesAtOnce() {
        let patch =
            changed("tests/limit.test.ts")
            + file(
                "tests/new.test.ts",
                [
                    "+// The cap follows the new limit.", "+it('caps', () => {",
                    "+  expect(cap(30)).toBe(20) /* not 30 */", "+})",
                ],
                header: [
                    "new file mode 100644", "index 0000000..3333333", "--- /dev/null",
                    "+++ b/tests/new.test.ts",
                ])
            + file(
                "tests/test_limit.py",
                [
                    " def test_limit():", "-    assert limit() == 10", "+    # The PR raised it.",
                    "+    assert limit() == 20",
                ])
        let paths = ["tests/limit.test.ts", "tests/new.test.ts", "tests/test_limit.py"]
        expectEqual(CIFixRule.route(paths: paths, patch: patch, changesBehaviour: false), .push)
    }

    // A snapshot or any file git calls binary waits, naming that file, as a file that isn't a
    // test does: updating one accepts whatever the app does now.
    @Test func snapshotsAndBinaryFilesWait() {
        let snap = "src/__snapshots__/a.test.ts.snap"
        expectEqual(
            CIFixRule.route(
                paths: ["tests/limit.test.ts", snap],
                patch: changed("tests/limit.test.ts")
                    + file(snap, [" exports[`a 1`] = `", "-10", "+20", " `;"]),
                changesBehaviour: false), .hold(.notTestsOnly(first: snap, others: 1)))
        let binary = file(
            "tests/fixtures/data.bin", [],
            header: [
                "new file mode 100644", "index 0000000..3333333",
                "Binary files /dev/null and b/tests/fixtures/data.bin differ",
            ])
        expectEqual(
            CIFixRule.route(
                paths: ["tests/fixtures/data.bin", "tests/limit.test.ts"],
                patch: binary + changed("tests/limit.test.ts"), changesBehaviour: false),
            .hold(.notTestsOnly(first: "tests/fixtures/data.bin", others: 1)))
    }

    // A fix that touches anything but tests waits, naming the first file that isn't a test and
    // how many other files the fix changes. It doesn't need the patch for that.
    @Test func anythingButTestsWaits() {
        let paths = ["src/limit.ts", "tests/limit.test.ts", "tsconfig.json"]
        expectEqual(
            CIFixRule.route(paths: paths, patch: nil, changesBehaviour: false),
            .hold(.notTestsOnly(first: "src/limit.ts", others: 2)))
        expectEqual(
            CIFixRule.route(paths: ["package.json"], patch: nil, changesBehaviour: false),
            .hold(.notTestsOnly(first: "package.json", others: 0)))
        expectEqual(
            CIFixRule.route(
                paths: ["tests/a.test.ts", "tests/package.json"], patch: nil,
                changesBehaviour: false),
            .hold(.notTestsOnly(first: "tests/package.json", others: 1)))
    }

    // The session can only make the rule stricter: its flag holds a test-only fix, and with no
    // flag a fix of app code still waits.
    @Test func theSessionsFlagHoldsATestOnlyFix() {
        let patch = changed("tests/limit.test.ts")
        expectEqual(
            CIFixRule.route(paths: ["tests/limit.test.ts"], patch: patch, changesBehaviour: true),
            .hold(.changesBehaviour))
        expectEqual(
            CIFixRule.route(paths: ["src/limit.ts"], patch: patch, changesBehaviour: false),
            .hold(.notTestsOnly(first: "src/limit.ts", others: 0)))
    }

    // A test-only fix whose patch Bifrost can't read, or has none of, waits, and so does one with
    // no paths at all.
    @Test func aPatchBifrostCantReadWaits() {
        let paths = ["tests/limit.test.ts"]
        expectEqual(
            CIFixRule.route(paths: paths, patch: nil, changesBehaviour: false),
            .hold(.unchecked))
        expectEqual(
            CIFixRule.route(paths: paths, patch: "not a diff\n", changesBehaviour: false),
            .hold(.unchecked))
        expectEqual(
            CIFixRule.route(
                paths: paths, patch: changed("tests/limit.test.ts") + "\u{FFFD}\n",
                changesBehaviour: false), .hold(.unchecked))
        expectEqual(
            CIFixRule.route(paths: [], patch: changed("tests/a.test.ts"), changesBehaviour: false),
            .hold(.unchecked))
    }

    // A deleted test file weakens the tests, with or without lines.
    @Test func aDeletedTestFileWaits() {
        let deleted = file(
            "tests/old.test.ts", ["-it('a', () => {})", "-it('b', () => {})"],
            header: [
                "deleted file mode 100644", "index 1111111..0000000", "--- a/tests/old.test.ts",
                "+++ /dev/null",
            ])
        let empty = file(
            "tests/empty.test.ts", [],
            header: ["deleted file mode 100644", "index e69de29..0000000"])
        let paths = ["tests/limit.test.ts", "tests/old.test.ts"]
        expectEqual(
            CIFixRule.route(
                paths: paths, patch: changed("tests/limit.test.ts") + deleted,
                changesBehaviour: false), .hold(.weakensTests("tests/old.test.ts")))
        expectEqual(
            CIFixRule.route(paths: ["tests/empty.test.ts"], patch: empty, changesBehaviour: false),
            .hold(.weakensTests("tests/empty.test.ts")))
    }

    // A test file whose change only takes lines out weakens the tests, even beside a file that
    // gains lines.
    @Test func aTestFileThatOnlyLosesLinesWaits() {
        let cut = file(
            "tests/limit.test.ts", [" it('limits', () => {", "-  expect(limit).toBe(10)", " })"])
        expectEqual(
            CIFixRule.route(
                paths: ["tests/limit.test.ts"], patch: cut, changesBehaviour: false),
            .hold(.weakensTests("tests/limit.test.ts")))
        let both = changed("tests/a.test.ts") + cut
        expectEqual(
            CIFixRule.route(
                paths: ["tests/a.test.ts", "tests/limit.test.ts"], patch: both,
                changesBehaviour: false), .hold(.weakensTests("tests/limit.test.ts")))
    }

    // A test file that moves can fall out of its runner's pattern, so a rename or a copy waits,
    // with or without line changes. The card names the new path.
    @Test func aRenamedOrCopiedTestWaits() {
        let moved = file(
            "tests/a.test.ts.skip", [],
            header: [
                "similarity index 100%", "rename from tests/a.test.ts",
                "rename to tests/a.test.ts.skip",
            ])
        let edited = file(
            "tests/b.test.ts", ["-  expect(limit).toBe(10)", "+  expect(limit).toBe(20)"],
            header: [
                "similarity index 90%", "rename from tests/a.test.ts", "rename to tests/b.test.ts",
                "index 1111111..2222222 100644", "--- a/tests/a.test.ts", "+++ b/tests/b.test.ts",
            ])
        let copied = file(
            "tests/c.test.ts", [],
            header: [
                "similarity index 100%", "copy from tests/a.test.ts", "copy to tests/c.test.ts",
            ])
        for (patch, path) in [
            (moved, "tests/a.test.ts.skip"), (edited, "tests/b.test.ts"),
            (copied, "tests/c.test.ts"),
        ] {
            expectEqual(
                CIFixRule.route(
                    paths: ["tests/a.test.ts", path], patch: patch, changesBehaviour: false),
                .hold(.weakensTests(path)))
        }
    }

    // Fewer test declarations or fewer assertions on a file's code lines weaken it, even when
    // other lines go in: a test taken out for a blank line or a note, an assertion swapped for a
    // log, and a test renamed so its runner skips it, in XCTest, Go and pytest.
    @Test(arguments: fewerTests)
    func fewerTestsOrAssertionsWait(_ path: String, _ lines: [String]) {
        expectEqual(
            CIFixRule.route(paths: [path], patch: file(path, lines), changesBehaviour: false),
            .hold(.weakensTests(path)))
    }

    @Test(arguments: sameAssertions)
    func aFixThatKeepsItsAssertionsGoesAtOnce(_ path: String, _ lines: [String]) {
        expectEqual(
            CIFixRule.route(paths: [path], patch: file(path, lines), changesBehaviour: false),
            .push)
    }

    // A test or a line of code commented out weakens the tests, and so does a line that opens a
    // block comment, which can hide tests that stay in the diff as context: /* */, #if false,
    // Python's string block and Ruby's =begin.
    @Test(arguments: commentedOut)
    func commentingTestsOutWaits(_ path: String, _ lines: [String]) {
        expectEqual(
            CIFixRule.route(paths: [path], patch: file(path, lines), changesBehaviour: false),
            .hold(.weakensTests(path)))
    }

    // A line that leaves the file, or part of it, out of the build weakens the tests, comment or
    // not: Go's build constraints, Rust's cfg attributes, a preprocessor #if and Ruby's __END__.
    @Test(arguments: leftOut)
    func leavingTestsOutOfTheBuildWaits(_ path: String, _ lines: [String]) {
        expectEqual(
            CIFixRule.route(paths: [path], patch: file(path, lines), changesBehaviour: false),
            .hold(.weakensTests(path)))
    }

    // A comment mark inside a string stays code, so a changed URL or a # in a Python string
    // doesn't drop the assertion around it.
    @Test func aCommentMarkInAStringStaysCode() {
        let url = file(
            "tests/limit.test.ts",
            ["-  expect(url).toBe('http://a')", "+  expect(url).toBe('http://b')"])
        let hash = file(
            "tests/test_limit.py", ["-    assert name == 'a#1'", "+    assert name == 'b#1'"])
        for (path, patch) in [("tests/limit.test.ts", url), ("tests/test_limit.py", hash)] {
            expectEqual(
                CIFixRule.route(paths: [path], patch: patch, changesBehaviour: false), .push)
        }
    }

    // A line that starts with a combining mark right after git's + still counts, though Swift
    // reads the two as one character.
    @Test func aLineThatStartsWithACombiningMarkCounts() {
        let patch = file(
            "tests/limit.test.ts", ["-  old();", "+  old();", "+\u{301}test.skip('caps')"])
        expectEqual(
            CIFixRule.route(paths: ["tests/limit.test.ts"], patch: patch, changesBehaviour: false),
            .hold(.weakensTests("tests/limit.test.ts")))
    }

    // A long run of spaces after expect doesn't make the check slow: the pattern never tries
    // every way of splitting the run.
    @Test func aLongRunOfSpacesIsQuick() {
        let line = "+  expect" + String(repeating: " ", count: 50_000) + "x"
        let patch = file("tests/limit.test.ts", ["-  expect(a).toBe(1)", line])
        let time = threadTime {
            expectEqual(
                CIFixRule.route(
                    paths: ["tests/limit.test.ts"], patch: patch, changesBehaviour: false),
                .hold(.weakensTests("tests/limit.test.ts")))
        }
        #expect(time < .seconds(3))
    }

    // A path git quotes keeps its name: a rename to a name with a tab, which git quotes on the
    // new side only, names the new path, and a quoted test file keeps its comment style.
    @Test func aQuotedPathKeepsItsName() {
        let renamed =
            [
                #"diff --git a/tests/a.test.ts "b/tests/a\tb.test.ts""#, "similarity index 100%",
                "rename from tests/a.test.ts", #"rename to "tests/a\tb.test.ts""#,
            ].joined(separator: "\n") + "\n"
        expectEqual(
            CIFixRule.route(
                paths: ["tests/a.test.ts", "tests/a\tb.test.ts"], patch: renamed,
                changesBehaviour: false), .hold(.weakensTests("tests/a\tb.test.ts")))
        let quoted =
            [
                #"diff --git "a/tests/a\"b.test.ts" "b/tests/a\"b.test.ts""#,
                "index 1111111..2222222 100644", #"--- "a/tests/a\"b.test.ts""#,
                #"+++ "b/tests/a\"b.test.ts""#, "@@ -1,1 +1,1 @@", "-  const total = sum(a, b)",
                "+  // const total = sum(a, b)",
            ].joined(separator: "\n") + "\n"
        expectEqual(
            CIFixRule.route(paths: ["tests/a\"b.test.ts"], patch: quoted, changesBehaviour: false),
            .hold(.weakensTests("tests/a\"b.test.ts")))
    }

    // An added line that skips, focuses or excuses a test weakens the tests, in the forms of the
    // test tools the repos use, unless the change takes out as many as it adds.
    @Test(arguments: [
        "it.skip('caps', () => {", "describe.only('limit', () => {", "test.todo('caps')",
        "test.fixme('caps', async () => {", "it.skipIf(isCI)('caps', () => {",
        "xit('caps', () => {", "xdescribe('limit', () => {", "fit('caps', () => {",
        "fdescribe('limit', () => {", "xtest('caps', () => {", "this.skip()",
        "@Test(.disabled(\"flaky on CI\"))", "withKnownIssue {", "try XCTSkipIf(isCI)",
        "throw XCTSkip(\"flaky\")", "t.Skip(\"flaky\")", "@pytest.mark.skip",
        "self.skipTest(\"flaky\")", "@Test(.enabled(if: false))", "it.fails('caps', () => {",
        "test.failing('caps', () => {", "@unittest.skipIf(True, \"flaky\")",
        "@unittest.expectedFailure", "pending()", "pytest.xfail(\"flaky\")",
        "#[ignore = \"flaky\"]", "test.fail()", "[Fact(Skip = \"flaky\")]", "assumeTrue(false)",
        "raise unittest.SkipTest(\"flaky\")", "pytestmark = pytest.mark.skip", "@moduletag :skip",
        "@tag skip: \"flaky\"",
    ])
    func anAddedSkipWaits(_ line: String) {
        let patch = file("tests/limit.test.ts", ["-  " + "old();", "+  " + line])
        expectEqual(
            CIFixRule.route(paths: ["tests/limit.test.ts"], patch: patch, changesBehaviour: false),
            .hold(.weakensTests("tests/limit.test.ts")))
    }

    // A line that already had a marker can change, and a marker can go: neither adds one. A
    // marker in a comment doesn't skip anything, so it doesn't count either, on a line of its own
    // or after code.
    @Test func aMarkerThatWasThereAlreadyDoesNotCount() {
        let renamed = file(
            "tests/limit.test.ts",
            ["-it.skip('caps at 10', () => {", "+it.skip('caps at 20', () => {"])
        let removed = file(
            "tests/limit.test.ts", ["-it.skip('caps', () => {", "+it('caps', () => {"])
        let near = file("tests/limit.test.ts", ["-benefit(10)", "+benefit(20)", " skipped(1)"])
        let note = file(
            "tests/limit.test.ts",
            [
                "-  expect(limit).toBe(10)", "+  // it.skip( once the API settles",
                "+  expect(limit).toBe(20)",
            ])
        let trailing = file("tests/limit.test.ts", ["-  old()", "+  old() // it.skip( later"])
        for patch in [renamed, removed, near, note, trailing] {
            expectEqual(
                CIFixRule.route(
                    paths: ["tests/limit.test.ts"], patch: patch, changesBehaviour: false),
                .push)
        }
    }

    // The reasons go in the order the card names them: files that aren't tests, the session's
    // flag, a patch Bifrost can't read, then a weakened test.
    @Test func theFirstReasonWins() {
        let cut = file("tests/a.test.ts", ["-  expect(limit).toBe(10)"])
        expectEqual(
            CIFixRule.route(paths: ["src/a.ts"], patch: cut, changesBehaviour: true),
            .hold(.notTestsOnly(first: "src/a.ts", others: 0)))
        expectEqual(
            CIFixRule.route(paths: ["tests/a.test.ts"], patch: cut, changesBehaviour: true),
            .hold(.changesBehaviour))
    }
}
