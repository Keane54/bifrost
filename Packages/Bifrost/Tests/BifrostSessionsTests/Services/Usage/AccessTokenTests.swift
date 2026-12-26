// The read of the access token (docs/behaviour/usage.md, "The account values"). Safety: each
// test gives a fake runner, so no test runs security or reads the Keychain. Each token is fake.
import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

private let now = Date(timeIntervalSince1970: 1_794_016_800)
private let nowMs = 1_794_016_800_000
private let fakeToken = "fake-access-token-for-tests"

// The output of the Keychain read: the JSON of the login and a line end, as security -w prints
// it. A nil expiresAt leaves the field out.
private func keychainText(
    token: JSONValue = .string(fakeToken), expiresAt: JSONValue? = .int(nowMs + 3_600_000)
) throws -> String {
    var login: [String: JSONValue] = [
        "accessToken": token, "refreshToken": "fake-refresh-token", "scopes": ["user:inference"],
    ]
    if let expiresAt { login["expiresAt"] = expiresAt }
    let json = JSONValue.object(["claudeAiOauth": .object(login)])
    return String(decoding: try JSONEncoder().encode(json), as: UTF8.self) + "\n"
}

private func read(_ text: String, end: ExecEnd = .exited(0)) async -> AccessToken.Answer {
    await AccessToken.read(FakeRunner(ExecResult(end, stdout: text)), now: { now })
}

private let later: JSONValue = .int(nowMs + 3_600_000)

// Logins of another shape: a token and an expiry time. nil leaves the expiry time out.
private let badLogins: [(JSONValue, JSONValue?)] = [
    // The token must be a text that is not empty.
    (.string(""), later), (.int(5), later), (.null, later), (["t"], later),
    // A token with no expiry time is another shape.
    (.string(fakeToken), nil), (.string(fakeToken), .null),
    (.string(fakeToken), .string("\(nowMs + 3_600_000)")), (.string(fakeToken), .bool(true)),
    (.string(fakeToken), ["n": 1]),
]

@Suite("access token")
struct AccessTokenTests {
    @Test func theReadRunsSecurityWithFixedArguments() async throws {
        let runner = FakeRunner(ExecResult(.exited(0), stdout: try keychainText()))
        _ = await AccessToken.read(runner, now: { now })
        expectEqual(
            runner.calls,
            [
                FakeRunner.Call(
                    file: "/usr/bin/security",
                    args: ["find-generic-password", "-s", "Claude Code-credentials", "-w"],
                    timeout: .seconds(120))
            ])
        #expect(runner.commands.first?.input == nil)
        #expect(runner.commands.first?.environment == nil)
        expectEqual(AccessToken.expiryMargin, .seconds(60))
    }

    @Test func aGoodLoginGivesTheAccessToken() async throws {
        await expectEqual(read(try keychainText()), .token(fakeToken))
        // An expiry time with a fraction is still a number.
        let fraction = try keychainText(expiresAt: .double(1_794_020_400_000.5))
        await expectEqual(read(fraction), .token(fakeToken))
    }

    @Test(arguments: [
        ExecEnd.exited(1), .exited(36), .overflow, .cancelled, .notStarted, .signal(9),
    ])
    func aFailedReadGivesNoToken(end: ExecEnd) async throws {
        await expectEqual(read(try keychainText(), end: end), .noToken)
    }

    // security ends with 51 or 128 when the user refuses the read. When nobody answers, the time
    // limit stops it, and that isn't a no.
    @Test func aRefusalAndAQuestionWithNoAnswerAreNotTheSame() async {
        await expectEqual(read("", end: .exited(51)), .denied)
        await expectEqual(read("", end: .exited(128)), .denied)
        await expectEqual(read("", end: .timedOut), .unanswered)
    }

    @Test(arguments: [
        "", "\n", "not json", "null", "[]", "\"text\"", "{\"claudeAiOauth\":[]}",
        "{\"claudeAiOauth\":\"x\"}", "{\"claudeAiOauth\":{}}",
        // A number that a Double cannot hold makes the whole text bad JSON.
        "{\"claudeAiOauth\":{\"accessToken\":\"t\",\"expiresAt\":1e400}}",
    ])
    func textThatIsNotALoginGivesNoToken(text: String) async {
        await expectEqual(read(text), .noToken)
    }

    // security ends with 44 when the Keychain has no item of Claude Code. The item can also be
    // there with no login in it.
    @Test func aMissingLoginIsNoLogin() async {
        await expectEqual(read("", end: .exited(44)), .noLogin)
        for text in ["{}", "{\"claudeAiOauth\":null}", "{\"other\":{\"accessToken\":\"t\"}}"] {
            await expectEqual(read(text), .noLogin)
        }
    }

    @Test(arguments: badLogins)
    func aLoginOfAnotherShapeGivesNoToken(token: JSONValue, expiresAt: JSONValue?) async throws {
        await expectEqual(read(try keychainText(token: token, expiresAt: expiresAt)), .noToken)
    }

    // A token that ends within the margin could expire during the request.
    @Test func aTokenThatEndsWithinAMinuteHasExpired() async throws {
        await expectEqual(
            read(try keychainText(expiresAt: .int(nowMs + 60_001))), .token(fakeToken))
        await expectEqual(read(try keychainText(expiresAt: .int(nowMs + 60_000))), .noToken)
        await expectEqual(read(try keychainText(expiresAt: .int(nowMs))), .noToken)
        await expectEqual(read(try keychainText(expiresAt: .int(nowMs - 1))), .noToken)
        await expectEqual(read(try keychainText(expiresAt: .double(-1e300))), .noToken)
        await expectEqual(read(try keychainText(expiresAt: .double(1e300))), .token(fakeToken))
    }
}
