import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Slack's own service over a connected account from a test folder and a reader on a fake Slack that
// runs on the test's clock, with fake tokens, and its samples. The test gives the service the
// channels each module chose and the modules that hold slack-read, and writes down each update,
// loss and Permissive line it hands on. One test runs a whole core. Nothing here reaches Slack or
// the keychain.

private let channel = SlackFixtures.channel
private let other = SlackFixtures.otherChannel
private let now = Date(timeIntervalSince1970: 1_800_000_000)

// The run's switch and the module's slack-read switch in Settings.
@MainActor
private final class Switches {
    var isOn = true
    var slackRead = true
}

private func demoEntry() -> ModuleEntry {
    let manifest = ModuleManifest(
        id: "demo", name: "Demo", framework: 1, panels: [ModulePanel(id: "main", title: "Demo")],
        permissions: [PermissionRequest(permission: .slackRead, reason: "To read the team.")])
    return ModuleEntry(
        manifest: manifest, folder: "", codeSha256: "", manifestSha256: nil, origin: .dev)
}

// The module as the router hands it over: on while the run's switch is, and holding slack-read
// while both switches are on, as the core's policy reads the grant.
@MainActor
private func demo(_ switches: Switches = Switches()) -> CallingModule {
    CallingModule(
        entry: demoEntry(), isOn: { switches.isOn },
        allows: { switches.isOn && switches.slackRead && $0 == .slackRead })
}

// An account connected to the example workspace from a slack.json of its own, which holds no
// token, as Bifrost would read it at a launch.
@MainActor
private func connectedAccount(in folder: TemporaryFolder, clock: ManualClock) async throws
    -> SlackAccount
{
    let slackFolder = folder.url.appending(path: "slack", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: slackFolder, withIntermediateDirectories: true)
    let connection = SlackConnection(
        teamID: SlackFixtures.teamID, teamName: SlackFixtures.teamName,
        teamURL: SlackFixtures.teamURL, userID: SlackFixtures.userID, clientID: nil,
        connectedAt: now)
    try JSONFile.write(
        JSONFile.encode(SlackConnectionFile(connection: connection)),
        to: SlackConnectionFile.url(in: slackFolder))
    let account = SlackAccount(
        variant: .development, support: slackFolder, store: MemorySecretStore(),
        web: FakeSlackWeb(), openInBrowser: { _ in false }, clock: clock, now: { now },
        log: { _ in })
    await account.waitForOpen()
    return account
}

// What the core would give the service, which a test changes as it goes, and what the service
// hands on, in order.
@MainActor
private final class Given {
    var chosen: [String: [String]] = ["demo": [channel, other]]
    var holders = ["demo"]
    var pickers: [String] = []
    var events: [String] = []

    // The Permissive lines among the events, which name the module first.
    var permissive: [String] { events.filter { $0.hasPrefix("demo: ") } }
}

@MainActor
private struct Rig {
    let folder: TemporaryFolder
    let clock = ManualClock()
    let web: FakeSlackWeb
    let tokens: FakeTokens
    let account: SlackAccount
    let reader: SlackReader
    let given = Given()
    let service: SlackService

    // A Disconnect has the reader forget everything, as the shell's does, and writes that down.
    init(budget: SlackBudget = .unlisted) async throws {
        folder = try TemporaryFolder()
        web = FakeSlackWeb(clock: clock)
        tokens = FakeTokens(budget: budget)
        account = try await connectedAccount(in: folder, clock: clock)
        let reader = SlackReader(
            tokens: tokens, web: web, clock: clock, now: { now }, log: { _ in })
        self.reader = reader
        let given = given
        account.onDisconnect = { [weak reader] in
            given.events.append("forgetAll")
            await reader?.forgetAll()
        }
        service = SlackService(
            parts: SlackParts(account: account, reader: reader),
            channels: { given.chosen[$0] ?? [] },
            access: { given.chosen[$1]?.contains($0) == true ? .inForce : .notChosen },
            readers: { given.holders }, picking: { given.pickers },
            permissive: { part, module, target in
                given.events.append("\(module): \(part.line(target))")
            })
        service.onUpdate = { given.events.append("update \($0.joined(separator: ","))") }
        service.onConnection = { given.events.append("connection \($0 ?? "none")") }
        service.onLost = { permission, modules in
            given.events.append("lost \(permission.rawValue) \(modules.joined(separator: ","))")
        }
    }

    // Slack answers every call the service makes, and the reader holds a thread's parent and its
    // author for the module from a read of the only chosen channel, which is due again by the
    // time this returns, so any call that gets past the service's checks reaches Slack.
    func holdThread(for module: CallingModule) async {
        let parent = SlackFixtures.message(3, replies: 1)
        web.always(.conversationsHistory, SlackFixtures.page([parent]))
        web.always(
            .conversationsReplies,
            SlackFixtures.page([parent, SlackFixtures.message(4, thread: SlackFixtures.ts(3))]))
        web.always(
            .conversationsInfo,
            SlackFixtures.info(SlackFixtures.channelObject(channel, name: "general")))
        web.always(.usersInfo, SlackFixtures.user(SlackFixtures.author, display: "user-a"))
        given.chosen["demo"] = [channel]
        _ = await service.history(channel: channel, limit: 30, for: module)
        clock.advance(by: .seconds(61))
    }

    func stop() async {
        await reader.stop()
        folder.remove()
    }
}

// A service that writes down each permission a module loses.
@MainActor
private final class LossHearing: CapabilityService {
    private(set) var heard: [String] = []

    func revoked(_ permission: ModulePermission, module: String) {
        heard.append("revoked \(permission.rawValue) \(module)")
    }
}

// The ts of each message of a page the generated serve encoded, in order.
private func stamps(_ answer: Result<WireValue, CallRefusal>) -> [String] {
    guard case .success(.object(let page)) = answer, case .array(let messages)? = page["messages"]
    else { return [] }
    return messages.compactMap { message in
        guard case .object(let fields) = message, case .string(let ts)? = fields["ts"] else {
            return nil
        }
        return ts
    }
}

// How many times something was asked, from the main actor.
@MainActor
private final class Count {
    var value = 0
}

// True once Slack has signed the account out, so it needs connecting again.
@MainActor
private func isSignedOut(_ account: SlackAccount) -> Bool {
    guard case .needsConnect = account.state else { return false }
    return true
}

// The ts of each message in a Slack page's answer as the router gives it, in order.
private func stamps(_ outcome: CallOutcome) -> [String] {
    guard case .value(.object(let page)) = outcome, case .array(let messages)? = page["messages"]
    else { return [] }
    return messages.compactMap { message in
        guard case .object(let fields) = message, case .string(let ts)? = fields["ts"] else {
            return nil
        }
        return ts
    }
}

