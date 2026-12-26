// Which CI fixes Bifrost pushes at once and which wait on a card for the user (docs/behaviour/
// reviews.md, "CI"). A fix goes out at once only when every file it changes is a test's text and
// it doesn't weaken the tests (CIFixRule.weakened). Everything else waits as a held change: app
// code, config, scripts, manifests and lockfiles, a test runner's setup, snapshots and binary
// files, wherever they are. The session's flag can only add a reason to wait, and the paths and
// the patch come from the commit Bifrost made, never from the session.
import Foundation

// Why a CI fix waits for the user, for the card's line (ProposalTexts.ciHeld).
package enum CIHoldReason: Sendable, Equatable {
    // A file a fix never changes by itself, the first in git's order, and how many other files
    // the fix changes: one that isn't a test (CIFixRule.isTest), or a binary file.
    case notTestsOnly(first: String, others: Int)
    // The session's result says the fix changes behaviour.
    case changesBehaviour
    // Bifrost couldn't read the patch, so it can't tell whether the tests got weaker.
    case unchecked
    // The outgoing check found something in the message or in a line the fix adds.
    case mayHold(OutgoingCheck.Hit)
    // The first test file the fix weakens (CIFixRule.weakened).
    case weakensTests(String)
    // The fix would go out by itself, but a fresh read doesn't say it's still needed
    // (CIRule.need). A job of the same name failed again in a new attempt.
    case ranAgain
    // Only other jobs fail now.
    case otherFailure
    case running
    // No checks, a result Bifrost can't read, or no answer at all.
    case cantTell
    // Bifrost quit during the push and couldn't look for the fix on the branch after the start, so
    // the fix may be there already.
    case maybePushed
    // Bifrost quit once the push may have begun, and the fix isn't on the branch now. It never got
    // there, or it did and somebody took it off again.
    case notOnBranch
    // Fix with Huginn started the round, and what that makes always waits.
    case asked

    // The reasons that say what CI does now, and the ones about the push. A card's line has one of
    // each at most (ProposalTexts.ciHeld).
    static let unclear: [CIHoldReason] = [.ranAgain, .otherFailure, .running, .cantTell]
    static let push: [CIHoldReason] = [.maybePushed, .notOnBranch]
}

package enum CIFixRoute: Sendable, Equatable {
    case push
    case hold(CIHoldReason)
}

