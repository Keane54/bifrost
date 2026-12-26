import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import BifrostWindows
import Foundation
import Synchronization
import Testing

@testable import BifrostApp
@testable import BifrostSettings
@testable import Heimdall

// How the modules' state reads in Settings > Modules: each permission, update and refusal, and the
// Slack group, with each problem's text, the links reaching a real account and which ends of an
// open of the sign-in's page count as opened. The account runs on an in-memory keychain, a fake
// Slack and a test folder, so nothing here reaches Slack, a browser or the real keychain.

// A keychain item in memory, as MemorySecretStore in HeimdallTests is, which this target can't
// reach. It counts every call, and failNextRead() makes the next read fail as a locked keychain
// would.
private final class MemoryStore: SecretStore {
    private struct State {
        var stored: Data?
        var calls = 0
        var readFails = false
    }

    private let state: Mutex<State>

    init(stored: Data? = nil) {
        state = Mutex(State(stored: stored))
    }

    var stored: Data? { state.withLock { $0.stored } }
    var calls: Int { state.withLock { $0.calls } }

    func failNextRead() {
        state.withLock { $0.readFails = true }
    }

    func read() async -> Result<Data?, KeychainProblem> {
        state.withLock { state in
            state.calls += 1
            defer { state.readFails = false }
            return state.readFails ? .failure(.locked) : .success(state.stored)
        }
    }

    func write(_ data: Data) async -> Result<Void, KeychainProblem> {
        state.withLock { state in
            state.calls += 1
            state.stored = data
            return .success(())
        }
    }

    func delete() async -> Result<Void, KeychainProblem> {
        state.withLock { state in
            state.calls += 1
            state.stored = nil
            return .success(())
        }
    }
}

// Slack, which only answers auth.revoke, and keeps the token each revoke went with.
private final class RevokingSlack: SlackWeb {
    private let revokes = Mutex<[String?]>([])

    var revoked: [String?] { revokes.withLock { $0 } }