@MainActor
@Suite("Slack service", .testTimeLimit, .waitsForCleanup)
struct SlackServiceTests {
    // A Disconnect, once the reader has dropped what it held, tells every service of the core
    // that each module whose record holds slack-read has lost it, and only those.
    @Test func aDisconnectTellsEachModuleThatHeldSlackRead() async throws {
        let folder = try TemporaryFolder()
        let cores = Recorder<HeimdallCore>()
        defer { folder.remove { for each in cores.values { await each.waitForWrites() } } }
        let clock = ManualClock()
        let account = try await connectedAccount(in: folder, clock: clock)
        let reader = SlackReader(
            tokens: FakeTokens(), web: FakeSlackWeb(clock: clock), clock: clock, now: { now },
            log: { _ in })
        account.onDisconnect = { [weak reader] in await reader?.forgetAll() }
        let core = HeimdallCore(
            supportFolder: folder.url.appending(path: "support", directoryHint: .isDirectory),
            jobsRoot: folder.url.appending(path: "jobs/bifrost-test", directoryHint: .isDirectory),
            links: LinkCalls().links, slack: SlackParts(account: account, reader: reader),
            clock: clock, log: { _ in })
        cores.record(core)
        defer { core.stopAll() }
        let hearing = LossHearing()
        core.listener = hearing
        func module(_ id: String, asks: ModulePermission) -> ModuleEntry {
            let manifest = ModuleManifest(
                id: id, name: "Demo", framework: 1,
                panels: [ModulePanel(id: "main", title: "Demo")],
                permissions: [PermissionRequest(permission: asks, reason: "To try it.")])
            return ModuleEntry(
                manifest: manifest, folder: "", codeSha256: "", manifestSha256: nil, origin: .dev)
        }
        let (reads, quiet) = (module("reads", asks: .slackRead), module("quiet", asks: .notify))
        core.lists.list([reads, quiet])
        await core.waitForOpen()
        core.setChannels([channel], module: "reads")
        core.allow(reads)
        core.allow(quiet)
        #expect(core.granted(.slackRead, to: reads))

        await account.onDisconnect()
        expectEqual(hearing.heard, ["revoked slack-read reads"])
        #expect(!core.isSlackConnected)
        await reader.stop()
    }

    // The loss comes last, once the reader has forgotten everything and the hub has heard which
    // workspace went, and it names every module that holds slack-read. The next connect only gives
    // the hub the workspace that came.
    @Test func theLossComesOnceTheReaderHasLetGo() async throws {
        let rig = try await Rig()
        rig.given.holders = ["alpha", "demo"]
        await rig.account.onDisconnect()
        let update = "connection \(SlackFixtures.teamID)"
        expectEqual(rig.given.events, ["forgetAll", update, "lost slack-read alpha,demo"])
        #expect(!rig.service.isConnected)
        rig.account.onConnect()
        #expect(rig.service.isConnected)
        expectEqual(rig.given.events, ["forgetAll", update, "lost slack-read alpha,demo", update])
        await rig.stop()
    }

    // The service has the reader drop what it holds itself, and the reader hears of a Disconnect
    // exactly once, so an ask checked before one is refused after it, while each ask made once
    // Slack is connected again is answered, however often that happens.
    @Test func theReaderHearsOfEachDisconnectOnce() async throws {
        let rig = try await Rig()
        rig.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        let reader = rig.reader
        for ended in 0..<3 {
            let read = await rig.service.history(channel: channel, limit: 30, for: demo())
            expectEqual(read.map { $0.messages.map(\.ts) }, .success([SlackFixtures.ts(1)]))
            let before = ReaderMark(stops: 0, leaves: 0, connections: ended)
            await expectEqual(reader.names([], for: "demo", seen: before), .success([]))
            await rig.account.onDisconnect()
            await expectEqual(reader.cachedCount(channel), 0)
            await expectEqual(
                reader.names([], for: "demo", seen: before), .failure(.notConnected))
            let after = ReaderMark(stops: 0, leaves: 0, connections: ended + 1)
            await expectEqual(reader.names([], for: "demo", seen: after), .success([]))
            let refused = await rig.service.history(channel: channel, limit: 30, for: demo())
            expectEqual(refused, .failure(.slackNotConnected))
            rig.account.onConnect()
            rig.clock.advance(by: .seconds(61))
        }
        expectEqual(rig.web.calls(.conversationsHistory).count, 3)
        await rig.stop()
    }

    // slack-read turned off hands the reader the module's stop, so its read that waits for
    // Slack's budget is dropped and nothing reaches Slack once the budget allows it. Another
    // permission going off leaves the read to run.
    @Test func turningSlackReadOffStopsTheReadersWork() async throws {
        for permission in [ModulePermission.notify, .slackRead] {
            let rig = try await Rig()
            rig.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
            let module = demo()
            // This read spends the minute's history budget, so the next one waits for it.
            let first = await rig.service.history(channel: channel, limit: 30, for: module)
            expectEqual(first.map { $0.messages.map(\.ts) }, .success([SlackFixtures.ts(1)]))
            let waiting = await rig.service.history(channel: other, limit: 30, for: module)
            expectEqual(waiting.map(\.pending), .success(true))
            rig.service.revoked(permission, module: "demo")
            await rig.service.waitForReader()
            rig.clock.advance(by: .seconds(61))
            #expect(await readerSettles(rig.reader))
            let fetches = permission == .slackRead ? 1 : 2
            expectEqual(rig.web.calls(.conversationsHistory).count, fetches, "\(permission)")
            await rig.stop()
        }
    }

    // A run's end hands the reader the module's stop, so its read that waits for Slack's budget
    // is dropped. A Remove of a running module ends its run again, and that second end hands the
    // reader nothing, so a read made between the two keeps its fetch, as does a stop that's
    // already been handed over twice. The reader's own count says the first end handed it
    // exactly one stop and the second none.
    @Test func aRunsEndLetsTheReaderGo() async throws {
        let rig = try await Rig()
        rig.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        let module = demo()
        // The stops the reader has had for the module, as an ask for no names with a mark that
        // counts them is the first it doesn't refuse, and that ask reads nothing.
        func stops(_ id: String = "demo") async -> Int {
            var counted = 0
            while await rig.reader.names(
                [], for: id, seen: ReaderMark(stops: counted, leaves: 0, connections: 0))
                == .failure(.moduleStopped)
            {
                counted += 1
            }
            return counted
        }
        rig.service.runStarted("demo")
        _ = await rig.service.history(channel: channel, limit: 30, for: module)
        let waiting = await rig.service.history(channel: other, limit: 30, for: module)
        expectEqual(waiting.map(\.pending), .success(true))
        rig.service.runEnded(module: "demo")
        await rig.service.waitForReader()
        await expectEqual(stops(), 1)

        let again = await rig.service.history(channel: other, limit: 30, for: module)
        expectEqual(again.map(\.pending), .success(true))
        rig.service.runEnded(module: "demo")
        rig.service.runEnded(module: "never-ran")
        await rig.service.waitForReader()
        await expectEqual(stops(), 1)
        await expectEqual(stops("never-ran"), 0)
        rig.clock.advance(by: .seconds(61))
        #expect(await readerSettles(rig.reader))
        let fetches = rig.web.calls(.conversationsHistory)
        expectEqual(fetches.map { $0.args["channel"] }, [channel, other])

        // Two stops in a row leave nothing behind, so the next read is answered as ever.
        rig.service.moduleStopped("demo")
        rig.service.moduleStopped("demo")
        await rig.service.waitForReader()
        await expectEqual(stops(), 3)
        let read = await rig.service.history(channel: other, limit: 30, for: module)
        expectEqual(read.map { $0.messages.map(\.ts) }, .success([SlackFixtures.ts(1)]))
        await rig.stop()
    }

