import BifrostApp
import BifrostTestSupport
import Foundation
import Heimdall
import Testing

// The keychain check of a signed app, on made-up results only: these tests never make the real
// store, so nothing here goes near a keychain. A round trip passes, a value that reads back wrong
// or a refusal fails, and a locked keychain skips, as does a runner whose data protection keychain
// refuses the app's group. The check runs only in a cutover Release build given just its argument.
@Suite("the keychain check")
struct KeychainCheckTests {
    private let value = Data("round-trip".utf8)
    private let missingEntitlement = KeychainStatus.missingEntitlement

    @Test func aFullRoundTripPasses() {
        expectEqual(
            KeychainCheck.outcome(
                write: .success(()), read: .success(value), delete: .success(()), expected: value),
            0)
        let verdict = KeychainCheck.verdict(
            write: .success(()), read: .success(value), delete: .success(()), expected: value,
            runner: true)
        expectEqual(verdict.code, 0)
        expectEqual(verdict.line, "PASS: the keychain kept the value, gave it back and deleted it.")
    }

    @Test func aMissingEntitlementFailsOnAMac() {
        expectEqual(missingEntitlement, -34018)
        let verdict = KeychainCheck.verdict(
            write: .failure(.refused(missingEntitlement)), read: .success(nil),
            delete: .success(()), expected: value, runner: false)
        expectEqual(verdict.code, 1)
        expectEqual(verdict.line, "FAIL: write: the keychain refused it (-34018).")
        expectEqual(
            KeychainCheck.outcome(
                write: .failure(.refused(missingEntitlement)), read: .success(nil),
                delete: .success(()), expected: value), 1)
    }

    // A runner with no login session answers -34018 for the data protection keychain, so there it
    // skips and leaves the real check to the hands-on (pre-flight R27).
    @Test func aMissingEntitlementSkipsOnARunner() {
        let verdict = KeychainCheck.verdict(
            write: .failure(.refused(missingEntitlement)), read: .success(nil),
            delete: .success(()), expected: value, runner: true)
        expectEqual(verdict.code, 3)
        #expect(verdict.line.hasPrefix("SKIP: write: the data protection keychain refused"))
        #expect(verdict.line.contains("(-34018)"))
        // Any other refusal still fails there.
        let other = KeychainCheck.verdict(
            write: .success(()), read: .failure(.refused(-25300)), delete: .success(()),
            expected: value, runner: true)
        expectEqual(other.code, 1)
        expectEqual(other.line, "FAIL: read: the keychain refused it (-25300).")
    }

    @Test func aValueThatReadsBackWrongFailsEvenOnARunner() {
        for runner in [false, true] {
            let different = KeychainCheck.verdict(
                write: .success(()), read: .success(Data("stale".utf8)), delete: .success(()),
                expected: value, runner: runner)
            expectEqual(different.code, 1)
            expectEqual(
                different.line,
                "FAIL: read: the value that came back isn't the one it wrote.")
            let nothing = KeychainCheck.verdict(
                write: .success(()), read: .success(nil), delete: .success(()), expected: value,
                runner: runner)
            expectEqual(nothing.code, 1)
            #expect(nothing.line.hasPrefix("FAIL: read: nothing came back"))
            let notData = KeychainCheck.verdict(
                write: .success(()), read: .failure(.badData), delete: .success(()),
                expected: value, runner: runner)
            expectEqual(notData.code, 1)
            #expect(notData.line.hasPrefix("FAIL: read: the keychain gave back something"))
        }
    }

    @Test func aFailedDeleteFails() {
        let verdict = KeychainCheck.verdict(
            write: .success(()), read: .success(value), delete: .failure(.refused(-25244)),
            expected: value, runner: false)
        expectEqual(verdict.code, 1)
        expectEqual(verdict.line, "FAIL: delete: the keychain refused it (-25244).")
        expectEqual(
            KeychainCheck.outcome(
                write: .success(()), read: .success(value), delete: .failure(.refused(-25244)),
                expected: value), 1)
    }

    @Test func aLockedKeychainSkipsAtAnyStep() {
        let locked: Result<Void, KeychainProblem> = .failure(.locked)
        let cases: [(Result<Void, KeychainProblem>, Result<Data?, KeychainProblem>,
            Result<Void, KeychainProblem>, String)] = [
                (locked, .failure(.locked), locked, "write"),
                (.success(()), .failure(.locked), .success(()), "read"),
                (.success(()), .success(value), locked, "delete"),
            ]
        for (write, read, delete, step) in cases {
            expectEqual(
                KeychainCheck.outcome(write: write, read: read, delete: delete, expected: value),
                3, "\(step)")
            let verdict = KeychainCheck.verdict(
                write: write, read: read, delete: delete, expected: value, runner: false)
            expectEqual(
                verdict.line,
                "SKIP: \(step): the keychain is locked or wants a person, so the hands-on "
                    + "checks this.")
        }
    }

    // The first step that went wrong decides, so a failed write isn't hidden by what came after.
    @Test func theFirstStepThatWentWrongDecides() {
        let verdict = KeychainCheck.verdict(
            write: .failure(.refused(-25308)), read: .failure(.locked), delete: .failure(.locked),
            expected: value, runner: false)
        expectEqual(verdict.code, 1)
        expectEqual(verdict.line, "FAIL: write: the keychain refused it (-25308).")
    }

    // Its own item, never Slack's sign-in.
    @Test func theCheckHasItsOwnItem() {
        expectEqual(
            KeychainCheck.service(bundleID: "com.example.app"),
            "com.example.app.keychain-check")
        #expect(KeychainCheck.service(bundleID: "") == nil)
        #expect(
            KeychainCheck.service(bundleID: "com.example.app")
                != SecretService.name(bundleID: "com.example.app", testHome: nil))
    }

    @Test func onlyACutoverReleaseBuildGivenJustTheArgumentRunsIt() {
        let app = "/Applications/Example.app/Contents/MacOS/Example"
        #expect(
            KeychainCheck.asked(
                arguments: [app, "--check-keychain"], debugBuild: false, cutover: true))
        #expect(
            !KeychainCheck.asked(
                arguments: [app, "--check-keychain"], debugBuild: true, cutover: true))
        #expect(
            !KeychainCheck.asked(
                arguments: [app, "--check-keychain"], debugBuild: false, cutover: false))
        for arguments in [
            [app], [app, "--check-keychain", "extra"], [app, "-check-keychain"],
            [app, "--check-keychain="], ["--check-keychain"], [app, "-NSDocumentRevisions", "NO"],
        ] {
            #expect(
                !KeychainCheck.asked(arguments: arguments, debugBuild: false, cutover: true),
                "\(arguments)")
        }
        expectEqual(KeychainCheck.argument, "--check-keychain")
    }
}