    func call(_ method: SlackMethod, _ args: [(String, String)], token: String?) async
        -> SlackReply
    {
        guard method == .authRevoke else { return .failed(404) }
        revokes.withLock { $0.append(token) }
        return .body(Data(#"{"ok":true,"revoked":true}"#.utf8))
    }
}

// Slack, which only lists one public channel, #general.
private final class ListingSlack: SlackWeb {
    func call(_ method: SlackMethod, _ args: [(String, String)], token: String?) async
        -> SlackReply
    {
        guard method == .conversationsList else { return .failed(404) }
        let list =
            #"{"ok":true,"channels":[{"id":"C0TEST0001","name":"general","is_private":false,"#
            + #""is_mpim":false}],"#
            + #""response_metadata":{"next_cursor":""}}"#
        return .body(Data(list.utf8))
    }
}

// The browser, which keeps every URL it was asked to open and opens them all.
@MainActor
private final class Browser {
    var opened: [URL] = []

    func open(_ url: URL) -> Bool {
        opened.append(url)
        return true
    }
}

// A made-up workspace and fake tokens in the real tokens' forms.
private let teamName = "example-team"
private let access = "xoxe.xoxp-1-testaccessone"
private let refresh = "xoxe-1-testrefreshone"
private let now = Date(timeIntervalSince1970: 1_800_000_000)

private let connection = SlackConnection(
    teamID: "T0EXAMPLE1", teamName: teamName, teamURL: "https://example-team.slack.com/",
    userID: "U0EXAMPLE1", clientID: nil, connectedAt: now)

// An account in a test folder. A connected one starts as after an earlier launch, with slack.json
// naming the workspace and the keychain holding the pair.
@MainActor
private final class Bed {
    let folder: TemporaryFolder
    let store: MemoryStore
    let slack: RevokingSlack
    let browser: Browser
    let account: SlackAccount

    init(connected: Bool = false) async throws {
        let folder = try TemporaryFolder()
        let (slack, browser) = (RevokingSlack(), Browser())
        let store: MemoryStore
        if connected {
            let file = SlackConnectionFile(connection: connection)
            try JSONFile.write(JSONFile.encode(file), to: SlackConnectionFile.url(in: folder.url))
            let ms = Int64(now.addingTimeInterval(43_200).timeIntervalSince1970 * 1000)
            let item =
                #"{"access":"\#(access)","expiresAt":\#(ms),"refresh":"\#(refresh)","#
                + #""teamID":"T0EXAMPLE1"}"#
            store = MemoryStore(stored: Data(item.utf8))
        } else {
            store = MemoryStore()
        }
        self.folder = folder
        self.store = store
        self.slack = slack
        self.browser = browser
        account = SlackAccount(
            variant: .development, support: folder.url, store: store, web: slack,
            openInBrowser: { browser.open($0) }, clock: ManualClock(), now: { now },
            log: { _ in })
        await account.waitForOpen()
    }

    var savedConnection: SlackConnection? {
        guard let data = try? JSONFile.read(SlackConnectionFile.url(in: folder.url)) else {
            return nil
        }
        return (try? JSONDecoder().decode(SlackConnectionFile.self, from: data))?.connection
    }

    // Takes the folder away once the test has ended, after any core a test made on it has
    // finished its stores' last saves, as each one hands that wait over first.
    func remove() { folder.remove {} }
}

@MainActor
@Suite("Heimdall's rows", .serialized, .testTimeLimit, .waitsForCleanup)
struct HeimdallRowsTests {
    // Each way a Connect can end without a connection has its own line under the button, as the
    // plan's texts give them, a code from Slack goes into its line as it is, and an account that
    // Slack signed out asks to connect again.
    @Test func eachProblemHasItsText() {
        let texts: [(SignInProblem, String)] = [
            (.denied, "Slack didn't connect, as Allow wasn't pressed."),
            (.timedOut, "Slack didn't connect in time, so try again."),
            (.offline, "Bifrost couldn't reach Slack, so check your connection and try again."),
            (
                .unexpectedScopes,
                "Slack gave Bifrost more access than it asked for, so Bifrost disconnected "
                    + "straight away."
            ),
            (
                .keychain,
                "Bifrost couldn't save the Slack sign-in in your keychain, so it didn't connect."
            ),
            (
                .noRotation,
                "Token rotation is off in your Slack app, so turn it on and connect again."
            ),
            (.slack("x"), "Slack didn't connect (x)."),
            (.slack("no_browser"), "Slack didn't connect (no_browser)."),
        ]
        for (problem, text) in texts {
            expectEqual(HeimdallRows.slackRow(.notConnected(problem)), .notConnected(problem: text))
        }
        expectEqual(HeimdallRows.slackRow(.notConnected(nil)), .notConnected(problem: nil))
        expectEqual(HeimdallRows.slackRow(.waiting), .waiting)
        expectEqual(HeimdallRows.slackRow(.connected(connection)), .connected(workspace: teamName))
        expectEqual(HeimdallRows.slackRow(.needsConnect(connection)), .signedOut)
        expectEqual(
            HeimdallRows.slackRow(.connected(connection), disconnectFailed: true),
            .connected(
                workspace: teamName,
                problem: "Couldn't disconnect, the keychain didn't open. Try again."))
        // Only a connected row has a Disconnect to try again.
        expectEqual(
            HeimdallRows.slackRow(.needsConnect(connection), disconnectFailed: true), .signedOut)
    }

    // Connect Slack opens the sign-in in the browser and the row waits, and Cancel ends it, with
    // nothing read from or written to the keychain.
    @Test func connectAndCancelReachTheAccount() async throws {
        let bed = try await Bed()
        defer { bed.remove() }
        let links = ShellModules.slackLinks(bed.account)
        expectEqual(links.row(), .notConnected(problem: nil))
        links.connect()
        await waitUntil { links.row() == .waiting && !bed.browser.opened.isEmpty }
        expectEqual(bed.browser.opened.count, 1)
        expectEqual(bed.browser.opened.first?.host(), "slack.com")
        links.cancel()
        expectEqual(links.row(), .notConnected(problem: nil))
        expectEqual(bed.store.calls, 0)
    }

    // A connection names its workspace, and Disconnect cancels both of Bifrost's tokens at Slack,
    // the refresh token first, then deletes them from the Mac and forgets the workspace.
    @Test func disconnectCancelsBothTokensAndForgets() async throws {
        let bed = try await Bed(connected: true)
        defer { bed.remove() }
        let links = ShellModules.slackLinks(bed.account)
        expectEqual(links.row(), .connected(workspace: teamName))
        links.disconnect()
        await waitUntil { links.row() == .notConnected(problem: nil) }
        expectEqual(bed.slack.revoked, [refresh, access])
        #expect(bed.store.stored == nil)
        #expect(bed.savedConnection == nil)
    }

    // A Disconnect the keychain stopped keeps the workspace and says why under the button, and
    // the next press that can read the pair goes through.
    @Test func aDisconnectTheKeychainStoppedSaysWhy() async throws {
        let bed = try await Bed(connected: true)
        defer { bed.remove() }
        let links = ShellModules.slackLinks(bed.account)
        bed.store.failNextRead()
        links.disconnect()
        let stopped = SlackRow.connected(workspace: teamName, problem: SlackRows.disconnectFailed)
        await waitUntil { links.row() == stopped }
        #expect(bed.slack.revoked.isEmpty)
        expectEqual(bed.savedConnection, connection)
        links.disconnect()
        await waitUntil { links.row() == .notConnected(problem: nil) }
        expectEqual(bed.slack.revoked, [refresh, access])
        #expect(bed.store.stored == nil)
    }

    // Only an open macOS turned down ends the sign-in. One that ran past the opener's time limit,
    // as a browser slow to start does, may still bring Slack's page up, so the sign-in keeps
    // waiting for the callback.
    @Test func onlyARefusedOpenEndsTheSignIn() {
        #expect(ShellModules.signInOpened(nil))
        #expect(ShellModules.signInOpened(.openFailed(WorkspaceOpener.tooSlow)))
        #expect(!ShellModules.signInOpened(.openFailed(AppActions.httpsOnly)))
        #expect(!ShellModules.signInOpened(.openFailed("The application can't be opened.")))
    }

    // A shell with no account, which only a test that leaves Slack out has, gives the group the
    // links that do nothing, and no redirect, so the group leaves the own app out.
    @Test func noAccountGivesTheLinksThatDoNothing() async {
        let links = ShellModules.slackLinks(nil)
        expectEqual(links.row(), .notConnected(problem: nil))
        links.connect()
        links.cancel()
        links.disconnect()
        expectEqual(links.row(), .notConnected(problem: nil))
        #expect(links.redirect == nil)
        #expect(await links.setOwnClientID("1234.5678") == nil)
        #expect(links.ownClientID() == nil)
    }

    // The own app's links reach the account. The redirect is this build's, and a client ID that
    // isn't two numbers with a dot between them is refused with its text and changes nothing. A
    // good one becomes the app in use once Slack has disconnected, Bifrost's own ID typed in is
    // Bifrost's app, which Settings is told so it goes as Use Bifrost's app, and nil brings
    // Bifrost's app back.
    @Test func theOwnAppLinksReachTheAccount() async throws {
        let bed = try await Bed(connected: true)
        defer { bed.remove() }
        let links = ShellModules.slackLinks(bed.account)
        expectEqual(links.redirect, "bifrost-dev://slack-auth")
        #expect(links.ownClientID() == nil)
        #expect(links.isBifrostsApp(SlackApp.bifrost.clientID))
        #expect(!links.isBifrostsApp("1234.5678"))
        let refusal =
            "That isn't a Slack client ID, which is two numbers with a dot between them."
        for bad in ["", "1234", "1234.5678 ", "A1234.5678"] {
            await expectEqual(links.setOwnClientID(bad), refusal, "\(bad)")
        }
        #expect(links.ownClientID() == nil)
        #expect(bed.slack.revoked.isEmpty)
        expectEqual(links.row(), .connected(workspace: teamName))

        #expect(await links.setOwnClientID("1234.5678") == nil)
        expectEqual(links.ownClientID(), "1234.5678")
        expectEqual(bed.slack.revoked, [refresh, access])
        expectEqual(links.row(), .notConnected(problem: nil))
        #expect(await links.setOwnClientID(SlackApp.bifrost.clientID) == nil)
        #expect(links.ownClientID() == nil)
        #expect(await links.setOwnClientID("1234.5678") == nil)
        #expect(await links.setOwnClientID(nil) == nil)
        #expect(links.ownClientID() == nil)
        expectEqual(bed.account.app, .bifrost)
    }

    // When neither the save nor the delete of the stamp works, the permission's row says from then
    // on that it may be on again after a restart, and once the delete works, that it's off but
    // still not saved. The other rows say nothing, and nor does this one once it's saved. A lowered
    // cap that isn't saved shows the same way on the llm-jobs row, which is still on.
    @Test func whenNothingWorksTheRowSaysSo() async throws {
        let folder = try TemporaryFolder()
        let support = folder.url.appending(path: "support", directoryHint: .isDirectory)
        let failing = Mutex(false)
        let steps = WriteSteps(
            sync: { handle in
                if failing.withLock({ $0 }) { throw POSIXError(.ENOSPC) }
                try WriteSteps.system.sync(handle)
            }, rename: WriteSteps.system.rename)
        let clock = ManualClock()
        let core = HeimdallCore(
            supportFolder: support,
            jobsRoot: folder.url.appending(path: "jobs/test", directoryHint: .isDirectory),
            links: .none, clock: clock, steps: steps, log: { _ in })
        defer {
            core.stopAll()
            folder.remove { await core.waitForWrites() }
        }
        let manifest = ModuleManifest(
            id: "demo", name: "Demo", framework: 1,
            panels: [ModulePanel(id: "main", title: "Demo")],
            permissions: [
                PermissionRequest(permission: .notify, reason: "Says when it's done."),
                PermissionRequest(permission: .readUsage, reason: "Shows your usage."),
                PermissionRequest(permission: .jobs, reason: "Sums it up."),
            ])
        let module = DevModule(manifest: manifest, folder: folder.appending("demo"), sha256: "")
            .entry
        core.lists.dev = [module]
        core.lists.developerOn = true
        await core.waitForOpen()
        for permission in [ModulePermission.notify, .readUsage, .jobs] {
            let asking = core.setPermission(permission, on: true, module: "demo")
            await waitUntil { core.desk.current != nil }
            core.desk.answer(true, item: try #require(core.desk.current?.id))
            await asking.value
        }
        await core.waitForWrites()
        let stamps = support.appending(path: "module-grants").path(percentEncoded: false)
        #expect(FileManager.default.fileExists(atPath: "\(stamps)/demo"))
        let mode = { (bits: Int) in
            try FileManager.default.setAttributes([.posixPermissions: bits], ofItemAtPath: stamps)
        }
        let warnings = { HeimdallRows.permissionRows(module, core: core).map(\.warning) }

        failing.withLock { $0 = true }
        try mode(0o500)
        defer { try? mode(0o700) }
        core.setPermission(.notify, on: false, module: "demo")
        #expect(
            await waitUntil {
                warnings() == [
                    "Off for now, but Bifrost couldn't save it, so it may be on again after a "
                        + "restart. Bifrost is still trying.", nil, nil,
                ]
            })
        expectEqual(HeimdallRows.permissionRows(module, core: core).map(\.on), [false, true, true])
        try mode(0o700)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(5))
        #expect(
            await waitUntil {
                warnings() == [
                    "Off. Bifrost couldn't save this yet and is trying again.", nil, nil,
                ]
            })
        #expect(!FileManager.default.fileExists(atPath: "\(stamps)/demo"))
        failing.withLock { $0 = false }
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(30))
        #expect(await waitUntil { warnings() == [nil, nil, nil] })
        #expect(FileManager.default.fileExists(atPath: "\(stamps)/demo"))