    // A call that waits for work handed to the reader before it while the user turns slack-read
    // off is not-allowed, and one whose run goes off meanwhile is module-off, as each has always
    // been, and Slack hears nothing and no Permissive line is written. The reader holds all a
    // call needs to reach Slack, so a call that checked before it waited would.
    @Test func aSwitchTurnedOffWhileTheCallWaitedDoesNothing() async throws {
        let rig = try await Rig()
        await rig.holdThread(for: demo())
        let (heard, lines) = (rig.web.calls.count, rig.given.permissive.count)
        let calls: [SlackCall] = [
            .channels, .history(channel: channel, limit: 30),
            .thread(channel: channel, ts: SlackFixtures.ts(3)),
            .user(id: SlackFixtures.author),
        ]
        let changes: [(off: @MainActor (Switches) -> Void, refusal: CallRefusal)] = [
            ({ $0.slackRead = false }, .notAllowed), ({ $0.isOn = false }, .moduleOff),
        ]
        let service = rig.service
        for call in calls {
            for change in changes {
                let switches = Switches()
                let gate = TestGate()
                defer { gate.openAll() }
                service.holdReaderLine { await gate.pass() }
                // This runs once the call below has reached its first wait, which is for the
                // held work, as both run on the main actor.
                let turnOff = Task {
                    #expect(await gate.waitUntilHolding(1))
                    change.off(switches)
                    gate.openAll()
                }
                let answer = await call.serve(with: service, for: demo(switches))
                await turnOff.value
                expectEqual(answer, .failure(change.refusal), "\(call)")
            }
        }
        #expect(await readerSettles(rig.reader))
        expectEqual(rig.web.calls.count, heard)
        expectEqual(rig.given.permissive.count, lines)
        await rig.stop()
    }

    // A read of a channel the user unticks while the call waits for work handed to the reader
    // before it is channel-not-chosen, and Slack hears nothing and no Permissive line is written.
    // The core also hands the reader the leave as it unticks, which would refuse the read at the
    // reader too, so it's left out here and only the check after the wait keeps the read from
    // Slack, as the reader holds all it needs to reach it.
    @Test func aChannelUntickedWhileTheCallWaitedIsRefused() async throws {
        let rig = try await Rig()
        await rig.holdThread(for: demo())
        let (heard, lines) = (rig.web.calls.count, rig.given.permissive.count)
        let calls: [SlackCall] = [
            .history(channel: channel, limit: 30),
            .thread(channel: channel, ts: SlackFixtures.ts(3)),
        ]
        let (service, given) = (rig.service, rig.given)
        for call in calls {
            given.chosen["demo"] = [channel]
            let gate = TestGate()
            defer { gate.openAll() }
            service.holdReaderLine { await gate.pass() }
            // This runs once the call below has reached its first wait, which is for the held
            // work, as both run on the main actor.
            let untick = Task {
                #expect(await gate.waitUntilHolding(1))
                given.chosen["demo"] = [other]
                gate.openAll()
            }
            let answer = await call.serve(with: service, for: demo())
            await untick.value
            expectEqual(answer, .failure(.channelNotChosen), "\(call)")
        }
        #expect(await readerSettles(rig.reader))
        expectEqual(rig.web.calls.count, heard)
        expectEqual(rig.given.permissive.count, lines)
        await rig.stop()
    }

    // A channel unticked while the reader works for a read of it, or slack-read turned off, is
    // refused when the reader answers, by the check the service makes as it hands the answer
    // over, with no Permissive line.
    @Test func aChannelUntickedWhileTheReaderWorkedIsRefused() async throws {
        let cases: [(thread: Bool, untick: Bool, refusal: CallRefusal)] = [
            (false, true, .channelNotChosen), (true, true, .channelNotChosen),
            (false, false, .notAllowed),
        ]
        for (thread, untick, refusal) in cases {
            let rig = try await Rig()
            let parent = SlackFixtures.message(3, replies: 1)
            rig.web.always(.conversationsHistory, SlackFixtures.page([parent]))
            rig.web.always(
                .conversationsReplies,
                SlackFixtures.page([
                    parent, SlackFixtures.message(4, thread: SlackFixtures.ts(3)),
                ]))
            let switches = Switches()
            let module = demo(switches)
            // A thread needs its parent read first, so the reader holds it.
            if thread { _ = await rig.service.history(channel: channel, limit: 30, for: module) }
            let lines = rig.given.permissive.count
            let gate = TestGate()
            defer { gate.openAll() }
            rig.web.hold(thread ? .conversationsReplies : .conversationsHistory, at: gate)
            let service = rig.service
            let reading = Task {
                if thread {
                    return await service.thread(
                        channel: channel, ts: SlackFixtures.ts(3), for: module)
                }
                return await service.history(channel: channel, limit: 30, for: module)
            }
            #expect(await gate.waitUntilHolding(1))
            if untick { rig.given.chosen["demo"] = [other] } else { switches.slackRead = false }
            gate.openAll()
            await expectEqual(ended(reading).map(\.pending), .failure(refusal), "\(thread)")
            expectEqual(rig.given.permissive.count, lines, "\(thread)")
            await rig.stop()
        }
    }

    // 1D M2: each call carries the mark the service took as it checked it, the stops and leaves
    // it had handed the reader by then. A stop the reader hears that the mark doesn't count, as
    // one the service hands after the check would be when the reader's actor runs it before the
    // ask, refuses all four calls before the reader queues anything, and such a leave of a
    // channel refuses the reads of that channel. A stop and a leave handed over before the check
    // count in the mark, so the calls after them are answered, and a stop handed after the check
    // that reaches the reader while the ask waits there for Slack's budget refuses it too, so no
    // order of the two lets a read through.
    @Test func eachAskCarriesTheMarkFromItsCheck() async throws {
        let module = demo()
        let calls: [SlackCall] = [
            .history(channel: channel, limit: 30),
            .thread(channel: channel, ts: SlackFixtures.ts(3)), .channels,
            .user(id: SlackFixtures.author),
        ]
        // A rig whose reader holds a thread's parent and its author, so only the mark can keep
        // any of the calls from Slack.
        func reading() async throws -> Rig {
            let rig = try await Rig()
            await rig.holdThread(for: module)
            return rig
        }

        // The reader hears a stop, or a leave of the channel, that the service hasn't counted,
        // after a leave of the other channel that it has, so a read is refused only when its mark
        // counts its own channel's leaves. A stop refuses all four calls and a leave the two reads
        // of the channel, while the channel list and a user lookup are held to stops only, so the
        // list comes back as the service cuts it and the author as nobody, as the reader has let
        // go of who wrote in the channel the module left.
        for leaving in [false, true] {
            let rig = try await reading()
            rig.service.moduleLeft("demo", channels: [other])
            await rig.service.waitForReader()
            if leaving {
                await rig.reader.moduleLeft("demo", channels: [channel])
            } else {
                await rig.reader.moduleStopped("demo")
            }
            let (heard, lines) = (rig.web.calls.count, rig.given.permissive.count)
            let reads = {
                rig.web.calls(.conversationsHistory).count
                    + rig.web.calls(.conversationsReplies).count
            }
            let read = reads()
            let refusal: CallRefusal = leaving ? .channelNotChosen : .moduleOff
            for call in calls[0...1] {
                let answer = await call.serve(with: rig.service, for: module)
                expectEqual(answer, .failure(refusal), "\(call)")
            }
            let names = await calls[2].serve(with: rig.service, for: module)
            let user = await calls[3].serve(with: rig.service, for: module)
            if leaving {
                let list = [SlackChannel(id: channel, name: "general").wire]
                expectEqual(names, .success(.array(list)))
                expectEqual(user, .success(.null))
            } else {
                expectEqual(names, .failure(.moduleOff))
                expectEqual(user, .failure(.moduleOff))
            }
            #expect(await readerSettles(rig.reader))
            expectEqual(reads(), read, "\(leaving)")
            if !leaving {
                expectEqual(rig.web.calls.count, heard)
                expectEqual(rig.given.permissive.count, lines)
            }
            await rig.stop()
        }

        // The service hands a stop and the leave of an unticked channel before the calls.
        let counted = try await reading()
        counted.service.moduleStopped("demo")
        counted.service.moduleLeft("demo", channels: [other])
        let history = await calls[0].serve(with: counted.service, for: module)
        expectEqual(stamps(history), [SlackFixtures.ts(3)])
        let thread = await calls[1].serve(with: counted.service, for: module)
        expectEqual(stamps(thread), [SlackFixtures.ts(3), SlackFixtures.ts(4)])
        let names = await calls[2].serve(with: counted.service, for: module)
        expectEqual(names, .success(.array([SlackChannel(id: channel, name: "general").wire])))
        let user = await calls[3].serve(with: counted.service, for: module)
        expectEqual(user, .success(SlackUser(id: SlackFixtures.author, name: "user-a").wire))
        await counted.stop()

        // The stop comes after the check and reaches the reader while the ask waits there.
        let late = try await reading()
        let gate = TestGate()
        defer { gate.openAll() }
        late.tokens.holdBudget(at: gate)
        let service = late.service
        let asking = Task { await service.history(channel: channel, limit: 30, for: module) }
        #expect(await gate.waitUntilHolding(1))
        late.service.moduleStopped("demo")
        await late.service.waitForReader()
        gate.openAll()
        await expectEqual(ended(asking).map(\.pending), .failure(.moduleOff))
        #expect(await readerSettles(late.reader))
        expectEqual(late.web.calls(.conversationsHistory).count, 1)
        await late.stop()
    }

