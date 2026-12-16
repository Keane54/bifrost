import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Slack's own service over a connected account from a test folder and a reader on a fake Slack
// that runs on the test's clock, with fake tokens, and its samples. The test gives the service
// the channels each module chose, the modules that hold slack-read and every channel, and writes
// down each update, loss and Permissive line it hands on. One test runs a whole core. Nothing
// here reaches Slack or the keychain.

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
// while both switches are on, as CoreServices reads the grant.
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
    var every = [channel, other]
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
            channels: { given.chosen[$0] ?? [] }, readers: { given.holders },
            everyChannel: { given.every }, picking: { given.pickers },
            permissive: { part, module, target in
                given.events.append("\(module): \(part.line(target))")
            })
        service.onUpdate = { channels, connection in
            given.events.append("update \(channels.joined(separator: ",")) \(connection)")
        }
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

@MainActor
@Suite("Slack service", .testTimeLimit)
struct SlackServiceTests {
    // A Disconnect, once the reader has dropped what it held, tells every service of the core
    // that each module whose record holds slack-read has lost it, and only those.
    @Test func aDisconnectTellsEachModuleThatHeldSlackRead() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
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
        defer { core.stopAll() }
        let hearing = LossHearing()
        core.lifecycle.append(hearing)
        func module(_ id: String, asks: ModulePermission) -> ModuleEntry {
            let manifest = ModuleManifest(
                id: id, name: "Demo", framework: 1,
                panels: [ModulePanel(id: "main", title: "Demo")],
                permissions: [PermissionRequest(permission: asks, reason: "To try it.")])
            return ModuleEntry(
                manifest: manifest, folder: "", codeSha256: "", manifestSha256: nil, origin: .dev)
        }
        let (reads, quiet) = (module("reads", asks: .slackRead), module("quiet", asks: .notify))
        core.listed = { id in [reads, quiet].first { $0.id == id } }
        await core.waitForOpen()
        core.setChannels([channel], module: "reads")
        core.allow(reads)
        core.allow(quiet)
        #expect(core.granted(.slackRead, to: reads))

