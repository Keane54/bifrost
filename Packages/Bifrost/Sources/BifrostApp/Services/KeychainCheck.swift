import Foundation
import Heimdall

// The keychain round trip the Release workflow's check-app job runs on the signed app, before a
// release goes out. The app's main() runs it only in a cutover Release build started with just
// --check-keychain, and exits before NSApplication starts. It writes a new value to an item of its
// own in the data protection keychain, reads it back and deletes it, with no fallback to the login
// keychain, so it proves the app's keychain group works under the release signature and profile.
// The item's service is the bundle id and ".keychain-check", so it never touches Slack's sign-in.
//
// It prints one line, PASS, FAIL or SKIP with the step that decided it, and gives 0, 1 or 3 as
// the exit code. SKIP is for a keychain that's locked or wants a person, and for a runner whose
// data protection keychain refuses the app's group, as one with no login session does, since
// verify-app.sh has already checked the entitlements and the hands-on covers the real thing. A
// value that reads back wrong always fails.
public enum KeychainCheck {
    public static let argument = "--check-keychain"
    package static let passed: Int32 = 0
    package static let failed: Int32 = 1
    package static let skipped: Int32 = 3

    // Whether this start is the check: only a cutover Release build, and only with that argument
    // and nothing else, so no other start of the app ever lands here. The first argument is the
    // app's own path.
    public static func asked(arguments: [String], debugBuild: Bool, cutover: Bool) -> Bool {
        !debugBuild && cutover && arguments.dropFirst().elementsEqual([argument])
    }

    // The check's own item, never Slack's, or nil for an app with no bundle id.
    package static func service(bundleID: String) -> String? {
        bundleID.isEmpty ? nil : "\(bundleID).keychain-check"
    }

    // The exit code for what the three steps gave: 0 passed, 1 failed, 3 skipped.
    package static func outcome(
        write: Result<Void, KeychainProblem>, read: Result<Data?, KeychainProblem>,
        delete: Result<Void, KeychainProblem>, expected: Data, runner: Bool = false
    ) -> Int32 {
        verdict(write: write, read: read, delete: delete, expected: expected, runner: runner).code
    }

    // The exit code and the line to print. The first step that didn't do its job decides.
    package static func verdict(
        write: Result<Void, KeychainProblem>, read: Result<Data?, KeychainProblem>,
        delete: Result<Void, KeychainProblem>, expected: Data, runner: Bool
    ) -> (code: Int32, line: String) {
        if case .failure(let problem) = write {
            return failure(problem, step: "write", runner: runner)
        }
        switch read {
        case .failure(let problem):
            return failure(problem, step: "read", runner: runner)
        case .success(nil):
            return (failed, "FAIL: read: nothing came back from the item it had just written.")
        case .success(let data?) where data != expected:
            return (failed, "FAIL: read: the value that came back isn't the one it wrote.")
        case .success:
            break
        }
        if case .failure(let problem) = delete {
            return failure(problem, step: "delete", runner: runner)
        }
        return (passed, "PASS: the keychain kept the value, gave it back and deleted it.")
    }

    // Runs the round trip on the real data protection keychain, prints the line and gives the
    // exit code. It always tries the delete, so a failed write or read leaves nothing behind.
    public static func run(bundleID: String) -> Int32 {
        guard let service = service(bundleID: bundleID) else {
            print("FAIL: the app has no bundle identifier, so it has no keychain item to check.")
            return failed
        }
        let keychain = SystemKeychain(
            service: service, dataProtection: true, fallback: false, log: { _ in })
        let expected = Data(UUID().uuidString.utf8)
        let write = keychain.writeNow(expected)
        let read = keychain.readNow()
        let delete = keychain.deleteNow()
        let runner = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true"
        let result = verdict(
            write: write, read: read, delete: delete, expected: expected, runner: runner)
        print(result.line)
        return result.code
    }

    private static func failure(
        _ problem: KeychainProblem, step: String, runner: Bool
    ) -> (code: Int32, line: String) {
        switch problem {
        case .locked:
            return (
                skipped,
                "SKIP: \(step): the keychain is locked or wants a person, so the hands-on checks "
                    + "this."
            )
        case .refused(let status) where status == KeychainStatus.missingEntitlement && runner:
            return (
                skipped,
                "SKIP: \(step): the data protection keychain refused the app's group "
                    + "(\(status)), as it does on a runner with no login session, so the "
                    + "hands-on checks this."
            )
        case .refused(let status):
            return (failed, "FAIL: \(step): the keychain refused it (\(status)).")
        case .badData:
            return (failed, "FAIL: \(step): the keychain gave back something that isn't data.")
        }
    }
}