    // The channel list and a user lookup checked before a leave the reader hears first, here of a
    // channel the module never read, are answered rather than refused, as neither is held to
    // leaves, and the author of the channel the module still has is found.
    @Test func aChannelsOrUserCallBeforeAnUnrelatedLeaveIsAnswered() async throws {
        let rig = try await Rig()
        let module = demo()
        await rig.holdThread(for: module)
        await rig.reader.moduleLeft("demo", channels: [other])
        let names = await SlackCall.channels.serve(with: rig.service, for: module)
        expectEqual(names, .success(.array([SlackChannel(id: channel, name: "general").wire])))
        let user = await SlackCall.user(id: SlackFixtures.author)
            .serve(with: rig.service, for: module)
        expectEqual(user, .success(SlackUser(id: SlackFixtures.author, name: "user-a").wire))
        await rig.stop()
    }

    // R4: a thread whose replies are far over the host's line keeps its parent and then the
    // newest replies that fit, oldest first, both from the reader and from a sample file, and the
    // answer the generated serve encodes fits answerBytes.
    @Test func aPageOverTheLineIsCut() async throws {
        let rig = try await Rig(budget: .ownApp)
        let text = String(repeating: "\u{20AC}", count: SlackMessage.textUnits)
        let parent = SlackFixtures.message(1, text: text, replies: 40)
        let replies = (2...41).map {
            SlackFixtures.message($0, text: text, thread: SlackFixtures.ts(1))
        }
        rig.web.always(.conversationsHistory, SlackFixtures.page([parent]))
        rig.web.always(.conversationsReplies, SlackFixtures.page([parent] + replies))
        let module = demo()
        _ = await rig.service.history(channel: channel, limit: 30, for: module)
        let thread = SlackCall.thread(channel: channel, ts: SlackFixtures.ts(1))
        let fromSlack = await thread.serve(with: rig.service, for: module)

        let message = { (n: Int) in
            SlackMessage(
                ts: SlackFixtures.ts(n), user: SlackFixtures.author, text: text,
                threadTs: SlackFixtures.ts(1), replies: n == 1 ? 40 : 0, edited: false)
        }
        let samples = SlackSamples(
            channels: nil, history: nil,
            threads: [SampleData.threadKey(channel: channel, ts: SlackFixtures.ts(1)):
                (1...41).map(message)],
            users: nil)
        let fromFile = await thread.serve(with: samples, for: module)

        for answer in [fromSlack, fromFile] {
            let kept = stamps(answer)
            expectEqual(kept.first, SlackFixtures.ts(1))
            #expect(kept.count > 2 && kept.count < 41)
            expectEqual(kept.dropFirst(), ArraySlice((43 - kept.count...41).map(SlackFixtures.ts)))
            guard case .success(let value) = answer else { continue }
            #expect(try JSONFile.encode(value, form: .compact).count <= SlackPage.answerBytes)
        }
        await rig.stop()
    }

    // R4: the service cuts a page before its last check, and the generated serve fits it again
    // for the router, which keeps every message of a page that's been cut, so nothing about the
    // page changes after that check. A thread the service hands over and a long channel page,
    // each over the line before its cut, and an empty page all go out exactly as they were.
    @Test func aCutPageGoesOutAsItWas() async throws {
        let rig = try await Rig(budget: .ownApp)
        let text = String(repeating: "\u{20AC}", count: SlackMessage.textUnits)
        let parent = SlackFixtures.message(1, text: text, replies: 40)
        let replies = (2...41).map {
            SlackFixtures.message($0, text: text, thread: SlackFixtures.ts(1))
        }
        rig.web.always(.conversationsHistory, SlackFixtures.page([parent]))
        rig.web.always(.conversationsReplies, SlackFixtures.page([parent] + replies))
        let module = demo()
        _ = await rig.service.history(channel: channel, limit: 30, for: module)
        let handed = await rig.service.thread(
            channel: channel, ts: SlackFixtures.ts(1), for: module)
        guard case .success(let thread) = handed else {
            Issue.record("The thread wasn't handed over: \(handed)")
            await rig.stop()
            return
        }
        #expect(thread.messages.count > 2 && thread.messages.count < 41)
        await expectEqual(CapabilityFit.thread(thread), thread.wire)

        let long = SlackPage(
            messages: (1...50).map { n in
                SlackMessage(
                    ts: SlackFixtures.ts(n), user: SlackFixtures.author, text: text,
                    threadTs: nil, replies: 0, edited: false)
            }, fetchedAt: 1_800_000_000_000, pending: true)
        let cut = long.cut(thread: false)
        #expect(cut.messages.count < 50)
        await expectEqual(CapabilityFit.history(cut), cut.wire)
        let empty = SlackPage(messages: [], fetchedAt: nil, pending: false)
        await expectEqual(CapabilityFit.history(empty), empty.wire)
        await expectEqual(CapabilityFit.thread(empty), empty.wire)
        await rig.stop()
    }

    // A sample run answers from its file: every channel it lists, a channel's newest limit
    // messages, a thread by its key, a user's name or null for one the file doesn't name, and
    // no-sample-data for a call or a key the file has no answer for.
    @Test func aSampleRunAnswersFromItsFile() async {
        let general = SlackChannel(id: channel, name: "general")
        let messages = [3, 2, 1].map { n in
            SlackMessage(
                ts: SlackFixtures.ts(n), user: SlackFixtures.author, text: "Message \(n)",
                threadTs: nil, replies: 0, edited: false)
        }
        let key = SampleData.threadKey(channel: channel, ts: SlackFixtures.ts(3))
        let samples = SlackSamples(
            channels: [general], history: [channel: messages], threads: [key: [messages[0]]],
            users: [SlackFixtures.author: "user-a"])
        let module = demo()
        let page = { (kept: [SlackMessage]) in
            WireValue?.some(SlackPage(messages: kept, fetchedAt: nil, pending: false).wire)
        }
        func answer(_ call: SlackCall, from samples: SlackSamples) async -> WireValue?? {
            switch await call.serve(with: samples, for: module) {
            case .success(let value): .some(value)
            case .failure(let refusal): refusal == .noSampleData ? .some(nil) : nil
            }
        }
        await expectEqual(answer(.channels, from: samples), .array([general.wire]))
        await expectEqual(
            answer(.history(channel: channel, limit: 2), from: samples),
            page(Array(messages.prefix(2))))
        await expectEqual(answer(.history(channel: other, limit: 2), from: samples), .some(nil))
        await expectEqual(
            answer(.thread(channel: channel, ts: SlackFixtures.ts(3)), from: samples),
            page([messages[0]]))
        await expectEqual(
            answer(.user(id: SlackFixtures.author), from: samples),
            SlackUser(id: SlackFixtures.author, name: "user-a").wire)
        await expectEqual(answer(.user(id: SlackFixtures.userID), from: samples), .null)

        let empty = SlackSamples(channels: nil, history: nil, threads: nil, users: nil)
        let calls: [SlackCall] = [
            .channels, .history(channel: channel, limit: 2),
            .thread(channel: channel, ts: SlackFixtures.ts(3)),
            .user(id: SlackFixtures.author),
        ]
        for call in calls {
            await expectEqual(answer(call, from: empty), .some(nil), "\(call)")
        }
    }