package enum CIFixRule {
    // A folder of tests in the repos' layouts: Node and Python test folders, Playwright's e2e,
    // Jest's tests and fixtures, and SwiftPM's Tests. A path inside one counts as a test, its
    // fixtures included (isLooseData), as long as no source root sits above that folder
    // (sourceRoots).
    package static let testFolders: Set<String> = [
        "test", "tests", "Tests", "__tests__", "e2e", "__fixtures__",
    ]

    // Folders that hold the code an app ships, compared in lower case. A test folder below one can
    // be app code, such as a route at app/test/page.tsx or helpers a library exports from
    // src/test, so it doesn't count. Maven's and Gradle's src/test/<language> is the one layout
    // below a source root that does (mavenFolders).
    private static let sourceRoots: Set<String> = [
        "src", "source", "sources", "lib", "app", "pages", "routes", "public", "static", "pkg",
        "internal", "cmd",
    ]
    private static let mavenFolders: Set<String> = [
        "java", "kotlin", "scala", "groovy", "resources",
    ]

    // The last extensions of the code a test can be written in. Only a file with one of them
    // counts as a test by its name (a.test.ts, Button.spec.tsx), so openapi.spec.yaml or
    // app.test.json don't.
    private static let codeExtensions: Set<String> = [
        "ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs", "swift", "py", "go", "rs", "java",
        "kt", "kts", "scala", "groovy", "rb", "php", "cs", "fs", "dart", "ex", "exs", "c", "cc",
        "cpp", "m", "mm",
    ]

    // Files that never count as tests, wherever they are, since they change how the project
    // builds, installs or runs its checks. Names and prefixes compare in lower case.
    private static let configNames: Set<String> = [
        "package.json", "package-lock.json", "npm-shrinkwrap.json", "pnpm-lock.yaml",
        "pnpm-workspace.yaml", "yarn.lock", "bun.lock", "bun.lockb", "package.swift",
        "package.resolved", "podfile", "podfile.lock", "cartfile", "cartfile.resolved", "gemfile",
        "gemfile.lock", "makefile", "dockerfile", "go.mod", "go.sum", "cargo.toml", "cargo.lock",
        "pyproject.toml", "poetry.lock", "pipfile", "pipfile.lock", "setup.py", "setup.cfg",
        "tox.ini", "pom.xml", "cmakelists.txt", "lerna.json", "nx.json", "turbo.json",
        "deno.json", "deno.jsonc", "biome.json", "biome.jsonc", "jenkinsfile",
    ]
    private static let configPrefixes = [
        "tsconfig", "jsconfig", "eslint", "prettier", "stylelint", "babel.config",
        "requirements", "docker-compose", "build.gradle", "settings.gradle",
    ]
    // Scripts, settings files, Terraform's among them, Xcode's build and test settings, and
    // lockfiles by their extension.
    private static let configExtensions: Set<String> = [
        "sh", "bash", "zsh", "fish", "ps1", "bat", "cmd", "ini", "cfg", "toml", "properties",
        "xcconfig", "pbxproj", "xcscheme", "xctestplan", "entitlements", "plist", "lock", "lockb",
        "tf", "tfvars", "hcl", "env",
    ]

    // A folder called test can also hold the settings of a test environment
    // (k8s/test/deployment.yaml), so a file of data only counts in a folder that's plainly for
    // fixtures, or in Maven's src/test/resources. Compared in lower case.
    private static let dataExtensions: Set<String> = ["yaml", "yml", "json", "jsonc", "xml"]
    private static let fixtureFolders: Set<String> = ["fixtures", "__fixtures__", "testdata"]

    // Files a test runner loads by itself to set up, filter or report on the run, so a change to
    // one changes how every test runs: pytest's and PHPUnit's, Mocha's, Minitest's and RSpec's
    // helpers, and JUnit's platform settings. Compared in lower case.
    private static let runnerNames: Set<String> = [
        "conftest.py", "pytest.ini", "mocha.opts", "phpunit.xml", "phpunit.xml.dist",
        "test_helper.rb", "spec_helper.rb", "rails_helper.rb", "junit-platform.properties",
    ]
    // The names, without their last extension, of the setup and teardown files that Jest,
    // Vitest, Playwright and the rest load from a config (setupTests.ts, global-setup.ts,
    // tests/setup.ts, bootstrap.php). A name with a .setup., .teardown. or .workspace. part
    // (jest.setup.js, auth.setup.ts, vitest.workspace.ts) is one too.
    private static let runnerStems: Set<String> = [
        "setup", "setuptests", "setup-tests", "setup_tests", "test-setup", "test_setup",
        "testsetup", "globalsetup", "global-setup", "global_setup", "teardown", "globalteardown",
        "global-teardown", "global_teardown", "bootstrap",
    ]
    private static let runnerParts: Set<String> = ["setup", "teardown", "workspace"]

    // Images, which a visual test compares against, by their extension. Any file git calls binary
    // waits too, but only the patch can say that (route).
    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "bmp", "tif", "tiff", "ico", "avif", "heic", "pdf",
    ]

    // True when the path is a test file a fix may push: inside a test folder that no source root
    // sits above, or in Maven's src/test/<language>; named as a test in a language's code
    // (a.test.ts, a.spec.tsx); or a Swift test (FooTests.swift, FooTest.swift) in a test target's
    // folder (one named Tests or ending in it, such as AppTests). A dotfile or a path through a
    // dot folder, a config, script, manifest or lockfile, a runner's setup or mocks, and a
    // snapshot or image never count.
    package static func isTest(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let name = parts.last, !name.isEmpty, !parts.contains(where: { $0.hasPrefix(".") })
        else { return false }
        let folders = Array(parts.dropLast())
        if isConfig(name) || isRunner(name, in: folders) || isSnapshot(name, in: folders) {
            return false
        }
        if inTestFolder(folders), !isLooseData(name, in: folders) { return true }
        if hasTestName(name) { return true }
        return (name.hasSuffix("Tests.swift") || name.hasSuffix("Test.swift"))
            && folders.contains { $0.hasSuffix("Tests") }
    }

    // True for a file of data in a test folder that doesn't say it's a fixture. A fixtures folder
    // above the test folder says nothing about what's in that one.
    private static func isLooseData(_ name: String, in folders: [String]) -> Bool {
        guard let last = extensionOf(name.lowercased()), dataExtensions.contains(last) else {
            return false
        }
        if inMaven(folders, ["resources"]) { return false }
        let below = folders.drop { !testFolders.contains($0) }
        return !below.contains { fixtureFolders.contains($0.lowercased()) }
    }

    // True for a path in src/test/<one of these>.
    private static func inMaven(_ folders: [String], _ last: Set<String>) -> Bool {
        folders.indices.contains { at in
            at + 2 < folders.count && folders[at] == "src" && folders[at + 1] == "test"
                && last.contains(folders[at + 2])
        }
    }

    // True for a path in Maven's or Gradle's src/test/<language>, or in a test folder with no
    // source root above it.
    private static func inTestFolder(_ folders: [String]) -> Bool {
        if inMaven(folders, mavenFolders) { return true }
        guard let at = folders.firstIndex(where: testFolders.contains) else { return false }
        return !folders[..<at].contains { sourceRoots.contains($0.lowercased()) }
    }

    // True for a name with a .test. or .spec. part and a code extension last.
    private static func hasTestName(_ name: String) -> Bool {
        let pieces = name.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count >= 3, let last = pieces.last, codeExtensions.contains(String(last))
        else { return false }
        return pieces.dropFirst().dropLast().contains { $0 == "test" || $0 == "spec" }
    }

    // True for a file that sets up the build, the install or the checks.
    private static func isConfig(_ name: String) -> Bool {
        let lower = name.lowercased()
        if configNames.contains(lower) { return true }
        if configPrefixes.contains(where: lower.hasPrefix) { return true }
        if lower.contains(".config.") || lower.contains(".conf.") || lower.hasSuffix(".config")
            || lower.hasSuffix(".conf")
        {
            return true
        }
        return extensionOf(lower).map { configExtensions.contains($0) } ?? false
    }

    // True for a file a test runner loads by itself, or one below a __mocks__ folder, which Jest
    // puts in place of the module it mocks.
    private static func isRunner(_ name: String, in folders: [String]) -> Bool {
        if folders.contains("__mocks__") { return true }
        let lower = name.lowercased()
        if runnerNames.contains(lower) { return true }
        let pieces = lower.split(separator: ".", omittingEmptySubsequences: false)
        if pieces.count >= 3,
            pieces.dropFirst().dropLast().contains(where: { runnerParts.contains(String($0)) })
        {
            return true
        }
        return pieces.count >= 2 && runnerStems.contains(pieces.dropLast().joined(separator: "."))
    }

    // True for a snapshot or an image a test compares against: a .snap file, anything in Jest's
    // __snapshots__ or __image_snapshots__ or in Playwright's <spec>-snapshots folders, and
    // images by their extension. Updating one accepts whatever the app does now, which only the
    // user can judge.
    private static func isSnapshot(_ name: String, in folders: [String]) -> Bool {
        let snapshotFolder = folders.contains {
            $0 == "__snapshots__" || $0 == "__image_snapshots__" || $0.hasSuffix("-snapshots")
        }
        if snapshotFolder { return true }
        guard let last = extensionOf(name.lowercased()) else { return false }
        return last == "snap" || imageExtensions.contains(last)
    }

    // The text after the last dot of a name, or nil without one.
    private static func extensionOf(_ name: String) -> String? {
        guard let dot = name.lastIndex(of: ".") else { return nil }
        return String(name[name.index(after: dot)...])
    }

    // Whether the fix goes at once. paths: the files the fix commit changes, as git lists them
    // against the round's head. patch: git's diff of those files, or nil when git couldn't give
    // it. A file that isn't a test holds the fix first, then the session's flag, then a patch
    // Bifrost can't read, then a file git calls binary, and last a test the fix weakens.
    package static func route(paths: [String], patch: String?, changesBehaviour: Bool)
        -> CIFixRoute
    {
        guard !paths.isEmpty else { return .hold(.unchecked) }
        if let first = paths.first(where: { !isTest($0) }) {
            return .hold(.notTestsOnly(first: first, others: paths.count - 1))
        }
        if changesBehaviour { return .hold(.changesBehaviour) }
        guard let patch, let files = HeldPatch.files(patch) else { return .hold(.unchecked) }
        if let binary = files.first(where: \.binary) {
            return .hold(.notTestsOnly(first: binary.path, others: paths.count - 1))
        }
        if let weak = weakened(files) { return .hold(.weakensTests(weak)) }
        return .push
    }
}