        failing.withLock { $0 = true }
        core.setDailyCap(1, module: "demo")
        #expect(
            await waitUntil {
                warnings() == [
                    nil, nil, "Bifrost couldn't save this change yet and is trying again.",
                ]
            })
        #expect(!FileManager.default.fileExists(atPath: "\(stamps)/demo"))
        failing.withLock { $0 = false }
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(5))
        #expect(await waitUntil { warnings() == [nil, nil, nil] })
    }

    // When nothing can be saved for as long as Bifrost runs, as heimdall.json can't be read, the
    // row says the change ends there. It says so of a permission that's off and of a lower cap on
    // one that's on. With an old stamp that won't go either, every answer may be undone after a
    // restart, and the row says that without saying Bifrost is still trying.
    @Test(arguments: [true, false])
    func whenSavingIsOffTheRowSaysHowLongTheChangeHolds(stampGoes: Bool) async throws {
        let folder = try TemporaryFolder()
        let support = folder.url.appending(path: "support", directoryHint: .isDirectory)
        let modules = support.appending(path: "Modules", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        let file = modules.appending(path: "heimdall.json")
        try Data("{}".utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0], ofItemAtPath: file.path(percentEncoded: false))
        let stamps = support.appending(path: "module-grants", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stamps, withIntermediateDirectories: true)
        try Data().write(to: stamps.appending(path: "demo"))
        let mode = { (bits: Int) in
            try FileManager.default.setAttributes(
                [.posixPermissions: bits], ofItemAtPath: stamps.path(percentEncoded: false))
        }
        if !stampGoes { try mode(0o500) }
        defer { try? mode(0o700) }
        let core = HeimdallCore(
            supportFolder: support,
            jobsRoot: folder.url.appending(path: "jobs/test", directoryHint: .isDirectory),
            links: .none, clock: ManualClock(), log: { _ in })
        defer {
            core.stopAll()
            folder.remove { await core.waitForWrites() }
        }
        let manifest = ModuleManifest(
            id: "demo", name: "Demo", framework: 1,
            panels: [ModulePanel(id: "main", title: "Demo")],
            permissions: [
                PermissionRequest(permission: .notify, reason: "Says when it's done."),
                PermissionRequest(permission: .jobs, reason: "Sums it up."),
            ])
        let module = DevModule(manifest: manifest, folder: folder.appending("demo"), sha256: "")
            .entry
        core.lists.dev = [module]
        core.lists.developerOn = true
        await core.waitForOpen()
        core.allow(module)
        let warnings = { HeimdallRows.permissionRows(module, core: core).map(\.warning) }
        let on = "Bifrost couldn't save this change, so it may be undone after a restart."
        expectEqual(warnings(), (stampGoes ? [nil, nil] : [on, on]))

        core.setPermission(.notify, on: false, module: "demo")
        let text =
            stampGoes
            ? "Bifrost can't save this change. It applies until Bifrost quits, and then the module "
                + "asks again."
            : "Off for now, but Bifrost couldn't save it, so it may be on again after a restart."
        #expect(await waitUntil { warnings() == [text, stampGoes ? nil : on] })
        core.setDailyCap(1, module: "demo")
        #expect(await waitUntil { warnings() == [text, stampGoes ? text : on] })
        expectEqual(HeimdallRows.permissionRows(module, core: core).map(\.on), [false, true])
    }

    // A module's slack-read row in Settings says when its channels wait for Slack to be connected,
    // and has Choose channels… only while slack-read is on. Its open-links row names the hosts
    // whose links open straight away: those the user allowed that the manifest still names while
    // it's on, and the manifest's own while it's off, as an Allow would give those.
    @Test func theSlackAndLinkRowsSayWhatTheyReach() async throws {
        let folder = try TemporaryFolder()
        let core = HeimdallCore(
            supportFolder: folder.url.appending(path: "support", directoryHint: .isDirectory),
            jobsRoot: folder.url.appending(path: "jobs/test", directoryHint: .isDirectory),
            links: .none, clock: ManualClock(), log: { _ in })
        defer {
            core.stopAll()
            folder.remove { await core.waitForWrites() }
        }
        core.lists.developerOn = true
        await core.waitForOpen()
        func finder(_ hosts: [String]) -> ModuleEntry {
            let manifest = ModuleManifest(
                id: "finder", name: "Finder", framework: 1,
                panels: [ModulePanel(id: "main", title: "Finder")],
                permissions: [
                    PermissionRequest(permission: .notify, reason: "Says when it's done."),
                    PermissionRequest(
                        permission: .slackRead, reason: "Shows the newest messages."),
                    PermissionRequest(
                        permission: .openLinks, reason: "Opens the pages.", hosts: hosts),
                ])
            return DevModule(manifest: manifest, folder: folder.appending("finder"), sha256: "")
                .entry
        }
        func links(_ named: String) -> String {
            "Links to \(named) open straight away, and any other link asks you first. "
                + PermissionNotes.bestEffort
        }
        let first = finder(["example.com", "b.example"])
        var rows = HeimdallRows.permissionRows(first, core: core)
        expectEqual(rows.map(\.on), [false, false, false])
        expectEqual(
            rows.map(\.detail),
            [nil, "No channels chosen yet.", links("example.com and b.example")])
        expectEqual(rows.map(\.action), [nil, nil, nil])

        // The hub lists the module, so the core takes its channels.
        core.lists.dev = [first]
        core.allow(first)
        core.setChannels(
            ["C0TEST0001", "C0TEST0002"], in: connection.teamID, module: "finder")
        rows = HeimdallRows.permissionRows(first, core: core)
        expectEqual(rows.map(\.on), [true, true, true])
        expectEqual(rows[1].detail, ModulesRows.channelsWaiting)
        expectEqual(rows[1].action, "Choose channels\u{2026}")
        expectEqual(rows[2].detail, links("example.com and b.example"))
        #expect(rows[0].action == nil && rows[2].action == nil)

        // A version that names a host the user hasn't allowed yet opens only the allowed one.
        let wider = finder(["b.example", "c.example"])
        expectEqual(HeimdallRows.permissionRows(wider, core: core)[2].detail, links("b.example"))
        let none = finder([])
        expectEqual(
            HeimdallRows.permissionRows(none, core: core)[2].detail, "Every link asks you first.")

        core.setPermission(.slackRead, on: false, module: "finder")
        core.setPermission(.openLinks, on: false, module: "finder")
        rows = HeimdallRows.permissionRows(wider, core: core)
        expectEqual(rows[1].detail, ModulesRows.channelsWaiting)
        #expect(rows[1].action == nil)
        expectEqual(rows[2].detail, links("b.example and c.example"))
        expectEqual(HeimdallRows.permissionRows(first, core: nil).map(\.on), [false, false, false])
        // A wildcard says what it includes, before the line about the check.
        expectEqual(
            HeimdallRows.permissionRows(finder(["*.example.org"]), core: core)[2].detail,
            "Links to *.example.org open straight away, and any other link asks you "
                + "first. *.example.org includes any subdomain of example.org. "
                + PermissionNotes.bestEffort)
    }

    // Once a picker's list has named a module's channels, its slack-read row shows the names in
    // place of the ids, and a channel the list doesn't have keeps its id. With none chosen in the
    // workspace that's connected, the row says the ones from another come back with it.
    @Test func theSlackRowNamesTheChannelsAPickerListed() async throws {
        let bed = try await Bed(connected: true)
        defer { bed.remove() }
        let reader = SlackReader(
            tokens: bed.account, web: ListingSlack(), clock: ManualClock(), now: { now },
            log: { _ in })
        let core = HeimdallCore(
            supportFolder: bed.folder.url.appending(path: "support", directoryHint: .isDirectory),
            jobsRoot: bed.folder.url.appending(path: "jobs/test", directoryHint: .isDirectory),
            links: .none, slack: SlackParts(account: bed.account, reader: reader),
            clock: ManualClock(), log: { _ in })
        defer {
            core.stopAll()
            TestCleanup.afterTest { await core.waitForWrites() }
        }
        let manifest = ModuleManifest(
            id: "finder", name: "Finder", framework: 1,
            panels: [ModulePanel(id: "main", title: "Finder")],
            permissions: [
                PermissionRequest(permission: .slackRead, reason: "Shows the newest messages.")
            ])
        let finder = DevModule(
            manifest: manifest, folder: bed.folder.appending("finder"), sha256: ""
        ).entry
        core.lists.dev = [finder]
        core.lists.developerOn = true
        await core.waitForOpen()
        let row = { HeimdallRows.permissionRows(finder, core: core)[0].detail }
        core.setChannels(["C0TEST0001"], in: "T0EXAMPLE2", module: "finder")
        expectEqual(row(), ModulesRows.channelsElsewhere)
        core.setChannels(
            ["C0TEST0001", "C0TEST0002"], in: connection.teamID, module: "finder")
        core.allow(finder)
        expectEqual(row(), "Channels: #C0TEST0001, #C0TEST0002")
        let choosing = core.chooseChannels(for: "finder")
        let item = try #require(core.desk.current?.id)
        guard case .success = await core.channelChoices(for: "finder") else {
            Issue.record("The picker's list didn't load.")
            return
        }
        expectEqual(row(), "Channels: #general, #C0TEST0002")
        core.desk.answerPick(nil, item: item)
        await ended(choosing)
        expectEqual(row(), "Channels: #general, #C0TEST0002")
    }

    // A Load or a Reload that Bifrost cancelled, as Developer mode going off does, says nothing
    // in Settings: the Load ends as a closed picker does and the Reload has no text, while every
    // other refusal shows its own.
    @Test func aCancelledLoadOrReloadShowsNoText() {
        expectEqual(HeimdallRows.moduleLoad(nil), .loaded)
        expectEqual(HeimdallRows.moduleLoad(.cancelled), .cancelled)
        expectEqual(HeimdallRows.moduleLoad(.notAllowed), .refused(LoadRefusal.notAllowed.text))
        #expect(HeimdallRows.reloadText(nil) == nil)
        #expect(HeimdallRows.reloadText(.cancelled) == nil)
        expectEqual(HeimdallRows.reloadText(.moreNotAllowed), LoadRefusal.moreNotAllowed.text)
    }

    // An entry this build can't use gets a row that says so, under its id when it gives no name.
    @Test func aHeldModuleGetsARowOfItsOwn() {
        let held = HeldModule(
            id: "notes", name: nil, version: nil, folder: "/Users/test/code/notes",
            why: .unreadable)
        let row = HeimdallRows.heldRow(held)
        #expect(row.id == "notes" && row.name == "notes" && row.held)
        #expect(row.version.isEmpty && row.source.isEmpty && row.tier.isEmpty)
        #expect(row.problem == ModulesRows.held && row.permissions.isEmpty)
        let dev = HeimdallRows.heldDevRow(held, home: "/Users/test")
        #expect(dev.id == "notes" && dev.name == "notes" && dev.held)
        #expect(dev.folder == "~/code/notes" && dev.problem == ModulesRows.held)
    }

    // How an update state reads on the module's row, the steps of the install dialog, how an
    // install ends in Settings and how a source reads. A failed update whose offer stays keeps
    // its button with the reason, and a refusal with no text says nothing.
    @Test func theInstalledRowsReadTheirStates() throws {
        let offline = InstallRefusal.release(.offline)
        let reason = try #require(offline.text)
        let moved = try #require(InstallRefusal.tagMoved("v1.3.0").text)
        let available = UpdateState.available(version: "1.3.0")
        let waiting = UpdateState.needsAllow(version: "1.3.0", count: 2)
        let line = ModulesRows.needsAllow(version: "1.3.0", count: 2, current: "1.2.0")
        let rows: [(UpdateState, UpdateRow?)] = [
            (.checking(offer: available), .checking), (.upToDate, .upToDate),
            (available, .available("1.3.0")), (waiting, .needsAllow(line)),
            (.refused(.tagMoved("v1.3.0")), .problem(moved)), (.failed(offline), .problem(reason)),
            (.failed(.cancelled), nil),
            (
                .retry(offline, offer: available),
                .retry(version: "1.3.0", needsAllow: nil, problem: reason)
            ),
            (
                .retry(offline, offer: waiting),
                .retry(version: "1.3.0", needsAllow: line, problem: reason)
            ),
            (.retry(.cancelled, offer: available), .available("1.3.0")),
        ]
        for (state, row) in rows {
            expectEqual(HeimdallRows.updateRow(state, current: "1.2.0"), row, "\(state)")
        }
        expectEqual(HeimdallRows.installStep(.lookingForRelease), .lookingForRelease)
        expectEqual(HeimdallRows.installStep(.downloading), .downloading)
        expectEqual(HeimdallRows.installLoad(nil), .loaded)
        expectEqual(HeimdallRows.installLoad(.cancelled), .cancelled)
        expectEqual(
            HeimdallRows.installLoad(.notAllowed), .refused(InstallRefusal.notAllowed.text ?? ""))
        // A busy module's install shows its text, and an update's busy refusal shows on the row.
        let busy = "Bifrost is already working on this module, try again when it's done."
        expectEqual(HeimdallRows.installLoad(.busy), .refused(busy))
        expectEqual(
            HeimdallRows.updateRow(.retry(.busy, offer: available), current: "1.2.0"),
            .retry(version: "1.3.0", needsAllow: nil, problem: busy))
        let repo = try #require(GitHubRepo.parse("example-owner/demo-module"))
        let home = "/Users/someone"
        expectEqual(HeimdallRows.source(.github(repo), home: home), "example-owner/demo-module")
        expectEqual(
            HeimdallRows.source(.folder(path: "/Users/someone/code/de\u{202E}mo"), home: home),
            "~/code/demo")
        expectEqual(HeimdallRows.source(.folder(path: "/opt/demo"), home: home), "/opt/demo")
    }
}