    // A sample file's names and texts are cut where the reader cuts Slack's own, as slack.json's
    // kept text and the reader's caps are the same numbers.
    @Test func theSpecsCutsAreTheReadersOwn() {
        let long = String(repeating: "a", count: SlackChannel.nameUnits + 5)
        let named = SlackChannel(wire: .object(["id": .string(channel), "name": .string(long)]))
        expectEqual(named?.name, String(repeating: "a", count: SlackChannel.nameUnits))
        let text = "\u{200B}" + String(repeating: "b", count: SlackMessage.textUnits + 1)
        let wire = WireValue.object([
            "ts": .string(SlackFixtures.ts(1)), "user": .null, "text": .string(text),
            "threadTs": .null, "replies": .number(0), "edited": .bool(false),
        ])
        expectEqual(SlackMessage(wire: wire)?.text, SlackMessage.clean(text))
        expectEqual(SlackMessage.clean(text).utf16.count, SlackMessage.textUnits)
    }

    // R8: a Slack id is matched by its UTF-8 bytes, so a Kelvin sign for a K is never an id,
    // wherever Bifrost checks one, and a call that names one is bad-input.
    @Test func aLookAlikeIdIsNoId() {
        let kelvin = "U0123ABC\u{212A}"
        #expect(SlackIDs.isUser("U0123ABCK"))
        #expect(!SlackIDs.isUser(kelvin))
        #expect(!SlackIDs.isConversation("C0123ABC\u{212A}"))
        #expect(!SlackIDs.isConversation("C0123ABCD\u{301}"))
        #expect(!SlackIDs.isTimestamp("176510160\u{FF10}.000100"))
        let args = WireValue.object(["id": .string(kelvin)])
        expectEqual(SlackCall.parse(.user, args: args, limits: .standard), .failure(.badInput))
        expectEqual(
            ModuleCall.parse(name: "slack.user", args: args, limits: .standard),
            .failure(.badInput))
    }

    // A left-out limit is slackHistoryDefault as it is, as it always has been, even under caps a
    // test lowers below it, and a limit that's given has to be in the range.
    @Test func aLeftOutLimitIsTheDefault() {
        var lowered = CallLimits.standard
        lowered.slackHistory = 1...10
        let leftOut = WireValue.object(["channel": .string(channel)])
        let given = WireValue.object(["channel": .string(channel), "limit": .number(11)])
        for limits in [CallLimits.standard, lowered] {
            expectEqual(
                SlackCall.parse(.history, args: leftOut, limits: limits),
                .success(.history(channel: channel, limit: limits.slackHistoryDefault)))
        }
        expectEqual(SlackCall.parse(.history, args: given, limits: lowered), .failure(.badInput))
        expectEqual(
            SlackCall.parse(.history, args: given, limits: .standard),
            .success(.history(channel: channel, limit: 11)))
    }

    // MARK: Through the core

    // Each Slack call answers from the reader in its own shape: the chosen channels Slack still
    // has, by name, which Settings then names too; a channel's newest messages with when Bifrost
    // read them; a thread's parent and replies; and a user's name. Each read writes its
    // Permissive line, and the hub hears the channel whose messages the read changed.
    @Test(.tags(.realProcess)) func slackCallsAnswerFromTheReader() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        let channel = SlackFixtures.channel
        let ts = SlackFixtures.ts
        bed.web.answer(
            .conversationsInfo,
            SlackFixtures.info(SlackFixtures.channelObject(channel, name: "general")))
        bed.web.answer(
            .conversationsHistory,
            SlackFixtures.page([
                SlackFixtures.message(3, replies: 2), SlackFixtures.message(2),
                SlackFixtures.message(1),
            ]))
        bed.web.answer(
            .conversationsReplies,
            SlackFixtures.page([
                SlackFixtures.message(3, replies: 2), SlackFixtures.message(4, thread: ts(3)),
                SlackFixtures.message(5, thread: ts(3)),
            ]))
        bed.web.answer(.usersInfo, SlackFixtures.user(SlackFixtures.author, display: "user-a"))