        await account.onDisconnect()
        #expect(hearing.heard == ["revoked slack-read reads"])
        #expect(!core.isSlackConnected)
        await reader.stop()
    }

    // The loss comes last, once the reader has forgotten everything and every channel has heard
    // of the change of connection, and it names every module that holds slack-read. The next
    // connect only tells the channels again.
    @Test func theLossComesOnceTheReaderHasLetGo() async throws {
        let rig = try await Rig()
        rig.given.holders = ["alpha", "demo"]
        await rig.account.onDisconnect()
        let update = "update \(channel),\(other) true"
        #expect(rig.given.events == ["forgetAll", update, "lost slack-read alpha,demo"])
        #expect(!rig.service.isConnected)
        rig.account.onConnect()
        #expect(rig.service.isConnected)
        #expect(rig.given.events == ["forgetAll", update, "lost slack-read alpha,demo", update])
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
            #expect(first.map { $0.messages.map(\.ts) } == .success([SlackFixtures.ts(1)]))
            let waiting = await rig.service.history(channel: other, limit: 30, for: module)
            #expect(waiting.map(\.pending) == .success(true))
            rig.service.revoked(permission, module: "demo")
            await rig.service.waitForReader()
            rig.clock.advance(by: .seconds(61))
            #expect(await readerSettles(rig.reader))
            let fetches = permission == .slackRead ? 1 : 2
            #expect(rig.web.calls(.conversationsHistory).count == fetches, "\(permission)")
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
            while await rig.reader.names([], for: id, seen: ReaderMark(stops: counted, leaves: 0))
                == .failure(.moduleStopped)
            {
                counted += 1
            }
            return counted
        }
        rig.service.runStarted("demo")
        _ = await rig.service.history(channel: channel, limit: 30, for: module)
        let waiting = await rig.service.history(channel: other, limit: 30, for: module)
        #expect(waiting.map(\.pending) == .success(true))
        rig.service.runEnded(module: "demo")
        await rig.service.waitForReader()
        #expect(await stops() == 1)

        let again = await rig.service.history(channel: other, limit: 30, for: module)
        #expect(again.map(\.pending) == .success(true))
        rig.service.runEnded(module: "demo")
        rig.service.runEnded(module: "never-ran")
        await rig.service.waitForReader()
        #expect(await stops() == 1)
        #expect(await stops("never-ran") == 0)
        rig.clock.advance(by: .seconds(61))
        #expect(await readerSettles(rig.reader))
        let fetches = rig.web.calls(.conversationsHistory)
        #expect(fetches.map { $0.args["channel"] } == [channel, other])

        // Two stops in a row leave nothing behind, so the next read is answered as ever.
        rig.service.moduleStopped("demo")
        rig.service.moduleStopped("demo")
        await rig.service.waitForReader()
        #expect(await stops() == 3)
        let read = await rig.service.history(channel: other, limit: 30, for: module)
        #expect(read.map { $0.messages.map(\.ts) } == .success([SlackFixtures.ts(1)]))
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
                service.toReader { _ in await gate.pass() }
                // This runs once the call below has reached its first wait, which is for the
                // held work, as both run on the main actor.
                let turnOff = Task {
                    #expect(await gate.waitUntilHolding(1))
                    change.off(switches)
                    gate.openAll()
                }
                let answer = await call.serve(with: service, for: demo(switches))
                await turnOff.value
                #expect(answer == .failure(change.refusal), "\(call)")
            }
        }
        #expect(await readerSettles(rig.reader))
        #expect(rig.web.calls.count == heard)
        #expect(rig.given.permissive.count == lines)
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
            service.toReader { _ in await gate.pass() }
            // This runs once the call below has reached its first wait, which is for the held
            // work, as both run on the main actor.
            let untick = Task {
                #expect(await gate.waitUntilHolding(1))
                given.chosen["demo"] = [other]
                gate.openAll()
            }
            let answer = await call.serve(with: service, for: demo())
            await untick.value
            #expect(answer == .failure(.channelNotChosen), "\(call)")
        }
        #expect(await readerSettles(rig.reader))
        #expect(rig.web.calls.count == heard)
        #expect(rig.given.permissive.count == lines)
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
            #expect(await ended(reading).map(\.pending) == .failure(refusal), "\(thread)")
            #expect(rig.given.permissive.count == lines, "\(thread)")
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
                #expect(answer == .failure(refusal), "\(call)")
            }
            let names = await calls[2].serve(with: rig.service, for: module)
            let user = await calls[3].serve(with: rig.service, for: module)
            if leaving {
                let list = [SlackChannel(id: channel, name: "general").wire]
                #expect(names == .success(.array(list)))
                #expect(user == .success(.null))
            } else {
                #expect(names == .failure(.moduleOff))
                #expect(user == .failure(.moduleOff))
            }
            #expect(await readerSettles(rig.reader))
            #expect(reads() == read, "\(leaving)")
            if !leaving {
                #expect(rig.web.calls.count == heard)
                #expect(rig.given.permissive.count == lines)
            }
            await rig.stop()
        }

        // The service hands a stop and the leave of an unticked channel before the calls.
        let counted = try await reading()
        counted.service.moduleStopped("demo")
        counted.service.moduleLeft("demo", channels: [other])
        let history = await calls[0].serve(with: counted.service, for: module)
        #expect(stamps(history) == [SlackFixtures.ts(3)])
        let thread = await calls[1].serve(with: counted.service, for: module)
        #expect(stamps(thread) == [SlackFixtures.ts(3), SlackFixtures.ts(4)])
        let names = await calls[2].serve(with: counted.service, for: module)
        #expect(names == .success(.array([SlackChannel(id: channel, name: "general").wire])))
        let user = await calls[3].serve(with: counted.service, for: module)
        #expect(user == .success(SlackUser(id: SlackFixtures.author, name: "user-a").wire))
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
        #expect(await ended(asking).map(\.pending) == .failure(.moduleOff))
        #expect(await readerSettles(late.reader))
        #expect(late.web.calls(.conversationsHistory).count == 1)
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
        #expect(names == .success(.array([SlackChannel(id: channel, name: "general").wire])))
        let user = await SlackCall.user(id: SlackFixtures.author)
            .serve(with: rig.service, for: module)
        #expect(user == .success(SlackUser(id: SlackFixtures.author, name: "user-a").wire))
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
            #expect(kept.first == SlackFixtures.ts(1))
            #expect(kept.count > 2 && kept.count < 41)
            #expect(kept.dropFirst() == ArraySlice((43 - kept.count...41).map(SlackFixtures.ts)))
            guard case .success(let value) = answer else { continue }
            #expect(try JSONFile.encode(value, form: .compact).count <= SlackPage.answerBytes)
        }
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
        #expect(await answer(.channels, from: samples) == .array([general.wire]))
        #expect(
            await answer(.history(channel: channel, limit: 2), from: samples)
                == page(Array(messages.prefix(2))))
        #expect(await answer(.history(channel: other, limit: 2), from: samples) == .some(nil))
        #expect(
            await answer(.thread(channel: channel, ts: SlackFixtures.ts(3)), from: samples)
                == page([messages[0]]))
        #expect(
            await answer(.user(id: SlackFixtures.author), from: samples)
                == SlackUser(id: SlackFixtures.author, name: "user-a").wire)
        #expect(await answer(.user(id: SlackFixtures.userID), from: samples) == .null)

        let empty = SlackSamples(channels: nil, history: nil, threads: nil, users: nil)
        let calls: [SlackCall] = [
            .channels, .history(channel: channel, limit: 2),
            .thread(channel: channel, ts: SlackFixtures.ts(3)),
            .user(id: SlackFixtures.author),
        ]
        for call in calls {
            #expect(await answer(call, from: empty) == .some(nil), "\(call)")
        }
    }

    // A sample file's names and texts are cut where the reader cuts Slack's own, as slack.json's
    // kept text and the reader's caps are the same numbers.
    @Test func theSpecsCutsAreTheReadersOwn() {
        let long = String(repeating: "a", count: SlackChannel.nameUnits + 5)
        let named = SlackChannel(wire: .object(["id": .string(channel), "name": .string(long)]))
        #expect(named?.name == String(repeating: "a", count: SlackChannel.nameUnits))
        let text = "\u{200B}" + String(repeating: "b", count: SlackMessage.textUnits + 1)
        let wire = WireValue.object([
            "ts": .string(SlackFixtures.ts(1)), "user": .null, "text": .string(text),
            "threadTs": .null, "replies": .number(0), "edited": .bool(false),
        ])
        #expect(SlackMessage(wire: wire)?.text == SlackMessage.clean(text))
        #expect(SlackMessage.clean(text).utf16.count == SlackMessage.textUnits)
    }

    // R8: a Slack id is matched by its UTF-8 bytes, so a Kelvin sign for a K is never an id,
    // wherever Bifrost checks one, and a call that names one is bad-input.
    @Test func aLookAlikeIdIsNoId() {
        let kelvin = "U0123ABC\u{212A}"
        #expect(SlackIDs.isUser("U0123ABCK"))
        #expect(!SlackIDs.isUser(kelvin))
        #expect(!SlackIDs.isChannel("C0123ABC\u{212A}"))
        #expect(!SlackIDs.isChannel("C0123ABCD\u{301}"))
        #expect(!SlackIDs.isTimestamp("176510160\u{FF10}.000100"))
        let args = WireValue.object(["id": .string(kelvin)])
        #expect(SlackCall.parse(.user, args: args, limits: .standard) == .failure(.badInput))
        #expect(
            ModuleCall.parse(name: "slack.user", args: args, limits: .standard)
                == .failure(.badInput))
    }

    // A left-out limit is slackHistoryDefault as it is, as it always has been, even under caps a
    // test lowers below it, and a limit that's given has to be in the range.
    @Test func aLeftOutLimitIsTheDefault() {
        var lowered = CallLimits.standard
        lowered.slackHistory = 1...10
        let leftOut = WireValue.object(["channel": .string(channel)])
        let given = WireValue.object(["channel": .string(channel), "limit": .number(11)])
        for limits in [CallLimits.standard, lowered] {
            #expect(
                SlackCall.parse(.history, args: leftOut, limits: limits)
                    == .success(.history(channel: channel, limit: limits.slackHistoryDefault)))
        }
        #expect(SlackCall.parse(.history, args: given, limits: lowered) == .failure(.badInput))
        #expect(
            SlackCall.parse(.history, args: given, limits: .standard)
                == .success(.history(channel: channel, limit: 11)))
    }
}
