import BifrostFoundation
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import Heimdall

// Slack's account on a fake Slack, a memory keychain, a manual clock and a test folder as the
// support folder. Nothing here reaches Slack, a browser or the real keychain.

// The browser: it keeps every URL it was asked to open, and opens them while works is true.
@MainActor
private final class FakeBrowser {
    var opened: [URL] = []
    var works = true

    func open(_ url: URL) -> Bool {
        opened.append(url)
        return works
    }
}

// The wall time the account dates tokens with, which a test moves on.
private final class TestNow: Sendable {
    private let value = Mutex(Date(timeIntervalSince1970: 1_800_000_000))

    var date: Date { value.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { value.withLock { $0 += seconds } }
}

private let pairExpiry: TimeInterval = 43_199

// The client ID of the user's own app in these tests, and the one a sign-in's authorize URL
// asks for.
private let ownID = "1234567890.9876543210"

private func clientID(in url: URL?) -> String? {
    let items = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems
    return items?.first { $0.name == "client_id" }?.value
}

@MainActor
private final class Bed {
    let folder: TemporaryFolder
    let store: MemorySecretStore
    let web: FakeSlackWeb
    let clock: ManualClock
    let now: TestNow
    let lines: Recorder<String>
    let browser: FakeBrowser
    let account: SlackAccount
    // The connection's own app, or nil for Bifrost's.
    let clientID: String?
    private(set) var connects = 0

    // A bed with a stored sign-in has slack.json name the workspace and the keychain hold the
    // pair, as after an earlier launch, with its access token running out in expiresIn seconds.
    // clientID is the app the stored connection was made with.
    init(
        storedPair pair: Int? = nil, expiresIn: TimeInterval = pairExpiry, clientID: String? = nil
    ) async throws {
        let folder = try TemporaryFolder()
        let (web, clock, now, lines, browser) =
            (FakeSlackWeb(), ManualClock(), TestNow(), Recorder<String>(), FakeBrowser())
        let store: MemorySecretStore
        if let pair {
            let file = SlackConnectionFile(
                connection: Self.connection(at: now.date, clientID: clientID))
            try JSONFile.write(JSONFile.encode(file), to: SlackConnectionFile.url(in: folder.url))
            store = MemorySecretStore(
                stored: SlackFixtures.item(pair, expiresAt: now.date.addingTimeInterval(expiresIn)))
        } else {
            store = MemorySecretStore()
        }
        self.folder = folder
        self.store = store
        self.web = web
        self.clock = clock
        self.now = now
        self.lines = lines
        self.browser = browser
        self.clientID = clientID
        account = SlackAccount(
            variant: .development, support: folder.url, store: store, web: web,
            openInBrowser: { browser.open($0) }, clock: clock, now: { now.date },
            log: { lines.record($0) }, records: .reasons(lines))
        account.onConnect = { [unowned self] in connects += 1 }
        await account.waitForOpen()
    }

    static func connection(at date: Date, clientID: String? = nil) -> SlackConnection {
        SlackConnection(
            teamID: SlackFixtures.teamID, teamName: SlackFixtures.teamName,
            teamURL: SlackFixtures.teamURL, userID: SlackFixtures.userID, clientID: clientID,
            connectedAt: date)
    }

    var connection: SlackConnection { Self.connection(at: now.date, clientID: clientID) }

    // The state of the sign-in the browser was last asked to open.
    var state: String {
        let url = browser.opened.last ?? URL(filePath: "/")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.first { $0.name == "state" }?.value ?? ""
    }

    func callback(code: String = "test-code-1", state: String? = nil) -> URL {
        URL(string: "bifrost-dev://slack-auth?code=\(code)&state=\(state ?? self.state)")
            ?? URL(filePath: "/")
    }

    // Starts a sign-in and hands back its callback, then waits for the exchange to end.
    func connect(code: String = "test-code-1") async -> Bool {
        await account.connect()
        let took = account.handle(callback(code: code))
        await waitUntil { account.state != .waiting }
        return took
    }

    var fileText: String {
        (try? String(contentsOf: SlackConnectionFile.url(in: folder.url), encoding: .utf8)) ?? ""
    }

    var savedConnection: SlackConnection? {
        guard let data = try? JSONFile.read(SlackConnectionFile.url(in: folder.url)) else {
            return nil
        }
        return (try? JSONDecoder().decode(SlackConnectionFile.self, from: data))?.connection
    }

    // The pair in the keychain, as access and refresh.
    var storedPair: [String]? {
        guard let data = store.stored,
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return [object["access"] as? String ?? "", object["refresh"] as? String ?? ""]
    }

    var revoked: [String?] { web.calls(.authRevoke).map(\.token) }

    func remove() { folder.remove() }
}

@Suite("Slack account", .serialized, .testTimeLimit)
@MainActor
struct SlackAccountTests {
    @Test func aConnectOpensTheAuthorizeURLAndWaits() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        expectEqual(bed.account.state, .notConnected(nil))
        await bed.account.connect()
        expectEqual(bed.account.state, .waiting)
        let url = try #require(bed.browser.opened.first)
        expectEqual(bed.browser.opened.count, 1)
        #expect(url.host == "slack.com" && url.path == "/oauth/v2/authorize")
        #expect(url.absoluteString.contains("redirect_uri=bifrost-dev%3A%2F%2Fslack-auth"))
        #expect(bed.web.calls.isEmpty)
        #expect(await bed.clock.waitForSleepers(exactly: 1))
        // A second Connect while one waits starts nothing.
        await bed.account.connect()
        expectEqual(bed.browser.opened.count, 1)
    }