        let general = SlackChannel(id: channel, name: "general")
        await expectEqual(bed.call("slack.channels"), .value(.array([general.wire])))
        expectEqual(bed.core.channelName(channel), "general")
        let history = await bed.call("slack.history", ["channel": .string(channel)])
        expectEqual(stamps(history), [ts(3), ts(2), ts(1)])
        guard case .value(.object(let page)) = history else {
            Issue.record("slack.history didn't give a page.")
            return
        }
        expectEqual(page["fetchedAt"], .number(1_800_000_000_000))
        expectEqual(page["pending"], .bool(false))
        #expect(await waitUntil { bed.updates.values.contains([channel]) })
        #expect(bed.connections.values.isEmpty)
        let thread = await bed.call(
            "slack.thread", ["channel": .string(channel), "ts": .string(ts(3))])
        expectEqual(stamps(thread), [ts(3), ts(4), ts(5)])
        await expectEqual(
            bed.call("slack.user", ["id": .string(SlackFixtures.author)]),
            .value(
                .object(["id": .string(SlackFixtures.author), "name": .string("user-a")])))
        expectEqual(
            bed.permissive,
            [
                "demo: listed its Slack channels.", "demo: read Slack channel \(channel).",
                "demo: read a Slack thread in \(channel).",
                "demo: looked up Slack users.",
            ])
        await bed.stop()
    }

    // Whatever a module reads, the Event log names the module, what it read and where, and never
    // holds a message's text, a channel's name or a user's.
    @Test(.tags(.realProcess)) func aLogLineHoldsNoMessageText() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        let channel = SlackFixtures.channel
        let texts = ["Lunch at the usual place?", "Yes, see you there.", "Running late"]
        bed.web.answer(
            .conversationsInfo,
            SlackFixtures.info(SlackFixtures.channelObject(channel, name: "team-chat")))
        bed.web.answer(
            .conversationsHistory,
            SlackFixtures.page([
                SlackFixtures.message(3, text: texts[0], replies: 1),
                SlackFixtures.message(2, text: texts[2]),
            ]))
        bed.web.answer(
            .conversationsReplies,
            SlackFixtures.page([
                SlackFixtures.message(3, text: texts[0], replies: 1),
                SlackFixtures.message(4, text: texts[1], thread: SlackFixtures.ts(3)),
            ]))
        bed.web.answer(.usersInfo, SlackFixtures.user(SlackFixtures.author, display: "user-b"))
        _ = await bed.call("slack.channels")
        _ = await bed.call("slack.history", ["channel": .string(channel)])
        _ = await bed.call(
            "slack.thread", ["channel": .string(channel), "ts": .string(SlackFixtures.ts(3))])
        #expect(
            await bed.call("slack.user", ["id": .string(SlackFixtures.author)]) != .value(.null))
        expectEqual(bed.permissive.count, 4)
        for line in bed.lines.values {
            for text in texts + ["team-chat", "user-b"] {
                #expect(!line.contains(text), "\(line)")
            }
        }
        await bed.stop()
    }

    // A channel the user didn't choose is refused before the reader is asked, so Slack hears
    // nothing about it and the reader keeps nothing for it.
    @Test(.tags(.realProcess)) func aChannelThatWasntChosenIsRefused() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        let other = SlackFixtures.otherChannel
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        let refused = CallRefusal.channelNotChosen.outcome
        await expectEqual(bed.call("slack.history", ["channel": .string(other)]), refused)
        await expectEqual(
            bed.call(
                "slack.thread", ["channel": .string(other), "ts": .string(SlackFixtures.ts(1))]),
            refused)
        #expect(bed.web.calls.isEmpty)
        await expectEqual(bed.reader.cachedCount(other), 0)
        #expect(bed.permissive.isEmpty)
        await bed.stop()
    }

    // A direct message, a group message and a channel the user didn't choose are refused with the
    // same code, so the answer says nothing about what the id is, and Slack hears nothing.
    @Test(.tags(.realProcess)) func aDirectMessageIsNeverChosen() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let ids = ["D0EXAMPLE01", "G0EXAMPLE01", SlackFixtures.otherChannel]
        let bed = try await SlackBed(rig, chosen: ["D0EXAMPLE01", SlackFixtures.channel])
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        for id in ids {
            let refused = CallRefusal.channelNotChosen.outcome
            await expectEqual(bed.call("slack.history", ["channel": .string(id)]), refused, "\(id)")
            let ts = WireValue.string(SlackFixtures.ts(1))
            await expectEqual(
                bed.call("slack.thread", ["channel": .string(id), "ts": ts]), refused,
                "\(id)")
        }
        #expect(bed.web.calls.isEmpty)
        #expect(bed.permissive.isEmpty)
        await bed.stop()
    }

    // A heimdall.json somebody typed a direct and a group message's id into opens without them,
    // so a module can't read them, while the channel beside them stays.
    @Test(.tags(.realProcess)) func aDirectMessageTypedIntoTheFileIsRefused() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        await bed.core.waitForWrites()
        let support = rig.folder.url.appending(path: "reads", directoryHint: .isDirectory)
        let file = HeimdallStore.file(in: support)
        let typed = String(decoding: try Data(contentsOf: file), as: UTF8.self).replacing(
            #""\#(SlackFixtures.channel)""#,
            with: #""D0EXAMPLE01","G0EXAMPLE01","\#(SlackFixtures.channel)""#)
        #expect(typed.contains("D0EXAMPLE01"))
        try Data(typed.utf8).write(to: file)
        let next = HeimdallCore(
            supportFolder: support,
            jobsRoot: rig.folder.url.appending(path: "jobs/typed", directoryHint: .isDirectory),
            links: rig.links.links, slack: SlackParts(account: bed.account, reader: bed.reader),
            clock: rig.clock, log: { _ in })
        rig.others.record(next)
        let demo = bed.demo
        next.lists.list(demo)
        await next.waitForOpen()
        expectEqual(next.channels(of: "demo"), [SlackFixtures.channel])
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        let router = next.router(for: demo, isOn: { true })
        for id in ["D0EXAMPLE01", "G0EXAMPLE01"] {
            await expectEqual(
                rig.call(router, "slack.history", ["channel": .string(id)]),
                CallRefusal.channelNotChosen.outcome, "\(id)")
        }
        #expect(bed.web.calls.isEmpty)
        let read = await rig.call(
            router, "slack.history", ["channel": .string(SlackFixtures.channel)])
        expectEqual(stamps(read), [SlackFixtures.ts(1)])
        next.stopAll()
        await bed.stop()
    }

    // A channel the user unticks is refused from the next call on, though the reader still holds
    // its messages.
    @Test(.tags(.realProcess)) func untickingAChannelRefusesTheNextCall() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let (channel, other) = (SlackFixtures.channel, SlackFixtures.otherChannel)
        let bed = try await SlackBed(rig, chosen: [channel, other])
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        let first = await bed.call("slack.history", ["channel": .string(other)])
        expectEqual(stamps(first), [SlackFixtures.ts(1)])
        bed.core.setChannels([channel], module: "demo")
        await expectEqual(
            bed.call("slack.history", ["channel": .string(other)]),
            CallRefusal.channelNotChosen.outcome)
        expectEqual(bed.web.calls(.conversationsHistory).count, 1)
        await bed.stop()
    }

    // Slack not connected is slack-not-connected, and the reader isn't asked: in a build with no
    // Slack, once Slack has signed Bifrost out, and from the moment a Disconnect starts, while
    // the account still says it's connected. A sign-out and a Disconnect each tell the hub which
    // workspace went, and the next connect which one came, after which reads work again.
    @Test(.tags(.realProcess)) func aDisconnectedSlackRefusesWithItsCode() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let channel = SlackFixtures.channel
        let history: [String: WireValue] = ["channel": .string(channel)]
        let user: [String: WireValue] = ["id": .string(SlackFixtures.author)]
        let notConnected = CallRefusal.slackNotConnected.outcome
        let demo = rig.module("demo", asks: [.slackRead])
        rig.list(demo)
        await rig.core.waitForOpen()
        rig.core.setChannels([channel], module: "demo")
        #expect(await rig.allow(demo))
        let noSlack = rig.core.router(for: demo, isOn: { true })
        await expectEqual(rig.call(noSlack, "slack.channels"), notConnected)
        await expectEqual(rig.call(noSlack, "slack.history", history), notConnected)

        // The keychain has no sign-in for this workspace, so the reader's first token signs
        // Slack out.
        let signedOut = try await SlackBed(rig, named: "signed-out", accountTokens: true)
        await expectEqual(signedOut.call("slack.history", history), notConnected)
        #expect(await waitUntil { isSignedOut(signedOut.account) })
        #expect(signedOut.updates.values.isEmpty)
        expectEqual(signedOut.connections.values, [SlackFixtures.teamID])
        await expectEqual(signedOut.call("slack.user", user), notConnected)
        #expect(signedOut.web.calls.isEmpty)
        await signedOut.stop()

        let bed = try await SlackBed(rig, named: "going")
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        await bed.account.onDisconnect()
        expectEqual(bed.core.isSlackConnected, false)
        await expectEqual(bed.call("slack.history", history), notConnected)
        #expect(bed.web.calls.isEmpty)
        bed.account.onConnect()
        expectEqual(bed.connections.values, [SlackFixtures.teamID, SlackFixtures.teamID])
        expectEqual(stamps(await bed.call("slack.history", history)), [SlackFixtures.ts(1)])
        await bed.stop()
    }

    // M1: channel names that haven't come within the reader's 30 s wait are Bifrost waiting its
    // turn, not Slack failing, so slack.channels says too-fast rather than call-failed, which the
    // framework takes as the end of the read until Refresh. The lookup goes on, so the next ask
    // has the name.
    @Test(.tags(.realProcess)) func channelNamesStillComingSayTooFast() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        let channel = SlackFixtures.channel
        bed.web.answer(
            .conversationsInfo, .rateLimited(.seconds(40)),
            SlackFixtures.info(SlackFixtures.channelObject(channel, name: "general")))
        let call = Task { await bed.call("slack.channels") }
        #expect(await waitUntil { bed.web.calls(.conversationsInfo).count == 1 })
        rig.clock.advance(by: .seconds(30))
        await expectEqual(ended(call), CallRefusal.tooFast.outcome)
        rig.clock.advance(by: .seconds(10))
        #expect(await waitUntil { bed.web.calls(.conversationsInfo).count == 2 })
        let general = SlackChannel(id: channel, name: "general")
        await expectEqual(bed.call("slack.channels"), .value(.array([general.wire])))
        expectEqual(bed.web.calls(.conversationsInfo).count, 2)
        await bed.stop()
    }

    // Slack's own failure reaches the module as call-failed with the usual message, and the method
    // and Slack's code go to the Event log only. Only a channel Slack doesn't have is
    // channel-not-readable: every other refusal, one Bifrost doesn't know among them, says nothing
    // about whether the channel is there or public. Nothing was read, so there's no Permissive
    // line.
    @Test(
        .tags(.realProcess),
        arguments: [
            ("channel_not_found", CallRefusal.channelNotReadable), ("missing_scope", .callFailed),
            ("not_in_channel", .callFailed), ("a_code_nobody_knows", .callFailed),
            ("internal_error", .callFailed),
        ])
    func aSlackFailureHasItsDetailInTheLogOnly(code: String, refusal: CallRefusal) async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        bed.web.answer(.conversationsHistory, SlackFixtures.failure(code))
        let outcome = await bed.call("slack.history", ["channel": .string(SlackFixtures.channel)])
        expectEqual(outcome, refusal.outcome)
        let line = "Slack's answer was \(code)."
        #expect(await waitUntil { bed.lines.values.contains(line) })
        #expect(bed.permissive.isEmpty)
        await bed.stop()
    }

    // A chosen channel that turns private, or goes, is channel-not-readable for its messages and
    // its threads once a lookup has said so, with no more asked of Slack, and slack.channels, which
    // made the lookup, leaves it out, so the code tells a module nothing that list didn't. A
    // channel the user hasn't ticked is channel-not-chosen whatever Slack thinks of it.
    @Test(.tags(.realProcess), arguments: ["private", "unsaid", "gone"])
    func aChannelThatIsntPublicAnyMoreSaysSo(_ what: String) async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        let channel = SlackFixtures.channel
        let parent = SlackFixtures.message(1, replies: 1)
        bed.web.answer(.conversationsHistory, SlackFixtures.page([parent]))
        var object = SlackFixtures.channelObject(channel, name: "general")
        if what == "private" { object["is_private"] = true }
        if what == "unsaid" { object["is_private"] = nil }
        bed.web.answer(
            .conversationsInfo,
            what == "gone"
                ? SlackFixtures.failure("channel_not_found") : SlackFixtures.info(object))
        let history: [String: WireValue] = ["channel": .string(channel)]
        let thread = history.merging(["ts": .string(SlackFixtures.ts(1))]) { $1 }
        guard case .value = await bed.call("slack.history", history) else {
            Issue.record("The channel's first read didn't give its page.")
            return
        }
        await expectEqual(bed.call("slack.channels"), .value(.array([])))
        let refused = CallRefusal.channelNotReadable.outcome
        await expectEqual(bed.call("slack.history", history), refused)
        await expectEqual(bed.call("slack.thread", thread), refused)
        expectEqual(bed.web.calls(.conversationsHistory).count, 1)
        #expect(bed.web.calls(.conversationsReplies).isEmpty)
        let unticked: [String: WireValue] = ["channel": .string("C0EXAMPLE99")]
        await expectEqual(bed.call("slack.history", unticked), CallRefusal.channelNotChosen.outcome)
        await bed.stop()
    }

    // R3: 50 messages of 4,000 units of text that takes three bytes a unit would be far over
    // the host's line cap, so the page keeps the newest that fit, and the module gets a page
    // rather than call-too-large. One more message wouldn't have fitted.
    @Test(.tags(.realProcess)) func aLongPageIsCutToFitTheLine() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig, budget: .ownApp)
        let text = String(repeating: "\u{20AC}", count: SlackMessage.textUnits)
        let messages = (0..<50).map { SlackFixtures.message(60 - $0, text: text) }
        bed.web.answer(.conversationsHistory, SlackFixtures.page(messages))
        let answer = await bed.call(
            "slack.history", ["channel": .string(SlackFixtures.channel), "limit": .number(50)])
        let kept = stamps(answer)
        #expect(!kept.isEmpty && kept.count < 50)
        expectEqual(kept.first, SlackFixtures.ts(60))
        let line = HostMessage.result(id: Int(Int32.max), outcome: answer)
        #expect(try line.encoded().count <= HostLimits.lineBytes)
        let one = SlackMessage(
            ts: SlackFixtures.ts(1), user: SlackFixtures.author, text: text, threadTs: nil,
            replies: 0, edited: false)
        let size = try JSONFile.encode(one.wire, form: .compact).count
        guard case .value(let value) = answer else { return }
        #expect(try JSONFile.encode(value, form: .compact).count + size + 1 > SlackPage.answerBytes)
        await bed.stop()
    }

    // R4: a module that looks up 1,000 users it has never read about gets null for each, Slack
    // hears nothing, and the Event log gets one line.
    @Test(.tags(.realProcess)) func aThousandUserLookupsLogOneLine() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        // The call cap lets 100 through a second. They go together, as one after another each would
        // wait for its own turn on the main actor behind every other test.
        for second in 0..<10 {
            if second > 0 { rig.clock.advance(by: .seconds(1)) }
            let calls = (0..<100).map { index in
                let id = String(format: "U%09d", second * 100 + index)
                return Task { await bed.call("slack.user", ["id": .string(id)]) }
            }
            for call in calls { await expectEqual(call.value, .value(.null)) }
        }
        #expect(bed.web.calls(.usersInfo).isEmpty)
        expectEqual(bed.permissive, ["demo: looked up Slack users."])
        await bed.stop()
    }

    // R8: a module whose run has ended stops the reader working for it. Its read that waits for
    // Slack's budget is dropped, so nothing reaches Slack once the budget allows it.
    @Test(.tags(.realProcess)) func aStoppedModuleLeavesNothingQueued() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let (channel, other) = (SlackFixtures.channel, SlackFixtures.otherChannel)
        let bed = try await SlackBed(rig, chosen: [channel, other])
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        let first = await bed.call("slack.history", ["channel": .string(channel)])
        expectEqual(stamps(first), [SlackFixtures.ts(1)])
        let waiting = await bed.call("slack.history", ["channel": .string(other)])
        guard case .value(.object(let page)) = waiting else {
            Issue.record("The second read didn't give a page.")
            return
        }
        expectEqual(page["pending"], .bool(true))
        bed.core.slackService.moduleStopped("demo")
        await bed.core.slackService.waitForReader()
        rig.clock.advance(by: .seconds(61))
        #expect(await readerSettles(bed.reader))
        expectEqual(bed.web.calls(.conversationsHistory).count, 1)
        await bed.stop()
    }

    // Turning slack-read off stops the reader working for the module, as a run ending does. Its
    // read that waits for Slack's budget is dropped, so nothing reaches Slack once the budget
    // allows it.
    @Test(.tags(.realProcess)) func slackReadTurnedOffLeavesNothingQueued() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let (channel, other) = (SlackFixtures.channel, SlackFixtures.otherChannel)
        let bed = try await SlackBed(rig, chosen: [channel, other])
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        _ = await bed.call("slack.history", ["channel": .string(channel)])
        let waiting = await bed.call("slack.history", ["channel": .string(other)])
        guard case .value(.object(let page)) = waiting else {
            Issue.record("The second read didn't give a page.")
            return
        }
        expectEqual(page["pending"], .bool(true))
        bed.core.setPermission(.slackRead, on: false, module: "demo")
        await bed.core.slackService.waitForReader()
        rig.clock.advance(by: .seconds(61))
        #expect(await readerSettles(bed.reader))
        expectEqual(bed.web.calls(.conversationsHistory).count, 1)
        await bed.stop()
    }

    // A read that loses its channel or slack-read while the reader works for it is refused when
    // the reader answers, with no Permissive line: an untick gives channel-not-chosen and the
    // switch turned off gives not-allowed, for each call that reads Slack.
    @Test(.tags(.realProcess)) func aReadThatLosesItsAccessMeanwhileIsRefused() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let (channel, other) = (SlackFixtures.channel, SlackFixtures.otherChannel)
        let ts = SlackFixtures.ts
        let history: [String: WireValue] = ["channel": .string(channel)]
        let thread: [String: WireValue] = ["channel": .string(channel), "ts": .string(ts(3))]
        let user: [String: WireValue] = ["id": .string(SlackFixtures.author)]
        let cases: [(SlackMethod, String, [String: WireValue], Bool, CallRefusal)] = [
            (.conversationsHistory, "slack.history", history, true, .channelNotChosen),
            (.conversationsHistory, "slack.history", history, false, .notAllowed),
            (.conversationsReplies, "slack.thread", thread, true, .channelNotChosen),
            (.conversationsInfo, "slack.channels", [:], false, .notAllowed),
            (.usersInfo, "slack.user", user, false, .notAllowed),
        ]
        for (index, (method, name, args, untick, refusal)) in cases.enumerated() {
            // One channel when the switch goes off, so the channel list needs one lookup.
            let chosen = untick ? [channel, other] : [channel]
            let bed = try await SlackBed(rig, named: "held-\(index)", chosen: chosen)
            let parent = SlackFixtures.message(3, replies: 1)
            bed.web.always(.conversationsHistory, SlackFixtures.page([parent]))
            bed.web.always(
                .conversationsReplies,
                SlackFixtures.page([parent, SlackFixtures.message(4, thread: ts(3))]))
            bed.web.always(
                .conversationsInfo,
                SlackFixtures.info(SlackFixtures.channelObject(channel, name: "general")))
            bed.web.always(.usersInfo, SlackFixtures.user(SlackFixtures.author, display: "user-a"))
            // A thread or a user needs the channel read first, so the reader holds the parent
            // and its author.
            if method == .conversationsReplies || method == .usersInfo {
                _ = await bed.call("slack.history", history)
            }
            let lines = bed.permissive.count
            let gate = TestGate()
            defer { gate.openAll() }
            bed.web.hold(method, at: gate)
            let reading = Task { await bed.call(name, args) }
            #expect(await gate.waitUntilHolding(1), "\(name)")
            if untick {
                bed.core.setChannels([other], module: "demo")
            } else {
                bed.core.setPermission(.slackRead, on: false, module: "demo")
            }
            gate.openAll()
            await expectEqual(ended(reading), refusal.outcome, "\(name)")
            expectEqual(bed.permissive.count, lines, "\(name)")
            await bed.stop()
        }
    }

    // A read inside the reader when its channel is unticked and ticked again is dropped there,
    // and the module gets channel-not-chosen rather than slack-not-connected while Slack's
    // connected, so it asks again once it hears about the channel. One the reader drops as the
    // run stops is module-off.
    @Test(.tags(.realProcess)) func aReadDroppedInsideTheReaderSaysWhy() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let (channel, other) = (SlackFixtures.channel, SlackFixtures.otherChannel)
        let history: [String: WireValue] = ["channel": .string(channel)]
        for stops in [false, true] {
            let bed = try await SlackBed(rig, named: "dropped-\(stops)", chosen: [channel, other])
            bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
            let gate = TestGate()
            defer { gate.openAll() }
            bed.tokens.holdBudget(at: gate)
            let reading = Task { await bed.call("slack.history", history) }
            #expect(await gate.waitUntilHolding(1))
            if stops {
                bed.core.slackService.moduleStopped("demo")
            } else {
                bed.core.setChannels([other], module: "demo")
                bed.core.setChannels([channel, other], module: "demo")
            }
            await bed.core.slackService.waitForReader()
            gate.openAll()
            let refusal: CallRefusal = stops ? .moduleOff : .channelNotChosen
            await expectEqual(ended(reading), refusal.outcome)
            expectEqual(stamps(await bed.call("slack.history", history)), [SlackFixtures.ts(1)])
            await bed.stop()
        }
    }

    // R4(b): a module that loses a channel can't look up the people it only saw there, even
    // though the reader still knows their names.
    @Test(.tags(.realProcess)) func aChannelLeftTakesItsPeopleWithIt() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let (channel, other) = (SlackFixtures.channel, SlackFixtures.otherChannel)
        let bed = try await SlackBed(rig, chosen: [channel, other])
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        bed.web.always(.usersInfo, SlackFixtures.user(SlackFixtures.author, display: "user-a"))
        _ = await bed.call("slack.history", ["channel": .string(channel)])
        let user: [String: WireValue] = ["id": .string(SlackFixtures.author)]
        let userA = WireValue.object([
            "id": .string(SlackFixtures.author), "name": .string("user-a"),
        ])
        await expectEqual(bed.call("slack.user", user), .value(userA))
        bed.core.setChannels([other], module: "demo")
        await expectEqual(bed.call("slack.user", user), .value(.null))
        expectEqual(bed.web.calls(.usersInfo).count, 1)
        await bed.stop()
    }

    // A Slack call waits for what's been handed to the reader before it, so a run's stop that's
    // slow to arrive can't overtake the next run's first read and drop it: the read waits until
    // the stop has landed, and its fetch then stays queued and runs once the budget allows.
    @Test(.tags(.realProcess)) func aReadAfterAStopWaitsForIt() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let (channel, other) = (SlackFixtures.channel, SlackFixtures.otherChannel)
        let bed = try await SlackBed(rig, chosen: [channel, other])
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        // This read spends the minute's history budget.
        _ = await bed.call("slack.history", ["channel": .string(channel)])
        let checks = Count()
        let router = bed.core.router(
            for: bed.demo,
            isOn: {
                checks.value += 1
                return true
            })
        let gate = TestGate()
        defer { gate.openAll() }
        bed.core.slackService.holdReaderLine { await gate.pass() }
        bed.core.slackService.moduleStopped("demo")
        #expect(await gate.waitUntilHolding(1))
        let reading = Task {
            await router.answer(name: "slack.history", args: .object(["channel": .string(other)]))
        }
        let end = TaskEnd(reading)
        // The router's two checks that the module's on come just before the service starts, and
        // the read can't end while the stop ahead of it is held.
        #expect(await waitUntil { checks.value >= 2 })
        #expect(!end.ended)
        gate.open()
        guard case .value(.object(let page)) = await ended(reading) else {
            Issue.record("The read after the stop didn't give a page.")
            return
        }
        expectEqual(page["pending"], .bool(true))
        rig.clock.advance(by: .seconds(61))
        #expect(await readerSettles(bed.reader))
        expectEqual(bed.web.calls(.conversationsHistory).count, 2)
        await bed.stop()
    }
}
