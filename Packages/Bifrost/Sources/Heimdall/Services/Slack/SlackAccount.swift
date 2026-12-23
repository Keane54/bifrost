import BifrostFoundation
import BifrostSessions
import Foundation
import Observation
import Synchronization

// What a build with the module host gives Heimdall's core for Slack: the account, and the reader
// that reads channels for the modules with the account's tokens.
package struct SlackParts: Sendable {
    package let account: SlackAccount
    package let reader: SlackReader?

    package init(account: SlackAccount, reader: SlackReader? = nil) {
        self.account = account
        self.reader = reader
    }
}

// Where whatever reads Slack gets its access token, says when Slack turned one down, and finds
// how fast it may ask.
package protocol SlackTokenSource: Sendable {
    // The access token, refreshed first when it's close to running out.
    func token() async -> Result<String, SlackProblem>
    // Slack answered a call made with this token with one of SlackCodes.refreshAfter, so the
    // account refreshes once, unless it already has a newer token.
    func tokenFailed(_ token: String) async
    // The budget of the app the connection was made with.
    func budget() async -> SlackBudget
}

// Bifrost's one Slack connection: the sign-in, the tokens and the workspace.
//
// connect() starts a PKCE sign-in, opens Slack's authorize page in the browser and waits up to
// 10 minutes for the callback, which handle(_:) takes once, from the sign-in that's waiting and
// no other. The code is swapped for tokens; a grant with more than the three user scopes, or a bot
// token, has every token revoked and nothing kept. auth.test gives the team URL, the tokens go in
// the keychain and only then does slack.json get the workspace.
//
// Nothing reads the keychain until a token is needed, so a Bifrost that's connected but has no
// Slack module running never touches it. token() reads it once and then keeps the pair in memory,
// and when the access token has 5 minutes or less it refreshes, in one task however many callers
// ask at once, and saves the new pair before handing a token out. A refresh Slack refuses for good
// forgets the sign-in and asks the user to connect again. So does a new pair the keychain won't
// take, which is revoked first, as after a quit nothing could reach it to revoke it, and so does a
// keychain item for another workspace or one that won't read, whose tokens are revoked too.
//
// Disconnect has the reader forget every message it holds (onDisconnect), revokes the refresh
// token and then the access token at Slack, so neither can be used or renewed, then deletes both
// from the keychain and forgets the workspace, whatever Slack answered. A sign-out has the reader
// forget too, before Settings hears of it. When the pair isn't in memory and the keychain won't
// hand it over, Disconnect stops and keeps the workspace, as forgetting it would leave a live
// refresh token nothing could reach, and Settings says to try again. secrets() hands the secret
// filter both tokens while they're in memory.
//
// A sign-in goes through Bifrost's shared app, or through the user's own app once they've given
// its client ID (useApp), which slack.json keeps whether or not Slack is connected. A connection
// belongs to the app that made it, which refreshes it and sets the reader's budget, so changing
// the app disconnects first.
//
// Every log line names a method and Slack's error code at most, and never a token, a code, a
// verifier or a state.
@MainActor
@Observable
package final class SlackAccount: SlackTokenSource {
    package enum State: Equatable, Sendable {
        case notConnected(SignInProblem?)
        case waiting
        case connected(SlackConnection)
        case needsConnect(SlackConnection)
    }

    package private(set) var state = State.notConnected(nil)
    package private(set) var app = SlackApp.bifrost
    // The last Disconnect couldn't read the sign-in from the keychain, so Bifrost is still
    // connected and Settings says so until the next Disconnect, sign-out or connect.
    package private(set) var disconnectFailed = false
    // Runs after each connect, so the modules that read Slack can be told (Task 8).
    @ObservationIgnored package var onConnect: @MainActor () -> Void = {}
    // Runs, and is waited for, before a Disconnect or a sign-out says Slack isn't connected, so
    // the reader has dropped every message it held by then (SlackReader.disconnected).
    @ObservationIgnored package var onDisconnect: @MainActor () async -> Void = {}

    static let disconnectedLine = "Slack: disconnected."
    static let expiredLine = "Slack: the sign-in has expired, so Slack needs connecting again."
    static let unsavedLine =
        "Slack: the keychain wouldn't save the new sign-in, so Slack needs connecting again."
    static let keychainClosedLine = "Slack: couldn't disconnect, the keychain didn't open."
    static let ignoredLine = "Slack: a sign-in link Bifrost didn't start was ignored."

    static func connectedLine(_ workspace: String) -> String {
        "Slack: connected to \(withoutHiddenCharacters(workspace))."
    }

    // An access token with this long left, or less, is refreshed before it's handed out.
    static let refreshMargin: TimeInterval = 300

    @ObservationIgnored private let variant: AppVariant
    @ObservationIgnored private let support: URL
    @ObservationIgnored private let store: any SecretStore
    @ObservationIgnored private let web: any SlackWeb
    @ObservationIgnored private let openInBrowser: @MainActor (URL) async -> Bool
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let log: @Sendable (String) -> Void
    @ObservationIgnored private let records: LogWriter
    // How far the clock has come since the account was made.
    @ObservationIgnored private let elapsed: @Sendable () -> Duration
    // The tokens in memory, for secrets(), which the filter reads from any thread.
    @ObservationIgnored private let secretList = Mutex<[String]>([])
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var file = SlackConnectionFile()
    // The sign-in waiting for its callback, and the timer that ends it.
    @ObservationIgnored private var signIn: SlackSignIn?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var exchanging: Task<Void, Never>?
    // Goes up whenever a sign-in starts or ends, so an exchange that a Cancel or the timer
    // overtook keeps nothing.
    @ObservationIgnored private var attempt = 0
    // Goes up at every connect, Disconnect and sign-out, so a read or a refresh that started
    // before one never brings its tokens back.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var tokens: SlackTokens?
    // The one read or refresh under way, which every caller who asks meanwhile joins.
    @ObservationIgnored private var pending: Task<Result<String, SlackProblem>, Never>?
    @ObservationIgnored private var disconnecting = false
    // When the last ignored-link line went out, so a web page can't flood the Event log.
    @ObservationIgnored private var lastIgnored: Duration?

    // support is the folder slack.json lives in, store the keychain item, and web the way to
    // Slack. openInBrowser opens the authorize page in the default browser and says whether it
    // did. The clock times the sign-in's wait and now dates the tokens.
    package init(
        variant: AppVariant, support: URL, store: any SecretStore, web: any SlackWeb,
        openInBrowser: @escaping @MainActor (URL) async -> Bool, clock: any Clock<Duration>,
        now: @escaping @Sendable () -> Date, log: @escaping @Sendable (String) -> Void,
        records: LogWriter = .none
    ) {
        self.variant = variant
        self.support = support
        self.store = store
        self.web = web
        self.openInBrowser = openInBrowser
        self.clock = clock
        self.now = now
        self.log = log
        self.records = records
        elapsed = Self.stopwatch(clock)
        opening = Task { [weak self, support] in
            let file = await SlackConnectionFile.read(from: support)
            self?.opened(file)
        }
    }

    // Waits until slack.json has been read.
    package func waitForOpen() async {
        await opening?.value
    }

    package nonisolated func secrets() -> [String] {
        secretList.withLock { $0 }
    }

    // MARK: Connect

    package func connect() async {
        await waitForOpen()
        switch state {
        case .notConnected, .needsConnect: break
        case .waiting, .connected: return
        }
        attempt += 1
        let current = attempt
        let sign = SlackSignIn(
            app: app, redirect: SlackRedirect.uri(for: variant), startedAt: elapsed())
        signIn = sign
        state = .waiting
        timer = Task { [weak self, clock] in
            do { try await clock.sleep(for: SlackSignIn.wait) } catch { return }
            self?.timedOut(current)
        }
        let opened = await openInBrowser(sign.authorizeURL)
        // With no browser no callback can come, so there's nothing to wait for.
        if !opened && current == attempt && signIn != nil { endSignIn(.slack("no_browser")) }
    }

    // Takes a URL at Bifrost's scheme. Only the callback of the sign-in that's waiting counts,
    // once, and true means it was that, so the window comes forward. Anything else at the scheme
    // is ignored with a line in the Event log, at most one a minute.
    package func handle(_ url: URL) -> Bool {
        let scheme = URLComponents(string: SlackRedirect.uri(for: variant))?.scheme
        guard url.scheme?.lowercased() == scheme else { return false }
        guard let sign = signIn, sign.isWaiting(at: elapsed()),
            let callback = sign.callback(url)
        else {
            noteIgnored()
            return false
        }
        signIn = nil
        timer?.cancel()
        timer = nil
        switch callback {
        case .refused(let problem):
            endSignIn(problem)
        case .code(let code):
            let current = attempt
            exchanging = Task { await self.exchange(code, sign, attempt: current) }
        }
        return true
    }

    // Ends a sign-in that's waiting, for its callback or for the exchange after it.
    package func cancel() {
        guard state == .waiting else { return }
        endSignIn(nil)
    }

    private func timedOut(_ which: Int) {
        guard which == attempt, signIn != nil else { return }
        endSignIn(.timedOut)
    }

    private func endSignIn(_ problem: SignInProblem?) {
        attempt += 1
        signIn = nil
        timer?.cancel()
        timer = nil
        state = .notConnected(problem)
    }

    // Swaps the code for tokens, checks them, finds the team URL and keeps them. Whatever goes
    // wrong after Slack has given tokens, they're revoked, so none is left live that Bifrost
    // doesn't hold.
    private func exchange(_ code: String, _ sign: SlackSignIn, attempt current: Int) async {
        let form = [
            ("client_id", sign.app.clientID), ("code", code),
            ("code_verifier", sign.pkce.verifier), ("redirect_uri", sign.redirect),
        ]
        let reply = await web.call(.oauthAccess, form, token: nil)
        let grant: SlackGrant
        switch Self.body(reply).flatMap({ SlackGrant.parse($0, now: now()) }) {
        case .success(let parsed):
            grant = parsed
        case .failure(let problem):
            noteSignIn(problem)
            // Slack can say ok to an answer Bifrost can't take, such as an org-wide install with
            // no team, or one with only a bot token, and its tokens are revoked all the same.
            if case .body(let data) = reply { await revoke(SlackAnswers.tokens(in: data)) }
            if current == attempt { endSignIn(Self.signInProblem(problem)) }
            return
        }
        if let problem = grant.problem {
            await revoke(grant.allTokens)
            if current == attempt { endSignIn(problem) }
            return
        }
        guard current == attempt else { return await revoke(grant.allTokens) }
        let teamURL: String
        switch await findTeamURL(grant.tokens.access) {
        case .success(let url):
            teamURL = url
        case .failure(let problem):
            noteSignIn(problem)
            await revoke(grant.allTokens)
            if current == attempt { endSignIn(Self.signInProblem(problem)) }
            return
        }
        guard current == attempt else { return await revoke(grant.allTokens) }
        guard case .success = await store.write(Self.item(grant.tokens, teamID: grant.teamID))
        else {
            await revoke(grant.allTokens)
            if current == attempt { endSignIn(.keychain) }
            return
        }
        file.connection = SlackConnection(
            teamID: grant.teamID, teamName: grant.teamName, teamURL: teamURL,
            userID: grant.userID, clientID: sign.app.isOwn ? sign.app.clientID : nil,
            connectedAt: now())
        let saved = await SlackConnectionFile.write(file, to: support)
        // A Cancel while the keychain and the file were written undoes the lot, and so does a
        // slack.json that wouldn't save, as the next launch would then never read the keychain
        // item, and Disconnect could never clear it.
        guard saved, current == attempt, let connection = file.connection else {
            await forget(revoking: grant.allTokens)
            if !saved && current == attempt { endSignIn(.keychain) }
            return
        }
        attempt += 1
        generation += 1
        tokens = grant.tokens
        publishSecrets()
        disconnectFailed = false
        state = .connected(connection)
        records.worked(.slackSignIn)
        log(Self.connectedLine(connection.teamName))
        onConnect()
    }

    private func findTeamURL(_ access: String) async -> Result<String, SlackProblem> {
        let reply = await web.call(.authTest, [], token: access)
        return Self.body(reply).flatMap { data in
            guard let answer = SlackAnswers.decode(AuthTestAnswer.self, data) else {
                return .failure(.badAnswer)
            }
            guard answer.ok else { return .failure(.slack(SlackCode.clean(answer.error ?? ""))) }
            return .success(answer.url ?? "")
        }
    }

    // MARK: Tokens

    // These two are the account's side of SlackTokenSource, which the reader calls from its own
    // actor. Said to be on the main actor here, as a witness of a protocol that isn't would
    // otherwise be taken as nonisolated.
    @MainActor package func token() async -> Result<String, SlackProblem> {
        await waitForOpen()
        if let pending { return await pending.value }
        switch state {
        case .connected where !disconnecting: break
        case .needsConnect: return .failure(.needsConnect)
        default: return .failure(.notConnected)
        }
        if let tokens, !Self.isDue(tokens, now: now()) { return .success(tokens.access) }
        return await shared(force: false)
    }

    @MainActor package func tokenFailed(_ token: String) async {
        await waitForOpen()
        guard case .connected = state, !disconnecting, tokens?.access == token else { return }
        _ = await shared(force: true)
    }

    // The user's own app keeps Slack's usual limits, and Bifrost's, which is unlisted until it's
    // on the Marketplace, has the strict ones.
    @MainActor package func budget() async -> SlackBudget {
        guard case .connected(let connection) = state, connection.clientID != nil else {
            return .unlisted
        }
        return .ownApp
    }

    // Runs one read or refresh, or joins the one under way.
    private func shared(force: Bool) async -> Result<String, SlackProblem> {
        if let pending { return await pending.value }
        let task = Task { await self.loadAndRefresh(force: force) }
        pending = task
        let result = await task.value
        if pending == task { pending = nil }
        return result
    }

    private func loadAndRefresh(force: Bool) async -> Result<String, SlackProblem> {
        guard case .connected(let connection) = state else { return .failure(.notConnected) }
        let started = generation
        if tokens == nil {
            let read = await store.read()
            guard started == generation else { return .failure(.notConnected) }
            switch read {
            case .failure(let problem):
                return .failure(.keychain(problem))
            case .success(let data):
                guard let data, let item = Self.item(from: data), item.teamID == connection.teamID
                else {
                    // The keychain has nothing this connection can use, so it needs connecting
                    // again. An item for another workspace, or one that won't read as a whole,
                    // has whatever tokens it holds revoked first, as nothing will hold them once
                    // the item has gone.
                    await revoke(data.map(Self.heldTokens) ?? [])
                    guard started == generation else { return .failure(.notConnected) }
                    await signOut(connection)
                    return .failure(.needsConnect)
                }
                tokens = item.tokens
                publishSecrets()
            }
        }
        guard let current = tokens else { return .failure(.notConnected) }
        guard force || Self.isDue(current, now: now()) else { return .success(current.access) }
        return await refresh(current, connection: connection, force: force, started: started)
    }

    // Swaps the refresh token for a new pair and saves it before handing a token out. A refresh
    // that fails for now leaves the old pair, whose access token, if this wasn't forced, may still
    // have a few minutes in it. The grant belongs to the app that made it, so the refresh names
    // the connection's client ID, not the app Bifrost would use for a new sign-in. An answer Slack
    // says is fine but that Bifrost can't take has whatever tokens it holds revoked first, as
    // nothing would ever hold them.
    private func refresh(
        _ current: SlackTokens, connection: SlackConnection, force: Bool, started: Int
    ) async -> Result<String, SlackProblem> {
        let form = [
            ("grant_type", "refresh_token"), ("refresh_token", current.refresh),
            ("client_id", connection.clientID ?? SlackApp.bifrost.clientID),
        ]
        let reply = await web.call(.oauthAccess, form, token: nil)
        let result = Self.body(reply).flatMap { SlackTokens.refreshed($0, now: now()) }
        if case .failure(.badAnswer) = result, case .body(let data) = reply {
            await revoke(SlackAnswers.tokens(in: data))
        }
        switch result {
        case .success(let new):
            guard started == generation else { return await dropLate(new) }
            if case .failure = await store.write(Self.item(new, teamID: connection.teamID)) {
                // A pair only in memory would be out of reach after a quit, live at Slack with
                // nothing to revoke it, so it's revoked now and the user connects again. The old
                // pair goes too, as a spent refresh token can work once more and the sign-out
                // deletes the item that holds it.
                records.record(
                    LogRecord(
                        .slackSignIn, fault: .outside, Self.unsavedLine,
                        next: "Connect Slack again in Settings.", setting: "Slack"))
                _ = await dropLate(new)
                await revoke([current.refresh, current.access])
                guard started == generation else { return .failure(.notConnected) }
                await signOut(connection)
                return .failure(.needsConnect)
            }
            guard started == generation else {
                // A Disconnect came while the keychain wrote, so the item may hold the new pair.
                _ = await store.delete()
                return await dropLate(new)
            }
            tokens = new
            publishSecrets()
            records.worked(.slackSignIn)
            return .success(new.access)
        case .failure(.slack(let code)) where SlackCodes.refusedRefresh.contains(code):
            guard started == generation else { return .failure(.notConnected) }
            records.record(
                LogRecord(
                    .slackSignIn, .warning, fault: .outside, Self.expiredLine,
                    next: "Connect Slack again in Settings.", setting: "Slack"))
            await signOut(connection)
            return .failure(.needsConnect)
        case .failure(let problem):
            noteSignIn(problem)
            guard started == generation else { return .failure(.notConnected) }
            if !force && current.expiresAt > now() { return .success(current.access) }
            return .failure(problem)
        }
    }

    // A refresh that landed after a Disconnect or a sign-out: its pair is revoked, as nothing
    // holds it any more.
    private func dropLate(_ new: SlackTokens) async -> Result<String, SlackProblem> {
        await revoke([new.refresh, new.access])
        return .failure(.notConnected)
    }

    // Slack has signed Bifrost out: the tokens go from memory and the keychain, slack.json
    // forgets the workspace, and Settings asks to connect again. A Disconnect while the reader
    // forgets has done all of that already, and leaves Slack not connected rather than asking.
    private func signOut(_ connection: SlackConnection) async {
        generation += 1
        let signingOut = generation
        tokens = nil
        publishSecrets()
        disconnectFailed = false
        await onDisconnect()
        guard generation == signingOut else { return }
        state = .needsConnect(connection)
        _ = await store.delete()
        file.connection = nil
        _ = await SlackConnectionFile.write(file, to: support)
    }

    // MARK: Disconnect

    package func disconnect() async {
        await waitForOpen()
        if state == .waiting { endSignIn(nil) }
        guard !disconnecting else { return }
        var held: [String] = []
        switch state {
        case .connected:
            held = tokens.map { [$0.refresh, $0.access] } ?? []
        case .needsConnect:
            break
        case .notConnected, .waiting:
            guard file.connection != nil else { return }
        }
        disconnecting = true
        disconnectFailed = false
        if held.isEmpty, case .connected = state {
            let read = await store.read()
            if case .success(let data?) = read { held = Self.heldTokens(in: data) }
            // A first token() that was already reading may have refreshed and saved a new pair
            // while this read waited, so that pair goes first, and the one read goes too.
            if let tokens {
                let newer = [tokens.refresh, tokens.access]
                held = newer + held.filter { !newer.contains($0) }
            } else if case .failure = read {
                // Nothing could revoke the pair once slack.json forgot the workspace, so it stays
                // connected and the user can try again.
                disconnecting = false
                disconnectFailed = true
                records.record(
                    LogRecord(
                        .slackSignOut, fault: .outside, Self.keychainClosedLine,
                        next: "Unlock the keychain, then disconnect again."))
                return
            }
        }
        await onDisconnect()
        await forget(revoking: held)
        disconnecting = false
        state = .notConnected(nil)
        records.worked(.slackSignOut)
        log(Self.disconnectedLine)
    }

    // Revokes the tokens, then deletes the keychain item and forgets the workspace, whatever
    // Slack answered, so nothing is left on the Mac. A refresh already under way may have saved
    // a new pair while the reader forgot, so the pair in memory goes first, newest first.
    private func forget(revoking held: [String]) async {
        generation += 1
        pending = nil
        let newest = tokens.map { [$0.refresh, $0.access] } ?? []
        tokens = nil
        publishSecrets()
        await revoke(newest + held.filter { !newest.contains($0) })
        _ = await store.delete()
        if file.connection != nil {
            file.connection = nil
            _ = await SlackConnectionFile.write(file, to: support)
        }
    }

    private func noteSignIn(_ problem: SlackProblem) {
        records.record(problem.record(.slackSignIn, "Bifrost couldn't sign in to Slack."))
    }

    // auth.revoke for each token in turn, each as the bearer. A revoke that fails gets its line
    // and the next one still goes.
    private func revoke(_ held: [String]) async {
        for token in held {
            let reply = await web.call(.authRevoke, [], token: token)
            let outcome = Self.body(reply).flatMap { data -> Result<Void, SlackProblem> in
                guard let answer = SlackAnswers.decode(PlainAnswer.self, data) else {
                    return .failure(.badAnswer)
                }
                return answer.ok
                    ? .success(()) : .failure(.slack(SlackCode.clean(answer.error ?? "")))
            }
            guard case .failure(let problem) = outcome else { continue }
            records.record(
                problem.record(
                    .slack(.authRevoke), "Slack didn't end an old sign-in of Bifrost.",
                    next: "You can remove Bifrost in Slack's own settings."))
        }
    }

    // MARK: The app

    // This build's redirect URL, which the user's own app has to list for the sign-in to come
    // back to Bifrost.
    package var redirect: String { SlackRedirect.uri(for: variant) }

    // Uses the app for every sign-in from now on and keeps its client ID in slack.json, so it's
    // still the one after a restart and while Slack isn't connected. A connection, or a sign-in
    // that's waiting, belongs to the app that started it, so changing the app disconnects first.
    // When that doesn't go through, as when the keychain won't hand over the sign-in or a new
    // sign-in started meanwhile, the app stays as it was, so the connection and the app in use
    // never differ.
    package func useApp(_ app: SlackApp) async {
        await waitForOpen()
        guard app != self.app else { return }
        await disconnect()
        guard case .notConnected = state, file.connection == nil else { return }
        self.app = app
        file.ownClientID = app.isOwn ? app.clientID : nil
        _ = await SlackConnectionFile.write(file, to: support)
    }

    // MARK: The rest

    private func opened(_ file: SlackConnectionFile) {
        self.file = file
        app = file.ownClientID.flatMap(SlackApp.own) ?? .bifrost
        if let connection = file.connection, state == .notConnected(nil) {
            state = .connected(connection)
        }
    }

    private func publishSecrets() {
        let list = tokens.map { [$0.access, $0.refresh] } ?? []
        secretList.withLock { $0 = list }
    }

    private func noteIgnored() {
        let at = elapsed()
        if let lastIgnored, at - lastIgnored < .seconds(60) { return }
        lastIgnored = at
        log(Self.ignoredLine)
    }

    private nonisolated static func stopwatch<C: Clock<Duration>>(_ clock: C)
        -> @Sendable () -> Duration
    {
        let origin = clock.now
        return { origin.duration(to: clock.now) }
    }

    private static func isDue(_ tokens: SlackTokens, now: Date) -> Bool {
        tokens.expiresAt.timeIntervalSince(now) <= refreshMargin
    }

    static func body(_ reply: SlackReply) -> Result<Data, SlackProblem> {
        switch reply {
        case .body(let data): .success(data)
        case .rateLimited(let wait): .failure(.rateLimited(wait))
        case .offline: .failure(.offline)
        case .tooLarge: .failure(.badAnswer)
        case .failed(let status): .failure(.slack("http_\(status)"))
        }
    }

    // A sign-in's problem from a call's.
    private static func signInProblem(_ problem: SlackProblem) -> SignInProblem {
        switch problem {
        case .offline: .offline
        case .keychain: .keychain
        default: .slack(problem.code)
        }
    }


    // The keychain item: {"access":"…","expiresAt":ms,"refresh":"…","teamID":"T…"}.
    private static func item(_ tokens: SlackTokens, teamID: String) -> Data {
        let item = KeychainItem(
            access: tokens.access, expiresAt: tokens.expiresAt.milliseconds,
            refresh: tokens.refresh, teamID: teamID)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(item)) ?? Data()
    }

    // The tokens an item holds, refresh first, read loosely so an item that won't read as a
    // whole, or that names another workspace, still gives them up to be revoked.
    private static func heldTokens(in data: Data) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        return [object["refresh"], object["access"]].compactMap { $0 as? String }
            .filter(SlackAnswers.isToken)
    }

    private static func item(from data: Data) -> (tokens: SlackTokens, teamID: String)? {
        guard let item = try? JSONDecoder().decode(KeychainItem.self, from: data),
            SlackAnswers.isToken(item.access), SlackAnswers.isToken(item.refresh)
        else { return nil }
        let tokens = SlackTokens(
            access: item.access, refresh: item.refresh,
            expiresAt: Date(milliseconds: item.expiresAt))
        return (tokens, item.teamID)
    }
}

private struct KeychainItem: Codable, Redacted {
    let access: String
    let expiresAt: Int64
    let refresh: String
    let teamID: String

    var redactedName: String { "KeychainItem" }
}

private struct AuthTestAnswer: Decodable {
    let ok: Bool
    let error: String?
    let url: String?
}

private struct PlainAnswer: Decodable {
    let ok: Bool
    let error: String?
}