    @Test func aCallbackWithTheRightStateConnects() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        #expect(await bed.connect())
        expectEqual(bed.account.state, .connected(bed.connection))
        expectEqual(bed.storedPair, [SlackFixtures.access[0], SlackFixtures.refresh[0]])
        expectEqual(bed.savedConnection, bed.connection)
        expectEqual(bed.connects, 1)
        // The exchange sent the code and the verifier with no token, then auth.test sent the new
        // access token.
        let calls = bed.web.calls
        expectEqual(calls.map(\.method), [.oauthAccess, .authTest])
        expectEqual(calls[0].names, ["client_id", "code", "code_verifier", "redirect_uri"])
        expectEqual(calls[0].args["code"], "test-code-1")
        expectEqual(calls[0].args["redirect_uri"], "bifrost-dev://slack-auth")
        #expect(calls[0].token == nil)
        expectEqual(calls[1].token, SlackFixtures.access[0])
        expectEqual(bed.lines.values, ["Slack: connected to example-team."])
        // The wait's timer has gone.
        #expect(await bed.clock.waitUntilNoSleepers())
    }

    @Test func slackJSONHoldsNoToken() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        #expect(await bed.connect())
        let text = bed.fileText
        #expect(text.contains(SlackFixtures.teamID))
        let verifier = try #require(bed.web.calls.first?.args["code_verifier"])
        for secret in [SlackFixtures.access[0], SlackFixtures.refresh[0], verifier, "test-code-1"] {
            #expect(!text.contains(secret))
        }
        #expect(text.contains(#""clientID" : null"#))
        let mode = try FileManager.default.attributesOfItem(
            atPath: SlackConnectionFile.url(in: bed.folder.url).path(percentEncoded: false)
        )[.posixPermissions] as? Int
        expectEqual(mode, 0o600)
    }

    // The real callback twice, or a callback with a guessed state, never makes a second
    // exchange, and an ignored link says so in the Event log at most once a minute.
    @Test func aSecondCallbackIsIgnored() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        await bed.account.connect()
        let first = bed.callback()
        #expect(!bed.account.handle(bed.callback(state: "guessed")))
        #expect(bed.account.handle(first))
        #expect(!bed.account.handle(first))
        await waitUntil { bed.account.state != .waiting }
        #expect(!bed.account.handle(first))
        expectEqual(bed.web.calls(.oauthAccess).count, 1)
        expectEqual(bed.lines.values.filter { $0 == SlackAccount.ignoredLine }.count, 1)
        bed.clock.advance(by: .seconds(60))
        #expect(!bed.account.handle(first))
        expectEqual(bed.lines.values.filter { $0 == SlackAccount.ignoredLine }.count, 2)
        // A URL at another scheme isn't Slack's sign-in at all, so it isn't logged.
        #expect(!bed.account.handle(URL(string: "https://slack.com/") ?? first))
        expectEqual(bed.lines.values.filter { $0 == SlackAccount.ignoredLine }.count, 2)
    }

    @Test func aConnectTimesOutAfterTenMinutes() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        await bed.account.connect()
        let late = bed.callback()
        #expect(await bed.clock.waitForSleepers(exactly: 1))
        bed.clock.advance(by: .seconds(599))
        expectEqual(bed.account.state, .waiting)
        bed.clock.advance(by: .seconds(1))
        await waitUntil { bed.account.state == .notConnected(.timedOut) }
        #expect(!bed.account.handle(late))
        #expect(bed.web.calls.isEmpty)
    }

    @Test func cancelEndsTheWait() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        await bed.account.connect()
        let late = bed.callback()
        bed.account.cancel()
        expectEqual(bed.account.state, .notConnected(nil))
        #expect(await bed.clock.waitUntilNoSleepers())
        #expect(!bed.account.handle(late))
        #expect(bed.web.calls.isEmpty)
    }

    // A Cancel while the code is being swapped keeps nothing: the tokens Slack gave are revoked.
    @Test func cancelDuringTheExchangeKeepsNothing() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        let gate = TestGate()
        defer { gate.openAll() }
        bed.web.hold(.authTest, at: gate)
        await bed.account.connect()
        #expect(bed.account.handle(bed.callback()))
        #expect(await gate.waitUntilHolding(1))
        bed.account.cancel()
        expectEqual(bed.account.state, .notConnected(nil))
        gate.openAll()
        await waitUntil { bed.revoked.count == 2 }
        expectEqual(bed.revoked, [SlackFixtures.refresh[0], SlackFixtures.access[0]])
        expectEqual(bed.store.writes, 0)
        #expect(bed.savedConnection == nil)
        expectEqual(bed.account.state, .notConnected(nil))
    }

    @Test func aDeniedSignInSaysSo() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        await bed.account.connect()
        let denied = URL(string: "bifrost-dev://slack-auth?error=access_denied&state=\(bed.state)")
        #expect(bed.account.handle(try #require(denied)))
        expectEqual(bed.account.state, .notConnected(.denied))
        #expect(bed.web.calls.isEmpty)
    }

    @Test func aBrowserThatWontOpenEndsTheSignIn() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        bed.browser.works = false
        await bed.account.connect()
        expectEqual(bed.account.state, .notConnected(.slack("no_browser")))
        #expect(await bed.clock.waitUntilNoSleepers())
    }

    // A grant with a fourth scope, or with a bot token, has every token revoked, refresh tokens
    // first, and nothing kept.
    @Test(arguments: [false, true])
    func aGrantWithMoreScopesIsRevoked(bot: Bool) async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        let grant =
            bot
            ? SlackFixtures.grant(bot: SlackFixtures.botToken)
            : SlackFixtures.grant(scope: "\(SlackFixtures.scopes),im:history")
        bed.web.answer(.oauthAccess, .body(grant))
        #expect(await bed.connect())
        expectEqual(bed.account.state, .notConnected(.unexpectedScopes))
        let expected = [SlackFixtures.refresh[0], SlackFixtures.access[0]]
            + (bot ? [SlackFixtures.botToken] : [])
        expectEqual(bed.revoked, expected)
        #expect(bed.web.calls(.authRevoke).allSatisfy { $0.names.isEmpty })
        #expect(bed.web.calls(.authTest).isEmpty)
        expectEqual(bed.store.writes, 0)
        #expect(bed.savedConnection == nil)
        #expect(bed.account.secrets().isEmpty)
    }

    @Test func aKeychainThatWontWriteDoesntConnect() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        bed.store.failNextWrite()
        #expect(await bed.connect())
        expectEqual(bed.account.state, .notConnected(.keychain))
        expectEqual(bed.revoked, [SlackFixtures.refresh[0], SlackFixtures.access[0]])
        #expect(bed.store.stored == nil)
        #expect(bed.savedConnection == nil)
        expectEqual(bed.connects, 0)
    }

    @Test func aFailedExchangeSaysWhy() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        bed.web.answer(.oauthAccess, .offline, .body(SlackFixtures.error("invalid_code")))
        #expect(await bed.connect())
        expectEqual(bed.account.state, .notConnected(.offline))
        #expect(await bed.connect())
        expectEqual(bed.account.state, .notConnected(.slack("invalid_code")))
        #expect(bed.web.calls(.authRevoke).isEmpty)
        expectEqual(
            bed.lines.values,
            [
                "Bifrost couldn't reach Slack.",
                "Slack's answer was invalid_code.",
            ])
    }

    // A Bifrost that's connected doesn't touch the keychain until a token is needed, and then
    // reads it once.
    @Test func theKeychainIsntReadUntilATokenIsNeeded() async throws {
        let bed = try await Bed(storedPair: 0)
        defer { bed.remove() }
        expectEqual(bed.account.state, .connected(bed.connection))
        expectEqual(bed.store.reads, 0)
        #expect(bed.account.secrets().isEmpty)
        try await expectEqual(bed.account.token().get(), SlackFixtures.access[0])
        try await expectEqual(bed.account.token().get(), SlackFixtures.access[0])
        expectEqual(bed.store.reads, 1)
        #expect(bed.web.calls.isEmpty)
        // A Bifrost with no connection never reads it at all.
        let empty = try await Bed()
        defer { empty.remove() }
        await expectEqual(empty.account.token(), .failure(.notConnected))
        expectEqual(empty.store.reads, 0)
    }

    // Two calls when the access token has 5 minutes left make one refresh, and both get the new
    // token. They go through the protocol, from off the main actor, as the reader will.
    @Test func twoCallsAtExpiryRefreshOnce() async throws {
        let bed = try await Bed(storedPair: 0, expiresIn: 300)
        defer { bed.remove() }
        let gate = TestGate()
        defer { gate.openAll() }
        bed.web.hold(.oauthAccess, at: gate)
        bed.web.answer(.oauthAccess, .body(SlackFixtures.refreshed(1)))
        let source: any SlackTokenSource = bed.account
        let first = Task.detached { await source.token() }
        let second = Task.detached { await source.token() }
        #expect(await gate.waitUntilHolding(1))
        gate.openAll()
        try await expectEqual(ended(first).get(), SlackFixtures.access[1])
        try await expectEqual(ended(second).get(), SlackFixtures.access[1])
        let refreshes = bed.web.calls(.oauthAccess)
        expectEqual(refreshes.count, 1)
        expectEqual(refreshes.first?.names, ["grant_type", "refresh_token", "client_id"])
        expectEqual(refreshes.first?.args["client_id"], SlackApp.bifrost.clientID)
        expectEqual(refreshes.first?.args["refresh_token"], SlackFixtures.refresh[0])
        #expect(refreshes.first?.token == nil)
    }

    // The new pair is in the keychain before the new token is handed out, so a quit straight
    // after can't lose it.
    @Test func aRefreshIsSavedBeforeItsUsed() async throws {
        let bed = try await Bed(storedPair: 0, expiresIn: 200)
        defer { bed.remove() }
        let gate = TestGate()
        defer { gate.openAll() }
        bed.store.holdWrites(at: gate)
        bed.web.answer(.oauthAccess, .body(SlackFixtures.refreshed(1)))
        let call = Task { await bed.account.token() }
        // While the keychain writes, the new pair isn't in use anywhere yet.
        #expect(await gate.waitUntilHolding(1))
        #expect(!bed.account.secrets().contains(SlackFixtures.access[1]))
        expectEqual(bed.storedPair, [SlackFixtures.access[0], SlackFixtures.refresh[0]])
        gate.openAll()
        let token = try await ended(call).get()
        expectEqual(token, SlackFixtures.access[1])
        expectEqual(bed.storedPair, [token, SlackFixtures.refresh[1]])
        expectEqual(bed.store.writes, 1)
        // The next call has the new token with hours left, so it doesn't refresh.
        try await expectEqual(bed.account.token().get(), token)
        expectEqual(bed.web.calls(.oauthAccess).count, 1)
    }

    // A new pair the keychain won't take would be out of reach after a quit, so it's revoked,
    // refresh token first, and the user connects again, with a line saying so.
    @Test func aRefreshTheKeychainWontKeepIsRevoked() async throws {
        let bed = try await Bed(storedPair: 0, expiresIn: 200)
        defer { bed.remove() }
        bed.web.answer(.oauthAccess, .body(SlackFixtures.refreshed(1)))
        bed.store.failNextWrite(with: .refused(-34018))
        await expectEqual(bed.account.token(), .failure(.needsConnect))
        // The old pair goes too, as a spent refresh token can work once more (Task 5 review,
        // Minor 8).
        expectEqual(
            bed.revoked,
            [
                SlackFixtures.refresh[1], SlackFixtures.access[1], SlackFixtures.refresh[0],
                SlackFixtures.access[0],
            ])
        expectEqual(bed.account.state, .needsConnect(bed.connection))
        #expect(bed.store.stored == nil)
        #expect(bed.savedConnection == nil)
        #expect(bed.account.secrets().isEmpty)
        expectEqual(bed.lines.values, [SlackAccount.unsavedLine])
    }

    // Slack spends a refresh token as it gives the new pair, so a keychain that's locked, as it can
    // be while the screen is, is found out first. The old pair stays, the access token goes on for
    // the minutes it has left, and the refresh works once the keychain opens.
    @Test func aLockedKeychainKeepsTheRefreshToken() async throws {
        let bed = try await Bed(storedPair: 0, expiresIn: 400)
        defer { bed.remove() }
        let connected = bed.account.state
        try await expectEqual(bed.account.token().get(), SlackFixtures.access[0])
        bed.now.advance(200)
        bed.store.failNextRead()
        try await expectEqual(bed.account.token().get(), SlackFixtures.access[0])
        bed.now.advance(200)
        bed.store.failNextRead()
        await expectEqual(bed.account.token(), .failure(.keychain(.locked)))
        #expect(bed.web.calls.isEmpty)
        expectEqual(bed.account.state, connected)
        bed.web.answer(.oauthAccess, .body(SlackFixtures.refreshed(1)))
        try await expectEqual(bed.account.token().get(), SlackFixtures.access[1])
        expectEqual(bed.storedPair, [SlackFixtures.access[1], SlackFixtures.refresh[1]])
    }

    // A keychain that locks between the check and the save doesn't lose the new pair either: it's
    // used from memory and saved at the next token. One that then won't take it for good signs out,
    // as before, with the pair revoked.
    @Test(arguments: [false, true])
    func aPairTheLockedKeychainMissedIsSavedLater(refused: Bool) async throws {
        let bed = try await Bed(storedPair: 0, expiresIn: 200)
        defer { bed.remove() }
        bed.web.answer(.oauthAccess, .body(SlackFixtures.refreshed(1)))
        bed.store.failNextWrite()
        try await expectEqual(bed.account.token().get(), SlackFixtures.access[1])
        expectEqual(bed.storedPair, [SlackFixtures.access[0], SlackFixtures.refresh[0]])
        #expect(bed.revoked.isEmpty)
        if refused {
            bed.store.failNextWrite(with: .refused(-34018))
            await expectEqual(bed.account.token(), .failure(.needsConnect))
            expectEqual(bed.revoked, [SlackFixtures.refresh[1], SlackFixtures.access[1]])
            #expect(bed.store.stored == nil)
        } else {
            try await expectEqual(bed.account.token().get(), SlackFixtures.access[1])
            expectEqual(bed.storedPair, [SlackFixtures.access[1], SlackFixtures.refresh[1]])
            // It's saved once, and then the pair in memory is all a token needs.
            _ = await bed.account.token()
            expectEqual(bed.store.writes, 2)
        }
        expectEqual(bed.web.calls(.oauthAccess).count, 1)
    }

    // A keychain item for another workspace, or one that won't read as a whole, can't be used,
    // so whatever tokens it holds are revoked, refresh first, before it's deleted.
    @Test(arguments: [false, true])
    func anItemBifrostCantUseIsRevokedFirst(otherTeam: Bool) async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        let file = SlackConnectionFile(connection: bed.connection)
        try JSONFile.write(JSONFile.encode(file), to: SlackConnectionFile.url(in: bed.folder.url))
        let item =
            otherTeam
            ? SlackFixtures.item(0, expiresAt: bed.now.date.addingTimeInterval(pairExpiry),
                teamID: "T0OTHERTEAM")
            : Data(
                (#"{"access":"\#(SlackFixtures.access[0])","#
                    + #""refresh":"\#(SlackFixtures.refresh[0])"}"#).utf8)
        let store = MemorySecretStore(stored: item)
        let account = SlackAccount(
            variant: .development, support: bed.folder.url, store: store, web: bed.web,
            openInBrowser: { _ in true }, clock: bed.clock, now: { bed.now.date },
            log: { bed.lines.record($0) }, records: .reasons(bed.lines))
        await account.waitForOpen()
        await expectEqual(account.token(), .failure(.needsConnect))
        expectEqual(bed.revoked, [SlackFixtures.refresh[0], SlackFixtures.access[0]])
        #expect(store.stored == nil)
        expectEqual(account.state, .needsConnect(bed.connection))
    }

    @Test(arguments: [
        "invalid_refresh_token", "token_revoked", "token_expired", "invalid_auth",
        "invalid_client_id",
    ])
    func aRefusedRefreshAsksToConnectAgain(code: String) async throws {
        let bed = try await Bed(storedPair: 0, expiresIn: 200)
        defer { bed.remove() }
        bed.web.answer(.oauthAccess, .body(SlackFixtures.error(code)))
        await expectEqual(bed.account.token(), .failure(.needsConnect))
        expectEqual(bed.account.state, .needsConnect(bed.connection))
        #expect(bed.store.stored == nil)
        expectEqual(bed.store.deletes, 1)
        #expect(bed.savedConnection == nil)
        #expect(bed.account.secrets().isEmpty)
        expectEqual(bed.lines.values, [SlackAccount.expiredLine])
        await expectEqual(bed.account.token(), .failure(.needsConnect))
        expectEqual(bed.web.calls(.oauthAccess).count, 1)
    }

    // Task 5 review, Minor 7: a refresh already under way that saves a new pair while the reader
    // forgets at a Disconnect has that pair revoked too, newest first, then the pair it replaced.
    @Test func aRefreshThatLandsWhileTheReaderForgetsIsRevoked() async throws {
        let bed = try await Bed(storedPair: 0, expiresIn: 200)
        defer { bed.remove() }
        let (refreshing, forgetting) = (TestGate(), TestGate())
        defer {
            refreshing.openAll()
            forgetting.openAll()
        }
        bed.web.hold(.oauthAccess, at: refreshing)
        bed.web.answer(.oauthAccess, .body(SlackFixtures.refreshed(1)))
        bed.account.onDisconnect = { await forgetting.pass() }
        let token = Task { await bed.account.token() }
        #expect(await refreshing.waitUntilHolding(1))
        let disconnect = Task { await bed.account.disconnect() }
        #expect(await forgetting.waitUntilHolding(1))
        refreshing.openAll()
        await expectEqual(ended(token), .success(SlackFixtures.access[1]))
        forgetting.openAll()
        await ended(disconnect)
        expectEqual(
            bed.revoked,
            [
                SlackFixtures.refresh[1], SlackFixtures.access[1], SlackFixtures.refresh[0],
                SlackFixtures.access[0],
            ])
        #expect(bed.store.stored == nil)
        expectEqual(bed.account.state, .notConnected(nil))
    }

    // Task 5 review, Minor 7: a Disconnect while a sign-out has the reader forget leaves Slack
    // not connected, rather than the sign-out then asking to connect again.
    @Test func aDisconnectDuringASignOutLeavesSlackNotConnected() async throws {
        let bed = try await Bed(storedPair: 0, expiresIn: 200)
        defer { bed.remove() }
        bed.web.answer(.oauthAccess, .body(SlackFixtures.error("invalid_refresh_token")))
        let gate = TestGate()
        defer { gate.openAll() }
        let forgets = Recorder<Int>()
        bed.account.onDisconnect = {
            forgets.record(forgets.values.count)
            if forgets.values.count == 1 { await gate.pass() }
        }
        let token = Task { await bed.account.token() }
        #expect(await gate.waitUntilHolding(1))
        await bed.account.disconnect()
        expectEqual(bed.account.state, .notConnected(nil))
        gate.openAll()
        await expectEqual(ended(token), .failure(.needsConnect))
        expectEqual(bed.account.state, .notConnected(nil))
        #expect(bed.savedConnection == nil)
        #expect(bed.store.stored == nil)
        expectEqual(forgets.values.count, 2)
    }

    // A refresh that fails for now keeps the pair, and the access token still has a few minutes.
    @Test func aRefreshThatFailsForNowKeepsTheTokens() async throws {
        let bed = try await Bed(storedPair: 0, expiresIn: 200)
        defer { bed.remove() }
        bed.web.answer(
            .oauthAccess, .rateLimited(.seconds(30)), .body(SlackFixtures.error("internal_error")))
        try await expectEqual(bed.account.token().get(), SlackFixtures.access[0])
        try await expectEqual(bed.account.token().get(), SlackFixtures.access[0])
        expectEqual(bed.account.state, .connected(bed.connection))
        expectEqual(bed.store.deletes, 0)
        // Once it has run out, there's nothing to hand out until a refresh works.
        bed.now.advance(300)
        bed.web.answer(.oauthAccess, .offline)
        await expectEqual(bed.account.token(), .failure(.offline))
        expectEqual(
            bed.lines.values,
            [
                "Slack's answer was ratelimited.",
                "Slack's answer was internal_error.",
                "Bifrost couldn't reach Slack.",
            ])
    }

    // A token Slack turned down gets one refresh, and a token that's already been replaced gets
    // none.
    @Test func aFailedTokenRefreshesOnce() async throws {
        let bed = try await Bed(storedPair: 0)
        defer { bed.remove() }
        bed.web.answer(.oauthAccess, .body(SlackFixtures.refreshed(1)))
        let old = try await bed.account.token().get()
        await bed.account.tokenFailed(old)
        await bed.account.tokenFailed(old)
        expectEqual(bed.web.calls(.oauthAccess).count, 1)
        try await expectEqual(bed.account.token().get(), SlackFixtures.access[1])
    }

    // Disconnect revokes the refresh token and then the access token, each as the bearer, then
    // deletes both from the keychain and forgets the workspace.
    @Test func disconnectRevokesAndForgets() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        #expect(await bed.connect())
        await bed.account.disconnect()
        expectEqual(bed.revoked, [SlackFixtures.refresh[0], SlackFixtures.access[0]])
        #expect(bed.web.calls(.authRevoke).allSatisfy { $0.names.isEmpty })
        #expect(bed.store.stored == nil)
        #expect(bed.savedConnection == nil)
        #expect(bed.fileText.contains(#""connection" : null"#))
        expectEqual(bed.account.state, .notConnected(nil))
        expectEqual(bed.lines.values.last, SlackAccount.disconnectedLine)
        await expectEqual(bed.account.token(), .failure(.notConnected))
    }

    // A Disconnect before any token was needed reads the pair to revoke it.
    @Test func disconnectRevokesAPairItHadntRead() async throws {
        let bed = try await Bed(storedPair: 0)
        defer { bed.remove() }
        await bed.account.disconnect()
        expectEqual(bed.revoked, [SlackFixtures.refresh[0], SlackFixtures.access[0]])
        #expect(bed.store.stored == nil)
        #expect(bed.savedConnection == nil)
    }

    // A Disconnect that can't read the pair from the keychain keeps the workspace, as forgetting
    // it would leave a live refresh token nothing could reach, and says so until a second press
    // gets the pair and revokes it.
    @Test func aDisconnectTheKeychainStopsKeepsTheWorkspace() async throws {
        let bed = try await Bed(storedPair: 0)
        defer { bed.remove() }
        bed.store.failNextRead()
        await bed.account.disconnect()
        #expect(bed.revoked.isEmpty)
        expectEqual(bed.account.state, .connected(bed.connection))
        #expect(bed.account.disconnectFailed)
        expectEqual(bed.savedConnection, bed.connection)
        expectEqual(bed.storedPair, [SlackFixtures.access[0], SlackFixtures.refresh[0]])
        expectEqual(bed.store.deletes, 0)
        expectEqual(bed.lines.values, [SlackAccount.keychainClosedLine])

        await bed.account.disconnect()
        expectEqual(bed.revoked, [SlackFixtures.refresh[0], SlackFixtures.access[0]])
        #expect(!bed.account.disconnectFailed)
        expectEqual(bed.account.state, .notConnected(nil))
        #expect(bed.store.stored == nil)
        #expect(bed.savedConnection == nil)
    }

    // Slack offline or refusing doesn't stop the Mac's copies going.
    @Test func aFailedRevokeStillForgets() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        #expect(await bed.connect())
        bed.web.answer(.authRevoke, .offline, .body(SlackFixtures.error("invalid_auth")))
        await bed.account.disconnect()
        expectEqual(bed.revoked, [SlackFixtures.refresh[0], SlackFixtures.access[0]])
        #expect(bed.store.stored == nil)
        #expect(bed.savedConnection == nil)
        expectEqual(bed.account.state, .notConnected(nil))
        expectEqual(
            bed.lines.values.suffix(3),
            [
                "Bifrost couldn't reach Slack.", "Slack's answer was invalid_auth.",
                SlackAccount.disconnectedLine,
            ])
    }

    // A refresh that lands after a Disconnect brings nothing back, and its pair is revoked too.
    @Test func aRefreshThatLandsAfterDisconnectIsRevoked() async throws {
        let bed = try await Bed(storedPair: 0, expiresIn: 200)
        defer { bed.remove() }
        let gate = TestGate()
        defer { gate.openAll() }
        bed.web.hold(.oauthAccess, at: gate)
        bed.web.answer(.oauthAccess, .body(SlackFixtures.refreshed(1)))
        let call = Task { await bed.account.token() }
        #expect(await gate.waitUntilHolding(1))
        await bed.account.disconnect()
        gate.openAll()
        await expectEqual(ended(call), .failure(.notConnected))
        expectEqual(
            bed.revoked,
            [
                SlackFixtures.refresh[0], SlackFixtures.access[0], SlackFixtures.refresh[1],
                SlackFixtures.access[1],
            ])
        #expect(bed.store.stored == nil)
        #expect(bed.account.secrets().isEmpty)
        expectEqual(bed.account.state, .notConnected(nil))
    }

    @Test func secretsHoldBothTokensWhileConnected() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        #expect(bed.account.secrets().isEmpty)
        #expect(await bed.connect())
        expectEqual(
            Set(bed.account.secrets()), [SlackFixtures.access[0], SlackFixtures.refresh[0]])
        bed.now.advance(pairExpiry)
        bed.web.answer(.oauthAccess, .body(SlackFixtures.refreshed(1)))
        _ = await bed.account.token()
        expectEqual(
            Set(bed.account.secrets()), [SlackFixtures.access[1], SlackFixtures.refresh[1]])
        await bed.account.disconnect()
        #expect(bed.account.secrets().isEmpty)
    }

    // Every line of a connect, two refreshes (one the keychain won't keep, which signs out), a
    // second connect, a refused refresh, a third connect and a Disconnect with a revoke Slack
    // refuses, checked for every token, code, verifier and state any of them used.
    @Test func noLogLineHoldsAToken() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        var states: [String] = []
        #expect(await bed.connect(code: "test-code-1"))
        states.append(bed.state)
        bed.now.advance(pairExpiry)
        bed.web.answer(.oauthAccess, .body(SlackFixtures.refreshed(1)))
        _ = await bed.account.token()
        bed.now.advance(pairExpiry)
        bed.web.answer(.oauthAccess, .body(SlackFixtures.refreshed(2)))
        bed.store.failNextWrite(with: .refused(-34018))
        await expectEqual(bed.account.token(), .failure(.needsConnect))
        bed.web.answer(.oauthAccess, .body(SlackFixtures.grant(3)))
        #expect(await bed.connect(code: "test-code-2"))
        states.append(bed.state)
        bed.now.advance(pairExpiry)
        bed.web.answer(.oauthAccess, .body(SlackFixtures.error("invalid_refresh_token")))
        await expectEqual(bed.account.token(), .failure(.needsConnect))
        #expect(await bed.connect(code: "test-code-3"))
        states.append(bed.state)
        bed.web.answer(.authRevoke, .body(SlackFixtures.error("invalid_auth")))
        await bed.account.disconnect()
        expectEqual(bed.account.state, .notConnected(nil))
        let verifiers = bed.web.calls.compactMap { $0.args["code_verifier"] }
        expectEqual(verifiers.count, 3)
        let secrets =
            SlackFixtures.access + SlackFixtures.refresh + verifiers + states
            + ["test-code-1", "test-code-2", "test-code-3"]
        let lines = bed.lines.values
        expectEqual(lines.count, 7)
        for line in lines {
            for secret in secrets {
                #expect(!line.contains(secret), "\(line)")
            }
        }
    }

    // MARK: Fixes from the review

    // A slack.json that won't save would leave a keychain item that no launch ever reads and that
    // Disconnect can't reach, so the connect is undone: both tokens revoked, refresh first, and
    // the item deleted.
    @Test func aSlackJSONThatWontSaveKeepsNothing() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        // A folder where slack.json goes, so the file can't be written.
        try FileManager.default.createDirectory(
            at: SlackConnectionFile.url(in: bed.folder.url), withIntermediateDirectories: false)
        #expect(await bed.connect())
        expectEqual(bed.account.state, .notConnected(.keychain))
        expectEqual(bed.revoked, [SlackFixtures.refresh[0], SlackFixtures.access[0]])
        expectEqual(bed.store.writes, 1)
        #expect(bed.store.stored == nil)
        #expect(bed.account.secrets().isEmpty)
        expectEqual(bed.connects, 0)
        #expect(bed.lines.values.allSatisfy { !$0.hasPrefix("Slack: connected") })
    }

    // Slack can say ok to an answer Bifrost can't take, such as an org-wide install with no team
    // or an answer with only a bot token, and whatever tokens it holds are revoked all the same.
    @Test(arguments: [false, true])
    func anAnswerBifrostCantTakeIsRevoked(botOnly: Bool) async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        let team = #""team":{"id":"\#(SlackFixtures.teamID)","name":"\#(SlackFixtures.teamName)"}"#
        let bot = #""access_token":"\#(SlackFixtures.botToken)","token_type":"bot""#
        let answer =
            botOnly
            ? #"{"ok":true,\#(bot),\#(team)}"#
            : String(decoding: SlackFixtures.grant(), as: UTF8.self)
                .replacingOccurrences(of: team, with: #""team":null"#)
        bed.web.answer(.oauthAccess, .body(Data(answer.utf8)))
        #expect(await bed.connect())
        expectEqual(bed.account.state, .notConnected(.slack("bad_answer")))
        let expected =
            botOnly ? [SlackFixtures.botToken] : [SlackFixtures.refresh[0], SlackFixtures.access[0]]
        expectEqual(bed.revoked, expected)
        #expect(bed.web.calls(.authTest).isEmpty)
        expectEqual(bed.store.writes, 0)
        #expect(bed.savedConnection == nil)
    }

    // A refresh answer that's ok but asks for more than Bifrost takes has its new pair revoked,
    // and the pair Bifrost holds stays until a refresh works or Slack turns it down.
    @Test func aRefreshBifrostCantTakeIsRevoked() async throws {
        let bed = try await Bed(storedPair: 0, expiresIn: 200)
        defer { bed.remove() }
        let wider = SlackFixtures.refreshed(1, scope: "identify,\(SlackFixtures.scopes),im:history")
        bed.web.answer(.oauthAccess, .body(wider))
        try await expectEqual(bed.account.token().get(), SlackFixtures.access[0])
        expectEqual(bed.revoked, [SlackFixtures.refresh[1], SlackFixtures.access[1]])
        expectEqual(bed.storedPair, [SlackFixtures.access[0], SlackFixtures.refresh[0]])
        expectEqual(bed.lines.values, ["Slack's answer was bad_answer."])
    }

    // A grant belongs to the app that made it, so a refresh names the connection's client ID,
    // whatever app Bifrost would use for a new sign-in.
    @Test func aRefreshNamesTheConnectionsApp() async throws {
        let bed = try await Bed(storedPair: 0, expiresIn: 200, clientID: "1234.5678")
        defer { bed.remove() }
        expectEqual(bed.account.app, .bifrost)
        bed.web.answer(.oauthAccess, .body(SlackFixtures.refreshed(1)))
        try await expectEqual(bed.account.token().get(), SlackFixtures.access[1])
        expectEqual(bed.web.calls(.oauthAccess).map { $0.args["client_id"] }, ["1234.5678"])
    }

    // A first token() that's already reading the keychain when Disconnect reads it too can
    // refresh and save a new pair before Disconnect's read comes back with the old one. Both
    // pairs are revoked, the newer first.
    @Test func aRefreshDuringDisconnectsReadIsRevokedToo() async throws {
        let bed = try await Bed(storedPair: 0, expiresIn: 200)
        defer { bed.remove() }
        let gate = TestGate()
        defer { gate.openAll() }
        bed.store.holdReads(at: gate)
        bed.web.answer(.oauthAccess, .body(SlackFixtures.refreshed(1)))
        let call = Task { await bed.account.token() }
        #expect(await gate.waitUntilHolding(1))
        let off = Task { await bed.account.disconnect() }
        #expect(await gate.waitUntilHolding(2))
        gate.open()
        try await expectEqual(ended(call).get(), SlackFixtures.access[1])
        gate.open()
        await ended(off)
        expectEqual(
            bed.revoked,
            [
                SlackFixtures.refresh[1], SlackFixtures.access[1], SlackFixtures.refresh[0],
                SlackFixtures.access[0],
            ])
        #expect(bed.store.stored == nil)
        expectEqual(bed.account.state, .notConnected(nil))
    }

    // A callback that comes after the 10 minutes but before the timer's task has run is still
    // turned away, by the account's own check of the wait.
    @Test func aCallbackPastTheWaitIsIgnoredBeforeTheTimerRuns() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        await bed.account.connect()
        let late = bed.callback()
        #expect(await bed.clock.waitForSleepers(exactly: 1))
        bed.clock.advance(by: .seconds(601))
        #expect(!bed.account.handle(late))
        expectEqual(bed.lines.values, [SlackAccount.ignoredLine])
        await waitUntil { bed.account.state == .notConnected(.timedOut) }
        #expect(bed.web.calls.isEmpty)
    }

    // slack.json remembers the sign-out, so Settings still says so after a restart, until the user
    // connects again or disconnects.
    @Test(arguments: [false, true])
    func aSignOutIsRememberedAfterARestart(connects: Bool) async throws {
        let bed = try await Bed(storedPair: 0, expiresIn: 200)
        defer { bed.remove() }
        bed.web.answer(.oauthAccess, .body(SlackFixtures.error("invalid_refresh_token")))
        await expectEqual(bed.account.token(), .failure(.needsConnect))
        let later = await relaunched(bed)
        expectEqual(later.state, .needsConnect(bed.connection))
        await expectEqual(later.token(), .failure(.needsConnect))
        if connects {
            #expect(await bed.connect())
        } else {
            await later.disconnect()
        }
        await expectEqual(
            relaunched(bed).state, connects ? .connected(bed.connection) : .notConnected(nil))
    }

    // slack.json says a Disconnect is under way before the first revoke, so a quit meanwhile leaves
    // the next start not connected, and it revokes and forgets what the last one didn't get to.
    @Test func aDisconnectAQuitCutShortIsFinishedAtTheNextStart() async throws {
        let bed = try await Bed(storedPair: 0)
        defer { bed.remove() }
        let gate = TestGate()
        defer { gate.openAll() }
        bed.web.hold(.authRevoke, at: gate)
        let off = Task { await bed.account.disconnect() }
        #expect(await gate.waitUntilHolding(1))
        let web = FakeSlackWeb()
        let later = await relaunched(bed, web: web)
        expectEqual(later.state, .notConnected(nil))
        await expectEqual(later.token(), .failure(.notConnected))
        await later.disconnect()
        expectEqual(
            web.calls(.authRevoke).map(\.token),
            [SlackFixtures.refresh[0], SlackFixtures.access[0]])
        #expect(bed.store.stored == nil)
        #expect(!bed.fileText.contains("disconnecting"))
        #expect(bed.savedConnection == nil)
        gate.openAll()
        await ended(off)
    }

    // When the keychain won't open to finish it, a new sign-in would leave the old pair live with
    // nothing to revoke it, so Connect tries again first and says what stopped it.
    @Test func aConnectWaitsForTheDisconnectAQuitCutShort() async throws {
        let bed = try await Bed(storedPair: 0)
        defer { bed.remove() }
        var file = SlackConnectionFile(connection: bed.connection)
        file.disconnecting = true
        try JSONFile.write(JSONFile.encode(file), to: SlackConnectionFile.url(in: bed.folder.url))
        bed.store.failNextRead()
        let later = await relaunched(bed)
        await waitUntil { !later.disconnecting }
        #expect(bed.store.stored != nil)
        bed.store.failNextRead()
        await later.connect()
        expectEqual(later.state, .notConnected(.keychain))
        await later.connect()
        expectEqual(later.state, .waiting)
        expectEqual(bed.revoked, [SlackFixtures.refresh[0], SlackFixtures.access[0]])
        #expect(bed.store.stored == nil)
    }

    // A Disconnect can wait on Slack, and Settings has its buttons off meanwhile. A change of app
    // that comes in the middle waits for it and then goes through.
    @Test func aChangeOfAppWaitsForTheDisconnectUnderWay() async throws {
        let bed = try await Bed(storedPair: 0)
        defer { bed.remove() }
        let own = try #require(SlackApp.own(ownID))
        let gate = TestGate()
        defer { gate.openAll() }
        bed.web.hold(.authRevoke, at: gate)
        #expect(!bed.account.disconnecting)
        let off = Task { await bed.account.disconnect() }
        #expect(await gate.waitUntilHolding(1))
        #expect(bed.account.disconnecting)
        let change = Task { await bed.account.useApp(own) }
        gate.openAll()
        await ended(off)
        await ended(change)
        #expect(!bed.account.disconnecting)
        expectEqual(bed.account.app, own)
        #expect(bed.fileText.contains(ownID))
        expectEqual(bed.revoked.count, 2)
    }

    // The user's own app with token rotation off gives a token that never runs out and nothing to
    // renew, so the sign-in says that rather than that Bifrost can't read the answer.
    @Test func anAppWithoutTokenRotationSaysSo() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        let answer = String(decoding: SlackFixtures.grant(), as: UTF8.self)
            .replacing(#""refresh_token":"\#(SlackFixtures.refresh[0])","expires_in":43199"#,
                with: #""enterprise_user":null"#)
        bed.web.answer(.oauthAccess, .body(Data(answer.utf8)))
        #expect(await bed.connect())
        expectEqual(bed.account.state, .notConnected(.noRotation))
        expectEqual(bed.revoked, [SlackFixtures.access[0]])
        #expect(bed.savedConnection == nil)
    }

    // Disconnect after Slack signed Bifrost out has nothing to revoke, and takes the group back
    // to not connected.
    @Test func disconnectAfterASignOutClearsIt() async throws {
        let bed = try await Bed(storedPair: 0, expiresIn: 200)
        defer { bed.remove() }
        bed.web.answer(.oauthAccess, .body(SlackFixtures.error("invalid_refresh_token")))
        await expectEqual(bed.account.token(), .failure(.needsConnect))
        await bed.account.disconnect()
        expectEqual(bed.account.state, .notConnected(nil))
        #expect(bed.revoked.isEmpty)
        #expect(bed.store.stored == nil)
        expectEqual(bed.lines.values.last, SlackAccount.disconnectedLine)
    }

    // Disconnect while the code is being swapped ends the sign-in, and the tokens the exchange
    // then gets are revoked, so nothing is kept.
    @Test func disconnectDuringTheExchangeKeepsNothing() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        let gate = TestGate()
        defer { gate.openAll() }
        bed.web.hold(.authTest, at: gate)
        await bed.account.connect()
        #expect(bed.account.handle(bed.callback()))
        #expect(await gate.waitUntilHolding(1))
        await bed.account.disconnect()
        expectEqual(bed.account.state, .notConnected(nil))
        gate.openAll()
        await waitUntil { bed.revoked.count == 2 }
        expectEqual(bed.revoked, [SlackFixtures.refresh[0], SlackFixtures.access[0]])
        expectEqual(bed.store.writes, 0)
        #expect(bed.savedConnection == nil)
        expectEqual(bed.account.state, .notConnected(nil))
    }

    // A Cancel while the keychain writes lets the write and slack.json finish, then undoes both,
    // with the tokens revoked.
    @Test func cancelAfterTheKeychainWriteUndoesIt() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        let gate = TestGate()
        defer { gate.openAll() }
        bed.store.holdWrites(at: gate)
        await bed.account.connect()
        #expect(bed.account.handle(bed.callback()))
        #expect(await gate.waitUntilHolding(1))
        bed.account.cancel()
        gate.openAll()
        await waitUntil { bed.revoked.count == 2 }
        expectEqual(bed.revoked, [SlackFixtures.refresh[0], SlackFixtures.access[0]])
        // slack.json was written with the workspace before the Cancel was seen, and goes last.
        await waitUntil { bed.store.deletes == 1 && bed.savedConnection == nil }
        expectEqual(bed.store.writes, 1)
        #expect(bed.store.stored == nil)
        #expect(bed.savedConnection == nil)
        expectEqual(bed.account.state, .notConnected(nil))
        expectEqual(bed.connects, 0)
    }

    // A refused refresh that lands after a Disconnect and a new connect belongs to the old
    // sign-in, so it doesn't sign the new one out.
    @Test func aLateRefusedRefreshLeavesTheNewConnection() async throws {
        let bed = try await Bed(storedPair: 0, expiresIn: 200)
        defer { bed.remove() }
        let gate = TestGate()
        defer { gate.openAll() }
        bed.web.hold(.oauthAccess, at: gate)
        bed.web.answer(.oauthAccess, .body(SlackFixtures.error("invalid_refresh_token")))
        let call = Task { await bed.account.token() }
        #expect(await gate.waitUntilHolding(1))
        await bed.account.disconnect()
        await bed.account.connect()
        #expect(bed.account.handle(bed.callback()))
        #expect(await gate.waitUntilHolding(2))
        gate.open()
        await expectEqual(ended(call), .failure(.notConnected))
        gate.open()
        await waitUntil { bed.account.state != .waiting }
        expectEqual(bed.account.state, .connected(bed.connection))
        expectEqual(bed.storedPair, [SlackFixtures.access[0], SlackFixtures.refresh[0]])
        #expect(!bed.lines.values.contains(SlackAccount.expiredLine))
    }

    // MARK: The user's own app

    // The user's own app signs in with its client ID: the authorize URL and the exchange carry
    // it, the connection keeps it, so its refresh names it too, and slack.json keeps it as the
    // app in use.
    @Test func ownAppConnectsWithItsClientID() async throws {
        let bed = try await Bed(clientID: ownID)
        defer { bed.remove() }
        let own = try #require(SlackApp.own(ownID))
        await bed.account.useApp(own)
        expectEqual(bed.account.app, own)
        #expect(bed.web.calls.isEmpty)
        #expect(await bed.connect())
        expectEqual(clientID(in: bed.browser.opened.last), ownID)
        expectEqual(bed.web.calls(.oauthAccess).map { $0.args["client_id"] }, [ownID])
        expectEqual(bed.account.state, .connected(bed.connection))
        expectEqual(bed.savedConnection?.clientID, ownID)
        #expect(bed.fileText.contains(#""ownClientID" : "\#(ownID)""#))
        bed.now.advance(43_000)
        bed.web.answer(.oauthAccess, .body(SlackFixtures.refreshed(1)))
        try await expectEqual(bed.account.token().get(), SlackFixtures.access[1])
        expectEqual(bed.web.calls(.oauthAccess).map { $0.args["client_id"] }, [ownID, ownID])
    }

    // Changing the app disconnects first: both tokens are revoked and deleted and the workspace
    // forgotten before the new app is kept. The same app again changes nothing, and a sign-in
    // that's waiting for the browser belongs to the app it started with, so it ends.
    @Test func changingTheAppDisconnectsFirst() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        #expect(await bed.connect())
        let own = try #require(SlackApp.own(ownID))
        await bed.account.useApp(own)
        expectEqual(bed.revoked, [SlackFixtures.refresh[0], SlackFixtures.access[0]])
        #expect(bed.store.stored == nil)
        #expect(bed.savedConnection == nil)
        expectEqual(bed.account.state, .notConnected(nil))
        expectEqual(bed.account.app, own)
        expectEqual(bed.lines.values.last, SlackAccount.disconnectedLine)
        #expect(bed.fileText.contains(#""ownClientID" : "\#(ownID)""#))
        await bed.account.useApp(own)
        expectEqual(bed.revoked.count, 2)

        await bed.account.connect()
        expectEqual(bed.account.state, .waiting)
        let late = bed.callback()
        await bed.account.useApp(.bifrost)
        expectEqual(bed.account.state, .notConnected(nil))
        expectEqual(bed.account.app, .bifrost)
        #expect(await bed.clock.waitUntilNoSleepers())
        #expect(!bed.account.handle(late))
        expectEqual(bed.web.calls(.oauthAccess).count, 1)
        #expect(bed.fileText.contains(#""ownClientID" : null"#))
    }

    // A change the keychain stops, as it won't hand over the sign-in to revoke, keeps the
    // connection, so the app stays the one it was made with until a second try goes through.
    @Test func aChangeTheKeychainStopsKeepsTheApp() async throws {
        let bed = try await Bed(storedPair: 0)
        defer { bed.remove() }
        let own = try #require(SlackApp.own(ownID))
        bed.store.failNextRead()
        await bed.account.useApp(own)
        expectEqual(bed.account.app, .bifrost)
        #expect(bed.account.disconnectFailed)
        expectEqual(bed.account.state, .connected(bed.connection))
        #expect(!bed.fileText.contains(ownID))
        await bed.account.useApp(own)
        expectEqual(bed.account.app, own)
        expectEqual(bed.account.state, .notConnected(nil))
        expectEqual(bed.revoked, [SlackFixtures.refresh[0], SlackFixtures.access[0]])
    }

    // The own app's client ID stays in slack.json whether or not Slack is connected, so the next
    // launch signs in with it, and a client ID the field wouldn't take, or Bifrost's own, reads
    // as Bifrost's app. Choosing an app with nothing connected disconnects nothing.
    @Test func theOwnClientIDIsKeptWhileDisconnected() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        let own = try #require(SlackApp.own(ownID))
        await bed.account.useApp(own)
        #expect(bed.web.calls.isEmpty)
        #expect(bed.lines.values.isEmpty)
        #expect(bed.fileText.contains(#""connection" : null"#))
        #expect(bed.fileText.contains(#""ownClientID" : "\#(ownID)""#))
        #expect(await bed.connect())
        await bed.account.disconnect()
        #expect(bed.fileText.contains(#""connection" : null"#))
        #expect(bed.fileText.contains(#""ownClientID" : "\#(ownID)""#))
        await expectEqual(relaunched(bed).app, own)
        for text in ["abc", "1.2.3", " \(ownID)", SlackApp.bifrost.clientID] {
            let file = #"{"connection":null,"ownClientID":"\#(text)","version":1}"#
            try Data(file.utf8).write(to: SlackConnectionFile.url(in: bed.folder.url))
            await expectEqual(relaunched(bed).app, .bifrost, "\(text)")
        }
    }

    // Use Bifrost's app brings Bifrost's app back: Slack disconnects from the user's app, and the
    // next sign-in goes through Bifrost's client ID at Bifrost's limits, with slack.json naming
    // no app of the user's.
    @Test func bifrostsAppIsBackAfterUseBifrostsApp() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        await bed.account.useApp(try #require(SlackApp.own(ownID)))
        #expect(await bed.connect())
        await expectEqual(bed.account.budget(), .ownApp)
        await bed.account.useApp(.bifrost)
        expectEqual(bed.revoked, [SlackFixtures.refresh[0], SlackFixtures.access[0]])
        expectEqual(bed.account.app, .bifrost)
        #expect(bed.fileText.contains(#""ownClientID" : null"#))
        await expectEqual(bed.account.budget(), .unlisted)
        #expect(await bed.connect())
        expectEqual(clientID(in: bed.browser.opened.last), SlackApp.bifrost.clientID)
        expectEqual(
            bed.web.calls(.oauthAccess).map { $0.args["client_id"] },
            [ownID, SlackApp.bifrost.clientID])
        expectEqual(bed.account.state, .connected(bed.connection))
        #expect(bed.savedConnection?.clientID == nil)
        await expectEqual(bed.account.budget(), .unlisted)
    }

    // The same app again does nothing, so Use this app, or Enter in the field, with the ID
    // already in use leaves a working connection alone, with nothing revoked.
    @Test func theSameAppAgainKeepsTheConnection() async throws {
        let bed = try await Bed(clientID: ownID)
        defer { bed.remove() }
        let own = try #require(SlackApp.own(ownID))
        await bed.account.useApp(own)
        #expect(await bed.connect())
        await bed.account.useApp(own)
        expectEqual(bed.account.state, .connected(bed.connection))
        #expect(bed.revoked.isEmpty)
        #expect(bed.store.stored != nil)
        expectEqual(bed.savedConnection?.clientID, ownID)
    }

    // A slack.json edited so its connection names Bifrost's own client ID reads as a connection
    // through Bifrost's app, so it keeps the shared app's limits rather than taking the own
    // app's, and the next write drops the ID. A connection through the user's own app keeps its
    // ID and its limits.
    @Test func aConnectionNamingBifrostsAppKeepsBifrostsLimits() async throws {
        let bed = try await Bed(storedPair: 0, clientID: SlackApp.bifrost.clientID)
        defer { bed.remove() }
        expectEqual(bed.account.state, .connected(Bed.connection(at: bed.now.date)))
        await expectEqual(bed.account.budget(), .unlisted)
        let own = try await Bed(storedPair: 0, clientID: ownID)
        defer { own.remove() }
        expectEqual(own.account.state, .connected(own.connection))
        await expectEqual(own.account.budget(), .ownApp)
    }

    // slack.json's own app is never Bifrost's, so a file that names Bifrost's client ID there
    // reads as no own app at all, and an ID the field would take is kept.
    @Test func slackJSONDropsBifrostsOwnClientID() throws {
        func ownClientID(_ id: String) throws -> String? {
            let text = #"{"connection":null,"ownClientID":"\#(id)","version":1}"#
            return try JSONDecoder().decode(SlackConnectionFile.self, from: Data(text.utf8))
                .ownClientID
        }
        #expect(try ownClientID(SlackApp.bifrost.clientID) == nil)
        try expectEqual(ownClientID(ownID), ownID)
    }

    // A new account on the bed's folder and keychain, as at the next launch.
    private func relaunched(_ bed: Bed, web: FakeSlackWeb? = nil) async -> SlackAccount {
        let now = bed.now
        let account = SlackAccount(
            variant: .development, support: bed.folder.url, store: bed.store,
            web: web ?? bed.web, openInBrowser: { _ in true }, clock: bed.clock,
            now: { now.date }, log: { _ in })
        await account.waitForOpen()
        return account
    }
}
